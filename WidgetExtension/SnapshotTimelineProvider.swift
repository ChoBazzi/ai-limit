import WidgetKit
import AILimitShared

struct UsageEntry: TimelineEntry {
    let date: Date
    let snapshot: SharedSnapshot?
    let selection: [String]
    /// Accounts that do not fit take turns.
    var rotates = true
    /// Accounts the user picked keep the picked order.
    var providers: [ProviderState] {
        let states = snapshot?.orderedProviders(selection: selection) ?? []
        return selection.isEmpty ? UsageFormat.byUrgency(states, at: date) : states
    }
}
struct SnapshotTimelineProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> UsageEntry { UsageEntry(date: .now, snapshot: nil, selection: []) }
    func snapshot(for configuration: ProviderSelectionIntent, in context: Context) async -> UsageEntry { UsageEntry(date: .now, snapshot: SnapshotReader.read(), selection: configuration.providers.map(\.id), rotates: configuration.rotates) }
    func timeline(for configuration: ProviderSelectionIntent, in context: Context) async -> Timeline<UsageEntry> {
        let now = Date(); let snapshot = SnapshotReader.read(); let selection = configuration.providers.map(\.id)
        // Countdowns and the accounts on show change each minute without another reload. WidgetKit
        // may grant the next reload late, so the entries reach well past the one requested below.
        let minute = (now.timeIntervalSince1970 / 60).rounded(.down) * 60
        var boundaries = [now] + (1...60).map { Date(timeIntervalSince1970: minute + Double($0) * 60) }
        for provider in snapshot?.orderedProviders(selection: selection) ?? [] {
            if let value = provider.lastSuccess {
                boundaries.append(value.fetchedAt.addingTimeInterval(900))
                boundaries.append(contentsOf: value.windows.compactMap { $0.resetBoundary() })
                boundaries.append(contentsOf: value.resetCredits?.credits?.compactMap(\.expiresAt) ?? [])
            }
        }
        let dates = Set(boundaries.filter { $0 >= now && $0 <= now.addingTimeInterval(3600) }).sorted()
        return Timeline(entries: dates.map { UsageEntry(date: $0, snapshot: snapshot, selection: selection, rotates: configuration.rotates) }, policy: .after(now.addingTimeInterval(900)))
    }
}
