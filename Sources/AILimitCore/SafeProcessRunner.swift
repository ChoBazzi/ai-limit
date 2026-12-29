import Foundation
import Darwin

private final class ProcessCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.withLock { cancelled = true } }
    var isCancelled: Bool { lock.withLock { cancelled } }
}

public struct SafeProcessRunner: ProcessRunning {
    private let runtimeDirectory: URL?
    public init() { runtimeDirectory = nil }
    init(runtimeDirectory: URL) { self.runtimeDirectory = runtimeDirectory }

    public func run(_ request: ProcessRequest) async throws -> ProcessOutput {
        let cancellation = ProcessCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do { continuation.resume(returning: try execute(request, cancellation: cancellation)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { cancellation.cancel() }
    }

    private func execute(_ request: ProcessRequest, cancellation: ProcessCancellation) throws -> ProcessOutput {
        guard !cancellation.isCancelled else { throw UsageError.cancelled }
        guard FileManager.default.isExecutableFile(atPath: request.executable.path) else { throw UsageError.configuration(String(localized: "선택한 실행 파일을 찾을 수 없습니다. 다시 선택하세요.")) }
        let runtime = runtimeDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AI Limit/runtime", isDirectory: true)
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
        let input = Pipe(); let output = Pipe(); let errors = Pipe()
        let handles = [input.fileHandleForReading, input.fileHandleForWriting, output.fileHandleForReading, output.fileHandleForWriting, errors.fileHandleForReading, errors.fileHandleForWriting]
        defer { for handle in handles { try? handle.close() } }
        let inputFD = input.fileHandleForWriting.fileDescriptor
        let outputFD = output.fileHandleForReading.fileDescriptor
        let errorFD = errors.fileHandleForReading.fileDescriptor
        for fd in [inputFD, outputFD, errorFD] {
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw UsageError.transport }
        }
        guard fcntl(inputFD, F_SETNOSIGPIPE, 1) == 0 else { throw UsageError.transport }

        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw UsageError.transport }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { throw UsageError.transport }
        defer { posix_spawnattr_destroy(&attributes) }
        func check(_ result: Int32) throws { if result != 0 { throw UsageError.configuration(String(localized: "선택한 CLI를 실행할 수 없습니다.")) } }
        try check(posix_spawn_file_actions_adddup2(&actions, input.fileHandleForReading.fileDescriptor, STDIN_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, output.fileHandleForWriting.fileDescriptor, STDOUT_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, errors.fileHandleForWriting.fileDescriptor, STDERR_FILENO))
        for handle in handles where handle.fileDescriptor > STDERR_FILENO {
            try check(posix_spawn_file_actions_addclose(&actions, handle.fileDescriptor))
        }
        try runtime.path.withCString { try check(posix_spawn_file_actions_addchdir_np(&actions, $0)) }
        // Establish the invocation's group atomically, before the executable can fork.
        try check(posix_spawnattr_setpgroup(&attributes, 0))
        var emptySignals = sigset_t(); sigemptyset(&emptySignals)
        var defaultSignals = sigset_t(); sigemptyset(&defaultSignals)
        for signal in [SIGTERM, SIGINT, SIGPIPE] { sigaddset(&defaultSignals, signal) }
        try check(posix_spawnattr_setsigmask(&attributes, &emptySignals))
        try check(posix_spawnattr_setsigdefault(&attributes, &defaultSignals))
        try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF)))
        let inherited = ProcessInfo.processInfo.environment
        var environment = ["HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(), "LANG": inherited["LANG"] ?? "en_US.UTF-8", "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
        if let home = request.codexHome { environment["CODEX_HOME"] = home.path }
        var pid: pid_t = 0
        try Self.withCStringArray([request.executable.path] + request.arguments) { argv in
            try Self.withCStringArray(environment.map { "\($0.key)=\($0.value)" }) { envp in
                try request.executable.path.withCString { path in
                    try check(posix_spawn(&pid, path, &actions, &attributes, argv, envp))
                }
            }
        }
        // Keep the leader unreaped until group cleanup, even when it exits first.
        // Its reserved PID prevents a later group signal from targeting a reused ID.
        defer {
            kill(-pid, SIGKILL)
            kill(pid, SIGKILL)
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        }
        try input.fileHandleForReading.close()
        try output.fileHandleForWriting.close()
        try errors.fileHandleForWriting.close()

        let deadline = ContinuousClock.now + .seconds(request.timeout)
        var stopAt: ContinuousClock.Instant?
        var failure: UsageError?
        var inputOpen = true; var outputOpen = true; var errorOpen = true
        var exitStatus: Int32?
        var stdout = Data(); var stderrCount = 0
        var pendingRPC = Data(); var expectedReply = 0; var finishedRPC = false
        var inputBytes = request.codexRPC ? Data("{\"id\":0,\"method\":\"initialize\",\"params\":{\"clientInfo\":{\"name\":\"ai_limit\",\"title\":\"AI Limit\",\"version\":\"0.1.0\"}}}\n".utf8) : Data()
        var inputOffset = 0
        func closeInput() {
            if inputOpen { try? input.fileHandleForWriting.close(); inputOpen = false }
        }
        func stop(_ error: UsageError? = nil) {
            if let error, failure == nil { failure = error }
            guard stopAt == nil else { return }
            stopAt = .now
            closeInput()
            kill(-pid, SIGTERM)
            // The selected executable may itself have changed its process group.
            kill(pid, SIGTERM)
        }
        if !request.codexRPC { closeInput() }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var descriptors = [pollfd](repeating: pollfd(), count: 3)
        while true {
            if cancellation.isCancelled { stop(.cancelled) }
            if stopAt == nil, ContinuousClock.now >= deadline { stop(.timeout) }
            if let stopAt, ContinuousClock.now - stopAt >= .seconds(1) { break }
            if exitStatus == nil {
                var info = siginfo_t()
                if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 {
                    if info.si_pid == pid { exitStatus = info.si_status }
                } else if errno != EINTR { stop(.transport) }
            }
            if exitStatus != nil, !outputOpen, !errorOpen { break }
            descriptors[0] = pollfd(fd: outputOpen ? outputFD : -1, events: Int16(POLLIN), revents: 0)
            descriptors[1] = pollfd(fd: errorOpen ? errorFD : -1, events: Int16(POLLIN), revents: 0)
            descriptors[2] = pollfd(fd: inputOpen && inputOffset < inputBytes.count ? inputFD : -1, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&descriptors, nfds_t(descriptors.count), 20)
            if ready < 0 { if errno != EINTR { stop(.transport) }; continue }
            if descriptors[2].revents != 0 {
                let written = inputBytes.withUnsafeBytes { bytes in
                    Darwin.write(inputFD, bytes.baseAddress!.advanced(by: inputOffset), bytes.count - inputOffset)
                }
                if written > 0 { inputOffset += written }
                else if written < 0, errno != EINTR, errno != EAGAIN { stop(.transport) }
            }
            for index in 0..<2 where descriptors[index].revents != 0 {
                let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptors[index].fd, $0.baseAddress!, $0.count) }
                if count == 0 {
                    if index == 0 { try? output.fileHandleForReading.close(); outputOpen = false }
                    else { try? errors.fileHandleForReading.close(); errorOpen = false }
                    continue
                }
                if count < 0 { if errno != EINTR && errno != EAGAIN { stop(.transport) }; continue }
                if index == 1 {
                    stderrCount += count
                    if stderrCount > 1_048_576 { stop(.malformed) }
                    continue
                }
                guard count <= 1_048_576 - stdout.count else { stop(.malformed); continue }
                stdout.append(buffer, count: count)
                if request.codexRPC {
                    pendingRPC.append(buffer, count: count)
                    while let newline = pendingRPC.firstIndex(of: 10) {
                        let line = pendingRPC.prefix(upTo: newline)
                        let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
                        pendingRPC.removeSubrange(...newline)
                        guard let object, let id = object["id"] as? Int else { continue }
                        guard id == expectedReply, object["error"] == nil, object["result"] != nil else { stop(.malformed); continue }
                        expectedReply += 1
                        let next: String
                        switch id {
                        case 0: next = "{\"method\":\"initialized\",\"params\":{}}\n{\"id\":1,\"method\":\"account/read\",\"params\":{}}\n"
                        case 1: next = "{\"id\":2,\"method\":\"account/rateLimits/read\",\"params\":{}}\n"
                        case 2: finishedRPC = true; stop(); next = ""
                        default: stop(.malformed); next = ""
                        }
                        if !next.isEmpty { inputBytes.append(contentsOf: next.utf8) }
                    }
                }
            }
        }
        // These handles are closed by this same worker, not by a racing cancellation
        // thread. A descendant outside our group cannot hold the drains indefinitely.
        if let failure { throw failure }
        if request.codexRPC {
            guard finishedRPC else { throw UsageError.malformed }
            return ProcessOutput(stdout: stdout, status: 0)
        }
        guard let exitStatus else { throw UsageError.transport }
        return ProcessOutput(stdout: stdout, status: exitStatus)
    }

    private static func withCStringArray<T>(_ strings: [String], _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) throws -> T) throws -> T {
        var pointers: [UnsafeMutablePointer<CChar>?] = []
        pointers.reserveCapacity(strings.count + 1)
        defer { for pointer in pointers { free(pointer) } }
        for string in strings {
            guard let pointer = strdup(string) else { throw UsageError.transport }
            pointers.append(pointer)
        }
        pointers.append(nil)
        return try pointers.withUnsafeMutableBufferPointer { try body($0.baseAddress!) }
    }
}
