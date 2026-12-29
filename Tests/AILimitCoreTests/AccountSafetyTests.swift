import XCTest
@testable import AILimitCore
import AILimitShared

/// Blocks chosen accounts like an unanswered Keychain prompt.
private final class PromptingSecrets: SecretStore, @unchecked Sendable {
    private let blocked: Set<String>
    private let blocksSaving: Bool
    private let gate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var values: [String: String]
    private var waiting = 0
    init(blocked: Set<String>, values: [String: String] = [:], blocksSaving: Bool = false) {
        self.blocked = blocked; self.values = values; self.blocksSaving = blocksSaving
    }
    func answerAll() { for _ in blocked { gate.signal() } }
    var prompts: Int { lock.withLock { waiting } }
    private func prompt(_ accountID: String) {
        guard blocked.contains(accountID) else { return }
        lock.withLock { waiting += 1 }
        gate.wait(); gate.signal()
    }
    func load(_ accountID: String) throws -> String? {
        if !blocksSaving { prompt(accountID) }
        return lock.withLock { values[accountID] } ?? "session=value"
    }
    func save(_ secret: String, for accountID: String) throws {
        if blocksSaving { prompt(accountID) }
        lock.withLock { values[accountID] = secret }
    }
    func remove(_ accountID: String) throws {}
    func removeAll() throws {}
}

