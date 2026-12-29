import Darwin
import Foundation
import XCTest
@testable import AILimitCore

@MainActor
final class OAuthLoopbackTests: XCTestCase {
    func testValidCallbackReturnsURLAndPortCanBeReusedImmediately() async throws {
        let callback = try Callback()
        let finished = XCTestExpectation(description: "Both browser requests receive replies")
        finished.expectedFulfillmentCount = 2
        let browser: @Sendable (URL) async throws -> Void = { url in
            defer { finished.fulfill() }
            XCTAssertEqual(url, callback.authorizationURL)
            let status = try callback.exchange(callback.request())
            XCTAssertEqual(status, "HTTP/1.1 200 OK")
        }
        let first = try await callback.authorize(openURL: browser)
        do {
            let second = try await callback.authorize(openURL: browser)
            XCTAssertEqual(second, callback.validURL)
        } catch {
            XCTFail("Could not immediately reuse the first session's port: \(error)")
        }
        XCTAssertEqual(first, callback.validURL)
        let replies = await XCTWaiter.fulfillment(of: [finished], timeout: 1)
        XCTAssertEqual(replies, .completed)
    }

    func testInvalidRequestsDoNotEndSession() async throws {
        let callback = try Callback()
        let url = try await authorizeWithBrowser(callback) { _ in
            let invalidRequests = [
                ("wrong state", callback.request(target: "/callback?state=wrong&code=test-code")),
                ("duplicate state", callback.request(target: "/callback?state=test-state&state=test-state&code=test-code")),
                ("missing code", callback.request(target: "/callback?state=test-state")),
                ("duplicate code", callback.request(target: "/callback?state=test-state&code=test-code&code=test-code")),
                ("wrong path", callback.request(target: "/other?state=test-state&code=test-code")),
                ("wrong Host", callback.request(host: "localhost:\(callback.port)")),
                ("non-GET", callback.request(method: "POST"))
            ]
            for (reason, request) in invalidRequests {
                let status = try callback.exchange(request)
                XCTAssertEqual(status, "HTTP/1.1 400 Bad Request", reason)
            }
            let status = try callback.exchange(callback.request())
            XCTAssertEqual(status, "HTTP/1.1 200 OK")
        }
        XCTAssertEqual(url, callback.validURL)
    }

    func testAccessDeniedEndsSessionWithAuthenticationError() async throws {
        let callback = try Callback()
        do {
            _ = try await authorizeWithBrowser(callback) { _ in
                let status = try callback.exchange(callback.request(target: "/callback?state=test-state&error=access_denied"))
                XCTAssertEqual(status, "HTTP/1.1 200 OK")
            }
            XCTFail("Denied authorization succeeded")
        } catch UsageError.authentication {}
    }

    func testCallbackSplitAcrossTCPWrites() async throws {
        let callback = try Callback()
        let url = try await authorizeWithBrowser(callback) { _ in
            let status = try callback.exchange(
                "GET /callback?state=test-",
                "state&code=test-code HTTP/1.1\r\nHost: ",
                "127.0.0.1:\(callback.port)\r\n\r",
                "\n"
            )
            XCTAssertEqual(status, "HTTP/1.1 200 OK")
        }
        XCTAssertEqual(url, callback.validURL)
    }

    func testOversizedRequestIsDroppedWithoutEndingSession() async throws {
        let callback = try Callback()
        let url = try await authorizeWithBrowser(callback) { _ in
            let prefix = "GET /callback?state=test-state&code=test-code HTTP/1.1\r\nHost: 127.0.0.1:\(callback.port)\r\nX-Oversized: "
            let request = prefix + String(repeating: "a", count: 16_384 - prefix.utf8.count) + "\r\n\r\n"
            let status = try callback.exchange(request)
            XCTAssertNil(status, "An oversized request should be dropped without a response")
            let validStatus = try callback.exchange(callback.request())
            XCTAssertEqual(validStatus, "HTTP/1.1 200 OK")
        }
        XCTAssertEqual(url, callback.validURL)
    }

