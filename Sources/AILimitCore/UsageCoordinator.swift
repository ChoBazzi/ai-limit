import Foundation
import AILimitShared

public enum SnapshotPublicationResult: Sendable, Equatable {
    case shared, appOnly, failed
}

public struct SnapshotStore: Sendable {
    public let url: URL
    private let groupURL: URL?
    private let fallbackURL: URL
    public init(groupURL: URL? = SnapshotReader.groupURL(), fallbackDirectory: URL = SettingsStore.directory) {
        self.groupURL = groupURL; fallbackURL = fallbackDirectory.appendingPathComponent("snapshot-v1.json"); url = groupURL ?? fallbackURL
    }
    public func write(_ snapshot: SharedSnapshot) throws -> Bool {
        let data = try snapshot.encoded()
        if let groupURL {
            do { try FileManager.default.createDirectory(at: groupURL.deletingLastPathComponent(), withIntermediateDirectories: true); try data.write(to: groupURL, options: .atomic); return true } catch { /* Keep the app usable without broadening extension access. */ }
        }
        try FileManager.default.createDirectory(at: fallbackURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fallbackURL, options: .atomic)
        return false
    }
    public func read() -> SharedSnapshot? {
        let primary = SnapshotReader.read(groupURL); let fallback = SnapshotReader.read(fallbackURL)
        if let primary, let fallback {
            if primary.updatedAt != fallback.updatedAt { return primary.updatedAt > fallback.updatedAt ? primary : fallback }
            // ISO8601 snapshot dates have second precision. Resolve ties using the
            // actual write times, without reusing URL resource-value caches.
            if let groupURL,
               let primaryWrite = try? URL(fileURLWithPath: groupURL.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               let fallbackWrite = try? URL(fileURLWithPath: fallbackURL.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               fallbackWrite > primaryWrite { return fallback }
            return primary
        }
        return primary ?? fallback
    }
    /// Every copy on disk; nil marks one that exists but cannot be read.
    fileprivate var copies: [SharedSnapshot?] {
        [groupURL, fallbackURL].compactMap { $0 }.filter { FileManager.default.fileExists(atPath: $0.path) }.map { SnapshotReader.read($0) }
    }
    fileprivate func writeAllCopies(_ snapshot: SharedSnapshot) throws -> Bool {
        let data = try snapshot.encoded()
        // Attempt both copies even if one fails. This is not a cross-file transaction;
        // a failed copy must remain a visible, retryable cleanup failure.
        var failure: (any Error)?
        for target in Set([fallbackURL] + (groupURL.map { [$0] } ?? [])) {
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .atomic)
            } catch { if failure == nil { failure = error } }
        }
        if let failure { throw failure }
        return groupURL != nil
    }
}
/// Why a refresh was requested. Only an explicit request bypasses failure backoff entirely.
public enum RefreshTrigger: Sendable {
    /// The periodic timer.
    case scheduled
    /// Opening a menu, window or widget link, or waking the Mac. Retries outages, not rejected logins.
    case activation
    /// A refresh button or a changed connection.
    case manual
}
private actor FetchSlots {
    private var active = 0
    private var queue: [(UUID, CheckedContinuation<Bool, Never>)] = []
    func acquire() async -> Bool {
        let ticket = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: false) }
                else if active < 3 { active += 1; continuation.resume(returning: true) }
                else { queue.append((ticket, continuation)) }
            }
        } onCancel: { Task { await self.cancel(ticket) } }
    }
    private func cancel(_ ticket: UUID) {
        guard let index = queue.firstIndex(where: { $0.0 == ticket }) else { return }
        queue.remove(at: index).1.resume(returning: false)
    }
    func release() { if queue.isEmpty { active -= 1 } else { queue.removeFirst().1.resume(returning: true) } }
}
public actor UsageCoordinator {
    /// Only remote fields are checkpointed; local arrays/facts stay account-scoped.
    private struct RemoteCheckpoint {
        let status: ConnectionStatus
        let lastSuccess: UsageSnapshot?
        let lastAttemptAt: Date?
        let message: String?
        let retryAfter: Date?
        init(_ state: ProviderState) {
            status = state.status; lastSuccess = state.lastSuccess
            lastAttemptAt = state.lastAttemptAt; message = state.message; retryAfter = state.retryAfter
        }
        func restore(into state: inout ProviderState) {
            state.status = status; state.lastSuccess = lastSuccess
            state.lastAttemptAt = lastAttemptAt; state.message = message; state.retryAfter = retryAfter
        }
    }
    private var remoteCheckpoints: [String: (generation: Int, remote: RemoteCheckpoint)] = [:]
    private var connections: [String: Connection] = [:]
    private var order: [String] = []
    private var states: [String: ProviderState] = [:]
    private var generations: [String: Int] = [:]
    private var jobs: [String: Task<Void, Never>] = [:]
    private var transitioning: Set<String> = []
    private var paused: Set<String> = []
    /// Generation for which the current or next job should also query the provider.
    private var remoteRequests: [String: Int] = [:]
    private struct Backoff { var failures: Int; var retryAt: Date; var authentication: Bool }
    private static let maximumBackoff: TimeInterval = 1800
    /// `agy usage` asks Google for fresh figures on every run, so only the user may ask more often.
    /// Refresh ticks may arrive a moment early relative to the previous attempt.
    private static let minimumAutomaticIntervals: [ProviderID: TimeInterval] = [.antigravity: 600 - 5]
    private var backoffs: [String: Backoff] = [:]
    private var stopped = false
    private var resetting = false
    private var overviewScans: [String: (generation: Int, facts: LocalOverviewFacts)] = [:]
    private var usageOverview: UsageOverview?
    private var online = true
    private var lastPublication: SnapshotPublicationResult?
    private let diagnostics: DiagnosticLog?
    private let secrets: RetainingSecretStore; private let http: any HTTPTransport; private let process: any ProcessRunning; private let now: @Sendable () -> Date; private let store: SnapshotStore; private let local = LocalUsageReader(); private let slots = FetchSlots(); private let changed: @Sendable (SharedSnapshot, SnapshotPublicationResult) -> Void
    public init(connections: [Connection], secrets: any SecretStore = KeychainStore(), http: any HTTPTransport = SecureHTTPTransport(), process: any ProcessRunning = SafeProcessRunner(), store: SnapshotStore = SnapshotStore(), now: @escaping @Sendable () -> Date = { Date() }, diagnostics: DiagnosticLog? = nil, changed: @escaping @Sendable (SharedSnapshot, SnapshotPublicationResult) -> Void = { _, _ in }) {
        self.secrets = secrets as? RetainingSecretStore ?? RetainingSecretStore(secrets); self.diagnostics = diagnostics; self.http = http; self.process = process; self.store = store; self.now = now; self.changed = changed
        // Ambiguous IDs must not choose one account's credentials or cached state arbitrarily.
        var seen: Set<String> = []; var duplicates: Set<String> = []
        for connection in connections where !seen.insert(connection.id).inserted { duplicates.insert(connection.id) }
        for connection in connections where Connection.validID(connection.id) && !duplicates.contains(connection.id) && !connection.accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.connections[connection.id] = connection
            order.append(connection.id)
        }
        if let prior = store.read() {
            for var state in prior.providers {
                guard let connection = self.connections[state.connectionID], connection.provider == state.provider,
                      state.lastSuccess == nil || state.lastSuccess?.provider == connection.provider,
                      connection.enabled || connection.localConsentedAt != nil else { continue }
                state.accountName = connection.accountName
                // The app ended during a query, so the status before it is unknown.
                if state.status == .loading { Self.markIncomplete(&state) }
                let scopes: Set<String> = connection.localSource == .omp ? ["ompSession", "ompHistory"] : ["localSession", "localHistory"]
                if connection.localConsentedAt == nil || state.localTokens.contains(where: { !scopes.contains($0.scope) }) { state.localTokens = []; state.localMessage = nil }
                // A message without token scopes has no persisted source provenance.
                if state.localTokens.isEmpty { state.localMessage = nil }
                states[connection.id] = state
            }
        }
        // Nothing will ever be collected for these, but they are still the user's accounts.
        for (id, connection) in self.connections where !connection.enabled && connection.localConsentedAt == nil {
            let retired = connection.directAuthentication == true && !connection.provider.supportsDirectLogin
            states[id] = ProviderState(provider: connection.provider, message: retired ? String(localized: "Google 약관에 맞춰 Antigravity 직접 로그인을 제거했습니다. 공식 CLI agy로 다시 연결하고, Google 계정의 ‘연결된 앱’에서 이전 권한을 해제하세요.") : nil, connectionID: id, accountName: connection.accountName)
        }
    }
    private var orderedIDs: [String] { ProviderID.allCases.flatMap { provider in order.filter { connections[$0]?.provider == provider } } }
    public func current() -> SharedSnapshot { SharedSnapshot(updatedAt: now(), providers: orderedIDs.compactMap { states[$0] }, usageOverview: usageOverview) }
    public func replace(_ connection: Connection, initial: UsageSnapshot? = nil) async {
        guard !stopped, !resetting else { return }
        let id = connection.id
        guard Connection.validID(id), !connection.accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              initial == nil || initial?.provider == connection.provider else { return }
        let localChanged = connections[id]?.provider != connection.provider || connections[id]?.localFolder != connection.localFolder || connections[id]?.localConsentedAt != connection.localConsentedAt || (connections[id]?.localSource ?? .native) != (connection.localSource ?? .native)
        restoreRemoteIfLoading(id, generation: generations[id, default: 0])
        paused.remove(id)
        generations[id, default: 0] += 1
        remoteCheckpoints.removeValue(forKey: id)
        backoffs.removeValue(forKey: id)
        let generation = generations[id, default: 0]
        if localChanged { overviewScans.removeValue(forKey: id) }
        else if let previous = overviewScans[id] { overviewScans[id] = (generation, previous.facts) }
        rebuildOverview()
        transitioning.insert(id)
        defer { if generations[id] == generation { transitioning.remove(id) } }
        // Keep draining jobs registered so shutdown/reset also await transitions.
        let previousJob = jobs[id]
        previousJob?.cancel()
        await previousJob?.value
        guard !stopped, !resetting, generations[id] == generation else { return }
        jobs.removeValue(forKey: id)
        if localChanged { await local.forget(id) }
        guard !stopped, !resetting, generations[id] == generation else { return }
        if connections[id] == nil { order.append(id) }
        connections[id] = connection
        let old = states[id]
        states[id] = ProviderState(provider: connection.provider, status: initial == nil ? .disconnected : .ready, lastSuccess: initial, lastAttemptAt: initial?.fetchedAt, localTokens: localChanged ? [] : old?.localTokens ?? [], localMessage: localChanged ? nil : old?.localMessage, connectionID: id, accountName: connection.accountName)
        rebuildOverview()
        persist()
    }
    /// Stops collecting one account and waits for its running query, so that its login can
    /// be replaced or removed. What is known about the account and its retry delay stay.
    public func pause(_ id: String) async {
        guard connections[id] != nil else { return }
        paused.insert(id)
        let previous = generations[id, default: 0]
        restoreRemoteIfLoading(id, generation: previous)
        generations[id] = previous + 1
        remoteCheckpoints.removeValue(forKey: id)
        if let scan = overviewScans[id] { overviewScans[id] = (previous + 1, scan.facts) }
        let job = jobs[id]
        job?.cancel()
        await job?.value
        if generations[id] == previous + 1 { jobs.removeValue(forKey: id) }
        persist()
    }
    /// The login was not changed after all.
    public func resume(_ id: String) { paused.remove(id) }
    /// The caller has already durably removed local consent. Finish cleanup even
    /// after shutdown admission closes, without recreating a deleted account.
    public func revokeLocalConsent(_ accountID: String) async throws {
        guard connections[accountID] != nil else {
            // Reset/disconnect may already have removed the account while its
            // old job is still draining. Do not return before that reader stops.
            let generation = generations[accountID, default: 0]
            let previousJob = jobs[accountID]
            previousJob?.cancel()
            await previousJob?.value
            guard generations[accountID, default: 0] == generation, connections[accountID] == nil else { return }
            await local.forget(accountID)
            guard generations[accountID, default: 0] == generation, connections[accountID] == nil else { return }
            try publishAllCopies()
            return
        }
        let oldGeneration = generations[accountID, default: 0]
        restoreRemoteIfLoading(accountID, generation: oldGeneration)
        generations[accountID] = oldGeneration + 1
        let generation = oldGeneration + 1
        remoteCheckpoints.removeValue(forKey: accountID)
        transitioning.insert(accountID)
        defer { if generations[accountID] == generation { transitioning.remove(accountID) } }
        let previousJob = jobs[accountID]
        previousJob?.cancel()
        connections[accountID]?.localFolder = nil
        connections[accountID]?.localConsentedAt = nil
        connections[accountID]?.localSource = nil
        states[accountID]?.localTokens = []
        states[accountID]?.localMessage = nil
        overviewScans.removeValue(forKey: accountID)
        rebuildOverview()
        // Leave the job registered: shutdown/reset must also drain protected
        // token rotation and the reader's bounded synchronous scan.
        await previousJob?.value
        guard generations[accountID] == generation else { return }
        jobs.removeValue(forKey: accountID)
        await local.forget(accountID)
        guard generations[accountID] == generation else { return }
        try publishAllCopies()
    }
    private func restoreRemoteIfLoading(_ id: String, generation: Int) {
        guard var state = states[id], state.status == .loading else { return }
        if let checkpoint = remoteCheckpoints[id], checkpoint.generation == generation,
           checkpoint.remote.status != .loading {
            checkpoint.remote.restore(into: &state)
        } else {
            Self.markIncomplete(&state)
        }
        states[id] = state
    }
    private static func markIncomplete(_ state: inout ProviderState) {
        state.status = .unavailable
        state.message = String(localized: "조회 미완료 · 새로고침 필요")
    }
    public func rename(_ accountID: String, accountName: String) async {
        guard !stopped, !resetting, !accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, connections[accountID] != nil else { return }
        connections[accountID]?.accountName = accountName
        states[accountID]?.accountName = accountName
        persist()
    }
    /// The caller has already durably removed the account. Throws when a snapshot copy
    /// could not be cleaned; `cleanSnapshotCopies()` retries without touching accounts.
    public func disconnect(_ id: String) async throws {
        guard !stopped, !resetting else { return }
        paused.remove(id)
        generations[id, default: 0] += 1
        remoteCheckpoints.removeValue(forKey: id)
        backoffs.removeValue(forKey: id)
        let generation = generations[id, default: 0]
        transitioning.insert(id)
        defer { if generations[id] == generation { transitioning.remove(id) } }
        let previousJob = jobs[id]
        previousJob?.cancel()
        connections.removeValue(forKey: id)
        order.removeAll { $0 == id }
        states.removeValue(forKey: id)
        overviewScans.removeValue(forKey: id)
        rebuildOverview()
        persist()
        await previousJob?.value
        guard !stopped, !resetting, generations[id] == generation else { return }
        jobs.removeValue(forKey: id)
        await local.forget(id)
        guard !stopped, !resetting, generations[id] == generation else { return }
        // Either copy may hold this account from an earlier write failure or recovery.
        try publishAllCopies()
    }
    /// Republish the current state to every copy. Never changes accounts or consent.
    public func cleanSnapshotCopies() throws {
        guard !stopped, !resetting else { return }
        try publishAllCopies()
    }
    /// Finish a cleanup that failed or was interrupted in an earlier run. Writes only
    /// when a copy still contains a deleted account or tokens without read consent, or
    /// cannot be read to rule that out.
    public func cleanStaleSnapshotCopies() throws {
        let hasLocalConsent = connections.values.contains { $0.localConsentedAt != nil }
        let stale = store.copies.contains { copy in
            guard let copy, copy.skippedProviderCount == 0 else { return true }
            return (copy.usageOverview != nil && !hasLocalConsent) || copy.providers.contains { state in
                guard let connection = connections[state.connectionID] else { return true }
                return connection.localConsentedAt == nil && !state.localTokens.isEmpty
            }
        }
        if stale { try cleanSnapshotCopies() }
    }
    /// Stop admission before awaiting jobs, including jobs being drained by replace.
    /// Protected rotating-token exchanges finish saving before this returns.
    public func shutdown() async {
        stopped = true
        let pending = Array(jobs.values)
        for task in pending { task.cancel() }
        for task in pending { await task.value }
        jobs.removeAll()
        for id in secrets.unsavedIDs { await secrets.retryUnsaved(id) }
        // Cancelled jobs restored their state in memory only; do not leave the widget "loading".
        if !pending.isEmpty { persist() }
    }
    /// Explicit user reset also clears an orphaned on-disk snapshot when settings
    /// could not be loaded. Initialization alone never writes or accesses secrets.
    public func reset() async throws {
        guard !stopped, !resetting else { return }
        resetting = true
        defer { resetting = false }
        let ids = Set(connections.keys).union(jobs.keys)
        for id in ids { generations[id, default: 0] += 1 }
        let pending = Array(jobs.values)
        for task in pending { task.cancel() }
        connections.removeAll(); order.removeAll(); states.removeAll()
        overviewScans.removeAll(); usageOverview = nil
        remoteCheckpoints.removeAll(); backoffs.removeAll(); paused.removeAll()
        for task in pending { await task.value }
        jobs.removeAll(); transitioning.removeAll()
        for id in ids { await local.forget(id) }
        try publishAllCopies()
    }
    /// While offline only an explicit request reaches the network; local records are still read.
    public func setOnline(_ value: Bool) {
        guard online != value else { return }
        online = value
        if value { startRefresh(trigger: .activation) }
    }
    public func refresh(only: String? = nil, trigger: RefreshTrigger = .manual) async {
        for task in admit(only: only, trigger: trigger) { await task.value }
    }
    /// Start due collections without waiting, so a stalled account cannot hold up the
    /// next round for the others. Jobs still in flight are shared, not duplicated.
    public func startRefresh(only: String? = nil, trigger: RefreshTrigger) {
        _ = admit(only: only, trigger: trigger)
    }
    private func admit(only: String?, trigger: RefreshTrigger) -> [Task<Void, Never>] {
        guard !stopped, !resetting, !Task.isCancelled else { return [] }
        var pending: [Task<Void, Never>] = []
        for id in orderedIDs where only == nil || only == id {
            guard !transitioning.contains(id), !paused.contains(id), let connection = connections[id] else { continue }
            let generation = generations[id, default: 0]
            let wantsRemote = connection.enabled && connection.consentedAt != nil && (online || trigger == .manual) && !isBackingOff(id, trigger: trigger) && !isTooSoon(connection, trigger: trigger)
            guard wantsRemote || connection.localConsentedAt != nil else { continue }
            if wantsRemote { remoteRequests[id] = generation }
            if let task = jobs[id] { pending.append(task); continue }
            let task = Task { await self.collect(connection, generation: generation) }; jobs[id] = task; pending.append(task)
        }
        return pending
    }
    private func isTooSoon(_ connection: Connection, trigger: RefreshTrigger) -> Bool {
        guard trigger != .manual, let interval = Self.minimumAutomaticIntervals[connection.provider],
              let last = states[connection.id]?.lastAttemptAt else { return false }
        // A clock moved backwards must not postpone the next query indefinitely.
        return (0..<interval).contains(now().timeIntervalSince(last))
    }
    private func isBackingOff(_ id: String, trigger: RefreshTrigger) -> Bool {
        guard let backoff = backoffs[id] else { return false }
        // A clock moved backwards must not extend the wait past its maximum.
        let remaining = backoff.retryAt.timeIntervalSince(now())
        guard remaining > 0, remaining <= Self.maximumBackoff else { return false }
        return switch trigger {
        case .scheduled: true
        case .activation: backoff.authentication
        case .manual: false
        }
    }
    private func isCurrent(_ id: String, _ generation: Int) -> Bool {
        !Task.isCancelled && generations[id, default: 0] == generation
    }
    private func collect(_ connection: Connection, generation: Int) async {
        let id = connection.id
        defer {
            if generations[id, default: 0] == generation {
                if Task.isCancelled { restoreRemoteIfLoading(id, generation: generation) }
                jobs.removeValue(forKey: id)
                remoteRequests.removeValue(forKey: id)
                if remoteCheckpoints[id]?.generation == generation { remoteCheckpoints.removeValue(forKey: id) }
            }
        }
        guard isCurrent(id, generation) else { return }
        var state = states[id] ?? ProviderState(provider: connection.provider, connectionID: id, accountName: connections[id]?.accountName ?? connection.accountName)
        var overviewFacts: LocalOverviewFacts?
        let remoteFirst = remoteRequests[id] == generation
        if remoteFirst { await collectRemote(connection, generation: generation, state: &state) }
        if isCurrent(id, generation), let folder = connection.localFolder, connection.localConsentedAt != nil {
            guard await slots.acquire() else { return }
            if isCurrent(id, generation) {
                let result = await local.scan(accountID: id, provider: connection.provider, root: folder, now: now(), source: connection.localSource ?? .native); state.localTokens = result.summaries; state.localMessage = result.message
                overviewFacts = result.overviewFacts
            }
            await slots.release()
        }
        // An explicit refresh may have joined a job that had skipped the provider.
        if !remoteFirst, remoteRequests[id] == generation { await collectRemote(connection, generation: generation, state: &state) }
        guard isCurrent(id, generation), let currentConnection = connections[id] else { return }
        state.accountName = currentConnection.accountName
        if let overviewFacts { overviewScans[id] = (generation, overviewFacts); rebuildOverview() }
        states[id] = state; persist()
    }
    private func collectRemote(_ connection: Connection, generation: Int, state: inout ProviderState) async {
        let id = connection.id
        guard isCurrent(id, generation), (state.retryAfter ?? .distantPast) <= now() else { return }
        remoteCheckpoints[id] = (generation, RemoteCheckpoint(state))
        state.status = .loading; state.lastAttemptAt = now(); states[id] = state
        // Saved copies keep the last result meanwhile, so there is nothing new to write.
        if let lastPublication, state.lastSuccess != nil { changed(current(), lastPublication) } else { persist() }
        do {
            // Read the secret before taking a slot: an unanswered Keychain prompt must
            // not occupy collection capacity shared with other accounts.
            var store: any SecretStore = secrets
            if connection.directAuthentication == true || !connection.provider.isCLI {
                store = PrefetchedSecret(accountID: id, value: try await secrets.loadDetached(id), store: secrets)
                if secrets.hasUnsaved(id) { await secrets.retryUnsaved(id) }
            }
            guard await slots.acquire() else { return }
            var context = FetchContext(connection: connection, secrets: store, http: http, process: process, now: now)
            context.saveRotated = { [secrets, slots] value in
                // Runs in the uncancelled rotation task, so the slot is always taken back.
                await slots.release()
                await secrets.saveRotated(value, for: id)
                _ = await slots.acquire()
            }
            let result: Result<UsageSnapshot, any Error>
            do { result = .success(try await Providers.make(connection.provider).fetch(context: context)) }
            catch { result = .failure(error) }
            await slots.release()
            let value = try result.get()
            state.lastSuccess = value; state.status = .ready; state.message = value.windows.isEmpty && value.balances.isEmpty ? String(localized: "사용량 정보 없음") : nil; state.retryAfter = nil
            if secrets.hasUnsaved(id) { state.message = String(localized: "새 로그인 정보를 Keychain에 저장하지 못했습니다. 앱을 종료하면 다시 로그인해야 할 수 있으니 Keychain 접근을 허용하세요.") }
            if isCurrent(id, generation) { backoffs.removeValue(forKey: id) }
        } catch {
            if isCurrent(id, generation) { diagnostics?.record("\(connection.provider.rawValue) #\(id.prefix(8)) → \(DiagnosticLog.category(error))") }
            state.message = (error as? UsageError)?.localizedDescription ?? String(localized: "조회 실패")
            var backsOff = true
            switch error {
            case UsageError.authentication: state.status = .needsAuthentication
            case UsageError.unavailable: state.status = .unavailable
            case UsageError.rateLimited(let date): state.status = .unavailable; state.retryAfter = date; backsOff = false
            default: state.status = .failed
            }
            if isCurrent(id, generation) {
                if backsOff { recordFailure(id, authentication: state.status == .needsAuthentication) }
                else { backoffs.removeValue(forKey: id) } // The server's own deadline applies.
            }
        }
        if isCurrent(id, generation) { remoteCheckpoints[id] = (generation, RemoteCheckpoint(state)) }
    }
    /// 2, 4, 8, 16, then 30 minutes between automatic attempts.
    private func recordFailure(_ id: String, authentication: Bool) {
        let failures = min((backoffs[id]?.failures ?? 0) + 1, 5)
        let delay = min(60 * pow(2, Double(failures)), Self.maximumBackoff)
        backoffs[id] = Backoff(failures: failures, retryAt: now().addingTimeInterval(delay), authentication: authentication)
    }
    private func rebuildOverview() {
        let scans = overviewScans.compactMap { id, value -> LocalOverviewFacts? in
            guard value.generation == generations[id, default: 0],
                  let connection = connections[id], connection.localConsentedAt != nil, connection.localFolder != nil else { return nil }
            return value.facts
        }
        let expected = connections.values.filter { $0.localConsentedAt != nil && $0.localFolder != nil }.count
        usageOverview = LocalUsageOverview.aggregate(scans, now: now(), awaitingScans: scans.count < expected)
    }
    private func publishAllCopies() throws {
        do { publish(try store.writeAllCopies(stored()) ? .shared : .appOnly) }
        catch { publish(.failed); throw error }
    }
    private func persist() {
        do { publish(try store.write(stored()) ? .shared : .appOnly) } catch { publish(.failed) }
    }
    private func publish(_ result: SnapshotPublicationResult) {
        lastPublication = result
        changed(current(), result)
    }
    /// The widget can read a copy at any moment. A query in progress must not replace the
    /// last known state there, where it would stay visible until the next reload.
    private func stored() -> SharedSnapshot {
        var value = current()
        for index in value.providers.indices where value.providers[index].status == .loading && value.providers[index].lastSuccess != nil {
            if let checkpoint = remoteCheckpoints[value.providers[index].id], checkpoint.remote.status != .loading { checkpoint.remote.restore(into: &value.providers[index]) }
        }
        return value
    }
}
