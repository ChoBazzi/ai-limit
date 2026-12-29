import Foundation
import AILimitShared

/// WidgetKit grants a limited number of reloads per day. Changes a user acts on reload at
/// once; drifting percentages and observation times share one reload per interval, which
/// stays below the 15 minutes after which the widget marks an observation as old.
public struct WidgetReloadPolicy: Sendable {
    private struct Row: Equatable {
        let id: String
        let title: String
        var status: ConnectionStatus
        let limits: [String]
        let resetCredits: Int64?
        let localTokens: Bool
        let localIssue: Bool
    }
    static let interval: TimeInterval = 600
    private var rows: [Row]?
    private var lastReload = Date.distantPast
    private var lastObservation = Date.distantPast
    public init() {}

    public mutating func shouldReload(_ snapshot: SharedSnapshot, at now: Date) -> Bool {
        let current = snapshot.orderedProviders().map { state in
            // A running query is not news; the row keeps what the widget already shows.
            let status = state.status == .loading ? rows?.first { $0.id == state.id }?.status ?? .loading : state.status
            return Row(id: state.id, title: state.displayTitle, status: status,
                       limits: state.lastSuccess?.windows.map { "\($0.id)/\($0.title)/\(UsageFormat.level($0))" } ?? [],
                       resetCredits: state.lastSuccess?.resetCredits?.availableCount,
                       localTokens: !state.localTokens.isEmpty, localIssue: state.localMessage != nil)
        }
        let observation = snapshot.providers.flatMap { state in [state.lastSuccess?.fetchedAt].compactMap { $0 } + state.localTokens.map(\.observedAt) }.max() ?? .distantPast
        // Spend the periodic reload on finished results: wait for the running queries of the
        // same round, but not for an account that hangs.
        let elapsed = now.timeIntervalSince(lastReload)
        let finished = !snapshot.providers.contains { $0.status == .loading } || elapsed >= Self.interval + 60
        let due = (elapsed >= Self.interval || elapsed < 0) && finished && observation != lastObservation
        guard current != rows || due else { return false }
        rows = current; lastReload = now; lastObservation = observation
        return true
    }
}
