import AILimitShared
import XCTest

final class MenuBarReadingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func window(_ used: Double?, resetsIn hours: Double = 5, unlimited: Bool = false) -> QuotaWindow {
        QuotaWindow(id: "w", title: "주간 한도", usedPercent: used, unlimited: unlimited, resetsAt: now.addingTimeInterval(hours * 3600), resetPrecision: .exact)
    }
    private func account(_ id: String, _ windows: [QuotaWindow], provider: ProviderID = .cursor, status: ConnectionStatus = .ready, age: TimeInterval = 60, balances: [BalanceMetric] = []) -> ProviderState {
        ProviderState(provider: provider, status: status, lastSuccess: UsageSnapshot(provider: provider, windows: windows, balances: balances, source: .unofficialWeb, fetchedAt: now.addingTimeInterval(-age)), connectionID: id, accountName: id)
    }
    private func title(_ states: [ProviderState], pinned: String? = nil) -> String? {
        UsageFormat.menuBarReading(states, pinnedID: pinned, at: now).title
    }

    func testUnpinnedShowsLowestCurrentLimitAcrossAccounts() {
        let states = [account("a", [window(38)]), account("b", [window(20), window(93)]), account("c", [])]
        let reading = UsageFormat.menuBarReading(states, pinnedID: nil, at: now)
        XCTAssertEqual(reading.title, "7%")
        XCTAssertTrue(reading.summary.contains("b"), "VoiceOver names the account")
        XCTAssertNil(title([])); XCTAssertNil(title([account("c", [])]))
    }

    func testLogoBelongsToTheAccountWhoseNumberIsShown() {
        func provider(_ states: [ProviderState], pinned: String? = nil) -> ProviderID? { UsageFormat.menuBarReading(states, pinnedID: pinned, at: now).provider }
        let states = [account("a", [window(38)], provider: .codex), account("b", [window(93)], provider: .claude),
                      account("old", [window(99)], provider: .kiro, age: 901), account("free", [window(nil, unlimited: true)], provider: .copilot)]
        XCTAssertEqual(provider(states), .claude)
        XCTAssertEqual(provider(states, pinned: "a"), .codex)
        XCTAssertEqual(provider(states, pinned: "old"), .kiro, "A pinned account keeps its logo beside the dash")
        XCTAssertEqual(provider(states, pinned: "free"), .copilot)
        XCTAssertNil(provider([])); XCTAssertNil(provider(states, pinned: "gone"))
    }

    func testOldOrAlreadyResetValuesNeverAppearAsCurrent() {
        XCTAssertNil(title([account("a", [window(100)], age: 901)]))
        XCTAssertEqual(title([account("a", [window(100)], age: 901)], pinned: "a"), "—")
        XCTAssertNil(title([account("a", [window(100, resetsIn: -1)])]))
        XCTAssertEqual(title([], pinned: "gone"), "—")
        XCTAssertEqual(title([account("a", [window(95)], status: .loading)]), "5%", "Refreshing must not blank the title")
        XCTAssertEqual(title([account("a", [window(95)], status: .failed)]), "5%", "Nor does one failed check of a recent value")
    }

    func testLimitThatResetDoesNotHideAnotherThatStillApplies() throws {
        var weekly = window(97, resetsIn: 40); weekly.id = "weekly"
        var elapsed = window(100, resetsIn: -1); elapsed.id = "elapsed"
        var first = window(5); first.id = "first"
        let state = account("a", [first, elapsed, weekly])
        XCTAssertEqual(title([state, account("b", [window(20)])]), "3%"); XCTAssertEqual(title([state], pinned: "a"), "3%")
        XCTAssertEqual(UsageFormat.summaryWindows(try XCTUnwrap(state.lastSuccess), maximum: 2, at: now).map(\.id), ["first", "weekly"])
    }

    func testMoneyUsesOneFormat() {
        XCTAssertEqual(UsageFormat.amount(12.4, unit: .currency(code: "USD")), "$12.40")
        XCTAssertEqual(UsageFormat.amount(12.4, unit: .credits), "12.4 크레딧")
    }

    func testTitleStaysShortAndZeroMeansUsedUp() {
        for (used, expected) in [(0.0, "100%"), (37.1, "62%"), (99.6, "<1%"), (100, "0%"), (130, "0%")] {
            XCTAssertEqual(title([account("a", [window(used)])]), expected)
        }
        XCTAssertEqual(title([account("a", [window(38)]), account("b", [window(93)])], pinned: "a"), "62%", "A pin wins over a lower limit")
        XCTAssertEqual(title([account("a", [], balances: [BalanceMetric(id: "credits_used", title: "사용 크레딧", amount: 12, unit: .credits)])], pinned: "a"), "—", "Spent credits must not look like what is left")
        XCTAssertEqual(title([account("a", [window(nil, unlimited: true)])], pinned: "a"), "무제한")
    }

    func testUrgencyOrderIsStableWhilePercentagesAndStatusChange() {
        func order(_ states: [ProviderState]) -> [String] { UsageFormat.byUrgency(states, at: now).map(\.id) }
        let states = [account("a", [window(10)]), account("b", [window(95)]), account("c", [window(80)]), account("d", [window(100)]), account("e", [window(91)])]
        XCTAssertEqual(order(states), ["d", "b", "e", "a", "c"])
        var moved = states
        moved[4] = account("e", [window(99)]); moved[2] = account("c", [window(89)], status: .loading); moved[0] = account("a", [window(11)], status: .failed)
        XCTAssertEqual(order(moved), order(states))
        XCTAssertEqual(order([account("a", [window(10)]), account("old", [window(100, resetsIn: -1)])]), ["a", "old"], "A limit that has reset is not urgent")
        XCTAssertEqual(order([account("a", [window(10)]), account("old", [window(100)], age: 5000)]), ["old", "a"], "A weekly limit stays used up until its reset")
    }

    func testRotationShowsEveryAccountAndAlwaysFillsTheWidget() {
        let states = (0..<9).map { account("\($0)", []) }
        func shown(_ count: Int, _ size: Int, minute: Int, second: Double = 0) -> [String] {
            UsageFormat.rotating(Array(states.prefix(count)), size: size, at: Date(timeIntervalSince1970: Double(minute * 60) + second)).map(\.id)
        }
        XCTAssertEqual((0..<4).map { shown(9, 4, minute: $0) }, [["0", "1", "2", "3"], ["4", "5", "6", "7"], ["8", "0", "1", "2"], ["0", "1", "2", "3"]])
        XCTAssertEqual(shown(9, 4, minute: 1, second: 59.9), shown(9, 4, minute: 1), "A reload within the minute keeps the same accounts")
        XCTAssertEqual(Set((100..<109).flatMap { shown(9, 1, minute: $0) }).count, 9)
        XCTAssertEqual(shown(4, 4, minute: 7), ["0", "1", "2", "3"]); XCTAssertEqual(shown(0, 4, minute: 7), [])
    }

    func testVisibleStatusIsNotRepeatedAsAnIssue() {
        for status in [ConnectionStatus.needsAuthentication, .failed, .unavailable, .disconnected] {
            XCTAssertNil(UsageFormat.agingIssue(account("a", [window(10)], status: status, age: 5000), at: now))
            XCTAssertNotNil(UsageFormat.agingIssue(account("a", [window(10, resetsIn: -1)], status: status), at: now))
        }
        var expired = account("a", [window(10)], status: .failed)
        expired.lastSuccess?.resetCredits = ResetCredits(availableCount: 1, credits: [ResetCredit(expiresAt: now.addingTimeInterval(-1))])
        XCTAssertNotNil(UsageFormat.agingIssue(expired, at: now), "The status does not explain an expired pass")
        XCTAssertNotNil(UsageFormat.agingIssue(account("a", [window(10)], age: 5000), at: now))
        XCTAssertNil(UsageFormat.agingIssue(account("a", [window(10)]), at: now))
    }
}
