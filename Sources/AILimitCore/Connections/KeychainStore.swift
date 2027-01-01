import Foundation
import os
import Security

/// The Keychain calls the store needs. Only `data` reads a secret, so only it makes macOS ask.
/// A later build may overwrite an item without asking but may be refused to delete it.
protocol KeychainItems: Sendable {
    func accounts() throws -> [String]
    /// The readable note stored beside a secret: empty without one, nil without an item.
    func note(_ account: String) throws -> Data?
    func data(_ account: String) throws -> Data?
    func write(_ data: Data, note: Data, to account: String) throws
    func delete(_ account: String) throws
    /// Keeps other running copies of the app from changing the items meanwhile.
    func exclusively<T>(_ body: () throws -> T) throws -> T
}

/// Keeps every login in one Keychain item. macOS asks for permission per item, and again
/// after each build signed without an Apple team, so one item per account multiplied prompts.
public final class KeychainStore: SecretStore, @unchecked Sendable {
    /// Readable without permission. Holds local connection IDs, which the settings file also has.
    private struct Index: Codable { let revision: UUID; let accounts: [String] }
    /// Connection IDs cannot contain a period.
    private static let vault = "all.accounts"
    /// Note of an item whose secret was overwritten because macOS refused to delete it.
    private static let erased = Data("erased".utf8)

    private let items: any KeychainItems
    /// Held while a permission prompt is open: whoever waits needs the same answer.
    private let lock = NSLock()
    /// Valid while the stored revision is unchanged; another running copy may have written.
    private var cached: (revision: UUID, secrets: [String: String])?
    private let refusals = OSAllocatedUnfairLock(initialState: 0)

    public convenience init(service: String = "dev.bazzi.ai-limit.credentials") { self.init(items: SystemKeychain(service: service)) }
    init(items: any KeychainItems) { self.items = items }

    public func load(_ accountID: String) throws -> String? {
        let arrival = refusals.withLock { $0 }
        if let stored = try lock.withLock({ try stored(accountID, arrival: arrival) }) { return stored }
        // Versions before the shared item kept one per account. Reading it can prompt as well.
        let old = try hasOldItem(accountID) ? items.data(accountID) : nil
        return try lock.withLock {
            try items.exclusively {
                // The account may have been moved, replaced or deleted while the prompt was open.
                if let stored = try stored(accountID, arrival: arrival) { return stored }
                guard let old, try hasOldItem(accountID) else { return nil }
                // A damaged record is an invalid login of this account, not a Keychain failure.
                let secret = String(decoding: old, as: UTF8.self)
                // If this fails the old item stays and is moved on a later read.
                do { try update(arrival: arrival) { $0[accountID] = secret }; try erase(accountID) } catch {}
                return secret
            }
        }
    }
    public func save(_ secret: String, for accountID: String) throws {
        let arrival = refusals.withLock { $0 }
        try lock.withLock {
            try items.exclusively {
                try update(arrival: arrival) { $0[accountID] = secret }
                try? erase(accountID) // An old item left behind is never read again.
            }
        }
    }
    public func remove(_ accountID: String) throws {
        let arrival = refusals.withLock { $0 }
        try lock.withLock {
            try items.exclusively {
                // The step that ends the login comes last, so a failure before it changes nothing.
                let isStored = try index()?.accounts.contains(accountID) == true
                try erase(accountID)
                if isStored { try update(arrival: arrival) { $0[accountID] = nil } }
            }
        }
    }
    public func removeAll() throws {
        try lock.withLock {
            try items.exclusively { for account in try items.accounts() { try erase(account) } }
            cached = nil
        }
    }

    private func stored(_ accountID: String, arrival: Int) throws -> String? {
        guard let index = try index(), index.accounts.contains(accountID) else { return nil }
        return try secrets(index, arrival: arrival)[accountID]
    }
    private func hasOldItem(_ accountID: String) throws -> Bool { try items.note(accountID).map { $0 != Self.erased } ?? false }
    private func erase(_ account: String) throws {
        // Marked items as well: an older version of the app may have stored a login in one.
        guard try items.note(account) != nil else { return }
        do { try items.delete(account) } catch { try items.write(Self.erased, note: Self.erased, to: account) }
    }
    private func index() throws -> Index? {
        guard let note = try items.note(Self.vault), note != Self.erased else { return nil }
        guard let index = try? JSONDecoder().decode(Index.self, from: note) else { throw SystemKeychain.unreadable }
        return index
    }
    private func secrets(_ index: Index, arrival: Int) throws -> [String: String] {
        if let cached, cached.revision == index.revision { return cached.secrets }
        // Refused while this caller waited: asking again would show one prompt per account.
        guard refusals.withLock({ $0 }) == arrival else { throw SystemKeychain.unreadable }
        let data: Data?
        do { data = try items.data(Self.vault) } catch { refusals.withLock { $0 += 1 }; throw error }
        guard let data else { throw SystemKeychain.unreadable } // Erased since the index was read.
        // Damaged contents cannot be recovered; signing in again replaces them.
        let secrets = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
        cached = (index.revision, secrets)
        return secrets
    }
    private func update(arrival: Int, _ change: (inout [String: String]) -> Void) throws {
        var secrets = try index().map { try self.secrets($0, arrival: arrival) } ?? [:]
        change(&secrets)
        guard !secrets.isEmpty else { try erase(Self.vault); cached = nil; return }
        let index = Index(revision: UUID(), accounts: secrets.keys.sorted())
        try items.write(JSONEncoder().encode(secrets), note: JSONEncoder().encode(index), to: Self.vault)
        cached = (index.revision, secrets)
    }
}

struct SystemKeychain: KeychainItems {
    static var unreadable: UsageError { .configuration(String(localized: "앱 전용 Keychain을 읽을 수 없습니다.")) }
    let service: String

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    private func copy(_ account: String, returning key: CFString) throws -> CFTypeRef? {
        var query = query(account)
        query[key as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let value else { throw Self.unreadable }
        return value
    }
    func note(_ account: String) throws -> Data? {
        guard let attributes = try copy(account, returning: kSecReturnAttributes) as? [String: Any] else { return nil }
        return attributes[kSecAttrGeneric as String] as? Data ?? Data()
    }
    func data(_ account: String) throws -> Data? { try copy(account, returning: kSecReturnData) as? Data }
    func write(_ data: Data, note: Data, to account: String) throws {
        let values: [String: Any] = [kSecValueData as String: data, kSecAttrGeneric as String: note]
        var status = SecItemUpdate(query(account) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(account).merging(values) { _, new in new }
            item[kSecAttrLabel as String] = "AI Limit"
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw UsageError.configuration(String(localized: "Keychain 저장 실패")) }
    }
    func delete(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw UsageError.configuration(String(localized: "Keychain 삭제 실패")) }
    }
    func accounts() throws -> [String] {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let found = value as? [[String: Any]] else { throw Self.unreadable }
        return found.compactMap { $0[kSecAttrAccount as String] as? String }
    }
    func exclusively<T>(_ body: () throws -> T) throws -> T {
        let file = open(NSTemporaryDirectory() + service + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Self.unreadable }
        defer { close(file) } // Also releases the lock.
        while flock(file, LOCK_EX) != 0 { guard errno == EINTR else { throw Self.unreadable } }
        return try body()
    }
}
