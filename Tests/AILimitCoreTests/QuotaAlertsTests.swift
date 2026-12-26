import XCTest
@testable import AILimitCore
import AILimitShared

final class QuotaAlertsTests: XCTestCase {
    private let start = fixedNow
    private var tick: TimeInterval = 0
    /// Without an explicit time each state is one second newer than the previous one.
    private func state(_ windows: [(String, Double?, TimeInterval?)], at time: TimeInterval? = nil, status: ConnectionStatus = .ready, id: String = "a") -> ProviderState {
        tick += 1
        let offset = time ?? tick
        let quotas = windows.map { QuotaWindow(id: $0.0, title: $0.0, usedPercent: $0.1, resetsAt: $0.2.map { start.addingTimeInterval($0) }, resetPrecision: .exact) }
        return ProviderState(provider: .codex, status: status, lastSuccess: UsageSnapshot(provider: .codex, windows: quotas, source: .unofficialWeb, fetchedAt: start.addingTimeInterval(offset)), connectionID: id, accountName: id)
    }
    /// "warned" / "recovered" window IDs of one observation.
    private func observe(_ memory: inout QuotaAlertMemory, _ states: ProviderState...) -> (warned: [String], recovered: [String]) {
        let alerts = memory.observe(states, accountIDs: Set(states.map(\.connectionID)))
        return (alerts.flatMap { $0.warnings.map(\.id) }, alerts.flatMap { $0.recoveries.map(\.id) })
    }

    func testEachStepAlertsOnceUntilTheLimitRecovers() {
        var memory = QuotaAlertMemory()
        for (used, warned, recovered) in [(50.0, false, false), (90, true, false), (95, false, false), (100, true, false), (110, false, false),
                                          (97, false, false), (100, false, false), (85, false, false), (91, false, false), (80, false, true), (70, false, false), (92, true, false)] {
            let result = observe(&memory, state([("w", used, 3600)]))
            XCTAssertEqual(result.warned, warned ? ["w"] : [], "\(used)")
            XCTAssertEqual(result.recovered, recovered ? ["w"] : [], "\(used)")
        }
    }

    func testFirstObservationIsSilentButItsRecoveryIsAnnounced() {
        var memory = QuotaAlertMemory()
        XCTAssertEqual(observe(&memory, state([("w", 100, 3600)])).warned, [])
        // Reset responses can omit the next boundary until the limit is used again.
        XCTAssertEqual(observe(&memory, state([("w", 0, nil)], at: 3601)).recovered, ["w"])
        // A window first reported later on a known account is not a baseline.
        XCTAssertEqual(observe(&memory, state([("w", 0, nil), ("new", 95, 7200)], at: 3700)).warned, ["new"])
    }

    func testNewCycleWarnsAgainButAnElapsedBoundaryDoesNotRepeat() {
        var memory = QuotaAlertMemory()
        _ = observe(&memory, state([("w", 10, 3600)]))
        XCTAssertEqual(observe(&memory, state([("w", 95, 3600)], at: 60)).warned, ["w"])
        for minute in 0..<5 { // The provider still reports the old reset time.
            let result = observe(&memory, state([("w", 95, 3600)], at: 3600 + Double(minute) * 60))
            XCTAssertEqual(result.warned + result.recovered, [])
        }
        XCTAssertEqual(observe(&memory, state([("w", 93, 21_600)], at: 4000)).warned, ["w"], "Already low again in the next cycle")
        XCTAssertEqual(observe(&memory, state([("w", 88, 39_600)], at: 21_700)).recovered, ["w"], "A reset counts even above the hysteresis level")
        // Rolling windows move their boundary without starting a new cycle.
        _ = observe(&memory, state([("w", 96, 39_700)], at: 21_800))
        XCTAssertEqual(observe(&memory, state([("w", 96, 39_760)], at: 21_860)).warned, [])
    }

    func testOnlyCompletedKnownValuesAreConsidered() {
        var memory = QuotaAlertMemory()
        _ = observe(&memory, state([("w", 95, 3600)]))
        let baseline = memory
        for status in [ConnectionStatus.loading, .failed, .unavailable, .needsAuthentication, .disconnected] {
            let result = observe(&memory, state([("w", 0, 7200)], at: 3700, status: status))
            XCTAssertEqual(result.warned + result.recovered, [])
        }
        XCTAssertEqual(memory, baseline)
        // An unknown percentage neither recovers the limit nor allows a repeated warning.
        let unknown = observe(&memory, state([("w", nil, 3600)], at: 100))
        XCTAssertEqual(unknown.warned + unknown.recovered, [])
        let known = observe(&memory, state([("w", 96, 3600)], at: 160))
        XCTAssertEqual(known.warned + known.recovered, [])
    }

    func testRestoredOlderSnapshotNeitherRecoversNorRepeats() {
        var memory = QuotaAlertMemory()
        let old = state([("w", 50, 3600)], at: 10)
        _ = observe(&memory, old)
        XCTAssertEqual(observe(&memory, state([("w", 95, 3600)], at: 100)).warned, ["w"])
        XCTAssertEqual(observe(&memory, old).recovered, [])
        XCTAssertEqual(observe(&memory, state([("w", 95, 3600)], at: 160)).warned, [])
        // After the clock is moved back, observations must not be ignored until it catches up.
        let current = state([("w", 100, 3600)], at: 50)
        XCTAssertEqual(memory.observe([current], accountIDs: ["a"], now: start.addingTimeInterval(50)).count, 1)
    }

