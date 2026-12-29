import CryptoKit
import Foundation
import AILimitShared

public struct UsageHistorySample: Codable, Sendable, Equatable {
    public let date: Date
    public let usedPercent: Double
}

public struct UsageHistory: Codable, Sendable, Equatable {
    private static let retention: TimeInterval = 30 * 24 * 60 * 60
    private static let sampleInterval: TimeInterval = 30 * 60
    private static let futureTolerance: TimeInterval = 5 * 60
    private static let sampleLimit = 2_048
    private var accounts: [String: [String: [UsageHistorySample]]] = [:]

    public init() {}

    /// Returns whether any samples were added or removed.
    public mutating func record(_ states: [ProviderState], accountIDs: Set<String>) -> Bool {
        record(states, accountIDs: accountIDs, now: Date())
    }

    mutating func record(_ states: [ProviderState], accountIDs: Set<String>, now: Date) -> Bool {
        let cutoff = now.addingTimeInterval(-Self.retention)
        let future = now.addingTimeInterval(Self.futureTolerance)
        var changed = prune(accountIDs: accountIDs, cutoff: cutoff, future: future)

        for state in states where state.status == .ready && accountIDs.contains(state.connectionID) {
            guard let snapshot = state.lastSuccess, (cutoff...now).contains(snapshot.fetchedAt) else { continue }
            let accountID = state.connectionID
            for window in snapshot.windows {
                guard !window.unlimited, let used = window.usedPercent, used.isFinite else { continue }
                let windowID = Self.key(window)
                if let last = accounts[accountID]?[windowID]?.last {
                    let elapsed = snapshot.fetchedAt.timeIntervalSince(last.date)
                    guard elapsed > 0 else { continue }
                    let increasedByAPoint = used > last.usedPercent && used >= last.usedPercent + 1
                    guard used < last.usedPercent || increasedByAPoint || elapsed >= Self.sampleInterval else { continue }
                }
                let count = accounts[accountID]?[windowID]?.count ?? 0
                if count >= Self.sampleLimit {
                    accounts[accountID]?[windowID]?.removeFirst(count - Self.sampleLimit + 1)
                }
                accounts[accountID, default: [:]][windowID, default: []].append(
                    UsageHistorySample(date: snapshot.fetchedAt, usedPercent: used)
                )
                changed = true
            }
        }
        return changed
    }

    public func samples(accountID: String, window: QuotaWindow) -> [UsageHistorySample] {
        accounts[accountID]?[Self.key(window)] ?? []
    }

    /// Some window IDs are positions in the response. Adding the title keeps one limit from
    /// continuing another's line when the service reorders them; hashed, as no names are stored.
    private static func key(_ window: QuotaWindow) -> String {
        window.id + "#" + SHA256.hash(data: Data(window.title.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    private mutating func prune(accountIDs: Set<String>, cutoff: Date, future: Date) -> Bool {
        var changed = false
        for accountID in accounts.keys {
            guard accountIDs.contains(accountID) else {
                accounts.removeValue(forKey: accountID)
                changed = true
                continue
            }
            for windowID in accounts[accountID]!.keys {
                let samples = accounts[accountID]![windowID]!
                guard let first = samples.first, let last = samples.last else { continue }
                guard first.date < cutoff || last.date > future else { continue }
                // Drop timestamps from a bad clock rather than inserting behind them.
                if let start = samples.firstIndex(where: { $0.date >= cutoff }),
                   let end = samples.lastIndex(where: { $0.date <= future }), start <= end {
                    accounts[accountID]?[windowID] = Array(samples[start...end])
                } else {
                    accounts[accountID]?.removeValue(forKey: windowID)
                }
                changed = true
            }
            if accounts[accountID]?.isEmpty == true { accounts.removeValue(forKey: accountID) }
        }
        return changed
    }
}

public struct UsageHistoryStore: Sendable {
    private let url: URL
    public init(directory: URL = SettingsStore.directory) {
        url = directory.appendingPathComponent("usage-history-v1.json")
    }

    public func load() -> UsageHistory {
        (try? JSONDecoder().decode(UsageHistory.self, from: Data(contentsOf: url))) ?? UsageHistory()
    }

    public func save(_ history: UsageHistory) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(history).write(to: url, options: .atomic)
    }

    public func clear() throws {
        do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
    }
}