private struct RotatingHTTP: HTTPTransport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if request.url.path == "/oauth/token" { return response(#"{"access_token":"new","refresh_token":"rotated","expires_in":3600}"#) }
        if request.url.host == "cursor.com" { return response(#"{"individualUsage":{"plan":{"totalPercentUsed":25}}}"#) }
        return response(#"{"rate_limit":{"primary_window":{"used_percent":25}}}"#)
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = fixedNow
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

@MainActor
final class AccountSafetyTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func cursor(_ id: String) -> Connection {
        Connection(provider: .cursor, enabled: true, consentedAt: fixedNow, id: id, accountName: id)
    }

    func testUnansweredSecretPromptsStallOnlyTheirAccountsAndNeverShutdown() async throws {
        let root = try directory()
        // More blocked accounts than collection slots.
        let blocked = (0..<4).map { cursor("blocked-\($0)") }
        let secrets = PromptingSecrets(blocked: Set(blocked.map(\.id)))
        defer { secrets.answerAll() }
        let http = MutableHTTP()
        let store = SnapshotStore(groupURL: nil, fallbackDirectory: root)
        let coordinator = UsageCoordinator(connections: blocked + [cursor("healthy")], secrets: secrets, http: http, store: store, now: { fixedNow })
        await coordinator.startRefresh(trigger: .scheduled)
        while secrets.prompts < blocked.count { try await Task.sleep(for: .milliseconds(5)) }
        for round in 1...2 {
            await coordinator.refresh(only: "healthy", trigger: .scheduled)
            let states = await coordinator.current().providers
            XCTAssertEqual(states.last?.status, .ready)
            XCTAssertEqual(states.dropLast().map(\.status), Array(repeating: .loading, count: 4))
            let calls = await http.calls
            XCTAssertGreaterThanOrEqual(calls, round)
        }
        await coordinator.shutdown()
        let saved = try XCTUnwrap(store.read()).providers
        XCTAssertEqual(saved.count, 5)
        XCTAssertFalse(saved.contains { $0.status == .loading }, "The widget must not keep showing a stopped refresh")
    }

    func testUnansweredTokenSavesReleaseSlotsAndKeepRotatedTokens() async throws {
        let rotating = (0..<3).map { index in
            var value = Connection(provider: .codex, enabled: true, consentedAt: fixedNow, id: "rotating-\(index)", accountName: "rotating")
            value.directAuthentication = true
            return value
        }
        let expiring = try DirectCredential(provider: .codex, accessToken: "old", refreshToken: "used", expiresAt: fixedNow).encoded()
        let secrets = PromptingSecrets(blocked: Set(rotating.map(\.id)), values: Dictionary(uniqueKeysWithValues: rotating.map { ($0.id, expiring) }), blocksSaving: true)
        let coordinator = UsageCoordinator(connections: rotating + [cursor("healthy")], secrets: secrets, http: RotatingHTTP(), store: SnapshotStore(groupURL: nil, fallbackDirectory: try directory()), now: { fixedNow })
        let round = Task { await coordinator.refresh(trigger: .scheduled) }
        while secrets.prompts < rotating.count { try await Task.sleep(for: .milliseconds(5)) }
        await coordinator.refresh(only: "healthy")
        let during = await coordinator.current().providers
        XCTAssertEqual(during.last?.status, .ready)
        secrets.answerAll()
        await round.value
        let finished = await coordinator.current().providers
        XCTAssertEqual(finished.map(\.status), Array(repeating: .ready, count: 4))
        for account in rotating {
            XCTAssertEqual(try DirectCredential.decode(XCTUnwrap(secrets.load(account.id)), for: .codex).refreshToken, "rotated")
        }
    }

    func testFailuresBackOffAutomaticQueriesButNotExplicitOnes() async throws {
        for (status, activationRetries) in [(401, false), (500, true)] {
            let clock = TestClock(); let http = MutableHTTP()
            await http.configure(status: status)
            let coordinator = UsageCoordinator(connections: [cursor("a")], secrets: SuppliedSecret("session=value"), http: http, store: SnapshotStore(groupURL: nil, fallbackDirectory: try directory()), now: { clock.now })
            func calls(after trigger: RefreshTrigger) async -> Int {
                await coordinator.refresh(trigger: trigger); return await http.calls
            }
            var expected = 1
            var count = await calls(after: .scheduled); XCTAssertEqual(count, expected)
            clock.advance(60)
            count = await calls(after: .scheduled); XCTAssertEqual(count, expected, "First retry waits two minutes")
            clock.advance(60)
            expected += 1
            count = await calls(after: .scheduled); XCTAssertEqual(count, expected)
            clock.advance(180)
            count = await calls(after: .scheduled); XCTAssertEqual(count, expected, "The wait doubles")
            if activationRetries { expected += 1 }
            count = await calls(after: .activation); XCTAssertEqual(count, expected)
            expected += 1
            count = await calls(after: .manual); XCTAssertEqual(count, expected)
            let failed = await coordinator.current().providers[0]
            XCTAssertNil(failed.retryAfter, "Only a server deadline may disable the refresh button")

            for _ in 0..<6 { _ = await calls(after: .manual) }
            expected += 6
            clock.advance(1799)
            count = await calls(after: .scheduled); XCTAssertEqual(count, expected)
            clock.advance(1)
            await http.configure(status: 200)
            expected += 1
            count = await calls(after: .scheduled); XCTAssertEqual(count, expected, "The wait never exceeds 30 minutes")
            expected += 1
            count = await calls(after: .scheduled); XCTAssertEqual(count, expected, "Success restores the normal schedule")
        }
    }

    func testAntigravityAutomaticQueriesStayTenMinutesApart() async throws {
        let clock = TestClock(); let process = RecordingProcess(version: "1.6.4", data: try fixture("antigravity.json"))
        let store = SnapshotStore(groupURL: nil, fallbackDirectory: try directory())
        let account = Connection(provider: .antigravity, enabled: true, executable: URL(fileURLWithPath: "/fixture/agy"), consentedAt: fixedNow, id: "a")
        func coordinator() -> UsageCoordinator { UsageCoordinator(connections: [account], secrets: SuppliedSecret(""), process: process, store: store, now: { clock.now }) }
        func queries() async -> Int { await process.commands.filter { $0 == ["usage", "--json"] }.count }
        let first = coordinator()
        await first.refresh(trigger: .scheduled)
        var count = await queries(); XCTAssertEqual(count, 1)
        clock.advance(300)
        await first.refresh(trigger: .scheduled); await first.refresh(trigger: .activation)
        count = await queries(); XCTAssertEqual(count, 1, "Neither the timer nor opening the menu may ask again")
        await first.shutdown()
        let restarted = coordinator()
        await restarted.refresh(trigger: .scheduled)
        count = await queries(); XCTAssertEqual(count, 1, "Restarting the app does not reset the interval")
        await restarted.refresh(trigger: .manual)
        count = await queries(); XCTAssertEqual(count, 2)
        clock.advance(599)
        await restarted.refresh(trigger: .scheduled)
        count = await queries(); XCTAssertEqual(count, 3, "A ten-minute timer must not skip every other round")
        clock.advance(-3600)
        await restarted.refresh(trigger: .scheduled)
        count = await queries(); XCTAssertEqual(count, 4, "A clock moved backwards does not stop queries")
    }

    func testLocalRecordsKeepUpdatingWhileProviderBacksOff() async throws {
        let logs = try directory(); let http = MutableHTTP()
        await http.configure(status: 401)
        func write(_ output: Int) throws {
            try Data("{\"type\":\"assistant\",\"timestamp\":\"2026-09-28T12:00:00Z\",\"requestId\":\"r\",\"message\":{\"id\":\"m\",\"stop_reason\":\"end_turn\",\"usage\":{\"input_tokens\":10,\"output_tokens\":\(output),\"cache_read_input_tokens\":0,\"cache_creation_input_tokens\":0}}}\n".utf8).write(to: logs.appendingPathComponent("usage.jsonl"), options: .atomic)
        }
        try write(1)
        let time = ISO8601DateFormatter().date(from: "2026-09-28T14:00:00Z")!
        let account = Connection(provider: .claude, enabled: true, localFolder: logs, localConsentedAt: time, claudeOrganization: "org", consentedAt: time, id: "a")
        let coordinator = UsageCoordinator(connections: [account], secrets: SuppliedSecret("sessionKey=value"), http: http, store: SnapshotStore(groupURL: nil, fallbackDirectory: try directory()), now: { time })
        await coordinator.refresh(trigger: .scheduled)
        try write(5)
        await coordinator.refresh(trigger: .scheduled)
        let state = await coordinator.current().providers[0]
        let calls = await http.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(state.status, .needsAuthentication)
        XCTAssertEqual(state.localTokens.first?.counters.total, 15)
    }

    func testAccountDeletionCleansEveryCopyAndRetriesWithoutChangingSiblings() async throws {
        for blockShared in [true, false] {
            let root = try directory()
            let group = root.appendingPathComponent("group.json")
            let fallbackDirectory = root.appendingPathComponent("private")
            let fallback = fallbackDirectory.appendingPathComponent("snapshot-v1.json")
            let store = SnapshotStore(groupURL: group, fallbackDirectory: fallbackDirectory)
            let coordinator = UsageCoordinator(connections: [cursor("deleted"), cursor("kept")], secrets: SuppliedSecret("session=value"), http: MutableHTTP(), store: store, now: { fixedNow })
            await coordinator.refresh()
            // An earlier App Group failure leaves an older app-only copy behind.
            _ = try SnapshotStore(groupURL: nil, fallbackDirectory: fallbackDirectory).write(await coordinator.current())
            let blocked = blockShared ? group : fallback
            try FileManager.default.removeItem(at: blocked)
            try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
            do { try await coordinator.disconnect("deleted"); XCTFail("An uncleaned copy must be reported") } catch {}
            try FileManager.default.removeItem(at: blocked)
            try await coordinator.cleanSnapshotCopies()
            for url in [group, fallback] {
                let copy = try XCTUnwrap(SnapshotReader.read(url))
                XCTAssertEqual(copy.providers.map(\.connectionID), ["kept"])
                XCTAssertEqual(copy.providers[0].lastSuccess?.mostLimited?.remainingPercent, 75)
            }
        }
    }

    func testStartupFinishesInterruptedCleanupOnlyWhenACopyIsStale() async throws {
        let root = try directory()
        let group = root.appendingPathComponent("group.json")
        let fallback = root.appendingPathComponent("snapshot-v1.json")
        let store = SnapshotStore(groupURL: group, fallbackDirectory: root)
        let tokens = [TokenSummary(scope: "localHistory", counters: TokenCounters(total: 35), observedAt: fixedNow)]
        let kept = ProviderState(provider: .cursor, connectionID: "kept", accountName: "kept")
        func start(_ connections: [Connection]) async throws {
            try await UsageCoordinator(connections: connections, store: store, now: { fixedNow }).cleanStaleSnapshotCopies()
        }
        try await start([cursor("kept")])
        XCTAssertFalse(FileManager.default.fileExists(atPath: group.path), "A first run writes nothing")

        _ = try store.write(SharedSnapshot(updatedAt: fixedNow, providers: [kept]))
        try await start([cursor("kept")])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fallback.path), "A clean copy is not rewritten or duplicated")

        // A copy that cannot be inspected is retried, and still reported when that fails.
        try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        do { try await start([cursor("kept")]); XCTFail("An unreadable copy must be reported") } catch {}
        try FileManager.default.removeItem(at: fallback)

        for stale in [ProviderState(provider: .cursor, connectionID: "deleted", accountName: "deleted"),
                      ProviderState(provider: .claude, localTokens: tokens, connectionID: "revoked", accountName: "revoked")] {
            _ = try SnapshotStore(groupURL: nil, fallbackDirectory: root).write(SharedSnapshot(updatedAt: fixedNow.addingTimeInterval(-60), providers: [kept, stale]))
            try await start([cursor("kept"), Connection(provider: .claude, id: "revoked")])
            for url in [group, fallback] {
                let copy = try XCTUnwrap(SnapshotReader.read(url))
                XCTAssertFalse(copy.providers.contains { $0.connectionID == "deleted" || !$0.localTokens.isEmpty })
                XCTAssertTrue(copy.providers.contains { $0.connectionID == "kept" })
            }
        }
    }

    func testReloginDetectsAnotherAccountForEveryIdentifiableProvider() {
        func jwt(_ subject: String) -> String {
            "h." + Data("{\"sub\":\"\(subject)\"}".utf8).base64EncodedString().replacingOccurrences(of: "=", with: "") + ".s"
        }
        func credential(_ provider: ProviderID, _ metadata: [String: String] = [:], token: String = "opaque") -> DirectCredential {
            DirectCredential(provider: provider, accessToken: token, metadata: metadata)
        }
        for (provider, key) in [(ProviderID.codex, "accountID"), (.codex, "subject"), (.claude, "accountID"), (.claude, "organizationID"), (.copilot, "userID"),
                                (.windsurf, "user_id"), (.windsurf, "org_id"), (.kiro, "profileARN"), (.perplexity, "email")] {
            let saved = credential(provider, [key: "work"])
            XCTAssertTrue(credential(provider, [key: "personal"]).belongsToDifferentAccount(than: saved), "\(provider) \(key)")
            XCTAssertFalse(credential(provider, [key: "work"]).belongsToDifferentAccount(than: saved), "\(provider) \(key)")
            XCTAssertFalse(credential(provider, [key: "work"]).belongsToDifferentAccount(than: credential(provider)), "Unknown saved identity: \(provider)")
            XCTAssertEqual(credential(provider).belongsToDifferentAccount(than: saved), provider == .codex)
        }
        for provider in [ProviderID.cursor, .grok] {
            let saved = credential(provider, token: jwt("work"))
            XCTAssertTrue(credential(provider, token: jwt("personal")).belongsToDifferentAccount(than: saved))
            XCTAssertFalse(credential(provider, token: jwt("work")).belongsToDifferentAccount(than: saved))
            XCTAssertFalse(credential(provider).belongsToDifferentAccount(than: saved))
        }
        // A per-login device value is not an account identity.
        XCTAssertFalse(credential(.kiro, ["machineID": "new"]).belongsToDifferentAccount(than: credential(.kiro, ["machineID": "old"])))
    }

    func testEmptyLegacyResponsesCannotReplaceAConnection() async throws {
        let empty = try await CursorProvider().fetch(context: testContext(.cursor, responses: ["/api/usage-summary": response(#"{"individualUsage":{}}"#)], secret: "session=value"))
        XCTAssertThrowsError(try empty.requireObservedUsage())
        let planOnly = try await KiroProvider().fetch(context: testContext(.kiro, cli: Data("Plan: Pro".utf8)))
        XCTAssertThrowsError(try planOnly.requireObservedUsage())
        let used = try await CursorProvider().fetch(context: testContext(.cursor, responses: ["/api/usage-summary": response(#"{"individualUsage":{"plan":{"totalPercentUsed":0}}}"#)], secret: "session=value"))
        XCTAssertNoThrow(try used.requireObservedUsage())
    }
}