    func testReorderedResponseIsNotAChange() {
        var memory = QuotaAlertMemory()
        func windows(_ values: [(String, Double)]) -> ProviderState {
            var result = state([], at: nil)
            result.lastSuccess?.windows = values.enumerated().map { QuotaWindow(id: "bucket-\($0.offset)", title: $0.element.0, usedPercent: $0.element.1) }
            return result
        }
        _ = observe(&memory, windows([("A", 10), ("B", 20)]))
        XCTAssertEqual(observe(&memory, windows([("A", 95), ("B", 20)])).warned, ["bucket-0"])
        let reordered = observe(&memory, windows([("B", 20), ("A", 95)]))
        XCTAssertEqual(reordered.warned + reordered.recovered, [])
    }

    func testTemporarilyMissingResetTimeKeepsTheKnownCycle() {
        var memory = QuotaAlertMemory()
        _ = observe(&memory, state([("w", 10, 3600)]))
        XCTAssertEqual(observe(&memory, state([("w", 95, 3600)])).warned, ["w"])
        XCTAssertEqual(observe(&memory, state([("w", 95, nil)])).warned, [])
        XCTAssertEqual(observe(&memory, state([("w", 95, 21_600)], at: 3700)).warned, ["w"])
    }

    func testDateOnlyResetsAdvanceByCalendarDate() {
        var memory = QuotaAlertMemory()
        func monthly(_ used: Double, _ date: String) -> ProviderState {
            var result = state([], at: nil)
            result.lastSuccess?.windows = [QuotaWindow(id: "m", title: "월간", usedPercent: used, resetPrecision: .dateOnly, resetDate: ResetCalendarDate(date))]
            return result
        }
        _ = observe(&memory, monthly(10, "2026-10-01"))
        XCTAssertEqual(observe(&memory, monthly(95, "2026-10-01")).warned, ["m"])
        XCTAssertEqual(observe(&memory, monthly(95, "2026-10-01")).warned, [])
        // Reported on the reset day itself, before the old local day has ended.
        XCTAssertEqual(observe(&memory, monthly(85, "2026-11-01")).recovered, ["m"])
    }

    func testAccountsAreIndependentAndRemovedAccountsAreForgotten() throws {
        var memory = QuotaAlertMemory()
        _ = observe(&memory, state([("w", 10, 3600)], id: "a"), state([("w", 10, 3600)], id: "b"))
        XCTAssertEqual(memory.observe([state([("w", 95, 3600)], id: "a"), state([("w", 20, 3600)], id: "b")], accountIDs: ["a", "b"]).map(\.accountID), ["a"])
        XCTAssertTrue(memory.observe([state([("w", 100, 3600)], id: "a")], accountIDs: ["b"]).isEmpty)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(memory), as: UTF8.self).contains("\"a\""))
    }

    func testRestartDoesNotRepeatAndUnreadableMemoryStartsSilently() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = QuotaAlertStore(directory: root)
        var memory = store.load()
        _ = observe(&memory, state([("w", 10, 3600)])); _ = observe(&memory, state([("w", 95, 3600)]))
        try store.save(memory)
        var restarted = store.load()
        XCTAssertEqual(observe(&restarted, state([("w", 95, 3600)])).warned, [])
        XCTAssertEqual(observe(&restarted, state([("w", 100, 3600)])).warned, ["w"])
        try Data("broken".utf8).write(to: root.appendingPathComponent("quota-alerts-v1.json"))
        var reset = store.load()
        XCTAssertEqual(observe(&reset, state([("w", 100, 3600)])).warned, [])
        try store.clear(); try store.clear()
        XCTAssertEqual(store.load(), QuotaAlertMemory())
    }

    func testBodyIncludesOnlyEnabledKindsAndKnownResets() throws {
        var memory = QuotaAlertMemory()
        _ = memory.observe([state([("5시간 한도", 10, 7200), ("주간 한도", 100, nil)])], accountIDs: ["a"])
        let alert = try XCTUnwrap(memory.observe([state([("5시간 한도", 92, 7200), ("주간 한도", 0, nil)])], accountIDs: ["a"]).first)
        XCTAssertEqual(alert.title, "Codex · a")
        XCTAssertEqual(alert.link.absoluteString, "ailimit://account/a")
        let warning = try XCTUnwrap(alert.body(warnings: true, recoveries: false, at: start))
        XCTAssertTrue(warning.hasPrefix("5시간 한도 8% 남음 · 한도 임박 · 2시간 후 리셋"), warning)
        XCTAssertEqual(alert.body(warnings: false, recoveries: true, at: start), "주간 한도 회복 · 100% 남음")
        XCTAssertEqual(alert.body(warnings: true, recoveries: true, at: start)?.split(separator: "\n").count, 2)
        XCTAssertNil(alert.body(warnings: false, recoveries: false, at: start))
    }

    func testAlertSettingsStayOffForExistingFilesAndRoundTrip() throws {
        let old = try JSONDecoder().decode(ConnectionSettings.self, from: Data(#"{"schemaVersion":2,"connections":[],"theme":"dark"}"#.utf8))
        XCTAssertFalse(old.alertWarnings || old.alertRecoveries)
        var settings = old; settings.alertRecoveries = true
        let restored = try JSONDecoder().decode(ConnectionSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertFalse(restored.alertWarnings); XCTAssertTrue(restored.alertRecoveries); XCTAssertEqual(restored.theme, "dark")
    }
}
