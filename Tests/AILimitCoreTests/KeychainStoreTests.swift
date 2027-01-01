import Security
import XCTest
@testable import AILimitCore

/// Counts secret reads, each of which can be a permission prompt.
private final class FakeKeychain: KeychainItems, @unchecked Sendable {
    struct Denied: Error {}
    private let condition = NSCondition()
    private var items: [String: (data: Data, note: Data)] = [:]
    private var prompts: [String] = []
    private var open = true
    private var denying = false
    private var refusingWrites = false
    private var refusingDeletes = false
    private let exclusive = NSLock()
    private var beforeWrite: (() -> Void)?

    init(legacy: [String: String] = [:]) { items = legacy.mapValues { (Data($0.utf8), Data()) } }
    private func locked<T>(_ body: () throws -> T) rethrows -> T { condition.lock(); defer { condition.unlock() }; return try body() }
    var names: [String] { locked { items.keys.sorted() } }
    func accounts() throws -> [String] { names }
    var reads: [String] { locked { prompts } }
    func set(answering: Bool? = nil, denying: Bool? = nil, refusingWrites: Bool? = nil, refusingDeletes: Bool? = nil) {
        locked {
            if let answering { open = answering }
            if let denying { self.denying = denying }
            if let refusingWrites { self.refusingWrites = refusingWrites }
            if let refusingDeletes { self.refusingDeletes = refusingDeletes }
            condition.broadcast()
        }
    }
    func note(_ account: String) throws -> Data? { locked { items[account]?.note } }
    func data(_ account: String) throws -> Data? {
        try locked {
            guard let item = items[account] else { return nil }
            prompts.append(account)
            while !open { condition.wait() }
            if denying { throw Denied() }
            return item.data
        }
    }
    /// Runs once, between reading and writing the shared item.
    func onNextWrite(_ body: @escaping () -> Void) { locked { beforeWrite = body } }
    func contains(_ text: String) -> Bool { locked { items.values.contains { String(decoding: $0.data, as: UTF8.self).contains(text) } } }
    func exclusively<T>(_ body: () throws -> T) throws -> T { try exclusive.withLock(body) }
    func write(_ data: Data, note: Data, to account: String) throws {
        locked { defer { beforeWrite = nil }; return beforeWrite }?()
        try locked { if refusingWrites { throw Denied() }; items[account] = (data, note) }
    }
    func delete(_ account: String) throws { try locked { if refusingDeletes, items[account] != nil { throw Denied() }; items[account] = nil } }
}

