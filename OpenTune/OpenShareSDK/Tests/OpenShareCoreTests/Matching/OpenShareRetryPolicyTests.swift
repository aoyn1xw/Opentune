import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import OpenShareCore

final class OpenShareRetryPolicyTests: XCTestCase {
    func testExponentialBackoffWithoutJitter() {
        let policy = OpenShareRetryPolicy(maxRetries: 5, baseDelay: 0.5, maxDelay: 3, jitter: 0)
        XCTAssertEqual(policy.delay(forAttempt: 1), 0.5)
        XCTAssertEqual(policy.delay(forAttempt: 2), 1)
        XCTAssertEqual(policy.delay(forAttempt: 3), 2)
        XCTAssertEqual(policy.delay(forAttempt: 4), 3)
        XCTAssertEqual(policy.delay(forAttempt: 5), 3)
        XCTAssertNil(policy.delay(forAttempt: 6))
        XCTAssertNil(policy.delay(forAttempt: 0))
    }

    func testJitterSpreadsTheDelay() throws {
        let policy = OpenShareRetryPolicy(maxRetries: 3, baseDelay: 1, maxDelay: 8, jitter: 0.2)
        XCTAssertEqual(try XCTUnwrap(policy.delay(forAttempt: 1, random: 0)), 0.8, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(policy.delay(forAttempt: 1, random: 0.5)), 1, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(policy.delay(forAttempt: 1, random: 1)), 1.2, accuracy: 1e-9)
        for _ in 0..<50 {
            let delay = try XCTUnwrap(policy.delay(forAttempt: 2))
            XCTAssertGreaterThanOrEqual(delay, 1.6 - 1e-9)
            XCTAssertLessThanOrEqual(delay, 2.4 + 1e-9)
        }
        XCTAssertEqual(OpenShareRetryPolicy(jitter: 7).jitter, 1)
    }

    func testRetryAfterIsHonouredUpToTheCap() {
        let policy = OpenShareRetryPolicy(maxRetries: 2, maxRetryAfter: 30)
        XCTAssertEqual(policy.delay(forAttempt: 1, retryAfter: 12), 12)
        XCTAssertEqual(policy.delay(forAttempt: 2, retryAfter: 30), 30)
        XCTAssertNil(policy.delay(forAttempt: 1, retryAfter: 31))
        XCTAssertNil(policy.delay(forAttempt: 3, retryAfter: 1))
        XCTAssertEqual(policy.delay(forAttempt: 1, retryAfter: -4), 0)
    }

    func testDefaults() {
        XCTAssertEqual(OpenShareRetryPolicy.default, OpenShareRetryPolicy(maxRetries: 3, baseDelay: 0.5, maxDelay: 8, jitter: 0.2, maxRetryAfter: 30))
        XCTAssertEqual(OpenShareRetryPolicy.none.maxRetries, 0)
        XCTAssertNil(OpenShareRetryPolicy.none.delay(forAttempt: 1))
    }

    func testRetryableErrors() {
        let policy = OpenShareRetryPolicy.default
        XCTAssertTrue(policy.isRetryable(OpenShareError.rateLimited(retryAfterSeconds: nil)))
        XCTAssertTrue(policy.isRetryable(OpenShareError.network("down")))
        XCTAssertFalse(policy.isRetryable(OpenShareError.cancelled))
        XCTAssertFalse(policy.isRetryable(OpenShareError.destination("no")))
        XCTAssertFalse(policy.isRetryable(OpenShareError.notFound("x")))
        XCTAssertFalse(policy.isRetryable(CancellationError()))
        for code in [URLError.Code.timedOut, .networkConnectionLost, .cannotConnectToHost, .badServerResponse] {
            XCTAssertTrue(policy.isRetryable(URLError(code)), "\(code)")
        }
        XCTAssertFalse(policy.isRetryable(URLError(.cancelled)))
        XCTAssertFalse(policy.isRetryable(URLError(.notConnectedToInternet)))
        XCTAssertFalse(policy.isRetryable(URLError(.badURL)))
        struct Other: Error {}
        XCTAssertFalse(policy.isRetryable(Other()))
    }

    func testRetryableStatuses() {
        let policy = OpenShareRetryPolicy.default
        for status in [408, 429, 500, 502, 503, 599] { XCTAssertTrue(policy.isRetryable(status: status), "\(status)") }
        for status in [200, 301, 400, 401, 403, 404, 600] { XCTAssertFalse(policy.isRetryable(status: status), "\(status)") }
    }

    func testParseRetryAfter() throws {
        XCTAssertEqual(OpenShareRetryPolicy.parseRetryAfter("120"), 120)
        XCTAssertEqual(OpenShareRetryPolicy.parseRetryAfter(" 2.5 "), 2.5)
        XCTAssertEqual(OpenShareRetryPolicy.parseRetryAfter("-3"), 0)
        XCTAssertNil(OpenShareRetryPolicy.parseRetryAfter(nil))
        XCTAssertNil(OpenShareRetryPolicy.parseRetryAfter(""))
        XCTAssertNil(OpenShareRetryPolicy.parseRetryAfter("soon"))
        // Wed, 21 Oct 2015 07:28:00 GMT
        let date = Date(timeIntervalSince1970: 1_445_412_480)
        let header = "Wed, 21 Oct 2015 07:28:00 GMT"
        XCTAssertEqual(try XCTUnwrap(OpenShareRetryPolicy.parseRetryAfter(header, now: date.addingTimeInterval(-90))), 90, accuracy: 0.001)
        XCTAssertEqual(OpenShareRetryPolicy.parseRetryAfter(header, now: date.addingTimeInterval(10)), 0)
    }
}
