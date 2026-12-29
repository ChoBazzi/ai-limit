import Foundation
import os

/// Recent request outcomes for a user-initiated export. Holds hosts, paths, status codes
/// and the field names of responses; never values, headers, queries, tokens or account names.
public final class DiagnosticLog: @unchecked Sendable {
    private struct Endpoint { var count = 0; var status = 0; var last = Date.distantPast; var shapes: [String] = [] }
    private static let capacity = 500
    private static let logger = Logger(subsystem: "dev.bazzi.ai-limit", category: "usage")
    private let lock = NSLock()
    private let now: @Sendable () -> Date
    private var events: [(date: Date, text: String)] = []
    private var endpoints: [String: Endpoint] = [:]
    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    /// Callers pass app-authored text only.
    public func record(_ text: String) {
        lock.withLock {
            events.append((now(), text))
            if events.count > Self.capacity { events.removeFirst(events.count - Self.capacity) }
        }
        Self.logger.notice("\(text, privacy: .public)")
    }
    /// Repeated successes only update a counter, so they cannot push failures out.
    func observe(_ request: HTTPRequest, response: HTTPResponse) {
        let name = Self.endpoint(request)
        let shape = Self.shape(response.body)
        let (statusChanged, newShape) = lock.withLock {
            var entry = endpoints[name] ?? Endpoint()
            let changed = entry.count > 0 && entry.status != response.status
            let unseen = !entry.shapes.contains(shape)
            let reportShape = unseen && !entry.shapes.isEmpty
            entry.count += 1; entry.status = response.status; entry.last = now()
            if unseen { entry.shapes = Array((entry.shapes + [shape]).suffix(4)) }
            endpoints[name] = entry
            return (changed, reportShape)
        }
        if statusChanged || !(200..<300).contains(response.status) { record("\(name) → \(response.status), \(response.body.count) bytes") }
        if newShape { record("\(name) new response shape: \(shape)") }
    }
    func observe(_ request: HTTPRequest, failure: any Error) { record("\(Self.endpoint(request)) → \(Self.category(failure))") }

    public func report(header: [String]) -> String {
        let (events, endpoints) = lock.withLock { (self.events, self.endpoints) }
        let format = Date.ISO8601FormatStyle()
        var lines = header + ["", "Endpoints"]
        for (name, entry) in endpoints.sorted(by: { $0.key < $1.key }) {
            lines.append("\(name): \(entry.count) requests, last \(entry.status) at \(entry.last.formatted(format))")
            lines += entry.shapes.map { "  " + $0 }
        }
        lines += ["", "Events"] + events.map { $0.date.formatted(format) + "  " + $0.text }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func category(_ error: any Error) -> String {
        switch error {
        case UsageError.authentication: "authentication"
        case UsageError.malformed: "malformed response"
        case UsageError.rateLimited(let date): "rate limited until \(date.formatted(Date.ISO8601FormatStyle()))"
        case UsageError.transport: "transport"
        case UsageError.timeout: "timeout"
        case UsageError.cancelled, is CancellationError: "cancelled"
        case UsageError.unavailable: "unavailable"
        case UsageError.configuration: "configuration"
        default: "other"
        }
    }
    /// Path segments that look like identifiers are masked; the query is never included.
    static func endpoint(_ request: HTTPRequest) -> String {
        let path = request.url.path.split(separator: "/", omittingEmptySubsequences: false).map { segment in
            UUID(uuidString: String(segment)) != nil || segment.filter(\.isNumber).count >= 6 || segment.contains("@") ? "<id>" : String(segment)
        }.joined(separator: "/")
        return "\(request.method) \(request.url.host ?? "")\(path)"
    }
    static func shape(_ body: Data) -> String {
        guard body.count <= 256 * 1024, let value = try? JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed) else { return "not JSON" }
        return String(describe(value, depth: 0).prefix(2000))
    }
    private static func describe(_ value: Any, depth: Int) -> String {
        switch value {
        case let object as [String: Any]:
            guard depth < 5 else { return "{…}" }
            let known = object.filter { isFieldName($0.key) }
            let fields = known.sorted { $0.key < $1.key }.map { $0.key + ":" + describe($0.value, depth: depth + 1) }
            let masked = object.count - known.count
            return "{" + (fields + (masked > 0 ? ["<\(masked) other keys>"] : [])).joined(separator: ",") + "}"
        case let array as [Any]: return array.first.map { "[" + describe($0, depth: depth + 1) + "]" } ?? "[]"
        case is String: return "string"
        case is NSNull: return "null"
        case let number as NSNumber: return CFGetTypeID(number) == CFBooleanGetTypeID() ? "bool" : "number"
        default: return "?"
        }
    }
    /// Objects can be keyed by e-mail addresses or identifiers instead of field names.
    private static func isFieldName(_ key: String) -> Bool {
        key.range(of: #"^[A-Za-z_][A-Za-z0-9_]{0,39}$"#, options: .regularExpression) != nil && key.filter(\.isNumber).count < 4
    }
}

public struct LoggingTransport: HTTPTransport {
    private let http: any HTTPTransport
    private let log: DiagnosticLog
    public init(_ http: any HTTPTransport, log: DiagnosticLog) { self.http = http; self.log = log }
    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        do {
            let response = try await http.send(request)
            log.observe(request, response: response)
            return response
        } catch {
            if !Task.isCancelled { log.observe(request, failure: error) }
            throw error
        }
    }
}