    func testTimeoutEndsSession() async throws {
        let callback = try Callback()
        let opened = XCTestExpectation(description: "Browser opens before callback timeout")
        do {
            _ = try await callback.authorize(timeout: 0.3) { _ in opened.fulfill() }
            XCTFail("Authorization succeeded without a callback")
        } catch UsageError.timeout {}
        let browser = await XCTWaiter.fulfillment(of: [opened], timeout: 0.2)
        XCTAssertEqual(browser, .completed)
    }

    func testCancellationEndsSessionPromptly() async throws {
        let callback = try Callback()
        let opened = XCTestExpectation(description: "Browser opens before cancellation")
        let ended = XCTestExpectation(description: "Authorization exits after cancellation")
        let session = Task {
            defer { ended.fulfill() }
            return try await callback.authorize { _ in opened.fulfill() }
        }
        defer { session.cancel() }
        let browser = await XCTWaiter.fulfillment(of: [opened], timeout: 1)
        XCTAssertEqual(browser, .completed)
        guard browser == .completed else { return }
        session.cancel()
        let completion = await XCTWaiter.fulfillment(of: [ended], timeout: 1)
        XCTAssertEqual(completion, .completed)
        guard completion == .completed else { return }
        switch await session.result {
        case .failure(let error) where error is CancellationError: break
        case .failure(UsageError.cancelled): break
        case let result: XCTFail("Expected cancellation, got \(result)")
        }
    }

    func testOccupiedPortFailsWithoutOpeningBrowser() async throws {
        let (port, socket) = try bindFreePort()
        defer { close(socket) }
        guard listen(socket, 1) == 0 else { throw SocketFailure("listen") }
        let callback = Callback(port: port)
        do {
            _ = try await callback.authorize(timeout: 1, openURL: unexpectedBrowser)
            XCTFail("Authorization used an occupied port")
        } catch UsageError.configuration {}
    }

    func testBrowserErrorPropagates() async throws {
        let callback = try Callback()
        do {
            _ = try await callback.authorize { _ in throw BrowserFailure.couldNotOpen }
            XCTFail("Authorization ignored the browser error")
        } catch BrowserFailure.couldNotOpen {}
    }

    func testInvalidConfigurationFailsWithoutOpeningBrowser() async throws {
        let callback = try Callback()
        let cases = [
            ("HTTPS callback", "https://127.0.0.1:\(callback.port)/callback", Callback.state),
            ("non-loopback callback", "http://192.0.2.1:\(callback.port)/callback", Callback.state),
            ("privileged port", "http://127.0.0.1:1023/callback", Callback.state),
            ("empty state", callback.redirectURL.absoluteString, "")
        ]
        for (reason, redirect, state) in cases {
            do {
                _ = try await OAuthLoopback.authorize(authorizationURL: callback.authorizationURL, redirectURL: XCTUnwrap(URL(string: redirect)),
                                                      state: state, openURL: unexpectedBrowser, timeout: 1)
                XCTFail("Accepted invalid configuration: \(reason)")
            } catch UsageError.configuration {} catch { XCTFail("Wrong error for \(reason): \(error)") }
        }
    }

    private func authorizeWithBrowser(_ callback: Callback, openURL: @escaping @Sendable (URL) throws -> Void) async throws -> URL {
        let finished = XCTestExpectation(description: "Browser finished exchanging callback requests")
        let result: Result<URL, any Error>
        do {
            result = .success(try await callback.authorize { url in
                defer { finished.fulfill() }
                try openURL(url)
            })
        } catch { result = .failure(error) }
        let browser = await XCTWaiter.fulfillment(of: [finished], timeout: 1)
        XCTAssertEqual(browser, .completed)
        return try result.get()
    }
}

private enum BrowserFailure: Error { case couldNotOpen, prematureResponse }

private func unexpectedBrowser(_ url: URL) async throws {
    XCTFail("Opened the browser for an invalid callback configuration: \(url)")
    throw BrowserFailure.couldNotOpen
}

