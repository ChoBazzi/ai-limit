import Foundation

/// Keeps a rotated token in memory while the Keychain refuses to store it. The server
/// already consumed the previous refresh token, so dropping the new one ends the login.
public final class RetainingSecretStore: SecretStore, @unchecked Sendable {
    private let store: any SecretStore
    private let lock = NSLock()
    private var unsaved: [String: String] = [:]
    public init(_ store: any SecretStore) { self.store = store }

    public func load(_ accountID: String) throws -> String? {
        if let value = lock.withLock({ unsaved[accountID] }) { return value }
        return try store.load(accountID)
    }
    public func save(_ secret: String, for accountID: String) throws {
        try store.save(secret, for: accountID)
        lock.withLock { unsaved[accountID] = nil }
    }
    public func remove(_ accountID: String) throws {
        try store.remove(accountID)
        lock.withLock { unsaved[accountID] = nil }
    }
    public func removeAll() throws {
        try store.removeAll()
        lock.withLock { unsaved.removeAll() }
    }

    var unsavedIDs: [String] { lock.withLock { Array(unsaved.keys) } }
    func hasUnsaved(_ accountID: String) -> Bool { lock.withLock { unsaved[accountID] != nil } }
    /// Never throws: the exchanged token stays usable until the app quits.
    func saveRotated(_ secret: String, for accountID: String) async {
        lock.withLock { unsaved[accountID] = secret }
        await retryUnsaved(accountID)
    }
    func retryUnsaved(_ accountID: String) async {
        guard let secret = lock.withLock({ unsaved[accountID] }) else { return }
        do { try await store.saveDetached(secret, for: accountID) } catch { return }
        lock.withLock { if unsaved[accountID] == secret { unsaved[accountID] = nil } }
    }
}
