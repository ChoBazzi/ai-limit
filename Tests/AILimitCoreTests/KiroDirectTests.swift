import XCTest
@testable import AILimitCore
import AILimitShared

private actor KiroHTTP: HTTPTransport {
    private var replies: [HTTPResponse]
    private(set) var requests: [HTTPRequest] = []
    init(_ replies: [HTTPResponse]) { self.replies = replies }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        guard !replies.isEmpty else { throw UsageError.transport }
        return replies.removeFirst()
    }
}

private final class KiroClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = fixedNow
    private var delays: [TimeInterval] = []
    func now() -> Date { lock.withLock { instant } }
    func advance(_ seconds: TimeInterval) { lock.withLock { instant.addTimeInterval(seconds); delays.append(seconds) } }
    var sleeps: [TimeInterval] { lock.withLock { delays } }
}

@MainActor
final class KiroDirectTests: XCTestCase {
    private let registration = #"{"clientId":"registered-client","clientSecret":"registered-secret","clientSecretExpiresAt":1893456000}"#
    private let device = #"{"deviceCode":"device-secret","userCode":"ABCD-EFGH","verificationUriComplete":"https://oidc.us-east-1.amazonaws.com/device_authorization?user_code=ABCD-EFGH","expiresIn":60,"interval":5}"#
    private let awsToken = #"{"accessToken":"aws-access","refreshToken":"aws-refresh","expiresIn":3600,"tokenType":"Bearer"}"#

    private func deviceUI() -> DirectSignInUI {
        DirectSignInUI(openURL: { _ in }, showCode: { _, _ in }, authorize: { _, _, _ in throw UsageError.configuration("Device flow must not use a callback") })
    }

