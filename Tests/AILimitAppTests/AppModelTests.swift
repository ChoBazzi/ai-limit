import AILimitCore
import AILimitShared
import XCTest

@MainActor
final class AppModelTests: XCTestCase {
    private struct Denied: Error {}
    private actor Gate {
        private var open = false
        private(set) var waiting = 0
        var isOpen: Bool { open }
        func release() { open = true }
        /// Ignores cancellation like a request that is already on the wire.
        func pass() async { waiting += 1; while !open { await Task.yield() } }
    }
    private nonisolated static let cursorUsage = Data(#"{"individualUsage":{"plan":{"totalPercentUsed":25}}}"#.utf8)

    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }
    private func model(_ root: URL, _ connections: [Connection], secrets: FakeSecrets, http: FakeHTTP = FakeHTTP(), notifier: FakeNotifier? = nil, connectivity: FakeConnectivity? = nil) throws -> AppModel {
        if !connections.isEmpty {
            var settings = ConnectionSettings(); settings.connections = connections
            try SettingsStore(directory: root).save(settings)
        }
        return AppModel(settingsStore: SettingsStore(directory: root), secrets: secrets, http: http, loginItem: FakeLoginItem(),
                        notifier: notifier ?? FakeNotifier(), connectivity: connectivity ?? FakeConnectivity())
    }
    private func saved(_ root: URL) throws -> [Connection] { try SettingsStore(directory: root).load().connections }
    private func account(_ provider: ProviderID, _ id: String, direct: Bool = false) -> Connection {
        var connection = Connection(provider: provider, enabled: true, consentedAt: Date(), id: id, accountName: id)
        connection.directAuthentication = direct ? true : nil
        return connection
    }
    private func wait(_ condition: () async -> Bool) async throws {
        for _ in 0..<1000 { if await condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
        XCTFail("Timed out")
    }

    func testFailedDeletionKeepsAccountAndLogin() async throws {
        let root = try directory(); let secrets = FakeSecrets(["a": "session=1"])
        let model = try model(root, [account(.cursor, "a")], secrets: secrets)
        secrets.setRemoveFailure(Denied(), for: "a")
        await model.disconnect("a")
        XCTAssertEqual(try saved(root).map(\.id), ["a"]); XCTAssertEqual(model.settings.connections.map(\.id), ["a"])
        secrets.setRemoveFailure(nil, for: "a")

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        await model.disconnect("a")
        XCTAssertEqual(try secrets.load("a"), "session=1", "The login must survive when settings cannot be saved")
        XCTAssertEqual(model.settings.connections.map(\.id), ["a"])

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        await model.disconnect("a")
        XCTAssertNil(try secrets.load("a")); XCTAssertEqual(try saved(root).count, 0)
        await model.prepareForTermination()
    }

    func testFailedDeletionDoesNotTurnAnExpiredLoginIntoAConnectedOne() async throws {
        let root = try directory(); let secrets = FakeSecrets(["a": "session=1"])
        let usage = UsageSnapshot(provider: .cursor, windows: [QuotaWindow(id: "w", title: "w", usedPercent: 25)], source: .unofficialWeb, fetchedAt: Date())
        try SharedSnapshot(updatedAt: Date(), providers: [ProviderState(provider: .cursor, status: .ready, lastSuccess: usage, connectionID: "a", accountName: "a")])
            .encoded().write(to: root.appendingPathComponent("snapshot-v1.json"))
        let model = try model(root, [account(.cursor, "a")], secrets: secrets, http: FakeHTTP { _ in HTTPResponse(status: 401, body: Data()) })
        try await wait { model.snapshot.providers.first?.status == .needsAuthentication }
        secrets.setRemoveFailure(Denied(), for: "a")
        await model.disconnect("a")
        await model.coordinator.refresh(trigger: .activation) // Rejected logins keep their retry delay.
        let state = try await XCTUnwrapAsync(await model.coordinator.current().providers.first)
        XCTAssertEqual(state.status, .needsAuthentication); XCTAssertNotNil(state.lastSuccess)
        await model.prepareForTermination()
    }
    private func XCTUnwrapAsync<T>(_ value: T?) async throws -> T { try XCTUnwrap(value) }

    func testFailedReplacementKeepsPreviousLoginAndSettings() async throws {
        let root = try directory(); let secrets = FakeSecrets(["a": "session=1"])
        let model = try model(root, [account(.cursor, "a")], secrets: secrets, http: FakeHTTP { _ in HTTPResponse(status: 200, body: Self.cursorUsage) })
        model.selectAccount("a"); model.accountName = "renamed"
        secrets.setSaveFailure(Denied(), for: "a")
        let connected = await model.connect(.cursor, rawSecret: "session=2", executable: nil, organization: nil, codexHome: nil)
        XCTAssertFalse(connected)
        XCTAssertEqual(try secrets.load("a"), "session=1"); XCTAssertEqual(try saved(root).map(\.accountName), ["a"])
        secrets.setSaveFailure(nil, for: "a")
        let retried = await model.connect(.cursor, rawSecret: "session=2", executable: nil, organization: nil, codexHome: nil)
        XCTAssertTrue(retried); XCTAssertEqual(try saved(root).map(\.accountName), ["renamed"])
        XCTAssertTrue(try XCTUnwrap(secrets.load("a")).contains("session=2"))
        await model.prepareForTermination()
    }

    func testQuittingWhileStoringFinishesTheVerifiedConnection() async throws {
        let root = try directory(); let secrets = FakeSecrets(["a": "session=1"]); let gate = Gate()
        let model = try model(root, [account(.cursor, "a")], secrets: secrets, http: FakeHTTP { request in
            if request.headers["Cookie"] == "session=1" { await gate.pass() }
            return HTTPResponse(status: 200, body: Self.cursorUsage)
        })
        model.selectAccount("a"); model.accountName = "new"
        try await wait { await gate.waiting == 1 } // The old login's refresh is in flight, so storing has to drain it.
        let connecting = Task { await model.connect(.cursor, rawSecret: "session=2", executable: nil, organization: nil, codexHome: nil) }
        try await wait { model.busy }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try secrets.load("a"), "session=1")
        let quitting = Task { await model.prepareForTermination() }
        try await wait { model.terminating }
        await gate.release()
        await quitting.value
        XCTAssertTrue(try XCTUnwrap(secrets.load("a")).contains("session=2"), "Stored before the app may exit")
        XCTAssertEqual(try saved(root).map(\.accountName), ["new"])
        let connected = await connecting.value
        XCTAssertTrue(connected)
    }

