import AILimitCore
import Foundation
import os
import XCTest

final class HarnessTests: XCTestCase {
    @MainActor
    func testFreshInstallHasNoConnectedAccounts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let settingsStore = SettingsStore(directory: directory)
        let model = AppModel(settingsStore: settingsStore, secrets: FakeSecrets(), http: FakeHTTP(),
                             loginItem: FakeLoginItem(), notifier: FakeNotifier(), connectivity: FakeConnectivity())
        XCTAssertTrue(model.settings.connections.isEmpty)
        XCTAssertTrue(model.snapshot.providers.isEmpty)
        XCTAssertTrue(model.showOverview)
        XCTAssertNil(model.selectedConnectionID)
        XCTAssertFalse(model.settingsCorrupt)
        XCTAssertNil(model.message)
        await model.prepareForTermination()
        XCTAssertFalse(FileManager.default.fileExists(atPath: settingsStore.url.path))
    }
}

final class FakeSecrets: SecretStore {
    private struct State {
        var values: [String: String]
        var saveFailures = [String: any Error]()
        var loadFailures = [String: any Error]()
        var removeFailures = [String: any Error]()
    }

    private let state: OSAllocatedUnfairLock<State>

    /// Entered while removals are held back, like an unanswered permission prompt.
    private let gate = DispatchGroup()
    private let waiting = OSAllocatedUnfairLock(initialState: 0)

    init(_ values: [String: String] = [:]) { state = OSAllocatedUnfairLock(initialState: State(values: values)) }

    var waitingRemovals: Int { waiting.withLock { $0 } }
    func holdRemovals() -> () -> Void { gate.enter(); return { self.gate.leave() } }

    func setSaveFailure(_ error: (any Error)?, for accountID: String) { state.withLock { $0.saveFailures[accountID] = error } }
    func setLoadFailure(_ error: (any Error)?, for accountID: String) { state.withLock { $0.loadFailures[accountID] = error } }
    func setRemoveFailure(_ error: (any Error)?, for accountID: String) { state.withLock { $0.removeFailures[accountID] = error } }

    func load(_ accountID: String) throws -> String? {
        try state.withLock {
            if let error = $0.loadFailures[accountID] { throw error }
            return $0.values[accountID]
        }
    }
    func save(_ secret: String, for accountID: String) throws {
        try state.withLock {
            if let error = $0.saveFailures[accountID] { throw error }
            $0.values[accountID] = secret
        }
    }
    func remove(_ accountID: String) throws {
        waiting.withLock { $0 += 1 }; gate.wait(); waiting.withLock { $0 -= 1 }
        try state.withLock {
            if let error = $0.removeFailures[accountID] { throw error }
            $0.values.removeValue(forKey: accountID)
        }
    }
    func removeAll() throws {
        try state.withLock {
            for id in $0.values.keys.sorted() {
                if let error = $0.removeFailures[id] { throw error }
            }
            $0.values.removeAll()
        }
    }
}

struct FakeHTTP: HTTPTransport {
    private let handler: @Sendable (HTTPRequest) async throws -> HTTPResponse

    init(_ handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse = { _ in throw URLError(.resourceUnavailable) }) {
        self.handler = handler
    }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse { try await handler(request) }
}

@MainActor
final class FakeLoginItem: LoginItemControlling {
    var status: LoginItemStatus

    init(status: LoginItemStatus = .off) { self.status = status }
    func setEnabled(_ enabled: Bool) throws { status = enabled ? .on : .off }
    func openSystemSettings() {}
}

@MainActor
final class FakeConnectivity: ConnectivityMonitoring {
    private var changed: (@MainActor (Bool) -> Void)?
    private(set) var stopped = false
    func start(_ changed: @escaping @MainActor (Bool) -> Void) { self.changed = changed }
    func stop() { stopped = true }
    func report(_ online: Bool) { changed?(online) }
}

@MainActor
final class FakeNotifier: AlertDelivering {
    struct Delivery {
        let accountID: String
        let title: String
        let body: String
        let link: URL
    }

    var authorized: Bool
    private(set) var deliveries: [Delivery] = []
    private(set) var withdrawals: [[String]] = []

    init(authorized: Bool = false) { self.authorized = authorized }
    func activate() {}
    func requestAuthorization() async -> Bool { authorized }
    func isAuthorized() async -> Bool { authorized }
    func deliver(accountID: String, title: String, body: String, link: URL) {
        deliveries.append(Delivery(accountID: accountID, title: title, body: body, link: link))
    }
    func withdraw(accountIDs: [String]) { withdrawals.append(accountIDs) }
    func openSystemSettings() {}
}
