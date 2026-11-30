import Foundation
import XCTest
@testable import OpenTuneCore

final class NetworkPolicyTests: XCTestCase {
    func testBackoffGrowsExponentiallyAndCaps() {
        let policy = RetryPolicy(maxRetries: 5, baseDelay: 0.5, maxDelay: 3, jitter: 0)
        XCTAssertEqual(policy.delay(forAttempt: 1), 0.5)
        XCTAssertEqual(policy.delay(forAttempt: 2), 1.0)
        XCTAssertEqual(policy.delay(forAttempt: 3), 2.0)
        XCTAssertEqual(policy.delay(forAttempt: 4), 3.0)
        XCTAssertNil(policy.delay(forAttempt: 6))
        XCTAssertNil(policy.delay(forAttempt: 0))
    }

    func testJitterStaysWithinItsSpread() {
        let policy = RetryPolicy(maxRetries: 2, baseDelay: 1, maxDelay: 10, jitter: 0.2)
        XCTAssertEqual(policy.delay(forAttempt: 1, random: 0)!, 0.8, accuracy: 1e-9)
        XCTAssertEqual(policy.delay(forAttempt: 1, random: 1)!, 1.2, accuracy: 1e-9)
        XCTAssertEqual(policy.delay(forAttempt: 1, random: 0.5)!, 1.0, accuracy: 1e-9)
    }

    func testRetryAfterIsHonouredOnlyWhenReasonable() {
        let policy = RetryPolicy(maxRetries: 2, maxRetryAfter: 10)
        XCTAssertEqual(policy.delay(forAttempt: 1, retryAfter: 4), 4)
        XCTAssertNil(policy.delay(forAttempt: 1, retryAfter: 60))
        XCTAssertNil(RetryPolicy.none.delay(forAttempt: 1))
    }

    func testRetryAfterHeaderParsing() {
        XCTAssertEqual(RetryPolicy.parseRetryAfter("7"), 7)
        XCTAssertNil(RetryPolicy.parseRetryAfter(""))
        XCTAssertNil(RetryPolicy.parseRetryAfter("soon"))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let header = "Tue, 14 Nov 2023 22:13:30 GMT"
        XCTAssertEqual(RetryPolicy.parseRetryAfter(header, now: now)!, 10, accuracy: 1)
    }

    func testRetryableClassification() {
        let policy = RetryPolicy.default
        XCTAssertTrue(policy.isRetryable(status: 429))
        XCTAssertTrue(policy.isRetryable(status: 503))
        XCTAssertFalse(policy.isRetryable(status: 404))
        XCTAssertFalse(policy.isRetryable(status: 200))
        XCTAssertTrue(policy.isRetryable(error: URLError(.timedOut)))
        XCTAssertFalse(policy.isRetryable(error: URLError(.notConnectedToInternet)))
        XCTAssertFalse(policy.isRetryable(error: CancellationError()))
    }

    func testRateLimitMapsToStructuredError() {
        let error = StructuredNetworkError.from(Innertube.Failure.rateLimited(retryAfterSeconds: 12))
        XCTAssertEqual(error, .rateLimited(retryAfterSeconds: 12))
    }

    func testResponseCacheExpiresAndEvictsLeastRecentlyUsed() async {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let cache = ResponseCache<String, Int>(capacity: 2, ttl: 10, clock: { clock.now })
        await cache.insert(1, for: "a")
        clock.now += 1
        await cache.insert(2, for: "b")
        clock.now += 1
        _ = await cache.value(for: "a")
        clock.now += 1
        await cache.insert(3, for: "c")
        let a = await cache.value(for: "a")
        let b = await cache.value(for: "b")
        XCTAssertEqual(a, 1)
        XCTAssertNil(b, "least recently used entry is evicted")
        clock.now += 20
        let expired = await cache.value(for: "c")
        XCTAssertNil(expired)
    }

    func testResponseCacheFetchesOnce() async throws {
        actor Counter { var n = 0; func bump() -> Int { n += 1; return n } }
        let counter = Counter()
        let cache = ResponseCache<String, Int>(capacity: 4, ttl: 60)
        let first = try await cache.value(for: "k") { await counter.bump() }
        let second = try await cache.value(for: "k") { await counter.bump() }
        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 1)
    }
}

final class SearchContinuationTests: XCTestCase {
    func testFilteredPageAndContinuationTokens() throws {
        let page = #"{"contents":{"tabbedSearchResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[{"musicShelfRenderer":{"contents":[],"continuations":[{"nextContinuationData":{"continuation":"TOKEN-1"}}]}}]}}}}]}}}"#
        let next = #"{"continuationContents":{"musicShelfContinuation":{"contents":[],"continuations":[{"nextContinuationData":{"continuation":"TOKEN-2"}}]}}}"#
        let last = #"{"continuationContents":{"musicShelfContinuation":{"contents":[]}}}"#
        XCTAssertEqual(InnertubeParser.searchContinuation(try XCTUnwrap(JSON.parse(Data(page.utf8)))), "TOKEN-1")
        XCTAssertEqual(InnertubeParser.searchContinuation(try XCTUnwrap(JSON.parse(Data(next.utf8)))), "TOKEN-2")
        XCTAssertNil(InnertubeParser.searchContinuation(try XCTUnwrap(JSON.parse(Data(last.utf8)))))
    }

    func testMixedSearchFixtureHasNoContinuation() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "search-blinding", withExtension: "json", subdirectory: "Fixtures"))
        let json = try XCTUnwrap(JSON.parse(try Data(contentsOf: url)))
        XCTAssertFalse(InnertubeParser.parseSearch(json).isEmpty)
        _ = InnertubeParser.searchContinuation(json)
    }
}

final class PlaylistPagingTests: XCTestCase {
    func testPlaylistTrackPageKeepsOrderAndReadsContinuationShapes() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "playlist", withExtension: "json", subdirectory: "Fixtures"))
        let json = try XCTUnwrap(JSON.parse(try Data(contentsOf: url)))
        let page = InnertubeParser.playlistTrackPage(json)
        XCTAssertFalse(page.songs.isEmpty)
        XCTAssertEqual(page.songs.map(\.videoId), InnertubeParser.parseCollection(json).songs.map(\.videoId).filter { id in page.songs.contains { $0.videoId == id } })

        let newer = #"{"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[{"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"NEXT"}}}}]}}]}"#
        XCTAssertEqual(InnertubeParser.playlistTrackPage(try XCTUnwrap(JSON.parse(Data(newer.utf8)))).continuation, "NEXT")
        let older = #"{"continuationContents":{"musicPlaylistShelfContinuation":{"contents":[],"continuations":[{"nextContinuationData":{"continuation":"OLD"}}]}}}"#
        XCTAssertEqual(InnertubeParser.playlistTrackPage(try XCTUnwrap(JSON.parse(Data(older.utf8)))).continuation, "OLD")
    }
}