    func testUnreadableSiblingDoesNotBlockLoginButUnreadableTargetDoes() async throws {
        let root = try directory(); let secrets = FakeSecrets(["b": "damaged"])
        secrets.setLoadFailure(Denied(), for: "a")
        let model = try model(root, [account(.codex, "a", direct: true), account(.codex, "b", direct: true)], secrets: secrets)
        let login = DirectCredential(provider: .codex, accessToken: "x", metadata: ["accountID": "1", "subject": "1"])
        try await model.validateAccountBinding(login, replacing: account(.codex, "new", direct: true))
        try await model.validateAccountBinding(login, replacing: account(.codex, "b", direct: true))
        do { try await model.validateAccountBinding(login, replacing: account(.codex, "a", direct: true)); XCTFail("Identity could not be checked") } catch is Denied {}
        await model.prepareForTermination()
    }

    func testDiagnosticReportOmitsNamesAndSecretsAndHistoryFollowsAccounts() async throws {
        let root = try directory(); let secrets = FakeSecrets(["a": "session=top-secret"])
        var connection = account(.cursor, "a"); connection.accountName = "비밀 이름"
        let model = try model(root, [connection], secrets: secrets, http: FakeHTTP { _ in HTTPResponse(status: 200, body: Self.cursorUsage) })
        try await wait { model.snapshot.providers.first?.status == .ready && !(model.snapshot.providers.first?.lastSuccess?.windows ?? []).isEmpty }
        let window = try XCTUnwrap(model.snapshot.providers.first?.lastSuccess?.windows.first)
        XCTAssertEqual(model.usageHistory.samples(accountID: "a", window: window).map(\.usedPercent), [25])
        let report = model.diagnosticReport
        XCTAssertTrue(report.contains("cursor #a: manual, ready")); XCTAssertTrue(report.contains("cursor.com/api/usage-summary"))
        XCTAssertFalse(report.contains("비밀 이름")); XCTAssertFalse(report.contains("top-secret"))
        await model.disconnect("a")
        try await wait { model.usageHistory.samples(accountID: "a", window: window).isEmpty }
        await model.prepareForTermination()
    }

    func testAntigravityDirectLoginIsTurnedOffAndItsTokenRemoved() async throws {
        let root = try directory(); let requests = Gate()
        let token = try DirectCredential(provider: .antigravity, accessToken: "google", refreshToken: "refresh").encoded()
        let secrets = FakeSecrets(["g": token, "c": "session=1"])
        let http = FakeHTTP { request in
            if request.url.host != "cursor.com" { await requests.release() }
            return HTTPResponse(status: 200, body: Self.cursorUsage)
        }
        secrets.setRemoveFailure(Denied(), for: "g")
        let first = try model(root, [account(.antigravity, "g", direct: true), account(.cursor, "c")], secrets: secrets, http: http)
        try await wait { first.snapshot.providers.first { $0.connectionID == "c" }?.status == .ready }
        XCTAssertEqual(first.settings.connections.map(\.enabled), [false, true])
        XCTAssertNotNil(first.snapshot.providers.first { $0.connectionID == "g" }?.message, "The user is told why the account is off")
        first.persistPreferences() // An unrelated save must not lose track of the token that is still stored.
        await first.prepareForTermination()
        XCTAssertNotNil(try secrets.load("g"))

        secrets.setRemoveFailure(nil, for: "g")
        let second = try model(root, [], secrets: secrets, http: http)
        try await wait { (try? self.saved(root).first { $0.id == "g" }?.directAuthentication) == .some(nil) }
        XCTAssertNil(try secrets.load("g")); XCTAssertNotNil(try secrets.load("c"))
        XCTAssertEqual(second.settings.connections.map(\.id), ["g", "c"]); XCTAssertEqual(second.settings.connections.map(\.enabled), [false, true])
        second.selectAccount("g"); second.startDirectLogin(.antigravity)
        XCTAssertFalse(second.busy); XCTAssertNil(second.oauthProgress)
        await second.prepareForTermination()
        let contacted = await requests.isOpen
        XCTAssertFalse(contacted, "No request may leave for Google")
    }

    func testLowPowerLengthensAndOfflinePausesAutomaticRefresh() async throws {
        XCTAssertEqual(AppModel.refreshMinutes(chosen: 1, lowPower: false), 1)
        XCTAssertEqual(AppModel.refreshMinutes(chosen: 3, lowPower: true), 10)
        let connectivity = FakeConnectivity()
        let model = try model(try directory(), [], secrets: FakeSecrets(), connectivity: connectivity)
        connectivity.report(false); XCTAssertFalse(model.isOnline)
        connectivity.report(true); XCTAssertTrue(model.isOnline)
        await model.prepareForTermination()
        XCTAssertTrue(connectivity.stopped)
    }
}