final class KeychainStoreTests: XCTestCase {
    private let ids = ["a", "b", "c", "d"]
    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
        XCTFail("Timed out")
    }

    func testAllAccountsShareOneItemAndOneRead() throws {
        let keychain = FakeKeychain(); let first = KeychainStore(items: keychain)
        for id in ids { try first.save("token-" + id, for: id) }
        XCTAssertEqual(keychain.names.count, 1)
        XCTAssertEqual(try ids.map { try first.load($0) }, ids.map { "token-" + $0 }); XCTAssertEqual(keychain.reads, [], "Own writes need no read")
        let relaunched = KeychainStore(items: keychain)
        for _ in 0..<3 { XCTAssertEqual(try ids.map { try relaunched.load($0) }, ids.map { "token-" + $0 }) }
        XCTAssertEqual(keychain.reads.count, 1)
    }

    func testOldItemsMoveOnceAndSurviveAFailedMove() throws {
        let keychain = FakeKeychain(legacy: ["a": "one", "b": "two"])
        keychain.set(refusingWrites: true)
        XCTAssertEqual(try KeychainStore(items: keychain).load("a"), "one"); XCTAssertEqual(keychain.names, ["a", "b"])
        keychain.set(refusingWrites: false)
        let store = KeychainStore(items: keychain)
        XCTAssertEqual(try store.load("a"), "one"); XCTAssertEqual(try store.load("b"), "two")
        XCTAssertEqual(keychain.names.count, 1); XCTAssertFalse(keychain.names.contains("a"))
        let relaunched = KeychainStore(items: keychain)
        XCTAssertEqual(try relaunched.load("a"), "one"); XCTAssertEqual(try relaunched.load("b"), "two")
    }

    func testOneRefusalAnswersEveryWaitingAccountButNotALaterTry() async throws {
        let keychain = FakeKeychain()
        for id in ids { try KeychainStore(items: keychain).save("token-" + id, for: id) }
        let before = keychain.reads.count
        keychain.set(answering: false, denying: true)
        let store = KeychainStore(items: keychain)
        let loads = ids.map { id in Task { try await store.loadDetached(id) } }
        try await wait { keychain.reads.count > before }
        try await Task.sleep(for: .milliseconds(100)) // Let the others reach the closed prompt.
        keychain.set(answering: true)
        for load in loads { let result = await load.result; XCTAssertThrowsError(try result.get()) }
        XCTAssertEqual(keychain.reads.count, before + 1)
        keychain.set(denying: false)
        XCTAssertEqual(try store.load("a"), "token-a")
    }

    func testAccountDeletedDuringThePromptDoesNotComeBack() async throws {
        let keychain = FakeKeychain(legacy: ["a": "one"]); let store = KeychainStore(items: keychain)
        keychain.set(answering: false)
        let load = Task { try await store.loadDetached("a") }
        try await wait { keychain.reads == ["a"] }
        try keychain.delete("a") // What removing the account does first; the prompt itself stays open.
        keychain.set(answering: true)
        let late = try await load.value
        XCTAssertNil(late); XCTAssertEqual(keychain.names, []); XCTAssertNil(try store.load("a"))
    }

    func testLoginReplacedDuringThePromptWins() async throws {
        let keychain = FakeKeychain(legacy: ["a": "one"]); let store = KeychainStore(items: keychain)
        keychain.set(answering: false)
        let load = Task { try await store.loadDetached("a") }
        try await wait { keychain.reads == ["a"] }
        try store.save("new", for: "a")
        keychain.set(answering: true)
        let late = try await load.value
        XCTAssertEqual(late, "new"); XCTAssertEqual(try store.load("a"), "new")
    }

    func testRefusedDeletionErasesTheSecretInstead() throws {
        let keychain = FakeKeychain(legacy: ["a": "secret-a", "b": "secret-b"]); keychain.set(refusingDeletes: true)
        let store = KeychainStore(items: keychain)
        XCTAssertEqual(try store.load("a"), "secret-a")
        try store.remove("b"); XCTAssertFalse(keychain.contains("secret-b"))
        try store.remove("a"); XCTAssertFalse(keychain.contains("secret-a"))
        let reads = keychain.reads.count, relaunched = KeychainStore(items: keychain)
        XCTAssertNil(try relaunched.load("a")); XCTAssertNil(try relaunched.load("b"))
        XCTAssertEqual(keychain.reads.count, reads, "Erased items never prompt")
        try keychain.write(Data("downgrade".utf8), note: XCTUnwrap(keychain.note("b")), to: "b") // Older versions leave the note.
        try relaunched.remove("b"); XCTAssertFalse(keychain.contains("downgrade"))
        try relaunched.save("again", for: "a"); XCTAssertEqual(try KeychainStore(items: keychain).load("a"), "again")
        try relaunched.removeAll(); XCTAssertFalse(keychain.contains("again")); XCTAssertNil(try KeychainStore(items: keychain).load("a"))
    }

    func testTwoRunningCopiesDoNotOverwriteEachOther() throws {
        let keychain = FakeKeychain(); let one = KeychainStore(items: keychain), two = KeychainStore(items: keychain)
        try one.save("a0", for: "a"); XCTAssertEqual(try two.load("a"), "a0")
        try one.save("a1", for: "a"); try two.save("b0", for: "b")
        XCTAssertEqual(try two.load("a"), "a1", "A rotated token must not be replaced by the cached one")
        XCTAssertEqual(try one.load("b"), "b0")

        // The other copy starts its own change while this one is between reading and writing.
        let finished = expectation(description: "other copy"), started = DispatchSemaphore(value: 0)
        keychain.onNextWrite {
            DispatchQueue.global().async { started.signal(); try? two.save("b1", for: "b"); finished.fulfill() }
            started.wait(); Thread.sleep(forTimeInterval: 0.05)
        }
        try one.save("a2", for: "a")
        wait(for: [finished], timeout: 5)
        let fresh = KeychainStore(items: keychain)
        XCTAssertEqual(try fresh.load("a"), "a2"); XCTAssertEqual(try fresh.load("b"), "b1")
    }

    func testFailedRemovalOfAnUnmovedLoginKeepsIt() throws {
        let keychain = FakeKeychain(legacy: ["a": "one"])
        try keychain.write(Data("{}".utf8), note: Data("unknown".utf8), to: "all.accounts")
        XCTAssertThrowsError(try KeychainStore(items: keychain).remove("a")); XCTAssertTrue(keychain.contains("one"))
    }

    func testRemovingNeedsNoReadWithoutAStoredLoginAndLeavesNothingBehind() throws {
        let keychain = FakeKeychain(legacy: ["old": "x"])
        try KeychainStore(items: keychain).save("token", for: "a")
        let store = KeychainStore(items: keychain)
        try store.remove("cli-account"); try store.remove("old"); XCTAssertNil(try store.load("cli-account"))
        XCTAssertEqual(keychain.reads, []); XCTAssertNil(try store.load("old"))
        keychain.set(denying: true)
        XCTAssertThrowsError(try store.remove("a"))
        keychain.set(denying: false)
        try store.remove("a"); XCTAssertEqual(keychain.names, [])
    }

    func testSystemKeychainMovesAnOldItemIntoTheSharedOne() throws {
        let service = "dev.bazzi.ai-limit.tests." + UUID().uuidString
        let system = SystemKeychain(service: service); defer { for account in (try? system.accounts()) ?? [] { try? system.delete(account) } }
        let old: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "a", kSecValueData as String: Data("one".utf8)]
        try XCTSkipUnless(SecItemAdd(old as CFDictionary, nil) == errSecSuccess, "No usable Keychain")
        XCTAssertEqual(try KeychainStore(items: system).load("a"), "one")
        XCTAssertNil(try system.note("a"), "The old item is gone")
        let relaunched = KeychainStore(items: system)
        try relaunched.save("two", for: "b")
        XCTAssertEqual(try KeychainStore(items: system).load("a"), "one"); XCTAssertEqual(try KeychainStore(items: system).load("b"), "two")
        XCTAssertEqual(try system.accounts().count, 1)
        try relaunched.remove("a"); XCTAssertNil(try KeychainStore(items: system).load("a")); XCTAssertEqual(try relaunched.load("b"), "two")
    }
}
