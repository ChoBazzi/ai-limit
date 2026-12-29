import XCTest
@testable import AILimitCore
import AILimitShared

private struct Scripted: HTTPTransport {
    let reply: @Sendable (HTTPRequest) throws -> HTTPResponse
    func send(_ request: HTTPRequest) async throws -> HTTPResponse { try reply(request) }
}

final class DiagnosticsTests: XCTestCase {
    func testReportHoldsStructureButNoValuesOrIdentifiers() async throws {
        let log = DiagnosticLog()
        let http = LoggingTransport(Scripted { request in
            if request.url.path.hasSuffix("/fail") { throw UsageError.timeout }
            return HTTPResponse(status: 200, headers: ["Set-Cookie": "cookie-secret"], body: Data(#"{"email":"me@example.com","limits":[{"used_percent":37.25,"on":true}],"me@example.com":1,"user_123456":2}"#.utf8))
        }, log: log)
        _ = try await http.send(HTTPRequest("https://claude.ai/api/organizations/0F9E5E0C-3B1D-4B0B-9C39-1E7A3E1F5A77/usage?verifier=query-secret", method: "POST", headers: ["Authorization": "Bearer header-secret"], body: Data("body-secret".utf8)))
        do { _ = try await http.send(HTTPRequest("https://claude.ai/fail")); XCTFail("Expected failure") } catch UsageError.timeout {}
        let report = log.report(header: ["header"])
        for secret in ["secret", "me@example.com", "37.25", "0F9E5E0C", "123456"] { XCTAssertFalse(report.contains(secret), secret) }
        XCTAssertTrue(report.contains("POST claude.ai/api/organizations/<id>/usage: 1 requests, last 200"))
        XCTAssertTrue(report.contains("limits:[{on:bool,used_percent:number}]"))
        XCTAssertTrue(report.contains("GET claude.ai/fail → timeout"))
    }

    func testRepeatedSuccessesDoNotPushOutFailures() async throws {
        let log = DiagnosticLog()
        let status = NSLock(); nonisolated(unsafe) var code = 500
        let http = LoggingTransport(Scripted { _ in HTTPResponse(status: status.withLock { code }, body: Data(#"{"a":1}"#.utf8)) }, log: log)
        _ = try await http.send(HTTPRequest("https://cursor.com/x"))
        status.withLock { code = 200 }
        for _ in 0..<2000 { _ = try await http.send(HTTPRequest("https://cursor.com/x")) }
        let report = log.report(header: [])
        XCTAssertTrue(report.contains("GET cursor.com/x → 500"))
        XCTAssertEqual(report.components(separatedBy: "→ 200").count, 2, "Only the recovery is an event")
    }

    func testChangedResponseShapeIsReportedOnce() async throws {
        let log = DiagnosticLog(); let request = HTTPRequest("https://cursor.com/x")
        for body in [#"{"used":1}"#, #"{"spent":1}"#, #"{"used":2}"#, #"{"spent":3}"#] { log.observe(request, response: HTTPResponse(status: 200, body: Data(body.utf8))) }
        XCTAssertEqual(log.report(header: []).components(separatedBy: "new response shape: {spent:number}").count, 2)
    }

    func testUpdateCheckAcceptsOnlyThisRepositoryAndComparesNumerically() async throws {
        func latest(_ status: Int, _ body: String = "{}") async throws -> UpdateChecker.Release? {
            try await UpdateChecker(http: Scripted { _ in HTTPResponse(status: status, body: Data(body.utf8)) }).latest()
        }
        let none = try await latest(404)
        XCTAssertNil(none)
        let release = try await latest(200, #"{"tag_name":"v0.10.0","html_url":"https://github.com/ChoBazzi/ai-limit/releases/tag/v0.10.0"}"#)
        XCTAssertEqual(release?.version, "0.10.0")
        for body in [#"{"tag_name":"v1.0","html_url":"https://example.com/ChoBazzi/ai-limit/releases/tag/v1"}"#, #"{"tag_name":"nightly","html_url":"https://github.com/ChoBazzi/ai-limit/releases/tag/nightly"}"#] {
            do { _ = try await latest(200, body); XCTFail("Expected rejection") } catch UsageError.malformed {}
        }
        XCTAssertTrue(UpdateChecker.isNewer("0.10.0", than: "0.9.1"))
        XCTAssertFalse(UpdateChecker.isNewer("0.1", than: "0.1.0")); XCTAssertFalse(UpdateChecker.isNewer("0.1.0", than: "0.2"))
    }

    func testWidgetReloadsForNewsAndOtherwiseOncePerInterval() {
        func snapshot(_ used: Double, status: ConnectionStatus = .ready, name: String = "work", at offset: TimeInterval = 0) -> SharedSnapshot {
            let usage = UsageSnapshot(provider: .codex, windows: [QuotaWindow(id: "w", title: "주간", usedPercent: used)], source: .unofficialWeb, fetchedAt: fixedNow.addingTimeInterval(offset))
            return SharedSnapshot(updatedAt: fixedNow, providers: [ProviderState(provider: .codex, status: status, lastSuccess: usage, connectionID: "a", accountName: name)])
        }
        var policy = WidgetReloadPolicy()
        XCTAssertTrue(policy.shouldReload(snapshot(10), at: fixedNow))
        XCTAssertFalse(policy.shouldReload(snapshot(10, status: .loading), at: fixedNow.addingTimeInterval(60)))
        XCTAssertFalse(policy.shouldReload(snapshot(12, at: 60), at: fixedNow.addingTimeInterval(61)))
        XCTAssertTrue(policy.shouldReload(snapshot(91), at: fixedNow.addingTimeInterval(120)), "Running low")
        XCTAssertTrue(policy.shouldReload(snapshot(91, status: .failed), at: fixedNow.addingTimeInterval(180)))
        XCTAssertFalse(policy.shouldReload(snapshot(91, status: .loading), at: fixedNow.addingTimeInterval(240)))
        XCTAssertTrue(policy.shouldReload(snapshot(91, status: .ready), at: fixedNow.addingTimeInterval(241)))
        XCTAssertTrue(policy.shouldReload(snapshot(91, name: "renamed"), at: fixedNow.addingTimeInterval(242)))
        XCTAssertFalse(policy.shouldReload(snapshot(92, name: "renamed", at: 841), at: fixedNow.addingTimeInterval(841)))
        XCTAssertFalse(policy.shouldReload(snapshot(91, status: .loading, name: "renamed", at: 841), at: fixedNow.addingTimeInterval(850)), "The result of this query is worth more")
        XCTAssertTrue(policy.shouldReload(snapshot(93, name: "renamed", at: 851), at: fixedNow.addingTimeInterval(851)))
        XCTAssertFalse(policy.shouldReload(snapshot(93, name: "renamed", at: 851), at: fixedNow.addingTimeInterval(1500)), "Nothing newer to show")
        XCTAssertTrue(policy.shouldReload(snapshot(94, status: .loading, name: "renamed", at: 1500), at: fixedNow.addingTimeInterval(1512)), "A stalled account must not block the others")
    }
}
