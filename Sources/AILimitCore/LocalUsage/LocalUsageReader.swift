import Foundation
import AILimitShared

public struct LocalScanResult: Sendable {
    public let summaries: [TokenSummary]
    public let message: String?
    var overviewFacts: LocalOverviewFacts? = nil
}
public actor LocalUsageReader {
    struct Record: Sendable {
        let key: String
        let at: Date
        let counters: TokenCounters
        let complete: Bool
        var session: String? = nil
        var entryID: String? = nil
        var origin: String? = nil
        var isPartial = false
        var model: String? = nil
        var cacheWriteLong: Int64? = nil
        var invalidPricing = false
    }
    private struct FileStamp: Equatable {
        let identity: String?
        let size: Int
        let modified: Date

        init(_ values: URLResourceValues) {
            identity = values.fileResourceIdentifier.map { String(describing: $0) }
            size = values.fileSize ?? 0
            modified = values.contentModificationDate ?? .distantPast
        }

        func grew(from old: FileStamp) -> Bool {
            identity != nil && identity == old.identity && size > old.size
        }
    }

    // Retain at most two non-overlapping 1 KiB samples of the consumed prefix.
    // A growing file can also be an in-place rewrite, even with the same inode.
    private struct PrefixSamples {
        private static let width = 1024
        private var head = Data()
        private var tail = Data()

        mutating func consume(_ chunk: Data) {
            let added = min(Self.width - head.count, chunk.count)
            if added > 0 { head.append(chunk.prefix(added)) }
            let rest = chunk.dropFirst(added)
            guard !rest.isEmpty else { return }
            let end = rest.suffix(Self.width)
            let excess = tail.count + end.count - Self.width
            if excess > 0 { tail.removeFirst(excess) }
            tail.append(end)
        }

        func matches(_ handle: FileHandle, offset: UInt64) throws -> Bool {
            if head.isEmpty { return true }
            guard try handle.read(upToCount: head.count) == head else { return false }
            if tail.isEmpty { return true }
            try handle.seek(toOffset: offset - UInt64(tail.count))
            return try handle.read(upToCount: tail.count) == tail
        }
    }

    private struct Cached: Sendable {
        var stamp: FileStamp
        var samples = PrefixSamples()
        var records: [Record] = []
        var partial = false
        var partialAt: Date?
        var offset: UInt64 = 0
        var buffer = Data()
        var discardingLine = false
        var finished: Bool { offset == UInt64(stamp.size) }
        var session: String? = nil
        var parentSession: String? = nil
    }
    private final class Traversal {
        var rootIndex = 0
        var enumerator: FileManager.DirectoryEnumerator?
        var pending: URL?
        var visited: Set<URL> = []
        var denied = false
        var partial = false
    }
    private struct AccountCache {
        let provider: ProviderID
        let root: URL
        let source: LocalTokenSource
        var files: [URL: Cached] = [:]
        var previous: [TokenSummary] = []
        var traversal: Traversal?
    }
    private var accounts: [String: AccountCache] = [:]
    private let scanByteLimit: Int
    private let scanTimeLimit: Duration
    private let scanFileLimit: Int
    public init() {
        scanByteLimit = 128 * 1024 * 1024
        scanTimeLimit = .seconds(5)
        scanFileLimit = 2000
    }
    init(scanByteLimit: Int, scanTimeLimit: Duration = .seconds(5), scanFileLimit: Int = 2000) {
        precondition(scanByteLimit > 0 && scanTimeLimit > .zero && scanFileLimit > 0)
        self.scanByteLimit = scanByteLimit
        self.scanTimeLimit = scanTimeLimit
        self.scanFileLimit = scanFileLimit
    }
    public func scan(accountID: String, provider: ProviderID, root: URL, now: Date, calendar: Calendar = .current, source: LocalTokenSource = .native) -> LocalScanResult {
        guard provider == .codex || provider == .claude else { accounts.removeValue(forKey: accountID); return LocalScanResult(summaries: [], message: String(localized: "로컬 토큰 지원 없음")) }
        let root = root.standardizedFileURL
        var account = accounts.removeValue(forKey: accountID).flatMap { $0.provider == provider && $0.root == root && $0.source == source ? $0 : nil } ?? AccountCache(provider: provider, root: root, source: source)
        var cache = account.files
        account.files = [:]
        defer { account.files = cache; accounts[accountID] = account }
        // Keep the directory cursor as well as per-file byte offsets. Restarting
        // enumeration here would starve every file beyond the per-scan limit.
        let traversal = account.traversal ?? Traversal()
        account.traversal = traversal
        let started = ContinuousClock.now
        var budget = scanByteLimit
        var count = 0
        if !FileManager.default.isReadableFile(atPath: root.path) { traversal.denied = true }
        let roots = source == .native && provider == .codex ? [root.appendingPathComponent("sessions"), root.appendingPathComponent("archived_sessions")] : [root]
        while traversal.rootIndex < roots.count {
            if traversal.enumerator == nil {
                let directory = roots[traversal.rootIndex]
                if !FileManager.default.fileExists(atPath: directory.path) {
                    if provider == .claude || source == .omp { traversal.denied = true }
                    traversal.rootIndex += 1
                    continue
                }
                traversal.enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileResourceIdentifierKey, .fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles], errorHandler: { [weak traversal] _, _ in traversal?.denied = true; return false })
                if traversal.enumerator == nil { traversal.denied = true; traversal.rootIndex += 1; continue }
            }
            let pending = traversal.pending
            traversal.pending = nil
            guard let url = pending ?? (traversal.enumerator?.nextObject() as? URL) else {
                traversal.enumerator = nil
                traversal.rootIndex += 1
                continue
            }
            // Probe for exhaustion before pausing. Otherwise a time-limited
            // final file costs an entire extra scan just to discover EOF.
            if ContinuousClock.now - started >= scanTimeLimit {
                traversal.pending = URL(fileURLWithPath: url.path)
                break
            }
            guard url.pathExtension == "jsonl" else { continue }
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileResourceIdentifierKey, .fileSizeKey, .contentModificationDateKey]); guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                let stamp = FileStamp(values)
                if let file = cache[url], file.stamp == stamp, file.finished {
                    traversal.visited.insert(url)
                    continue
                }
                // Check the limit only after finding actual work. Save the lookahead
                // without prefetched metadata so the next scan sees any changes.
                guard count < scanFileLimit, budget > 0 else {
                    traversal.pending = URL(fileURLWithPath: url.path)
                    break
                }
                count += 1
                var file = cache.removeValue(forKey: url) ?? Cached(stamp: stamp)
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                if file.stamp != stamp {
                    if stamp.grew(from: file.stamp), try file.samples.matches(handle, offset: file.offset) {
                        file.stamp = stamp
                    } else {
                        file = Cached(stamp: stamp)
                    }
                }
                try handle.seek(toOffset: file.offset)
                while !file.finished && budget > 0 && ContinuousClock.now - started < scanTimeLimit {
                    let chunk = try handle.read(upToCount: min(65_536, budget, stamp.size - Int(file.offset))) ?? Data()
                    guard !chunk.isEmpty else { throw UsageError.malformed }
                    budget -= chunk.count
                    file.offset += UInt64(chunk.count)
                    file.samples.consume(chunk)
                    consume(chunk, into: &file, provider: provider, source: source)
                }
                // Growth after the snapshot belongs to the next scan. Keep the
                // original stamp so that scan verifies and reads the append.
                let current = FileStamp(try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileResourceIdentifierKey, .fileSizeKey, .contentModificationDateKey]))
                guard current == stamp || current.grew(from: stamp) else {
                    traversal.partial = true
                    continue
                }
                cache[url] = file
                traversal.visited.insert(url)
            } catch let error as CocoaError where pending != nil && error.code == .fileReadNoSuchFile {
                // The deferred file was deleted between scans.
                continue
            } catch { traversal.denied = true }
        }
        let enumerationFinished = traversal.rootIndex == roots.count
        if enumerationFinished {
            if cache.count != traversal.visited.count {
                cache = cache.filter { traversal.visited.contains($0.key) }
            }
            account.traversal = nil
        }
        // Until deletion is established by a full traversal, include cached files
        // not yet revisited. An unfinished line is provisional, not a parse error.
        var partial = !enumerationFinished
        var records: [Record] = []
        for file in cache.values {
            // Cache future rows, but do not let them affect this observation.
            records.append(contentsOf: file.records.lazy.filter { $0.at <= now })
            partial = partial || file.partial || !file.finished || !file.buffer.isEmpty || file.partialAt.map { $0 <= now } == true
        }
        let denied = traversal.denied
        partial = partial || denied || traversal.partial
        partial = partial || records.contains(where: \.isPartial)
        if source == .omp {
            // Lineage can name a session ID or an opaque path. Only already-scanned
            // headers/files can resolve it; never follow a parent outside consent.
            let knownSessions = Set(cache.values.compactMap(\.session))
            let knownPaths = Set(cache.filter { $0.value.session != nil }.keys.map(\.path))
            for file in cache.values {
                if let parent = file.parentSession, !knownSessions.contains(parent), !knownPaths.contains(parent) { partial = true }
            }
            let overviewFacts = LocalOverviewFacts(provider: provider, source: source, observedAt: now, records: records, isPartial: partial)
            let summaries = ompSummaries(records, provider: provider, now: now, calendar: calendar, partial: &partial)
            let result: [TokenSummary]
            if partial, !account.previous.isEmpty { result = account.previous.map { var value = $0; value.isPartial = true; return value } }
            else { result = summaries; if !partial { account.previous = summaries } }
            return LocalScanResult(summaries: result, message: denied ? String(localized: "OMP 기록 읽기 실패 · 권한과 폴더를 확인하세요.") : partial ? String(localized: "OMP 일부 기록만 확인됨 · 이전 완전한 결과가 있으면 유지합니다.") : result.isEmpty ? String(localized: "OMP 기록 없음 · 사용량 0을 의미하지 않습니다.") : nil, overviewFacts: overviewFacts)
        }
        var selected: [String: Record] = [:]; var conflicts: Set<String> = []; var incomplete: Set<String> = []
        for record in records {
            let key = provider == .codex ? record.key + "@" + String(record.at.timeIntervalSince1970) : record.key
            guard record.complete else { incomplete.insert(key); continue }
            if let old = selected[key] {
                if record.at > old.at { selected[key] = record; conflicts.remove(key) }
                else if record.at == old.at && record.counters != old.counters { conflicts.insert(key) }
            } else { selected[key] = record }
        }
        // Native Claude streaming rows are provisional, not permanently malformed.
        // A complete revision resolves the same request even across different files.
        partial = partial || !conflicts.isEmpty || incomplete.contains { selected[$0] == nil }
        let valid = selected.filter { !conflicts.contains($0.key) }.map(\.value)
        var summaries: [TokenSummary] = []
        if provider == .codex {
            if let latest = valid.max(by: { $0.at < $1.at }) { summaries = [TokenSummary(scope: "localSession", counters: latest.counters, observedAt: latest.at, isPartial: partial, note: String(localized: "최근 로컬 세션 · 누적 카운터(상속 문맥 포함 가능). 이 Mac 기록이며 계정 총량이 아닙니다."))] }
        } else {
            let today = calendar.startOfDay(for: now); let end = calendar.date(byAdding: .day, value: 1, to: today)!
            for (start, title) in [(today, String(localized: "오늘")), (calendar.date(byAdding: .day, value: -6, to: today)!, String(localized: "최근 7일"))] {
                let rows = valid.filter { $0.at >= start && $0.at < end }; guard !rows.isEmpty else { continue }
                func sum(_ key: KeyPath<TokenCounters, Int64?>) -> Int64? { var total: Int64 = 0; for row in rows { guard let value = row.counters[keyPath: key] else { return nil }; let (next, overflow) = total.addingReportingOverflow(value); guard !overflow else { partial = true; return nil }; total = next }; return total }
                let counters = TokenCounters(input: sum(\.input), output: sum(\.output), cacheRead: sum(\.cacheRead), cacheWrite: sum(\.cacheWrite), total: sum(\.total))
                summaries.append(TokenSummary(scope: "localHistory", counters: counters, observedAt: rows.map(\.at).max()!, periodStart: start, periodEnd: end, isPartial: partial, note: String(localized: "\(title) · 이 Mac에 남아 있는 기록 · 일부 기록/출력 토큰이 누락될 수 있음")))
            }
        }
        if partial, !account.previous.isEmpty { summaries = account.previous.map { var value = $0; value.isPartial = true; return value } }
        else if !partial { account.previous = summaries }
        return LocalScanResult(summaries: summaries, message: denied ? String(localized: "기록 읽기 실패 · 권한과 폴더를 확인하세요.") : partial ? String(localized: "일부 기록만 확인됨 · 이전 완전한 결과가 있으면 유지합니다.") : summaries.isEmpty ? String(localized: "기록 없음 · 사용량 0을 의미하지 않습니다.") : nil, overviewFacts: LocalOverviewFacts(provider: provider, source: source, observedAt: now, records: provider == .codex ? [] : records, isPartial: partial))
    }
    public func forget(_ accountID: String) { accounts.removeValue(forKey: accountID) }

    private func consume(_ chunk: Data, into file: inout Cached, provider: ProviderID, source: LocalTokenSource) {
        // Parse whole lines directly from the chunk; buffer only split records.
        var remaining = chunk[...]
        while !remaining.isEmpty {
            let newline = remaining.firstIndex(of: 10)
            let fragment = remaining[..<(newline ?? remaining.endIndex)]
            if file.discardingLine || file.buffer.count + fragment.count > 8 * 1024 * 1024 {
                file.partial = true
                file.discardingLine = newline == nil
                file.buffer = Data()
            } else if newline == nil {
                file.buffer.append(fragment)
            } else if !file.buffer.isEmpty {
                file.buffer.append(fragment)
                decodeLine(file.buffer, into: &file, provider: provider, source: source)
                file.buffer = Data()
            } else if !fragment.isEmpty {
                decodeLine(fragment, into: &file, provider: provider, source: source)
            }
            guard let newline else { break }
            remaining = remaining[(newline + 1)...]
        }
    }

    private func decodeLine(_ line: Data, into file: inout Cached, provider: ProviderID, source: LocalTokenSource) {
        do {
            let json = try JSON(data: line)
            if source == .omp, json["type"].string == "session" {
                file.session = nil
                guard let id = json["id"].string, !id.isEmpty, let version = try json["version"].integer(), version == 2 || version == 3 else { throw UsageError.malformed }
                file.session = id
                file.parentSession = json["parentSession"].string
                if !json["parentSession"].isNull && (file.parentSession?.isEmpty != false) { file.partial = true }
            } else if source == .native, provider == .codex, json["type"].string == "session_meta" { file.session = json["payload"]["id"].string }
            do {
                if let record = try source == .omp ? decodeOMP(json, provider: provider, session: file.session) : decode(json, provider: provider, session: file.session) {
                    file.records.append(record)
                }
            } catch {
                let at: Date?
                if source == .omp, json["timestamp"].isNull {
                    at = (try? json["message"]["timestamp"].integer()).map { Date(timeIntervalSince1970: Double($0) / 1000) }
                } else if source == .native || json["timestamp"].string?.contains("T") == true {
                    at = json["timestamp"].date
                } else { at = nil }
                if let at { file.partialAt = min(file.partialAt ?? at, at) }
                else { file.partial = true }
            }
        } catch { file.partial = true }
    }

    private func decode(_ json: JSON, provider: ProviderID, session: String?) throws -> Record? {
        let usage: JSON; let key: String
        if provider == .codex {
            guard json["type"].string == "event_msg", json["payload"]["type"].string == "token_count" else { return nil }
            usage = json["payload"]["info"]["total_token_usage"]; guard !usage.isNull else { return nil }; guard let session else { throw UsageError.malformed }; key = session
        } else {
            guard json["type"].string == "assistant" else { return nil }; usage = json["message"]["usage"]; guard !usage.isNull else { return nil }
            guard let message = json["message"]["id"].string, let request = json["requestId"].string ?? json["sessionId"].string else { throw UsageError.malformed }; key = request + ":" + message
        }
        guard let at = json["timestamp"].date else { throw UsageError.malformed }
        let input = try usage["input_tokens"].integer(); let output = try usage["output_tokens"].integer(); let read = try usage[provider == .codex ? "cached_input_tokens" : "cache_read_input_tokens"].integer(); let write = try usage[provider == .codex ? "cache_write_input_tokens" : "cache_creation_input_tokens"].integer()
        var total = try provider == .codex ? usage["total_tokens"].integer() : nil
        if provider == .claude, let input, let output, let read, let write { var sum: Int64 = 0; for value in [input, output, read, write] { let (next, overflow) = sum.addingReportingOverflow(value); guard !overflow else { throw UsageError.malformed }; sum = next }; total = sum }
        let complete = !(provider == .claude && json["message"]["stop_reason"].isNull && (input ?? 0) > 0 && output == 0 && (read ?? 0) == 0 && (write ?? 0) == 0)
        var cacheWriteLong: Int64?
        var invalidPricing = false
        if provider == .claude, !usage["cache_creation"].isNull {
            do {
                cacheWriteLong = try usage["cache_creation"]["ephemeral_1h_input_tokens"].integer()
                let short = try usage["cache_creation"]["ephemeral_5m_input_tokens"].integer()
                if let long = cacheWriteLong, let write, long > write { invalidPricing = true }
                if let short, let write {
                    let (sum, overflow) = short.addingReportingOverflow(cacheWriteLong ?? 0)
                    if overflow || sum != write { invalidPricing = true }
                }
            } catch { invalidPricing = true }
        }
        return Record(key: key, at: at, counters: TokenCounters(input: input, output: output, cacheRead: read, cacheWrite: write, reasoning: provider == .codex ? try usage["reasoning_output_tokens"].integer() : nil, total: total), complete: complete, entryID: provider == .claude ? json["message"]["id"].string : nil, model: json["message"]["model"].string, cacheWriteLong: cacheWriteLong, invalidPricing: invalidPricing)
    }
}