    func testKiroPendingSlowDownAndPublicRegistrationExpiry() async throws {
        let clock = KiroClock()
        let http = KiroHTTP([response(registration), response(device), response(#"{"error":"authorization_pending"}"#, status: 400),
                                  response(#"{"error":"slow_down"}"#, status: 400), response(awsToken)])
        let credential = try await KiroDirectAuth(http: http, now: { clock.now() }, sleep: { clock.advance($0) }).signIn(ui: deviceUI())
        XCTAssertEqual(clock.sleeps, [5, 5, 10])
        XCTAssertEqual(credential.expiresAt, clock.now().addingTimeInterval(3600))
        XCTAssertEqual(credential.metadata["clientId"], "registered-client")
        XCTAssertEqual(credential.metadata["clientSecret"], "registered-secret")
        XCTAssertNil(credential.metadata["profileARN"])
        let raw = try credential.encoded()
        XCTAssertEqual(try DirectCredential.decode(raw, for: .kiro).metadata, credential.metadata)
    }

    func testKiroDenialDeadlineAndPhishingNeverAuthorize() async throws {
        for code in ["access_denied", "expired_token", "invalid_grant"] {
            let clock = KiroClock()
            let http = KiroHTTP([response(registration), response(device), response("{\"error\":\"\(code)\",\"error_description\":\"private-remote-text\"}", status: 400)])
            do { _ = try await KiroDirectAuth(http: http, now: { clock.now() }, sleep: { clock.advance($0) }).signIn(ui: deviceUI()); XCTFail("Denied grant authorized") }
            catch { XCTAssertFalse(error.localizedDescription.contains("private-remote-text")) }
        }
        let clock = KiroClock()
        let http = KiroHTTP([response(registration), response(device)])
        do { _ = try await KiroDirectAuth(http: http, now: { clock.now() }, sleep: { _ in clock.advance(61) }).signIn(ui: deviceUI()); XCTFail("Expired device code polled") } catch {}
        let requests = await http.requests
        XCTAssertFalse(requests.contains { $0.url.path == "/token" })
        for url in ["https://oidc.us-east-1.amazonaws.com.attacker.invalid/device_authorization", "http://view.awsapps.com/start", "https://user@view.awsapps.com/start"] {
            XCTAssertThrowsError(try KiroDirectAuth.verificationURL(url))
        }
    }

    func testKiroCancellationCannotPublishDeviceToken() async throws {
        let http = KiroHTTP([response(registration), response(device), response(awsToken)])
        let ui = deviceUI()
        let task = Task {
            try await KiroDirectAuth(http: http, now: { fixedNow }, sleep: { _ in
                try await Task.sleep(for: .seconds(60))
            }).signIn(ui: ui)
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled login produced a credential") } catch {}
        let requests = await http.requests
        XCTAssertFalse(requests.contains { $0.url.path == "/token" })
    }

    func testKiroNonJSONRateLimitKeepsBackoffDuringRefresh() async throws {
        let http = KiroHTTP([HTTPResponse(status: 429, headers: ["Retry-After": "42"], body: Data("rate limited".utf8))])
        let credential = DirectCredential(provider: .kiro, accessToken: "old", refreshToken: "refresh",
            metadata: ["region": "us-east-1", "clientId": "client", "clientSecret": "secret"])
        do {
            _ = try await KiroDirectAuth(http: http, now: { fixedNow }).refresh(credential)
            XCTFail("Rate-limited refresh succeeded")
        } catch let error as UsageError {
            guard case .rateLimited(let retry) = error else { return XCTFail("Non-JSON error lost HTTP classification") }
            XCTAssertEqual(retry, fixedNow.addingTimeInterval(42))
        }
    }

    func testKiroRefreshRotationAndRegistrationExpiryFailClosed() async throws {
        var existing = DirectCredential(provider: .kiro, accessToken: "old", refreshToken: "old-refresh", expiresAt: fixedNow,
            metadata: ["region": "us-east-1", "clientId": "client", "clientSecret": "secret", "profileARN": "actual-profile", "clientSecretExpiresAt": "1893456000"])
        let http = KiroHTTP([response(awsToken)])
        let auth = KiroDirectAuth(http: http, now: { fixedNow })
        let rotated = try await auth.refresh(existing)
        XCTAssertEqual(rotated.refreshToken, "aws-refresh")
        XCTAssertEqual(rotated.metadata["profileARN"], "actual-profile")
        existing.metadata["clientSecretExpiresAt"] = String(fixedNow.timeIntervalSince1970)
        do { _ = try await auth.refresh(existing); XCTFail("Expired registration refreshed") } catch {}
        let requests = await http.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertThrowsError(try KiroDirectAuth.credential(JSON(data: Data(#"{"accessToken":"new","expiresIn":3600,"profileArn":"other-profile"}"#.utf8)), metadata: rotated.metadata, previousRefresh: rotated.refreshToken, now: fixedNow))
    }

    func testKiroPreciseMainTrialAndBonusRemainSeparate() throws {
        let body = #"{"subscriptionInfo":{"subscriptionTitle":"KIRO PRO"},"nextDateReset":1790812800,"userInfo":{"email":"private@example.test"},"usageBreakdownList":[{"resourceType":"AGENTIC_REQUEST","unit":"CREDITS","currentUsage":10,"currentUsageWithPrecision":10.25,"usageLimit":100,"freeTrialInfo":{"freeTrialStatus":"ACTIVE","currentUsageWithPrecision":2.5,"usageLimitWithPrecision":20,"freeTrialExpiry":1893456000},"bonuses":[{"status":"ACTIVE","currentUsage":3,"usageLimit":15,"expiresAt":1893456000},{"status":"EXPIRED","currentUsage":1,"usageLimit":1000},{"status":"ACTIVE","currentUsage":0,"usageLimit":1000,"expiresAt":1}]}]}"#
        let snapshot = try KiroDirectProvider.decode(JSON(data: Data(body.utf8)), now: fixedNow)
        XCTAssertEqual(snapshot.windows.map(\.used), [Decimal(string: "10.25"), Decimal(string: "2.5"), 3])
        XCTAssertEqual(snapshot.windows.map(\.limit), [100, 20, 15])
        XCTAssertEqual(snapshot.windows[0].usedPercent, 10.25)
        XCTAssertEqual(snapshot.windows[0].resetsAt, Date(timeIntervalSince1970: 1790812800))
        XCTAssertEqual(snapshot.windows[1].resetsAt, Date(timeIntervalSince1970: 1893456000))
        XCTAssertTrue(snapshot.windows.allSatisfy { $0.unit == .credits })
        let shared = String(decoding: try SharedSnapshot(updatedAt: fixedNow, providers: [ProviderState(provider: .kiro, lastSuccess: snapshot)]).encoded(), as: UTF8.self)
        XCTAssertFalse(shared.contains("private@example.test"))
    }

    func testKiroMissingZeroOverageAndUnknownUnitSemantics() throws {
        let body = #"{"usageBreakdownList":[{"resourceType":"AGENTIC_REQUEST","usageLimit":100},{"unit":"custom units","currentUsage":0,"usageLimit":0},{"resourceType":"AGENTIC_REQUEST","currentUsage":120,"usageLimit":100,"overageCap":1000}]}"#
        let snapshot = try KiroDirectProvider.decode(JSON(data: Data(body.utf8)), now: fixedNow)
        XCTAssertNil(snapshot.windows[0].used)
        XCTAssertNil(snapshot.windows[0].usedPercent)
        XCTAssertEqual(snapshot.windows[1].used, 0)
        XCTAssertNil(snapshot.windows[1].usedPercent)
        XCTAssertEqual(snapshot.windows[1].unit, .providerUnits(name: "custom units"))
        XCTAssertEqual(snapshot.windows[2].usedPercent, 120)
        XCTAssertEqual(snapshot.windows[2].limit, 100)
        for body in [#"{"subscriptionInfo":{"subscriptionTitle":"KIRO PRO"}}"#, #"{"usageBreakdownList":[{"currentUsageWithPrecision":-1,"currentUsage":0,"usageLimit":100}]}"#] {
            XCTAssertThrowsError(try KiroDirectProvider.decode(JSON(data: Data(body.utf8)), now: fixedNow))
        }
    }

    func testKiroDirectManagementDoesNotInventProfile() async throws {
        for profile in [nil, "arn:aws:codewhisperer:us-east-1:123:profile/actual"] as [String?] {
            let http = KiroHTTP([response(#"{"usageBreakdownList":[{"resourceType":"AGENTIC_REQUEST","currentUsage":1,"usageLimit":10}]}"#)])
            var context = testContext(.kiro); context.http = http
            var credential = DirectCredential(provider: .kiro, accessToken: "token", metadata: ["region": "us-east-1"])
            credential.metadata["profileARN"] = profile
            let snapshot = try await KiroDirectProvider().fetch(context: context, credential: credential)
            XCTAssertEqual(snapshot.windows[0].usedPercent, 10)
            let requests = await http.requests
            let url = try XCTUnwrap(requests.first?.url)
            XCTAssertEqual(url.host, "management.us-east-1.kiro.dev")
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "profileArn" }?.value, profile)
        }
    }
}
