import Foundation
import XCTest
@testable import AssKick

final class CoralSessionTests: XCTestCase {
    override func tearDown() {
        MockCoralURLProtocol.reset()
        super.tearDown()
    }

    func testAuthenticationFlowHeadersCookiesAndTokenCache() async throws {
        let cookieStorage = URLSessionConfiguration.ephemeral.httpCookieStorage!
        let requests = RequestRecorder()
        MockCoralURLProtocol.configure { request in
            requests.append(request)
            switch request.url?.path {
            case "/":
                return StubResponse(status: 200, headers: [:], body: Data())
            case "/ajax/modalAuth.php":
                for cookie in [
                    self.makeCookie(domain: ".pl.coral.club", value: "pl-session"),
                    self.makeCookie(domain: ".coral.club", value: "root-session")
                ] {
                    cookieStorage.setCookie(cookie)
                }
                return StubResponse(
                    status: 200,
                    headers: ["Content-Type": "text/html; charset=UTF-8"],
                    body: Data(#"{"ACTION":"reload"}"#.utf8)
                )
            case "/restApi/proxyCC4/auth/session":
                return StubResponse(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"success":true,"data":{"token_type":"Bearer","expires_in":1799,"access_token":"test-token"}}"#.utf8)
                )
            case "/api":
                return StubResponse(status: 200, headers: [:], body: Data("ok".utf8))
            default:
                XCTFail("Unexpected request URL")
                return StubResponse(status: 500, headers: [:], body: Data())
            }
        }

        let session = makeSession(cookieStorage: cookieStorage)
        _ = try await session.requestData(path: "/api")
        _ = try await session.requestData(path: "/api")

        let recorded = requests.all
        XCTAssertEqual(recorded.map { $0.url?.path }, [
            "/",
            "/ajax/modalAuth.php",
            "/restApi/proxyCC4/auth/session",
            "/api",
            "/api"
        ])
        XCTAssertNil(recorded[0].value(forHTTPHeaderField: "Content-Type"))
        XCTAssertNil(recorded[0].value(forHTTPHeaderField: "Origin"))
        XCTAssertEqual(recorded[0].value(forHTTPHeaderField: "Accept"), "text/html,application/xhtml+xml")
        XCTAssertEqual(recorded[1].value(forHTTPHeaderField: "Priority"), "u=1, i")
        XCTAssertEqual(recorded[1].httpMethod, "POST")
        XCTAssertEqual(recorded[1].value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(
            String(data: try XCTUnwrap(requestBody(recorded[1])), encoding: .utf8),
            #"{"login":"user-123","password":"pass-456"}"#
        )
        XCTAssertEqual(recorded[3].value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        XCTAssertEqual(recorded[4].value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        let storedCookies = cookieStorage.cookies(for: CoralConfig.origin) ?? []
        XCTAssertEqual(storedCookies.filter { $0.name == "PHPSESSID" }.count, 2)
        let cookieHeader = HTTPCookie.requestHeaderFields(with: storedCookies)["Cookie"] ?? ""
        XCTAssertTrue(cookieHeader.contains("PHPSESSID=pl-session"))
        XCTAssertTrue(cookieHeader.contains("PHPSESSID=root-session"))
        await session.invalidate()
        XCTAssertTrue((cookieStorage.cookies(for: CoralConfig.origin) ?? []).isEmpty)
    }

    func testConcurrentRequestsShareOneAuthenticationFlight() async throws {
        let requests = RequestRecorder()
        MockCoralURLProtocol.configure { request in
            requests.append(request)
            if request.url?.path == "/ajax/modalAuth.php" {
                Thread.sleep(forTimeInterval: 0.03)
                return StubResponse(status: 200, headers: [:], body: Data(#"{"ACTION":"reload"}"#.utf8))
            }
            if request.url?.path == "/restApi/proxyCC4/auth/session" {
                return StubResponse(
                    status: 200,
                    headers: [:],
                    body: Data(#"{"success":true,"data":{"expires_in":1799,"access_token":"shared-token"}}"#.utf8)
                )
            }
            return StubResponse(status: 200, headers: [:], body: Data("ok".utf8))
        }

        let session = makeSession()
        async let first = session.requestData(path: "/first")
        async let second = session.requestData(path: "/second")
        _ = try await (first, second)

        XCTAssertEqual(requests.all.filter { $0.url?.path == "/" }.count, 1)
        XCTAssertEqual(requests.all.filter { $0.url?.path == "/ajax/modalAuth.php" }.count, 1)
        XCTAssertEqual(requests.all.filter { $0.url?.path == "/restApi/proxyCC4/auth/session" }.count, 1)
    }

    func testUnauthorizedRequestReauthenticatesOnlyOnce() async throws {
        let requests = RequestRecorder()
        var apiAttempts = 0
        MockCoralURLProtocol.configure { request in
            requests.append(request)
            switch request.url?.path {
            case "/ajax/modalAuth.php":
                return StubResponse(status: 200, headers: [:], body: Data(#"{"ACTION":"reload"}"#.utf8))
            case "/restApi/proxyCC4/auth/session":
                let token = requests.all.filter { $0.url?.path == "/restApi/proxyCC4/auth/session" }.count == 1
                    ? "old-token"
                    : "new-token"
                return StubResponse(
                    status: 200,
                    headers: [:],
                    body: Data(#"{"success":true,"data":{"expires_in":1799,"access_token":"\#(token)"}}"#.utf8)
                )
            case "/protected":
                apiAttempts += 1
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer old-token" {
                    return StubResponse(status: 401, headers: [:], body: Data())
                }
                return StubResponse(status: 200, headers: [:], body: Data("ok".utf8))
            default:
                return StubResponse(status: 200, headers: [:], body: Data())
            }
        }

        let session = makeSession()
        let (data, response) = try await session.requestData(path: "/protected")

        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(String(data: data, encoding: .utf8), "ok")
        XCTAssertEqual(apiAttempts, 2)
        XCTAssertEqual(requests.all.filter { $0.url?.path == "/ajax/modalAuth.php" }.count, 2)
    }

    func testSecondUnauthorizedResponseIsReturnedAsTypedError() async throws {
        let requests = RequestRecorder()
        MockCoralURLProtocol.configure { request in
            requests.append(request)
            switch request.url?.path {
            case "/ajax/modalAuth.php":
                return StubResponse(status: 200, headers: [:], body: Data(#"{"ACTION":"reload"}"#.utf8))
            case "/restApi/proxyCC4/auth/session":
                let count = requests.all.filter { $0.url?.path == "/restApi/proxyCC4/auth/session" }.count
                return StubResponse(
                    status: 200,
                    headers: [:],
                    body: Data(#"{"success":true,"data":{"expires_in":1799,"access_token":"denied-\#(count)"}}"#.utf8)
                )
            case "/protected":
                return StubResponse(status: 401, headers: [:], body: Data())
            default:
                return StubResponse(status: 200, headers: [:], body: Data())
            }
        }

        let session = makeSession()
        do {
            _ = try await session.requestData(path: "/protected")
            XCTFail("Expected unauthorized response")
        } catch {
            XCTAssertEqual(error as? CoralError, .unauthorized)
        }
        XCTAssertEqual(requests.all.filter { $0.url?.path == "/protected" }.count, 2)
        XCTAssertEqual(requests.all.filter { $0.url?.path == "/ajax/modalAuth.php" }.count, 2)
    }

    func testConcurrentUnauthorizedResponsesShareOneReauthentication() async throws {
        let requests = RequestRecorder()
        MockCoralURLProtocol.configure { request in
            requests.append(request)
            switch request.url?.path {
            case "/ajax/modalAuth.php":
                Thread.sleep(forTimeInterval: 0.02)
                return StubResponse(status: 200, headers: [:], body: Data(#"{"ACTION":"reload"}"#.utf8))
            case "/restApi/proxyCC4/auth/session":
                let count = requests.all.filter { $0.url?.path == "/restApi/proxyCC4/auth/session" }.count
                let token = count == 1 ? "old-token" : "new-token"
                return StubResponse(
                    status: 200,
                    headers: [:],
                    body: Data(#"{"success":true,"data":{"expires_in":1799,"access_token":"\#(token)"}}"#.utf8)
                )
            case "/protected":
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer old-token" {
                    Thread.sleep(forTimeInterval: 0.02)
                    return StubResponse(status: 401, headers: [:], body: Data())
                }
                return StubResponse(status: 200, headers: [:], body: Data("ok".utf8))
            default:
                return StubResponse(status: 200, headers: [:], body: Data())
            }
        }

        let session = makeSession()
        async let first = session.requestData(path: "/protected")
        async let second = session.requestData(path: "/protected")
        _ = try await (first, second)

        XCTAssertEqual(requests.all.filter { $0.url?.path == "/" }.count, 2)
        XCTAssertEqual(requests.all.filter { $0.url?.path == "/ajax/modalAuth.php" }.count, 2)
        XCTAssertEqual(requests.all.filter { $0.url?.path == "/restApi/proxyCC4/auth/session" }.count, 2)
    }

    func testRequestJSONReauthenticatesOnceForHTMLLoginPage() async throws {
        let requests = RequestRecorder()
        MockCoralURLProtocol.configure { request in
            requests.append(request)
            switch request.url?.path {
            case "/ajax/modalAuth.php":
                return StubResponse(status: 200, headers: [:], body: Data(#"{"ACTION":"reload"}"#.utf8))
            case "/restApi/proxyCC4/auth/session":
                let count = requests.all.filter { $0.url?.path == "/restApi/proxyCC4/auth/session" }.count
                let token = count == 1 ? "first-token" : "second-token"
                return StubResponse(
                    status: 200,
                    headers: [:],
                    body: Data(#"{"success":true,"data":{"expires_in":1799,"access_token":"\#(token)"}}"#.utf8)
                )
            case "/report":
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer first-token" {
                    return StubResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data("<html>login</html>".utf8))
                }
                return StubResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data(#"{"value":7}"#.utf8))
            default:
                return StubResponse(status: 200, headers: [:], body: Data())
            }
        }

        let session = makeSession()
        let report = try await session.requestJSON(TestPayload.self, path: "/report")

        XCTAssertEqual(report.value, 7)
        XCTAssertEqual(requests.all.filter { $0.url?.path == "/report" }.count, 2)
        XCTAssertEqual(requests.all.filter { $0.url?.path == "/ajax/modalAuth.php" }.count, 2)
    }

    func testTransientStatusRetriesWithInjectedSleep() async throws {
        let requests = RequestRecorder()
        let sleeps = SleepRecorder()
        var apiAttempts = 0
        var timeoutAttempts = 0
        MockCoralURLProtocol.configure { request in
            requests.append(request)
            if request.url?.path == "/ajax/modalAuth.php" {
                return StubResponse(status: 200, headers: [:], body: Data(#"{"ACTION":"reload"}"#.utf8))
            }
            if request.url?.path == "/restApi/proxyCC4/auth/session" {
                return StubResponse(
                    status: 200,
                    headers: [:],
                    body: Data(#"{"success":true,"data":{"expires_in":1799,"access_token":"retry-token"}}"#.utf8)
                )
            }
            if request.url?.path == "/unstable" {
                apiAttempts += 1
                return apiAttempts == 1
                    ? StubResponse(status: 503, headers: ["Content-Type": "text/html"], body: Data("<html>busy</html>".utf8))
                    : StubResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data(#"{"value":7}"#.utf8))
            }
            if request.url?.path == "/timeout" {
                timeoutAttempts += 1
                if timeoutAttempts == 1 {
                    throw URLError(.timedOut)
                }
                return StubResponse(status: 200, headers: [:], body: Data("ok".utf8))
            }
            return StubResponse(status: 200, headers: [:], body: Data())
        }

        let session = makeSession(sleep: { duration in sleeps.append(duration) })
        let report = try await session.requestJSON(TestPayload.self, path: "/unstable")
        _ = try await session.requestData(path: "/timeout")

        XCTAssertEqual(apiAttempts, 2)
        XCTAssertEqual(report.value, 7)
        XCTAssertEqual(timeoutAttempts, 2)
        XCTAssertEqual(sleeps.values.count, 2)
        XCTAssertGreaterThan(sleeps.values[0], .milliseconds(0))
        XCTAssertEqual(requests.all.filter { $0.url?.path == "/ajax/modalAuth.php" }.count, 1)
    }

    func testLoginRetriesAtMostOnceOnServerError() async throws {
        let requests = RequestRecorder()
        let sleeps = SleepRecorder()
        var loginAttempts = 0
        MockCoralURLProtocol.configure { request in
            requests.append(request)
            switch request.url?.path {
            case "/ajax/modalAuth.php":
                loginAttempts += 1
                return loginAttempts == 1
                    ? StubResponse(status: 503, headers: [:], body: Data("<html>busy</html>".utf8))
                    : StubResponse(status: 200, headers: [:], body: Data(#"{"ACTION":"reload"}"#.utf8))
            case "/restApi/proxyCC4/auth/session":
                return StubResponse(
                    status: 200,
                    headers: [:],
                    body: Data(#"{"success":true,"data":{"expires_in":1799,"access_token":"login-retry-token"}}"#.utf8)
                )
            default:
                return StubResponse(status: 200, headers: [:], body: Data())
            }
        }

        let session = makeSession(sleep: { duration in sleeps.append(duration) })
        _ = try await session.requestData(path: "/private")

        XCTAssertEqual(loginAttempts, 2)
        XCTAssertEqual(sleeps.values.count, 1)
    }

    func testInvalidateForcesFullAuthenticationOnNextRequest() async throws {
        let requests = RequestRecorder()
        MockCoralURLProtocol.configure { request in
            requests.append(request)
            switch request.url?.path {
            case "/ajax/modalAuth.php":
                return StubResponse(status: 200, headers: [:], body: Data(#"{"ACTION":"reload"}"#.utf8))
            case "/restApi/proxyCC4/auth/session":
                return StubResponse(
                    status: 200,
                    headers: [:],
                    body: Data(#"{"success":true,"data":{"expires_in":1799,"access_token":"invalidate-token"}}"#.utf8)
                )
            default:
                return StubResponse(status: 200, headers: [:], body: Data())
            }
        }

        let session = makeSession()
        _ = try await session.requestData(path: "/before")
        await session.invalidate()
        _ = try await session.requestData(path: "/after")

        XCTAssertEqual(requests.all.filter { $0.url?.path == "/" }.count, 2)
        XCTAssertEqual(requests.all.filter { $0.url?.path == "/ajax/modalAuth.php" }.count, 2)
    }

    func testIdleTimeoutExpiresTokenEvenWhenHardExpiryIsFarAway() async throws {
        let requests = RequestRecorder()
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        MockCoralURLProtocol.configure { request in
            requests.append(request)
            switch request.url?.path {
            case "/ajax/modalAuth.php":
                return StubResponse(status: 200, headers: [:], body: Data(#"{"ACTION":"reload"}"#.utf8))
            case "/restApi/proxyCC4/auth/session":
                let count = requests.all.filter { $0.url?.path == "/restApi/proxyCC4/auth/session" }.count
                return StubResponse(
                    status: 200,
                    headers: [:],
                    body: Data(#"{"success":true,"data":{"expires_in":7200,"access_token":"idle-\#(count)"}}"#.utf8)
                )
            default:
                return StubResponse(status: 200, headers: [:], body: Data())
            }
        }

        let session = makeSession(now: { clock.current })
        _ = try await session.requestData(path: "/first")
        clock.advance(by: 901)
        _ = try await session.requestData(path: "/second")

        XCTAssertEqual(requests.all.filter { $0.url?.path == "/" }.count, 2)
    }

    func testHardExpiryIsNotExtendedByFrequentSuccessfulRequests() async throws {
        let requests = RequestRecorder()
        let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
        MockCoralURLProtocol.configure { request in
            requests.append(request)
            switch request.url?.path {
            case "/ajax/modalAuth.php":
                return StubResponse(status: 200, headers: [:], body: Data(#"{"ACTION":"reload"}"#.utf8))
            case "/restApi/proxyCC4/auth/session":
                let count = requests.all.filter { $0.url?.path == "/restApi/proxyCC4/auth/session" }.count
                return StubResponse(
                    status: 200,
                    headers: [:],
                    body: Data(#"{"success":true,"data":{"expires_in":120,"access_token":"hard-\#(count)"}}"#.utf8)
                )
            default:
                return StubResponse(status: 200, headers: [:], body: Data())
            }
        }

        let session = makeSession(now: { clock.current })
        _ = try await session.requestData(path: "/first")
        clock.advance(by: 30)
        _ = try await session.requestData(path: "/second")
        clock.advance(by: 31)
        _ = try await session.requestData(path: "/third")

        XCTAssertEqual(requests.all.filter { $0.url?.path == "/" }.count, 2)
    }

    func testInvalidCredentialsAreNotRetried() async throws {
        let requests = RequestRecorder()
        MockCoralURLProtocol.configure { request in
            requests.append(request)
            if request.url?.path == "/ajax/modalAuth.php" {
                return StubResponse(
                    status: 200,
                    headers: ["Content-Type": "text/html; charset=UTF-8"],
                    body: Data(#"{"TYPE":"ERROR","ERROR_TYPE":"ACCOUNT"}"#.utf8)
                )
            }
            return StubResponse(status: 200, headers: [:], body: Data())
        }

        let session = makeSession()
        do {
            _ = try await session.requestData(path: "/private")
            XCTFail("Expected invalid credentials")
        } catch {
            XCTAssertEqual(error as? CoralError, .invalidCredentials)
        }
        XCTAssertEqual(requests.all.filter { $0.url?.path == "/ajax/modalAuth.php" }.count, 1)
        XCTAssertEqual(requests.all.filter { $0.url?.path == "/restApi/proxyCC4/auth/session" }.count, 0)
    }

    func testCoralJSONStripsLeadingScriptsButRejectsHTML() throws {
        let json = Data(#"{"script":"<script>keep me</script>","value":1}"#.utf8)
        let oneScript = Data("  <script>const zone = () => 'UTC';</script> \n".utf8) + json
        let twoScripts = Data("<SCRIPT async>first()</SCRIPT> <script>second()</script>\n".utf8) + json

        XCTAssertEqual(try CoralJSON.normalize(oneScript), json)
        XCTAssertEqual(try CoralJSON.normalize(twoScripts), json)
        XCTAssertThrowsError(
            try CoralJSON.normalize(Data("<script>setup()</script><html>login</html>".utf8))
        ) { error in
            XCTAssertEqual(error as? CoralError, .invalidResponse)
        }
    }

    private func makeSession(
        cookieStorage: HTTPCookieStorage? = nil,
        now: @escaping () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) },
        sleep: @escaping CoralSession.Sleeper = { _ in }
    ) -> CoralSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = cookieStorage ?? configuration.httpCookieStorage
        configuration.protocolClasses = [MockCoralURLProtocol.self]
        return CoralSession(
            configuration: configuration,
            credentialsStore: MockCredentialsStore(),
            now: now,
            sleep: sleep
        )
    }

    private func makeCookie(domain: String, value: String) -> HTTPCookie {
        HTTPCookie(properties: [
            .domain: domain,
            .path: "/",
            .name: "PHPSESSID",
            .value: value,
            .secure: "TRUE"
        ])!
    }

    private func requestBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return nil
        }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else {
                break
            }
            data.append(buffer, count: count)
        }
        return data
    }
}

private struct StubResponse {
    let status: Int
    let headers: [String: String]
    let body: Data
}

private final class RequestRecorder {
    private let lock = NSLock()
    private var requests: [URLRequest] = []

    var all: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    func append(_ request: URLRequest) {
        lock.lock()
        requests.append(request)
        lock.unlock()
    }
}

private final class SleepRecorder {
    private let lock = NSLock()
    private var durations: [Duration] = []

    var values: [Duration] {
        lock.lock()
        defer { lock.unlock() }
        return durations
    }

    func append(_ duration: Duration) {
        lock.lock()
        durations.append(duration)
        lock.unlock()
    }
}

private final class MutableClock {
    private let lock = NSLock()
    private var date: Date

    init(_ date: Date) {
        self.date = date
    }

    var current: Date {
        lock.lock()
        defer { lock.unlock() }
        return date
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        date = date.addingTimeInterval(interval)
        lock.unlock()
    }
}

private struct TestPayload: Decodable {
    let value: Int
}

private final class MockCredentialsStore: CoralCredentialsStore {
    func save(login: String, password: String) throws {}

    func load() throws -> CoralCredentials? {
        CoralCredentials(login: "user-123", password: "pass-456")
    }

    func delete() throws {}
}

private final class MockCoralURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> StubResponse)?

    static func configure(handler: @escaping (URLRequest) throws -> StubResponse) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.lock()
        let handler = Self.handler
        Self.lock.unlock()

        do {
            guard let handler else {
                throw CoralError.invalidResponse
            }
            let stub = try handler(request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: stub.status,
                httpVersion: "HTTP/1.1",
                headerFields: stub.headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: stub.body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
