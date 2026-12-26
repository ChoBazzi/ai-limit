import XCTest
import Darwin
@testable import AILimitCore
import AILimitShared

@MainActor
final class SafeProcessRunnerTests: XCTestCase {
    private func fixture(_ body: String) throws -> (root: URL, executable: URL, runner: SafeProcessRunner) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("cli.sh")
        try Data(("#!/bin/sh\n" + body).utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        addTeardownBlock {
            let pidFile = root.appendingPathComponent("child.pid")
            if let text = try? String(contentsOf: pidFile, encoding: .utf8) {
                let ids = text.split(separator: " ").compactMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                if ids.count == 2, getpgid(ids[0]) == ids[1] { kill(ids[0], SIGKILL) }
            }
            try? FileManager.default.removeItem(at: root)
        }
        return (root, executable, SafeProcessRunner(runtimeDirectory: root.appendingPathComponent("runtime")))
    }
    private let descendant = "(trap '' TERM; exec /bin/sleep 15) &\nprintf '%s %s' \"$!\" \"$$\" > ../child.pid\n"
    private func childPID(_ root: URL) async throws -> pid_t {
        let deadline = ContinuousClock.now + .seconds(5)
        let file = root.appendingPathComponent("child.pid")
        while ContinuousClock.now < deadline {
            if let text = try? String(contentsOf: file, encoding: .utf8), let token = text.split(separator: " ").first, let pid = Int32(token) { return pid }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CocoaError(.fileReadNoSuchFile)
    }
    private func assertExited(_ pid: pid_t, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while kill(pid, 0) == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(kill(pid, 0), -1, "Owned descendant is still present", file: file, line: line)
    }

    func testTimeoutKillsDescendantAfterLeaderExitsAndBoundsDrain() async throws {
        let fixture = try fixture(descendant + "exit 0\n")
        let started = ContinuousClock.now
        do {
            _ = try await fixture.runner.run(ProcessRequest(executable: fixture.executable, arguments: [], timeout: 2))
            XCTFail("Expected deadline failure")
        } catch UsageError.timeout {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertLessThan(started.duration(to: .now), .seconds(6))
        let pid = try await childPID(fixture.root)
        try await assertExited(pid)
    }

    func testCancellationKillsOwnedGroupWithoutTouchingUnrelatedChild() async throws {
        let fixture = try fixture(descendant + "exit 0\n")
        let unrelated = Process()
        unrelated.executableURL = URL(fileURLWithPath: "/bin/sleep")
        unrelated.arguments = ["15"]
        try unrelated.run()
        defer { if unrelated.isRunning { unrelated.terminate() }; unrelated.waitUntilExit() }
        let task = Task { try await fixture.runner.run(ProcessRequest(executable: fixture.executable, arguments: [], timeout: 10)) }
        let pid: pid_t
        do { pid = try await childPID(fixture.root) }
        catch { task.cancel(); _ = await task.result; throw error }
        let cancelledAt = ContinuousClock.now
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch UsageError.cancelled {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertLessThan(cancelledAt.duration(to: .now), .seconds(4))
        try await assertExited(pid)
        XCTAssertTrue(unrelated.isRunning)
    }

    func testNormalExitPreservesStdoutAndNonzeroStatusWhileDrainingStderr() async throws {
        let fixture = try fixture("printf 'complete output\\n'\nprintf 'diagnostic\\n' >&2\nexit 7\n")
        let result = try await fixture.runner.run(ProcessRequest(executable: fixture.executable, arguments: [], timeout: 5))
        XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "complete output\n")
        XCTAssertEqual(result.status, 7)
    }

    func testCodexRPCCompletesAndCleansUpPipeHoldingDescendant() async throws {
        let fixture = try fixture(descendant + #"""
        IFS= read -r initialize
        printf '%s\n' '{"id":0,"result":{}}'
        IFS= read -r initialized
        IFS= read -r account
        printf '%s\n' '{"id":1,"result":{"account":{"type":"chatgpt","planType":"plus"}}}'
        IFS= read -r limits
        printf '%s\n' '{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":25,"windowDurationMins":300}}}}'
        wait
        """#)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let connection = Connection(provider: .codex, enabled: true, executable: fixture.executable, consentedAt: now)
        let started = ContinuousClock.now
        let result = try await CodexProvider().fetch(context: FetchContext(connection: connection, secrets: SuppliedSecret("unused"), process: fixture.runner, now: { now }))
        XCTAssertEqual(result.windows.first?.remainingPercent, 75)
        XCTAssertEqual(result.plan, "plus")
        XCTAssertLessThan(started.duration(to: .now), .seconds(5))
        let pid = try await childPID(fixture.root)
        try await assertExited(pid)
    }

    func testBothOutputCapsRejectOversizedStreams() async throws {
        for redirect in ["", "1>&2"] {
            let fixture = try fixture("/bin/dd if=/dev/zero bs=65536 count=17 \(redirect) 2>/dev/null\n")
            do {
                _ = try await fixture.runner.run(ProcessRequest(executable: fixture.executable, arguments: [], timeout: 5))
                XCTFail("Expected output limit failure")
            } catch UsageError.malformed {} catch { XCTFail("Unexpected error: \(error)") }
        }
    }

    func testMalformedRPCReplyFailsWithoutWaitingForCLIExit() async throws {
        let fixture = try fixture("IFS= read -r initialize\nprintf '%s\\n' '{\"id\":1,\"result\":{}}'\nexec /bin/sleep 15\n")
        let started = ContinuousClock.now
        do {
            _ = try await fixture.runner.run(ProcessRequest(executable: fixture.executable, arguments: [], timeout: 5, codexRPC: true))
            XCTFail("Expected malformed RPC failure")
        } catch UsageError.malformed {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertLessThan(started.duration(to: .now), .seconds(3))
    }
}