private struct Callback: Sendable {
    static let state = "test-state"
    private static let target = "/callback?state=test-state&code=test-code"
    let authorizationURL = URL(string: "https://example.invalid/authorize")!
    let port: UInt16
    var redirectURL: URL { URL(string: "http://127.0.0.1:\(port)/callback")! }
    var validURL: URL { URL(string: "http://127.0.0.1:\(port)\(Self.target)")! }

    init(port: UInt16) { self.port = port }
    init() throws {
        let (port, socket) = try bindFreePort()
        close(socket)
        self.init(port: port)
    }

    func authorize(timeout: TimeInterval = 2, openURL: @escaping @Sendable (URL) async throws -> Void) async throws -> URL {
        try await OAuthLoopback.authorize(authorizationURL: authorizationURL, redirectURL: redirectURL,
                                          state: Self.state, openURL: openURL, timeout: timeout)
    }

    func request(method: String = "GET", target: String = Self.target, host: String? = nil) -> String {
        "\(method) \(target) HTTP/1.1\r\nHost: \(host ?? "127.0.0.1:\(port)")\r\n\r\n"
    }

    func exchange(_ fragments: String...) throws -> String? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketFailure("socket") }
        defer { close(fd) }
        var one: Int32 = 1
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one))) == 0,
              setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout.size(ofValue: one))) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0 else {
            throw SocketFailure("setsockopt")
        }
        guard withLoopbackAddress(port, { connect(fd, $0, $1) }) == 0 else { throw SocketFailure("connect") }
        for (index, fragment) in fragments.enumerated() {
            try Data(fragment.utf8).withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    let count = send(fd, bytes.baseAddress! + sent, bytes.count - sent, 0)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { throw SocketFailure("send") }
                    sent += count
                }
            }
            if index < fragments.count - 1 {
                // Leave incomplete headers on the wire and check for premature replies.
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&descriptor, 1, 25)
                guard ready >= 0 else { throw SocketFailure("poll") }
                if ready > 0 { throw BrowserFailure.prematureResponse }
            }
        }
        return try statusLine(from: fd)
    }
}

private func statusLine(from fd: Int32) throws -> String? {
    var response = Data()
    var buffer = [UInt8](repeating: 0, count: 256)
    while response.count < 256 {
        let count = recv(fd, &buffer, buffer.count, 0)
        if count < 0, errno == EINTR { continue }
        if count == 0 || (count < 0 && errno == ECONNRESET) { break }
        guard count > 0 else { throw SocketFailure("recv") }
        response.append(contentsOf: buffer.prefix(count))
        if let lineEnd = response.range(of: Data([13, 10]))?.lowerBound {
            return String(decoding: response[..<lineEnd], as: UTF8.self)
        }
    }
    return response.isEmpty ? nil : String(decoding: response, as: UTF8.self)
}

private func bindFreePort() throws -> (UInt16, Int32) {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw SocketFailure("socket") }
    for _ in 0..<64 {
        // Outside the ephemeral range, where other programs' connections take ports at any moment.
        let port = UInt16.random(in: 20000...49151)
        if withLoopbackAddress(port, { bind(fd, $0, $1) }) == 0 { return (port, fd) }
        guard errno == EADDRINUSE else { break }
    }
    let error = SocketFailure("bind")
    close(fd)
    throw error
}

private func withLoopbackAddress<T>(_ port: UInt16, _ operation: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    let length = MemoryLayout<sockaddr_in>.size
    var address = sockaddr_in(sin_len: UInt8(length), sin_family: sa_family_t(AF_INET),
                              sin_port: port.bigEndian, sin_addr: in_addr(s_addr: INADDR_LOOPBACK.bigEndian),
                              sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
    return withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { operation($0, socklen_t(length)) }
    }
}

private struct SocketFailure: Error, CustomStringConvertible {
    let operation: String
    let code: Int32
    init(_ operation: String) { self.operation = operation; code = errno }
    var description: String { "\(operation): \(String(cString: strerror(code))) (\(code))" }
}
