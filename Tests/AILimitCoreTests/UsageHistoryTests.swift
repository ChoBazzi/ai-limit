import Foundation
import XCTest
@testable import AILimitCore
import AILimitShared

final class UsageHistoryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_780_000_000)
    private let accountID = "local-connection-id"
    private let windowID = "rolling-window-id"
    private let accountName = "Private Account Name"
    private let title = "Private Quota Title"
    private let plan = "Private Plan"

    private func state(_ used: Double?, after seconds: TimeInterval = 0, status: ConnectionStatus = .ready,
                       unlimited: Bool = false, id: String? = nil) -> ProviderState {
        let window = QuotaWindow(id: windowID, title: title, usedPercent: used, unlimited: unlimited)
        let snapshot = UsageSnapshot(provider: .codex, plan: plan, windows: [window], source: .publicCLI,
                                     fetchedAt: start.addingTimeInterval(seconds))
        return ProviderState(provider: .codex, status: status, lastSuccess: snapshot,
                             connectionID: id ?? accountID, accountName: accountName)
    }

    @discardableResult
    private func record(_ states: [ProviderState], into history: inout UsageHistory, now: TimeInterval = 0) -> Bool {
        history.record(states, accountIDs: [accountID], now: start.addingTimeInterval(now))
    }

    private func samples(_ history: UsageHistory) -> [UsageHistorySample] {
        history.samples(accountID: accountID, window: QuotaWindow(id: windowID, title: title))
    }

    func testReorderedLimitsDoNotContinueEachOthersHistory() {
        func usage(_ titles: [String], _ used: [Double], after seconds: TimeInterval) -> ProviderState {
            let windows = titles.enumerated().map { QuotaWindow(id: "model-\($0.offset)", title: $0.element, usedPercent: used[$0.offset]) }
            return ProviderState(provider: .codex, status: .ready, lastSuccess: UsageSnapshot(provider: .codex, windows: windows, source: .unofficialWeb, fetchedAt: start.addingTimeInterval(seconds)), connectionID: accountID, accountName: accountName)
        }
        var history = UsageHistory()
        record([usage(["A", "B"], [10, 80], after: 0)], into: &history)
        record([usage(["B", "A"], [82, 12], after: 60)], into: &history, now: 60)
        XCTAssertEqual(history.samples(accountID: accountID, window: QuotaWindow(id: "model-0", title: "A")).map(\.usedPercent), [10])
        XCTAssertEqual(history.samples(accountID: accountID, window: QuotaWindow(id: "model-0", title: "B")).map(\.usedPercent), [82])
    }

    func testOlderAndEqualSnapshotsNeverAddOrReplaceSamples() {
        var history = UsageHistory()
        XCTAssertTrue(record([state(50), state(51, after: 60)], into: &history, now: 60))
        XCTAssertFalse(record([state(10), state(0, after: 60), state(51, after: 60)], into: &history, now: 3_600))
        XCTAssertEqual(samples(history).map(\.date), [start, start.addingTimeInterval(60)])
        XCTAssertEqual(samples(history).map(\.usedPercent), [50, 51])
    }

    func testSamplesUseTheLastStoredValueAndTimestamp() {
        var history = UsageHistory()
        XCTAssertTrue(record([state(0.4)], into: &history))
        XCTAssertFalse(record([state(1.39, after: 60)], into: &history, now: 120))
        XCTAssertTrue(record([state(1.4, after: 120)], into: &history, now: 180))
        XCTAssertFalse(record([state(1.6, after: 1_919)], into: &history, now: 2_000))
        XCTAssertTrue(record([state(1.6, after: 1_920)], into: &history, now: 2_001))
        XCTAssertEqual(samples(history).map(\.date.timeIntervalSince1970), [0, 120, 1_920].map { start.timeIntervalSince1970 + $0 })
    }

    func testEvenASmallDropIsRecordedImmediately() {
        var history = UsageHistory()
        record([state(5.5)], into: &history)
        XCTAssertTrue(record([state(5.4, after: 60)], into: &history, now: 60))
        XCTAssertEqual(samples(history).map(\.usedPercent), [5.5, 5.4])
    }

    func testRetentionUsesCurrentTimeWithoutNewSnapshots() {
        var history = UsageHistory()
        let retention: TimeInterval = 30 * 24 * 60 * 60
        record([state(1), state(2, after: 60)], into: &history, now: 60)
        XCTAssertTrue(record([], into: &history, now: retention + 60))
        XCTAssertEqual(samples(history).map(\.usedPercent), [2])
        XCTAssertFalse(record([state(1)], into: &history, now: retention + 60))
        XCTAssertTrue(record([], into: &history, now: retention + 61))
        XCTAssertEqual(history, UsageHistory())
    }

    func testFrequentChangesCapEachWindowAndKeepTheNewestSamples() {
        var history = UsageHistory()
        let count = 2_100
        let observations = (0..<count).map { state(Double($0 % 2), after: Double($0) * 60) }
        XCTAssertTrue(record(observations, into: &history, now: Double(count) * 60))
        let saved = samples(history)
        XCTAssertEqual(saved.count, 2_048)
        XCTAssertEqual(saved.first?.date, start.addingTimeInterval(Double(count - 2_048) * 60))
        XCTAssertEqual(saved.last?.date, observations.last?.lastSuccess?.fetchedAt)
    }

    func testRemovedAccountsAreDeletedAndCannotBeReintroducedByStaleState() {
        var history = UsageHistory()
        let other = "second-account"
        XCTAssertTrue(history.record([state(1), state(10, id: other)], accountIDs: [accountID, other], now: start))
        XCTAssertTrue(record([state(0, after: 60, id: other)], into: &history, now: 60))
        XCTAssertTrue(history.samples(accountID: other, window: QuotaWindow(id: windowID, title: title)).isEmpty)
        XCTAssertEqual(samples(history).map(\.usedPercent), [1])
        XCTAssertFalse(record([state(0, after: 60, id: other)], into: &history, now: 60))
    }

    func testOnlyReadyKnownFiniteLimitedSnapshotsAreRecorded() {
        var history = UsageHistory()
        let states = [state(2, status: .loading), state(2, status: .failed), state(2, unlimited: true),
                      state(nil), state(.infinity), state(.nan), ProviderState(provider: .codex, status: .ready,
                                                                             connectionID: accountID)]
        XCTAssertFalse(record(states, into: &history))
        record([state(2)], into: &history)
        XCTAssertFalse(record([state(nil, after: 3_600)], into: &history, now: 3_600))
        XCTAssertEqual(samples(history).map(\.usedPercent), [2])
    }

    func testClockRollbackDropsFarFutureSamplesWithoutErasingGoodHistory() {
        var history = UsageHistory()
        let badClock: TimeInterval = 24 * 60 * 60
        record([state(40), state(80, after: badClock)], into: &history, now: badClock)
        XCTAssertFalse(record([state(50, after: badClock - 60)], into: &history, now: badClock - 60))
        XCTAssertTrue(record([state(42, after: 120)], into: &history, now: 120))
        XCTAssertFalse(record([state(80, after: badClock), state(42, after: 120)], into: &history, now: 180))
        XCTAssertEqual(samples(history).map(\.date), [start, start.addingTimeInterval(120)])
        XCTAssertEqual(samples(history).map(\.usedPercent), [40, 42])
    }

    func testStoreLoadsEmptyIfMissingOrUnreadable() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = UsageHistoryStore(directory: directory)
        XCTAssertEqual(store.load(), UsageHistory())
        try Data("not json".utf8).write(to: directory.appendingPathComponent("usage-history-v1.json"))
        XCTAssertEqual(store.load(), UsageHistory())
        try store.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("usage-history-v1.json").path))
        try store.clear()
    }

    func testStoreRoundTripsOnlyLocalIDsAndObservations() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = UsageHistoryStore(directory: directory)
        var history = UsageHistory()
        record([state(17)], into: &history)
        try store.save(history)
        XCTAssertEqual(store.load(), history)
        let encoded = try String(contentsOf: directory.appendingPathComponent("usage-history-v1.json"), encoding: .utf8)
        for value in [accountName, title, plan, ProviderID.codex.rawValue] { XCTAssertFalse(encoded.contains(value)) }
        XCTAssertTrue(encoded.contains(accountID))
        XCTAssertTrue(encoded.contains(windowID))
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
