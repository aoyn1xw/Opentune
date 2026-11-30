import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OpenShareCore

final class OpenShareHTTPClientTests: XCTestCase {
    private let hosts: Set<String> = ["api.example.org"]
    private let url = URL(string: "https://api.example.org/v1/thing")!

    override func setUp() {
        super.setUp()
        ProvidersStubURLProtocol.reset()
    }

    override func tearDown() {
        ProvidersStubURLProtocol.reset()
        super.tearDown()
    }

    private func client(
        retry: OpenShareRetryPolicy = OpenShareRetryPolicy(maxRetries: 3, baseDelay: 0.5, maxDelay: 8, jitter: 0, maxRetryAfter: 30),
        maxConcurrent: Int = 2, sleeps: ProvidersTestBox<[TimeInterval]> = ProvidersTestBox([])
    ) -> OpenShareHTTPClient {
        OpenShareHTTPClient(session: ProvidersStubURLProtocol.session(), retry: retry, maxConcurrentRequests: maxConcurrent) { seconds in
            sleeps.update { $0.append(seconds) }
        }
    }

    func testReturnsSuccessfulResponse() async throws {
        ProvidersStubURLProtocol.install { _ in .json(#"{"ok":true}"#) }
        let result = try await client().send(URLRequest(url: url), allowedHosts: hosts)
        XCTAssertEqual(result.response.statusCode, 200)
        XCTAssertEqual(String(data: result.data, encoding: .utf8), #"{"ok":true}"#)
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 1)
    }

    func testRetriesServerErrorsWithExponentialBackoff() async throws {
        let calls = ProvidersTestBox(0)
        ProvidersStubURLProtocol.install { _ in
            let n = calls.update { value -> Int in value += 1; return value }
            return n < 3 ? .json("{}", status: 503) : .json(#"{"ok":true}"#)
        }
        let sleeps = ProvidersTestBox<[TimeInterval]>([])
        let result = try await client(sleeps: sleeps).send(URLRequest(url: url), allowedHosts: hosts)
        XCTAssertEqual(result.response.statusCode, 200)
        XCTAssertEqual(calls.value, 3)
        XCTAssertEqual(sleeps.value, [0.5, 1.0])
    }

    func testReturnsFinalServerErrorWhenRetriesRunOut() async throws {
        ProvidersStubURLProtocol.install { _ in .json("{}", status: 500) }
        let sleeps = ProvidersTestBox<[TimeInterval]>([])
        let policy = OpenShareRetryPolicy(maxRetries: 2, baseDelay: 0.5, maxDelay: 8, jitter: 0)
        let result = try await client(retry: policy, sleeps: sleeps).send(URLRequest(url: url), allowedHosts: hosts)
        XCTAssertEqual(result.response.statusCode, 500)
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 3)
        XCTAssertEqual(sleeps.value.count, 2)
    }

    func testDoesNotRetryClientErrors() async throws {
        ProvidersStubURLProtocol.install { _ in .json("{}", status: 404) }
        let result = try await client().send(URLRequest(url: url), allowedHosts: hosts)
        XCTAssertEqual(result.response.statusCode, 404)
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 1)
    }

    func testRetriesTransientTransportErrors() async throws {
        let calls = ProvidersTestBox(0)
        ProvidersStubURLProtocol.install { _ in
            let n = calls.update { value -> Int in value += 1; return value }
            if n == 1 { throw URLError(.timedOut) }
            return .json("{}")
        }
        let sleeps = ProvidersTestBox<[TimeInterval]>([])
        let result = try await client(sleeps: sleeps).send(URLRequest(url: url), allowedHosts: hosts)
        XCTAssertEqual(result.response.statusCode, 200)
        XCTAssertEqual(sleeps.value, [0.5])
    }

    func testTransportFailureBecomesNetworkErrorWithoutTheURL() async {
        ProvidersStubURLProtocol.install { _ in throw URLError(.notConnectedToInternet) }
        let error = await providersAssertThrows(try await client().send(URLRequest(url: url), allowedHosts: hosts))
        guard case let .network(message)? = error else { return XCTFail("Expected .network, got \(String(describing: error))") }
        XCTAssertFalse(message.contains("api.example.org"))
    }

    func testWaitsOutShortRetryAfter() async throws {
        let calls = ProvidersTestBox(0)
        ProvidersStubURLProtocol.install { _ in
            let n = calls.update { value -> Int in value += 1; return value }
            return n == 1 ? .json("{}", status: 429, headers: ["Retry-After": "7"]) : .json("{}")
        }
        let sleeps = ProvidersTestBox<[TimeInterval]>([])
        let result = try await client(sleeps: sleeps).send(URLRequest(url: url), allowedHosts: hosts)
        XCTAssertEqual(result.response.statusCode, 200)
        XCTAssertEqual(sleeps.value, [7])
    }

    func testLongRetryAfterThrowsRateLimitedWithoutWaiting() async {
        ProvidersStubURLProtocol.install { _ in .json("{}", status: 429, headers: ["Retry-After": "120"]) }
        let sleeps = ProvidersTestBox<[TimeInterval]>([])
        let error = await providersAssertThrows(try await client(sleeps: sleeps).send(URLRequest(url: url), allowedHosts: hosts))
        XCTAssertEqual(error, .rateLimited(retryAfterSeconds: 120))
        XCTAssertEqual(sleeps.value, [])
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 1)
    }

