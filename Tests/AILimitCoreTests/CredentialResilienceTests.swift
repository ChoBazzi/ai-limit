import XCTest
@testable import AILimitCore
import AILimitShared

private final class RefusingSecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]
    private var refusing: Bool
    init(_ values: [String: String], refusing: Bool = false) { self.values = values; self.refusing = refusing }
    func refuse(_ value: Bool) { lock.withLock { refusing = value } }
    func value(_ id: String) -> String? { lock.withLock { values[id] } }
    func load(_ accountID: String) throws -> String? { value(accountID) }
    func save(_ secret: String, for accountID: String) throws {
        try lock.withLock {
            if refusing { throw UsageError.configuration("denied") }
            values[accountID] = secret
        }
    }
    func remove(_ accountID: String) throws { lock.withLock { values[accountID] = nil } }
    func removeAll() throws { lock.withLock { values.removeAll() } }
}

/// Codex-shaped server that accepts only the listed access tokens.
private actor TokenHTTP: HTTPTransport {
    private var accepted: Set<String>
    private var hold = false
    private(set) var refreshTokens: [String] = []
    private(set) var usageCalls = 0
    private let rejection: Int
    init(accepted: Set<String>, rejection: Int = 401) { self.accepted = accepted; self.rejection = rejection }
    func setHold(_ value: Bool) { hold = value }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if request.url.path == "/oauth/token" {
            let body = String(decoding: request.body ?? Data(), as: UTF8.self)
            let token = body.split(separator: "&").first { $0.hasPrefix("refresh_token=") }.map { String($0.dropFirst(14)) } ?? ""
            refreshTokens.append(token)
            return response(#"{"access_token":"access\#(refreshTokens.count)","refresh_token":"refresh\#(refreshTokens.count)","expires_in":3600}"#)
        }
        guard request.url.path == "/backend-api/wham/usage" else { return HTTPResponse(status: 404, body: Data()) }
        usageCalls += 1
        while hold { try await Task.sleep(for: .milliseconds(5)) }
        let token = request.headers["Authorization"]?.replacingOccurrences(of: "Bearer ", with: "") ?? ""
        return accepted.contains(token) ? response(#"{"rate_limit":{"primary_window":{"used_percent":25}}}"#) : HTTPResponse(status: rejection, body: Data())
    }
}

final class CredentialResilienceTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func codex(_ id: String = "work") -> Connection {
        var connection = Connection(provider: .codex, enabled: true, consentedAt: fixedNow, id: id, accountName: id)
        connection.directAuthentication = true
        return connection
    }
    private func credential(expiresIn seconds: TimeInterval, refresh: String? = "refresh0") throws -> String {
        try DirectCredential(provider: .codex, accessToken: "access0", refreshToken: refresh, expiresAt: fixedNow.addingTimeInterval(seconds)).encoded()
    }

    func testRotatedTokenSurvivesARefusingKeychainAndIsStoredLater() async throws {
        let secrets = RefusingSecrets(["work": try credential(expiresIn: 0)], refusing: true)
        let http = TokenHTTP(accepted: ["access1"])
        let coordinator = UsageCoordinator(connections: [codex()], secrets: secrets, http: http, store: SnapshotStore(groupURL: nil, fallbackDirectory: try directory()), now: { fixedNow })
        await coordinator.refresh()
        var state = await coordinator.current().providers[0]
        XCTAssertEqual(state.status, .ready)
        XCTAssertNotNil(state.message, "The user must learn that quitting can end this login")
        XCTAssertTrue(secrets.value("work")!.contains("access0"))
        await coordinator.refresh()
        var spent = await http.refreshTokens
        XCTAssertEqual(spent, ["refresh0"], "A consumed refresh token must not be used twice")
        secrets.refuse(false)
        await coordinator.refresh()
        state = await coordinator.current().providers[0]
        XCTAssertEqual(state.status, .ready); XCTAssertNil(state.message)
        XCTAssertTrue(secrets.value("work")!.contains("refresh1"))
        spent = await http.refreshTokens
        XCTAssertEqual(spent, ["refresh0"])
    }

    func testShutdownStoresARetainedToken() async throws {
        let secrets = RefusingSecrets(["work": try credential(expiresIn: 0)], refusing: true)
        let coordinator = UsageCoordinator(connections: [codex()], secrets: secrets, http: TokenHTTP(accepted: ["access1"]), store: SnapshotStore(groupURL: nil, fallbackDirectory: try directory()), now: { fixedNow })
        await coordinator.refresh()
        secrets.refuse(false)
        await coordinator.shutdown()
        XCTAssertTrue(secrets.value("work")!.contains("refresh1"))
    }

    func testReplacingOrRemovingALoginDropsTheRetainedToken() async throws {
        let store = RefusingSecrets(["a": "old", "b": "old"], refusing: true)
        let secrets = RetainingSecretStore(store)
        await secrets.saveRotated("rotated-a", for: "a"); await secrets.saveRotated("rotated-b", for: "b")
        XCTAssertThrowsError(try secrets.save("new", for: "a"))
        XCTAssertEqual(try secrets.load("a"), "rotated-a", "A failed replacement keeps the only usable token")
        store.refuse(false)
        try secrets.save("new", for: "a"); try secrets.remove("b")
        XCTAssertEqual(try secrets.load("a"), "new"); XCTAssertNil(try secrets.load("b"))
        await secrets.retryUnsaved("b")
        XCTAssertNil(store.value("b"), "A deleted login must not come back")
    }

    func testTokenRejectedBeforeExpiryIsRenewedOnce() async throws {
        let secrets = RefusingSecrets(["work": try credential(expiresIn: 3600)])
        let http = TokenHTTP(accepted: ["access1"])
        let context = FetchContext(connection: codex(), secrets: secrets, http: http, now: { fixedNow })
        let usage = try await AuthenticatedUsageProvider(id: .codex).fetch(context: context)
        XCTAssertEqual(usage.windows.first?.usedPercent, 25)
        XCTAssertTrue(secrets.value("work")!.contains("refresh1"))

        let revoked = TokenHTTP(accepted: [])
        do { _ = try await AuthenticatedUsageProvider(id: .codex).fetch(context: FetchContext(connection: codex(), secrets: secrets, http: revoked, now: { fixedNow })); XCTFail("Expected rejection") }
        catch UsageError.authentication {}
        let (renewals, calls) = (await revoked.refreshTokens.count, await revoked.usageCalls)
        XCTAssertEqual(renewals, 1); XCTAssertEqual(calls, 2)
    }

    func testRenewalNeedsARefreshTokenAndAnActualTokenRejection() async throws {
        for (secret, http) in [(try credential(expiresIn: 3600, refresh: nil), TokenHTTP(accepted: [])), (try credential(expiresIn: 3600), TokenHTTP(accepted: [], rejection: 403))] {
            do { _ = try await AuthenticatedUsageProvider(id: .codex).fetch(context: FetchContext(connection: codex(), secrets: RefusingSecrets(["work": secret]), http: http, now: { fixedNow })); XCTFail("Expected rejection") }
            catch UsageError.authentication {}
            let renewals = await http.refreshTokens
            XCTAssertEqual(renewals, [])
        }
    }

    func testManualSessionCannotReachAnotherService() async throws {
        let sealed = try Credentials.sealed("sessionKey=secret", for: .claude)
        XCTAssertEqual(try Credentials.unsealed(sealed, for: .claude), "sessionKey=secret")
        XCTAssertThrowsError(try Credentials.unsealed(sealed, for: .cursor))
        XCTAssertThrowsError(try Credentials.unsealed(credential(expiresIn: 60), for: .codex), "A direct login is not a manual session")
        let devin = #"{"devin_session_token":"a","devin_auth1_token":"b","devin_account_id":"c","devin_primary_org_id":"d"}"#
        XCTAssertEqual(try Credentials.unsealed(devin, for: .windsurf), devin)
        XCTAssertEqual(try Credentials.unsealed("a=b", for: .cursor), "a=b", "Sessions saved by earlier versions stay readable")

        XCTAssertThrowsError(try Credentials.validate("sessionKey=sk-ant-sid", for: .cursor))
        XCTAssertThrowsError(try Credentials.validate("pplx.visitor-id=1; __Secure-authjs.session-token=x", for: .cursor))
        XCTAssertNoThrow(try Credentials.validate("WorkosCursorSessionToken=x; other=1", for: .cursor))
    }

    func testDamagedKeychainRecordIsAnInvalidLoginNotAKeychainFailure() throws {
        let service = "dev.bazzi.ai-limit.tests." + UUID().uuidString
        let store = KeychainStore(service: service)
        defer { try? store.removeAll() }
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "a", kSecValueData as String: Data([0xFF, 0xFE, 0x00])]
        try XCTSkipUnless(SecItemAdd(item as CFDictionary, nil) == errSecSuccess, "No usable Keychain")
        let value = try XCTUnwrap(store.load("a"))
        XCTAssertThrowsError(try DirectCredential.decode(value, for: .codex))
    }

    func testOfflineSkipsAutomaticQueriesAndResumesOnReconnect() async throws {
        let http = TokenHTTP(accepted: ["access0"])
        let coordinator = UsageCoordinator(connections: [codex()], secrets: RefusingSecrets(["work": try credential(expiresIn: 3600)]), http: http, store: SnapshotStore(groupURL: nil, fallbackDirectory: try directory()), now: { fixedNow })
        await coordinator.setOnline(false)
        await coordinator.refresh(trigger: .scheduled); await coordinator.refresh(trigger: .activation)
        var calls = await http.usageCalls
        XCTAssertEqual(calls, 0)
        await coordinator.refresh(trigger: .manual)
        calls = await http.usageCalls
        XCTAssertEqual(calls, 1, "An explicit request still tries")
        await coordinator.setOnline(true)
        await coordinator.refresh(trigger: .activation) // Joins the query started by reconnecting.
        calls = await http.usageCalls
        XCTAssertGreaterThanOrEqual(calls, 2)
        await coordinator.shutdown()
    }

    func testSavedCopyKeepsTheLastResultDuringAQuery() async throws {
        let root = try directory(); let file = root.appendingPathComponent("snapshot-v1.json")
        let http = TokenHTTP(accepted: ["access0"])
        let coordinator = UsageCoordinator(connections: [codex(), codex("other")], secrets: RefusingSecrets(["work": try credential(expiresIn: 3600), "other": try credential(expiresIn: 3600)]), http: http, store: SnapshotStore(groupURL: nil, fallbackDirectory: root), now: { fixedNow })
        await coordinator.refresh()
        await http.setHold(true)
        let query = Task { await coordinator.refresh(only: "work") }
        while await coordinator.current().providers.first(where: { $0.id == "work" })?.status != .loading { await Task.yield() }
        await coordinator.rename("other", accountName: "renamed") // Writes the file meanwhile.
        let saved = try XCTUnwrap(SnapshotReader.read(file))
        XCTAssertEqual(saved.providers.map(\.status), [.ready, .ready])
        XCTAssertEqual(saved.providers.last?.accountName, "renamed")
        await http.setHold(false); await query.value
    }

    func testReplacingAnAccountNeverSavesItAsRunning() async throws {
        let root = try directory(); let file = root.appendingPathComponent("snapshot-v1.json")
        let http = TokenHTTP(accepted: ["access0"])
        let coordinator = UsageCoordinator(connections: [codex(), codex("other")], secrets: RefusingSecrets(["work": try credential(expiresIn: 3600), "other": try credential(expiresIn: 3600)]), http: http, store: SnapshotStore(groupURL: nil, fallbackDirectory: root), now: { fixedNow })
        await coordinator.refresh()
        await http.setHold(true)
        let query = Task { await coordinator.refresh(only: "work") }
        while await http.usageCalls < 3 { await Task.yield() }
        await coordinator.pause("work"); await coordinator.rename("other", accountName: "renamed")
        XCTAssertEqual(SnapshotReader.read(file)?.providers.map(\.status), [.ready, .ready])
        await http.setHold(false); await query.value
        await coordinator.refresh(only: "work")
        var calls = await http.usageCalls
        XCTAssertEqual(calls, 3, "A paused account is not queried")
        await coordinator.resume("work"); await coordinator.refresh(only: "work")
        calls = await http.usageCalls
        XCTAssertEqual(calls, 4)
    }

    func testAccountWithoutAnySourceStaysListedAfterRestart() async throws {
        let account = Connection(provider: .claude, id: "local", accountName: "로컬")
        let coordinator = UsageCoordinator(connections: [account], store: SnapshotStore(groupURL: nil, fallbackDirectory: try directory()))
        let providers = await coordinator.current().providers
        XCTAssertEqual(providers.map(\.accountName), ["로컬"]); XCTAssertEqual(providers.map(\.status), [.disconnected])
    }

    func testPartlyDamagedCopyIsRewritten() async throws {
        let root = try directory(); let file = root.appendingPathComponent("snapshot-v1.json")
        let valid = try SharedSnapshot(updatedAt: fixedNow, providers: [ProviderState(provider: .codex, connectionID: "work", accountName: "work")]).encoded()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        object["providers"] = (object["providers"] as! [Any]) + [["provider": "codex", "accountName": "삭제된 계정"]]
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        let coordinator = UsageCoordinator(connections: [codex()], store: SnapshotStore(groupURL: nil, fallbackDirectory: root))
        try await coordinator.cleanStaleSnapshotCopies()
        XCTAssertFalse(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("삭제된 계정"))
    }

    func testRefreshIntervalDefaultsAndRejectsUnknownValues() throws {
        func minutes(_ json: String) throws -> Int { try JSONDecoder().decode(ConnectionSettings.self, from: Data(json.utf8)).refreshMinutes }
        XCTAssertEqual(try minutes(#"{"schemaVersion":2,"connections":[]}"#), 1)
        XCTAssertEqual(try minutes(#"{"schemaVersion":2,"connections":[],"refreshMinutes":0}"#), 1)
        var settings = ConnectionSettings(); settings.refreshMinutes = 5
        XCTAssertEqual(try JSONDecoder().decode(ConnectionSettings.self, from: JSONEncoder().encode(settings)).refreshMinutes, 5)
    }
}
