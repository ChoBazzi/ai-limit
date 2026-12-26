import XCTest
@testable import AILimitCore
import AILimitShared

@MainActor
final class LocalUsageRecoveryTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-10-12T20:00:00Z")!
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func line(_ request: String, output: Int, complete: Bool = true) -> String {
        "{\"type\":\"assistant\",\"requestId\":\"\(request)\",\"timestamp\":\"2026-10-12T12:00:00Z\",\"message\":{\"id\":\"m\",\"model\":\"claude-sonnet-4-5\",\"stop_reason\":\(complete ? "\"end_turn\"" : "null"),\"usage\":{\"input_tokens\":10,\"output_tokens\":\(output),\"cache_read_input_tokens\":0,\"cache_creation_input_tokens\":0}}}\n"
    }
    private func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }
    private func scan(_ reader: LocalUsageReader, _ root: URL) async -> LocalScanResult {
        await reader.scan(accountID: "local", provider: .claude, root: root, now: now, calendar: calendar)
    }
    private func finish(_ reader: LocalUsageReader, _ root: URL, attempts: Int = 100) async -> LocalScanResult {
        var result = await scan(reader, root)
        for _ in 1..<attempts where result.message != nil { result = await scan(reader, root) }
        return result
    }

    func testClaudeFutureUsageBecomesEligibleWithoutFileChanges() async throws {
        let root = try directory()
        let past = ISO8601DateFormatter().date(from: "2026-10-12T11:00:00Z")!
        let future = past.addingTimeInterval(2 * 3600)
        let baseline = line("past", output: 1).replacingOccurrences(of: "T12:", with: "T11:")
        let later = line("future", output: 990).replacingOccurrences(of: "T12:", with: "T13:")
        try Data((baseline + later).utf8).write(to: root.appendingPathComponent("usage.jsonl"))
        let reader = LocalUsageReader()
        for (cutoff, total, observed) in [(past.addingTimeInterval(3600), 11, past), (future, 1011, future), (future.addingTimeInterval(1), 1011, future)] {
            let result = await reader.scan(accountID: "local", provider: .claude, root: root, now: cutoff, calendar: calendar)
            XCTAssertEqual(result.summaries.map(\.counters.total), [Int64(total), Int64(total)])
            XCTAssertEqual(result.summaries.map(\.observedAt), [observed, observed])
            XCTAssertTrue(result.summaries.allSatisfy { !$0.isPartial })
            XCTAssertNil(result.message)
            let overview = try XCTUnwrap(LocalUsageOverview.aggregate([try XCTUnwrap(result.overviewFacts)], now: cutoff, calendar: calendar))
            XCTAssertEqual(overview.periods.first?.tokens, Int64(total))
            XCTAssertFalse(overview.isPartial)
        }
    }

    func testClaudeFutureRevisionsAndMalformedRowsDoNotPoisonObservedUsage() async throws {
        let future = ISO8601DateFormatter().date(from: "2026-10-12T13:00:00Z")!
        let baseline = line("same", output: 1).replacingOccurrences(of: "T12:", with: "T11:")
        let revisions = [
            (line("same", output: 990), false),
            (line("same", output: 990) + line("same", output: 991), true),
            (line("incomplete", output: 0, complete: false), true),
            (line("same", output: -1), true),
            (line("same", output: 990).replacingOccurrences(of: "\"requestId\":\"same\",", with: ""), true)
        ]
        for (revision, isPartial) in revisions {
            let root = try directory()
            try Data((baseline + revision.replacingOccurrences(of: "T12:", with: "T13:")).utf8).write(to: root.appendingPathComponent("usage.jsonl"))
            let reader = LocalUsageReader()
            let observed = await reader.scan(accountID: "local", provider: .claude, root: root, now: future.addingTimeInterval(-3600), calendar: calendar)
            XCTAssertEqual(observed.summaries.map(\.counters.total), [11, 11])
            XCTAssertTrue(observed.summaries.allSatisfy { !$0.isPartial })
            XCTAssertNil(observed.message)
            let overview = try XCTUnwrap(LocalUsageOverview.aggregate([try XCTUnwrap(observed.overviewFacts)], now: future.addingTimeInterval(-3600), calendar: calendar))
            XCTAssertEqual(overview.periods.first?.tokens, 11)
            XCTAssertFalse(overview.isPartial)
            // Once eligible, a genuine partial scan still retains the complete result.
            let eligible = await reader.scan(accountID: "local", provider: .claude, root: root, now: future, calendar: calendar)
            XCTAssertEqual(eligible.summaries.map(\.counters.total), isPartial ? [11, 11] : [1000, 1000])
            XCTAssertEqual(eligible.summaries.map(\.observedAt), isPartial ? observed.summaries.map(\.observedAt) : [future, future])
            XCTAssertTrue(eligible.summaries.allSatisfy { $0.isPartial == isPartial })
            XCTAssertEqual(eligible.message != nil, isPartial)
        }
    }

    func testCodexLatestSessionUsesObservationCutoffWithCachedRows() async throws {
        let root = try directory()
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        for (id, hour, total) in [("past", 11, 11), ("future", 13, 1000)] {
            let text = "{\"type\":\"session_meta\",\"payload\":{\"id\":\"\(id)\"}}\n"
                + "{\"type\":\"event_msg\",\"timestamp\":\"2026-10-12T\(hour):00:00Z\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"total_tokens\":\(total)}}}}\n"
            try Data(text.utf8).write(to: sessions.appendingPathComponent("\(id).jsonl"))
        }
        let reader = LocalUsageReader()
        for (hour, total, observedHour) in [(12, 11, 11), (13, 1000, 13), (14, 1000, 13)] {
            let cutoff = ISO8601DateFormatter().date(from: "2026-10-12T\(hour):00:00Z")!
            let result = await reader.scan(accountID: "local", provider: .codex, root: root, now: cutoff, calendar: calendar)
            XCTAssertEqual(result.summaries.map(\.scope), ["localSession"])
            XCTAssertEqual(result.summaries.first?.counters.total, Int64(total))
            XCTAssertEqual(result.summaries.first?.observedAt, ISO8601DateFormatter().date(from: "2026-10-12T\(observedHour):00:00Z"))
            XCTAssertFalse(result.summaries.first?.isPartial ?? true)
            XCTAssertNil(result.message)
        }
    }

    func testCompletedStreamResolvesPartialAndReplacesPreviousSummary() async throws {
        let root = try directory()
        let file = root.appendingPathComponent("usage.jsonl")
        let baseline = line("old", output: 1)
        try Data(baseline.utf8).write(to: file)
        let reader = LocalUsageReader()
        let initial = await scan(reader, root)
        XCTAssertEqual(initial.summaries.first?.counters.total, 11)
        let provisional = line("new", output: 0, complete: false)
        try Data((baseline + provisional).utf8).write(to: file)
        let unresolved = await scan(reader, root)
        XCTAssertEqual(unresolved.summaries.first?.counters.total, 11)
        XCTAssertTrue(unresolved.summaries.first?.isPartial == true)
        // The complete revision can be in another file; deduplication is request-wide.
        try Data(line("new", output: 5).utf8).write(to: root.appendingPathComponent("complete.jsonl"))
        for _ in 0..<2 {
            let complete = await scan(reader, root)
            XCTAssertEqual(complete.summaries.first?.counters.total, 26)
            XCTAssertFalse(complete.summaries.first?.isPartial ?? true)
            XCTAssertNil(complete.message)
            let overview = try XCTUnwrap(LocalUsageOverview.aggregate([try XCTUnwrap(complete.overviewFacts)], now: now, calendar: calendar))
            XCTAssertEqual(overview.periods.first?.tokens, 26)
            XCTAssertEqual(overview.periods.first?.estimatedUSD, Decimal(string: "0.00015"))
            XCTAssertFalse(overview.isPartial)
        }
        try Data((baseline + provisional + "not-json\n").utf8).write(to: file)
        for _ in 0..<2 {
            let malformed = await scan(reader, root)
            XCTAssertEqual(malformed.summaries.first?.counters.total, 26)
            XCTAssertTrue(malformed.summaries.first?.isPartial == true)
            XCTAssertNotNil(malformed.message)
        }
    }

    func testByteBudgetResumesAcrossRecordsAndFilesUntilComplete() async throws {
        let root = try directory()
        // Each valid record and each file exceeds the scan budget. A saved cursor
        // must preserve a bounded unfinished line, not restart it on every scan.
        let padding = String(repeating: "{}\n", count: 150)
        let firstFile = root.appendingPathComponent("a.jsonl")
        try Data((padding + line("a", output: 0) + padding).utf8).write(to: firstFile)
        let reader = LocalUsageReader(scanByteLimit: 128)
        let baseline = await finish(reader, root)
        XCTAssertEqual(baseline.summaries.first?.counters.total, 10)
        XCTAssertNil(baseline.message)
        try Data((padding + line("b", output: 0) + padding).utf8).write(to: root.appendingPathComponent("b.jsonl"))
        let interrupted = await scan(reader, root)
        XCTAssertNotNil(interrupted.message)
        XCTAssertEqual(interrupted.summaries.first?.counters.total, 10)
        XCTAssertTrue(interrupted.summaries.first?.isPartial == true)
        let complete = await finish(reader, root)
        XCTAssertEqual(complete.summaries.first?.counters.total, 20)
        XCTAssertFalse(complete.summaries.first?.isPartial ?? true)
        XCTAssertNil(complete.message)
        let cached = await scan(reader, root)
        XCTAssertEqual(cached.summaries.first?.counters.total, 20)
        XCTAssertNil(cached.message)
    }

    func testGrowingFileConvergesAcrossByteBudgetsAndResumesFromEOF() async throws {
        let root = try directory()
        let file = root.appendingPathComponent("usage.jsonl")
        let rows = (100...120).map { line(String($0), output: 1) }
        try Data(rows.prefix(16).joined().utf8).write(to: file)
        // Each pass can read four rows plus a fragment, never the growing file.
        let reader = LocalUsageReader(scanByteLimit: rows[0].utf8.count * 4 + 13)
        for pass in 0...5 {
            if pass > 0 { try append(rows[15 + pass], to: file) }
            let result = await scan(reader, root)
            let expected = min((pass + 1) * 4, 16 + pass)
            XCTAssertEqual(result.overviewFacts?.records.count, expected)
            XCTAssertEqual(result.summaries.map(\.counters.total), Array(repeating: Int64(expected * 11), count: 2))
            XCTAssertEqual(result.summaries.first?.isPartial, pass < 4)
            XCTAssertEqual(result.message != nil, pass < 4)
        }
    }

    func testTrailingLineCompletedByAppendClearsOnlyProvisionalPartial() async throws {
        let root = try directory()
        let file = root.appendingPathComponent("usage.jsonl")
        let second = line("second", output: 5)
        let initial = line("first", output: 1) + second.dropLast(50)
        try Data(initial.utf8).write(to: file)
        let reader = LocalUsageReader(scanByteLimit: initial.utf8.count)
        for _ in 0..<2 {
            let result = await scan(reader, root)
            XCTAssertEqual(result.summaries.first?.counters.total, 11)
            XCTAssertTrue(result.summaries.first?.isPartial == true)
        }
        try append(String(second.suffix(50)), to: file)
        for _ in 0..<2 {
            let result = await scan(reader, root)
            XCTAssertEqual(result.summaries.map(\.counters.total), [26, 26])
            XCTAssertEqual(result.overviewFacts?.records.count, 2)
            XCTAssertFalse(result.summaries.first?.isPartial ?? true)
            XCTAssertNil(result.message)
        }
        try append("not-json\n", to: file)
        let invalid = await scan(reader, root)
        XCTAssertTrue(invalid.summaries.first?.isPartial == true)
        try append(line("third", output: 2), to: file)
        let sticky = await scan(reader, root)
        XCTAssertEqual(sticky.overviewFacts?.records.count, 3)
        XCTAssertTrue(sticky.overviewFacts?.isPartial == true)
        XCTAssertEqual(sticky.summaries.first?.counters.total, 26)
    }

    func testLongerInPlaceRewriteInvalidatesBothHeadAndCursorSamples() async throws {
        let padding = String(repeating: "{}\n", count: 2000)
        for (prefix, suffix) in [(padding, ""), ("", padding)] {
            let root = try directory()
            let file = root.appendingPathComponent("usage.jsonl")
            try Data((prefix + line("old", output: 1) + suffix).utf8).write(to: file)
            let reader = LocalUsageReader()
            let original = await scan(reader, root)
            XCTAssertEqual(original.summaries.first?.counters.total, 11)
            // Overwrite through the same inode and extend it. Only one end of
            // the previously consumed bytes changes in each case.
            let handle = try FileHandle(forWritingTo: file)
            let text = prefix + line("new", output: 9) + suffix + line("extra", output: 2)
            try handle.write(contentsOf: Data(text.utf8))
            try handle.close()
            let result = await scan(reader, root)
            XCTAssertEqual(result.summaries.map(\.counters.total), [31, 31])
            XCTAssertEqual(result.overviewFacts?.records.count, 2)
            XCTAssertNil(result.message)
        }
    }

    func testFileBudgetResumesIntoArchiveAndStartsNewTraversal() async throws {
        let root = try directory()
        let sessions = root.appendingPathComponent("sessions")
        let archive = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        func codexLine(_ session: String, total: Int, hour: Int) -> Data {
            Data(("{\"type\":\"session_meta\",\"payload\":{\"id\":\"\(session)\"}}\n"
                + "{\"type\":\"event_msg\",\"timestamp\":\"2026-10-12T\(hour):00:00Z\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"total_tokens\":\(total)}}}}\n").utf8)
        }
        for index in 0..<2 {
            try codexLine("old-\(index)", total: 1, hour: 12).write(to: sessions.appendingPathComponent("\(index).jsonl"))
        }
        let latest = archive.appendingPathComponent("latest.jsonl")
        try codexLine("latest", total: 9999, hour: 13).write(to: latest)
        let reader = LocalUsageReader(scanByteLimit: 128 * 1024, scanFileLimit: 2)
        let interrupted = await reader.scan(accountID: "local", provider: .codex, root: root, now: now)
        XCTAssertEqual(interrupted.summaries.first?.counters.total, 1)
        XCTAssertTrue(interrupted.summaries.first?.isPartial == true)
        let complete = await reader.scan(accountID: "local", provider: .codex, root: root, now: now)
        XCTAssertEqual(complete.summaries.first?.counters.total, 9999)
        XCTAssertFalse(complete.summaries.first?.isPartial ?? true)
        XCTAssertNil(complete.message)

        // The two unchanged files cost no slots. The new event has no header
        // of its own and must inherit the archived session.
        let event = String(decoding: codexLine("latest", total: 10001, hour: 14), as: UTF8.self).split(separator: "\n")[1]
        try append(event + "\n", to: latest)
        let updated = await reader.scan(accountID: "local", provider: .codex, root: root, now: now)
        XCTAssertEqual(updated.summaries.first?.counters.total, 10001)
        XCTAssertNil(updated.message)
    }

    func testFileBudgetCombinesBatchesAndPrunesDeletedFilesAfterTraversal() async throws {
        let root = try directory()
        for request in ["a", "b", "c"] {
            try Data(line(request, output: 1).utf8).write(to: root.appendingPathComponent("\(request).jsonl"))
        }
        let reader = LocalUsageReader(scanByteLimit: 128 * 1024, scanFileLimit: 2)
        let initial = await finish(reader, root)
        XCTAssertEqual(initial.summaries.map(\.counters.total), [33, 33])
        XCTAssertNil(initial.message)
        let overview = try XCTUnwrap(LocalUsageOverview.aggregate([try XCTUnwrap(initial.overviewFacts)], now: now, calendar: calendar))
        XCTAssertEqual(overview.periods.first?.tokens, 33)
        XCTAssertFalse(overview.isPartial)

        try Data(line("a", output: 9).utf8).write(to: root.appendingPathComponent("a.jsonl"), options: .atomic)
        let updated = await scan(reader, root)
        XCTAssertEqual(updated.summaries.map(\.counters.total), [41, 41])
        XCTAssertNil(updated.message)

        try FileManager.default.removeItem(at: root.appendingPathComponent("b.jsonl"))
        let pruned = await scan(reader, root)
        XCTAssertEqual(pruned.summaries.map(\.counters.total), [30, 30])
        XCTAssertNil(pruned.message)
        XCTAssertEqual(pruned.overviewFacts?.records.count, 2)
    }

    func testCachedFilesStayInOverviewDuringAndAfterLimitedTraversals() async throws {
        let root = try directory()
        let reader = LocalUsageReader(scanByteLimit: 128 * 1024, scanFileLimit: 2)
        func writeFiles(output: Int) throws {
            for request in ["a", "b", "c", "d", "e"] {
                try Data(line(request, output: output).utf8).write(to: root.appendingPathComponent("\(request).jsonl"), options: .atomic)
            }
        }
        try writeFiles(output: 1)
        for expected in [22, 44, 55, 55, 55, 55] {
            let result = await scan(reader, root)
            let overview = try XCTUnwrap(LocalUsageOverview.aggregate([try XCTUnwrap(result.overviewFacts)], now: now, calendar: calendar))
            XCTAssertEqual(overview.periods.map(\.tokens), [Int64(expected), Int64(expected)])
            XCTAssertEqual(overview.isPartial, expected < 55)
            XCTAssertEqual(result.message != nil, expected < 55)
        }
        try writeFiles(output: 2)
        for expected in [57, 59, 60, 60] {
            let result = await scan(reader, root)
            let overview = try XCTUnwrap(LocalUsageOverview.aggregate([try XCTUnwrap(result.overviewFacts)], now: now, calendar: calendar))
            XCTAssertEqual(overview.periods.map(\.tokens), [Int64(expected), Int64(expected)])
            XCTAssertEqual(overview.isPartial, expected < 60)
            XCTAssertEqual(result.summaries.first?.counters.total, expected < 60 ? 55 : 60)
            XCTAssertEqual(result.summaries.first?.isPartial, expected < 60)
        }

        // Exactly two files need reading, with three untouched cache entries.
        for request in ["a", "b"] {
            try append(line(request + "-extra", output: 1), to: root.appendingPathComponent("\(request).jsonl"))
        }
        let exact = await scan(reader, root)
        XCTAssertEqual(exact.summaries.map(\.counters.total), [82, 82])
        XCTAssertNil(exact.message)
    }

    func testFolderChangeDiscardsPendingTraversal() async throws {
        let original = try directory()
        for request in ["a", "b", "c"] {
            try Data(line(request, output: 1).utf8).write(to: original.appendingPathComponent("\(request).jsonl"))
        }
        let replacement = try directory()
        try Data(line("replacement", output: 7).utf8).write(to: replacement.appendingPathComponent("new.jsonl"))
        let reader = LocalUsageReader(scanByteLimit: 128 * 1024, scanFileLimit: 2)
        let interrupted = await scan(reader, original)
        XCTAssertTrue(interrupted.summaries.first?.isPartial == true)
        let changed = await scan(reader, replacement)
        XCTAssertEqual(changed.summaries.map(\.counters.total), [17, 17])
        XCTAssertNil(changed.message)
    }

    func testReplacementWithSameSizeAndDateInvalidatesSavedCursor() async throws {
        let root = try directory()
        let file = root.appendingPathComponent("usage.jsonl")
        let padding = String(repeating: "{}\n", count: 100)
        let old = line("old", output: 1) + padding
        let replacement = line("new", output: 9) + padding
        XCTAssertEqual(old.utf8.count, replacement.utf8.count)
        try Data(old.utf8).write(to: file)
        let modified = try XCTUnwrap(file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let reader = LocalUsageReader(scanByteLimit: 128)
        _ = await scan(reader, root)
        try Data(replacement.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        let complete = await finish(reader, root)
        XCTAssertEqual(complete.summaries.first?.counters.total, 19)
        XCTAssertNil(complete.message)
        try Data(line("shrunk", output: 2).utf8).write(to: file)
        let shrunk = await finish(reader, root)
        XCTAssertEqual(shrunk.summaries.first?.counters.total, 12)
        XCTAssertNil(shrunk.message)
    }

    func testOversizedLineIsSkippedWithoutLosingFollowingUsage() async throws {
        let root = try directory()
        let file = root.appendingPathComponent("usage.jsonl")
        let oversized = String(repeating: "x", count: 8 * 1024 * 1024 + 1)
        try Data((oversized + "\n" + line("valid", output: 5)).utf8).write(to: file)
        let reader = LocalUsageReader(scanByteLimit: 1024 * 1024)
        var result = await scan(reader, root)
        for _ in 0..<10 { result = await scan(reader, root) }
        XCTAssertEqual(result.summaries.first?.counters.total, 15)
        XCTAssertTrue(result.summaries.first?.isPartial == true)
        XCTAssertNotNil(result.message)
    }
}
