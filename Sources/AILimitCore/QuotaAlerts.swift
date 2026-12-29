import Foundation
import AILimitShared

/// Quota changes of one account found in a single observation.
public struct QuotaAlert: Sendable {
    public let accountID: String
    public let title: String
    public let link: URL
    public let warnings: [QuotaWindow]
    public let recoveries: [QuotaWindow]

    /// Nil when every change belongs to a kind the user turned off.
    public func body(warnings includeWarnings: Bool, recoveries includeRecoveries: Bool, at now: Date) -> String? {
        var lines: [String] = []
        if includeWarnings {
            lines += warnings.map { window in
                var parts = [window.title + " " + UsageFormat.compactQuota(window)]
                if let warning = UsageFormat.quotaWarning(window) { parts.append(warning) }
                if window.resetsAt != nil || window.resetDate != nil { parts.append(UsageFormat.resetDisplay(window, at: now)) }
                return parts.joined(separator: " · ")
            }
        }
        if includeRecoveries { lines += recoveries.map { String(localized: "\($0.title) 회복 · \(UsageFormat.compactQuota($0))") } }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// What was already announced per quota window, so each step alerts once per cycle.
/// Holds local connection IDs and quota titles only; no account names, usage or credentials.
public struct QuotaAlertMemory: Codable, Sendable, Equatable {
    private enum Severity: Int, Codable { case normal, low, exhausted }
    private struct Window: Codable, Equatable {
        var severity = Severity.normal
        var resetsAt: Date?
        var resetDate: ResetCalendarDate?
        /// A provider may keep reporting an elapsed reset time for a while. Only a later,
        /// still upcoming boundary proves that the next cycle began. Civil dates are
        /// compared as dates: they advance on the reset day and ignore the time zone.
        func isFollowed(by window: QuotaWindow, at observed: Date) -> Bool {
            switch window.resetPrecision {
            case .exact:
                guard let previous = resetsAt, let current = window.resetsAt else { return false }
                return previous <= observed && current > observed
            case .dateOnly:
                guard let previous = resetDate, let current = window.resetDate else { return false }
                return current.rawValue > previous.rawValue
            default: return false
            }
        }
    }
    private struct Account: Codable, Equatable {
        var observedAt: Date
        var windows: [String: Window] = [:]
    }
    private var accounts: [String: Account] = [:]
    /// Usage hovering around the warning threshold must not count as a recovery.
    private static let recoveredUsage = 80.0

    public init() {}

    /// The first observation of an account is a silent baseline. Only completed
    /// queries newer than the last one count: failed states and restored or rolled
    /// back snapshots never raise an alert.
    public mutating func observe(_ states: [ProviderState], accountIDs: Set<String>, now: Date = Date()) -> [QuotaAlert] {
        accounts = accounts.filter { accountIDs.contains($0.key) }
        var alerts: [QuotaAlert] = []
        for state in states where state.status == .ready && accountIDs.contains(state.connectionID) {
            guard let usage = state.lastSuccess else { continue }
            let known = accounts[state.connectionID]
            // A recorded time in the future means the clock was moved back.
            if let last = known?.observedAt, last <= now, usage.fetchedAt <= last { continue }
            var account = known ?? Account(observedAt: usage.fetchedAt)
            account.observedAt = usage.fetchedAt
            var warnings: [QuotaWindow] = []
            var recoveries: [QuotaWindow] = []
            var titles: [String: Int] = [:]
            for window in usage.windows {
                // Some window IDs are positions in the response, which may be reordered.
                titles[window.title, default: 0] += 1
                let key = window.title + "#\(titles[window.title, default: 1])"
                guard let current = Self.severity(window) else { continue }
                var previous = account.windows[key] ?? Window()
                let newCycle = previous.isFollowed(by: window, at: usage.fetchedAt)
                if current == .normal, previous.severity != .normal, newCycle || (window.usedPercent ?? 0) <= Self.recoveredUsage {
                    recoveries.append(window)
                    previous.severity = .normal
                } else if newCycle {
                    previous.severity = .normal
                }
                if current.rawValue > previous.severity.rawValue {
                    warnings.append(window)
                    previous.severity = current
                }
                // A response without reset information does not erase the known boundary.
                if window.resetPrecision == .exact, let reset = window.resetsAt { previous.resetsAt = reset }
                if window.resetPrecision == .dateOnly, let date = window.resetDate { previous.resetDate = date }
                account.windows[key] = previous
            }
            accounts[state.connectionID] = account
            if known != nil, !warnings.isEmpty || !recoveries.isEmpty {
                alerts.append(QuotaAlert(accountID: state.connectionID, title: state.displayTitle, link: state.deepLink, warnings: warnings, recoveries: recoveries))
            }
        }
        return alerts
    }

    /// Unknown percentages keep the previous state instead of looking like a recovery.
    private static func severity(_ window: QuotaWindow) -> Severity? {
        switch UsageFormat.level(window) {
        case .normal, .unlimited: .normal
        case .low: .low
        case .exhausted, .exceeded: .exhausted
        case .unknown: nil
        }
    }
}

public struct QuotaAlertStore: Sendable {
    private let url: URL
    public init(directory: URL = SettingsStore.directory) { url = directory.appendingPathComponent("quota-alerts-v1.json") }
    /// A missing or unreadable file starts over with a silent baseline.
    public func load() -> QuotaAlertMemory {
        (try? JSONDecoder().decode(QuotaAlertMemory.self, from: Data(contentsOf: url))) ?? QuotaAlertMemory()
    }
    public func save(_ memory: QuotaAlertMemory) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(memory).write(to: url, options: .atomic)
    }
    public func clear() throws {
        do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
    }
}