    func testRateLimitWithoutHeaderBacksOffThenGivesUp() async {
        ProvidersStubURLProtocol.install { _ in .json("{}", status: 429) }
        let sleeps = ProvidersTestBox<[TimeInterval]>([])
        let policy = OpenShareRetryPolicy(maxRetries: 2, baseDelay: 1, maxDelay: 8, jitter: 0)
        let error = await providersAssertThrows(try await client(retry: policy, sleeps: sleeps).send(URLRequest(url: url), allowedHosts: hosts))
        XCTAssertEqual(error, .rateLimited(retryAfterSeconds: nil))
        XCTAssertEqual(sleeps.value, [1, 2])
    }

    func testRefusesHostsOutsideTheAllowList() async {
        ProvidersStubURLProtocol.install { _ in .json("{}") }
        for raw in ["https://evil.example/v1/thing", "https://api.example.org.evil.example/x", "https://api.example.org@evil.example/x"] {
            let error = await providersAssertThrows(try await client().send(URLRequest(url: URL(string: raw)!), allowedHosts: hosts))
            guard case .invalidURL? = error else { return XCTFail("Expected .invalidURL for \(raw)") }
        }
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 0)
    }

    func testRefusesInsecureAndOddRequests() async {
        ProvidersStubURLProtocol.install { _ in .json("{}") }
        for raw in ["http://api.example.org/v1/thing", "https://api.example.org:8443/v1", "https://user:pw@api.example.org/v1", "ftp://api.example.org/x"] {
            let error = await providersAssertThrows(try await client().send(URLRequest(url: URL(string: raw)!), allowedHosts: hosts))
            guard case .invalidURL? = error else { return XCTFail("Expected .invalidURL for \(raw)") }
        }
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 0)
    }

    func testAllowListIsCaseInsensitive() async throws {
        ProvidersStubURLProtocol.install { _ in .json("{}") }
        let result = try await client().send(URLRequest(url: URL(string: "https://API.Example.org/v1")!), allowedHosts: ["Api.Example.Org"])
        XCTAssertEqual(result.response.statusCode, 200)
    }

    func testRedirectResponsesAreReturnedNotFollowed() async throws {
        ProvidersStubURLProtocol.install { _ in .redirect("https://evil.example/steal") }
        let result = try await client().send(URLRequest(url: url), allowedHosts: hosts)
        XCTAssertEqual(result.response.statusCode, 302)
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 1)
    }

    func testCancelledBackoffSurfacesAsCancellation() async {
        ProvidersStubURLProtocol.install { _ in .json("{}", status: 503) }
        let client = OpenShareHTTPClient(session: ProvidersStubURLProtocol.session(), retry: .default) { _ in throw CancellationError() }
        do {
            _ = try await client.send(URLRequest(url: url), allowedHosts: hosts)
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testNeverRunsMoreThanTheConfiguredNumberOfRequestsAtOnce() async throws {
        let inFlight = ProvidersTestBox((current: 0, peak: 0))
        ProvidersStubURLProtocol.install { _ in
            inFlight.update { state in
                state.current += 1
                state.peak = max(state.peak, state.current)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.04) { inFlight.update { $0.current -= 1 } }
            return ProvidersStubURLProtocol.Stub(status: 200, body: Data("{}".utf8), delay: 0.05)
        }
        let client = client(maxConcurrent: 2)
        let url = url
        let hosts = hosts
        try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<8 {
                group.addTask { try await client.send(URLRequest(url: url), allowedHosts: hosts).response.statusCode }
            }
            for try await status in group { XCTAssertEqual(status, 200) }
        }
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 8)
        XCTAssertLessThanOrEqual(inFlight.value.peak, 2)
        XCTAssertGreaterThanOrEqual(inFlight.value.peak, 1)
    }

    // MARK: fetch

    func testFetchReturnsSmallBodies() async throws {
        let body = Data(repeating: 7, count: 512)
        ProvidersStubURLProtocol.install { _ in ProvidersStubURLProtocol.Stub(status: 200, headers: ["Content-Type": "image/jpeg"], body: body) }
        let data = try await client().fetch(URL(string: "https://images.example.org/cover.jpg")!, maxBytes: 512, allowedHostSuffixes: ["example.org"])
        XCTAssertEqual(data, body)
        let request = try XCTUnwrap(ProvidersStubURLProtocol.requests.first)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
    }

    func testFetchRejectsBodiesOverTheLimit() async {
        ProvidersStubURLProtocol.install { _ in ProvidersStubURLProtocol.Stub(status: 200, body: Data(repeating: 1, count: 2_000)) }
        let error = await providersAssertThrows(try await client().fetch(URL(string: "https://images.example.org/cover.jpg")!, maxBytes: 1_000, allowedHostSuffixes: ["example.org"]))
        XCTAssertEqual(error, .fileTooLarge(limitBytes: 1_000))
    }

    func testFetchRejectsDeclaredLengthOverTheLimit() async {
        ProvidersStubURLProtocol.install { _ in
            ProvidersStubURLProtocol.Stub(status: 200, headers: ["Content-Length": "5000"], body: Data(repeating: 1, count: 5_000))
        }
        let error = await providersAssertThrows(try await client().fetch(URL(string: "https://images.example.org/cover.jpg")!, maxBytes: 100, allowedHostSuffixes: ["example.org"]))
        XCTAssertEqual(error, .fileTooLarge(limitBytes: 100))
    }

    func testFetchIsHTTPSOnly() async {
        ProvidersStubURLProtocol.install { _ in .json("{}") }
        for raw in ["http://images.example.org/cover.jpg", "file:///etc/passwd", "https://user:pw@images.example.org/a.jpg", "https://127.0.0.1/a.jpg"] {
            let error = await providersAssertThrows(try await client().fetch(URL(string: raw)!, maxBytes: 1_000))
            guard case .invalidURL? = error else { return XCTFail("Expected .invalidURL for \(raw)") }
        }
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 0)
    }

    func testFetchOnlyReturnsSuccessfulResponses() async {
        ProvidersStubURLProtocol.install { _ in .json("nope", status: 404) }
        let missing = await providersAssertThrows(try await client().fetch(URL(string: "https://images.example.org/cover.jpg")!, maxBytes: 1_000, allowedHostSuffixes: ["example.org"]))
        XCTAssertEqual(missing, .notFound("The file"))
        ProvidersStubURLProtocol.install { _ in .json("nope", status: 500) }
        let failed = await providersAssertThrows(try await client().fetch(URL(string: "https://images.example.org/cover.jpg")!, maxBytes: 1_000, allowedHostSuffixes: ["example.org"]))
        guard case .network? = failed else { return XCTFail("Expected .network") }
    }

    func testFetchFollowsSecureRedirectsAndRefusesDowngrades() async throws {
        ProvidersStubURLProtocol.install { request in
            switch request.url?.absoluteString {
            case "https://images.example.org/a.jpg": return .redirect("https://cdn.example.org/b.jpg")
            case "https://cdn.example.org/b.jpg": return ProvidersStubURLProtocol.Stub(status: 200, body: Data("img".utf8))
            case "https://images.example.org/down.jpg": return .redirect("http://cdn.example.org/b.jpg")
            default: return .json("", status: 404)
            }
        }
        let data = try await client().fetch(URL(string: "https://images.example.org/a.jpg")!, maxBytes: 100, allowedHostSuffixes: ["example.org"])
        XCTAssertEqual(data, Data("img".utf8))
        let error = await providersAssertThrows(try await client().fetch(URL(string: "https://images.example.org/down.jpg")!, maxBytes: 100, allowedHostSuffixes: ["example.org"]))
        guard case .invalidURL? = error else { return XCTFail("Expected .invalidURL") }
        XCTAssertTrue(ProvidersStubURLProtocol.requests.allSatisfy { $0.url?.scheme == "https" })
    }

    func testFetchRefusesHostsOutsideTheArtworkAllowlist() async {
        ProvidersStubURLProtocol.install { _ in .json("{}") }
        let error = await providersAssertThrows(try await client().fetch(URL(string: "https://images.example.org/cover.jpg")!, maxBytes: 1_000))
        guard case .invalidURL? = error else { return XCTFail("Expected .invalidURL") }
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 0, "a refused host is never requested")
    }

    func testFetchAllowsArtworkHosts() async throws {
        let body = Data(repeating: 7, count: 64)
        ProvidersStubURLProtocol.install { _ in ProvidersStubURLProtocol.Stub(status: 200, body: body) }
        for host in ["https://i.scdn.co/image/abc", "https://is1-ssl.mzstatic.com/image/thumb/x/600x600bb.jpg"] {
            let data = try await client().fetch(URL(string: host)!, maxBytes: 1_000)
            XCTAssertEqual(data, body)
        }
    }

    func testFetchRefusesRedirectToDisallowedHost() async {
        ProvidersStubURLProtocol.install { request in
            switch request.url?.absoluteString {
            case "https://i.scdn.co/a.jpg": return .redirect("https://evil.example.org/b.jpg")
            case "https://evil.example.org/b.jpg": return ProvidersStubURLProtocol.Stub(status: 200, body: Data("img".utf8))
            default: return .json("", status: 404)
            }
        }
        let error = await providersAssertThrows(try await client().fetch(URL(string: "https://i.scdn.co/a.jpg")!, maxBytes: 100))
        guard case .invalidURL? = error else { return XCTFail("Expected .invalidURL") }
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 1, "the redirect target is never requested")
    }
}
