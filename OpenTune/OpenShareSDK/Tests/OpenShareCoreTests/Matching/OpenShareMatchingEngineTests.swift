import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import OpenShareCore

private let weeknd = mtCatalog("bl", "Blinding Lights", ["The Weeknd"], 200_000, album: "After Hours")
private let weekndQuery = "Blinding Lights The Weeknd"

/** A catalog entry that is the exact recording of whatever the query's track is. */
private let echoCatalog: @Sendable (OpenShareCatalogQuery) -> [OpenShareCatalogTrack] = { query in
    [mtCatalog("id-\(query.track.title)", query.track.title, query.track.artists.map(\.name), query.track.durationMs)]
}

private struct AdapterFailure: Error, LocalizedError {
    var errorDescription: String? { "Adapter exploded" }
}

/** A clock tests can move. */
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_000_000)

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}

final class OpenShareMatchingEngineTests: XCTestCase {
    private func track(_ id: String = "t", ms: Int64? = 200_040) -> OpenShareTrack {
        mtTrack("Blinding Lights", ["The Weeknd"], ms: ms, id: id)
    }

    private func engine(
        _ catalog: MTFakeCatalog, limit: Int = 4, retry: OpenShareRetryPolicy = .none, slept: MTRecorder<TimeInterval>? = nil
    ) -> OpenShareMatchingEngine {
        OpenShareMatchingEngine(catalog: catalog, maxConcurrentSearches: limit, retry: retry, sleep: { slept?.record($0) })
    }

    // MARK: - Queries

    func testQueriesForTrack() {
        XCTAssertEqual(OpenShareMatchingEngine.queries(for: track()), ["Blinding Lights The Weeknd"])
        XCTAssertEqual(
            OpenShareMatchingEngine.queries(for: mtTrack("Song (feat. Guest) [Live]", ["Main", "Guest"])),
            ["Song live Main", "Song (feat. Guest) [Live] Main, Guest"]
        )
        XCTAssertEqual(
            OpenShareMatchingEngine.queries(for: mtTrack("Don't Stop Me Now - Remastered 2011", ["Queen"])),
            ["Don't Stop Me Now Queen", "Don't Stop Me Now - Remastered 2011 Queen"]
        )
        // Version flags the source states go into the query too.
        XCTAssertEqual(
            OpenShareMatchingEngine.queries(for: mtTrack("Song", ["Main"], version: [.acoustic, .remaster])),
            ["Song acoustic Main", "Song Main"]
        )
        XCTAssertEqual(OpenShareMatchingEngine.queries(for: mtTrack("  Song   Title ", [])), ["Song Title"])
        XCTAssertEqual(OpenShareMatchingEngine.queries(for: mtTrack("夜に駆ける", ["YOASOBI"])), ["夜に駆ける YOASOBI"])
        XCTAssertEqual(OpenShareMatchingEngine.queries(for: mtTrack("  ", ["Main"])), [])
        for title in ["A", "A (Live) [Remix] - Radio Edit feat. B", "A | Topic"] {
            XCTAssertLessThanOrEqual(OpenShareMatchingEngine.queries(for: mtTrack(title, ["X", "Y"])).count, 2)
        }
    }

    func testOneSearchWhenTheFirstIsAccepted() async throws {
        let catalog = MTFakeCatalog(always: [mtCatalog("live", "Blinding Lights (Live)", ["The Weeknd"], 200_000), weeknd])
        let source = mtTrack("Blinding Lights (Official Audio)", ["The Weeknd", "Someone"], ms: 200_040)
        let result = try await engine(catalog).match(source)
        XCTAssertEqual(result.classification, .exact)
        XCTAssertEqual(result.accepted?.id, "bl")
        XCTAssertEqual(result.candidates.map(\.id), ["bl", "live"])
        let queries = await catalog.queries
        XCTAssertEqual(queries, [weekndQuery])
    }

    func testSecondSearchOnlyWhenNothingIsAccepted() async throws {
        let raw = "Song (feat. Guest) [Live] Main, Guest"
        let found = mtCatalog("s", "Song (Live)", ["Main", "Guest"], 180_000)
        let catalog = MTFakeCatalog(results: [raw: [found]])
        let result = try await engine(catalog).match(mtTrack("Song (feat. Guest) [Live]", ["Main", "Guest"], ms: 180_000))
        XCTAssertEqual(result.classification, .exact)
        XCTAssertEqual(result.accepted?.id, "s")
        XCTAssertTrue(result.candidates[0].reasons.contains("Featured artists match"), "\(result.candidates[0].reasons)")
        let queries = await catalog.queries
        XCTAssertEqual(queries, ["Song live Main", raw])
    }

    func testNothingFoundIsUnmatchedAfterAtMostTwoSearches() async throws {
        let catalog = MTFakeCatalog()
        let result = try await engine(catalog).match(mtTrack("Song (feat. Guest) [Live]", ["Main", "Guest"]))
        XCTAssertEqual(result.classification, .unmatched)
        XCTAssertTrue(result.candidates.isEmpty)
        let count = await catalog.searchCount
        XCTAssertEqual(count, 2)
    }

    func testQueryCarriesTheTrackAndALimit() async throws {
        let seen = MTRecorder<OpenShareCatalogQuery>()
        let catalog = MTFakeCatalog(fallback: { query in
            seen.record(query)
            return [weeknd]
        })
        let source = track("carried")
        _ = try await engine(catalog).match(source)
        XCTAssertEqual(seen.values.count, 1)
        XCTAssertEqual(seen.values.first?.track, source)
        XCTAssertEqual(seen.values.first?.text, weekndQuery)
        XCTAssertGreaterThanOrEqual(seen.values.first?.limit ?? 0, OpenShareMatchingPolicy.default.maxCandidates)
    }

    func testQueryPlansIncludeISRCAndAlbum() {
        let source = mtTrack("Blinding Lights", ["The Weeknd"], album: "After Hours", isrc: "USUG11904206")
        let plans = OpenShareMatchingEngine.queryPlans(for: source)
        // The raw fallback duplicates the primary text query, so it is dropped.
        XCTAssertEqual(plans.map(\.text), ["Blinding Lights The Weeknd", "USUG11904206", "Blinding Lights The Weeknd After Hours"])
        XCTAssertEqual(plans.map(\.kind), [.text, .isrc, .titleArtistAlbum])
        XCTAssertTrue(plans.allSatisfy { $0.track == source })
        XCTAssertEqual(OpenShareMatchingEngine.queries(for: source), plans.map(\.text))
        // Without an ISRC or an album there is just the text query.
        XCTAssertEqual(OpenShareMatchingEngine.queryPlans(for: track()).map(\.kind), [.text])
        // The ISRC is normalized, and an empty album adds no plan.
        let bare = mtTrack("Song", ["Main"], album: "", isrc: "usug11904206")
        XCTAssertEqual(OpenShareMatchingEngine.queryPlans(for: bare).map(\.text), ["Song Main", "USUG11904206"])
        XCTAssertEqual(OpenShareMatchingEngine.queryPlans(for: bare).map(\.kind), [.text, .isrc])
    }

    func testResultsOfBothSearchesAreMergedWithoutDuplicates() async throws {
        let live = mtCatalog("live", "Song (Live at Home)", ["Main"], 200_000)
        let other = mtCatalog("other", "Song (Live in Paris)", ["Main"], 260_000)
        let catalog = MTFakeCatalog(results: ["Song Main": [live], "Song (Official Audio) Main": [live, other]])
        let result = try await engine(catalog).match(mtTrack("Song (Official Audio)", ["Main"], ms: 200_000))
        XCTAssertEqual(result.classification, .ambiguous)
        XCTAssertEqual(result.candidates.map(\.id), ["live"])
        // The 60 s-longer cut is rejected as the wrong recording, not kept for review.
        XCTAssertEqual(result.rejected.map(\.id), ["other"])
    }

    // MARK: - Progress callbacks

    func testProgressCallbacks() async throws {
        let catalog = MTFakeCatalog(always: [weeknd])
        let engine = engine(catalog)
        let events = MTRecorder<String>()
        _ = try await engine.match(track("a"), onSearchStarted: { events.record("search") }, onScoring: { events.record("score") })
        XCTAssertEqual(events.values, ["search", "score"])
        // From the cache: nothing is searched, results are still scored.
        let cached = MTRecorder<String>()
        _ = try await engine.match(track("b"), onSearchStarted: { cached.record("search") }, onScoring: { cached.record("score") })
        XCTAssertEqual(cached.values, ["score"])
        // Two searches still report each stage once.
        let twice = MTRecorder<String>()
        let none = MTFakeCatalog()
        _ = try await self.engine(none).match(
            mtTrack("Song (Live)", ["Main", "Guest"]), onSearchStarted: { twice.record("search") }, onScoring: { twice.record("score") }
        )
        XCTAssertEqual(twice.values, ["search", "score"])
        // Nothing is reported for a track that can't be matched at all.
        let unsupported = MTRecorder<String>()
        _ = try await engine.match(mtTrack("", ["X"]), onSearchStarted: { unsupported.record("search") }, onScoring: { unsupported.record("score") })
        XCTAssertEqual(unsupported.values, [])
    }

    func testSearchStartedWaitsForAConcurrencySlot() async throws {
        let catalog = MTFakeCatalog(delay: { $0.hasPrefix("First") ? 300_000_000 : 0 }, fallback: echoCatalog)
        let engine = engine(catalog, limit: 1)
        let events = MTRecorder<String>()
        let first = Task { try await engine.match(mtTrack("First", ["A"], ms: 1_000), onSearchStarted: { events.record("first") }) }
        try await Task.sleep(nanoseconds: 60_000_000)
        let second = Task { try await engine.match(mtTrack("Second", ["B"], ms: 1_000), onSearchStarted: { events.record("second") }) }
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(events.values, ["first"])
        _ = try await first.value
        _ = try await second.value
        XCTAssertEqual(events.values, ["first", "second"])
    }

    // MARK: - De-duplication and cache

    func testConcurrentIdenticalTracksShareOneSearch() async throws {
        let catalog = MTFakeCatalog(always: [weeknd], delayNanoseconds: 80_000_000)
        let engine = engine(catalog)
        let started = MTRecorder<Int>()
        let results = try await withThrowingTaskGroup(of: OpenShareMatchResult.self) { group in
            for index in 0..<12 {
                let source = track("dup-\(index)")
                group.addTask { try await engine.match(source, onSearchStarted: { started.record(index) }) }
            }
            var all: [OpenShareMatchResult] = []
            for try await result in group { all.append(result) }
            return all
        }
        XCTAssertEqual(results.count, 12)
        XCTAssertTrue(results.allSatisfy { $0.classification == .exact && $0.accepted?.id == "bl" })
        let queries = await catalog.queries
        XCTAssertEqual(queries, [weekndQuery])
        // Every waiter hears that the shared search began.
        XCTAssertEqual(started.values.sorted(), Array(0..<12))
    }

    func testRepeatedTrackHitsTheCache() async throws {
        let catalog = MTFakeCatalog(always: [weeknd])
        let engine = engine(catalog)
        let first = try await engine.match(track("a"))
        let second = try await engine.match(track("b"))
        // Same search text in another case and spacing.
        let third = try await engine.match(mtTrack("blinding  lights", ["the weeknd"], ms: 200_040, id: "c"))
        XCTAssertEqual(first, second)
        XCTAssertEqual(third.accepted?.id, "bl")
        var count = await catalog.searchCount
        XCTAssertEqual(count, 1)
        await engine.clearCache()
        _ = try await engine.match(track("d"))
        count = await catalog.searchCount
        XCTAssertEqual(count, 2)
    }

    func testSearchesForDifferentISRCsAreNotShared() async throws {
        // An adapter may search by the query track's ISRC, so its results belong to that ISRC.
        let catalog = MTFakeCatalog(fallback: { query in
            [mtCatalog("for-\(query.track.isrc ?? "none")", "Blinding Lights", ["The Weeknd"], 200_000, isrc: query.track.isrc)]
        })
        let engine = engine(catalog)
        let single = try await engine.match(mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040, isrc: "USUG11904206", id: "1"))
        let album = try await engine.match(mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040, isrc: "USUG12000001", id: "2"))
        let again = try await engine.match(mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040, isrc: "US-UG1-19-04206", id: "3"))
        XCTAssertEqual(single.accepted?.id, "for-USUG11904206")
        XCTAssertEqual(album.accepted?.id, "for-USUG12000001")
        XCTAssertEqual(again.accepted?.id, "for-USUG11904206")
        let count = await catalog.searchCount
        XCTAssertEqual(count, 2)
    }

    func testCacheExpiresAfterItsLifetime() async throws {
        let catalog = MTFakeCatalog(always: [weeknd])
        let clock = TestClock()
        let engine = OpenShareMatchingEngine(
            catalog: catalog, policy: .default, maxConcurrentSearches: 4, retry: .none, sleep: { _ in }, cacheCapacity: 1_000,
            cacheTTL: 3_600, now: { clock.now }
        )
        _ = try await engine.match(track("a"))
        clock.advance(3_599)
        _ = try await engine.match(track("b"))
        var count = await catalog.searchCount
        XCTAssertEqual(count, 1)
        clock.advance(2)
        _ = try await engine.match(track("c"))
        count = await catalog.searchCount
        XCTAssertEqual(count, 2)
    }

    func testCacheIsBounded() {
        var cache = OpenShareSearchCache(capacity: 10, ttl: 100)
        let now = Date(timeIntervalSince1970: 0)
        for index in 0..<10 { cache.insert(OpenShareCatalogPage(tracks: [weeknd]), for: "k\(index)", now: now) }
        XCTAssertEqual(cache.count, 10)
        // Touch k0 so it is the most recently used.
        XCTAssertNotNil(cache.value(for: "k0", now: now))
        for index in 10..<200 { cache.insert(OpenShareCatalogPage(tracks: [weeknd]), for: "k\(index)", now: now) }
        XCTAssertLessThanOrEqual(cache.count, 10)
        XCTAssertNotNil(cache.value(for: "k199", now: now))
        XCTAssertNil(cache.value(for: "k1", now: now))
        // Expired entries are dropped on lookup and make room first.
        XCTAssertNil(cache.value(for: "k199", now: now.addingTimeInterval(101)))
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(OpenShareSearchCache(capacity: 0, ttl: 1).capacity, 1)
    }

    func testFailedSearchIsNotCached() async throws {
        let catalog = MTFakeCatalog(always: [weeknd], failures: [OpenShareError.destination("broken")])
        let engine = engine(catalog)
        do {
            _ = try await engine.match(track("a"))
            XCTFail("expected an error")
        } catch let error as OpenShareError {
            XCTAssertEqual(error, .destination("broken"))
        }
        let result = try await engine.match(track("b"))
        XCTAssertEqual(result.accepted?.id, "bl")
        let count = await catalog.searchCount
        XCTAssertEqual(count, 2)
    }

    func testDuplicateSourceTracksEachGetTheirOwnResult() async throws {
        let catalog = MTFakeCatalog(always: [weeknd], delayNanoseconds: 20_000_000)
        let engine = engine(catalog)
        let same = track("same-id")
        async let first = engine.match(same)
        async let second = engine.match(same)
        async let third = engine.match(same)
        let results = try await [first, second, third]
        let later = try await engine.match(same)
        for result in results + [later] {
            XCTAssertEqual(result.classification, .exact)
            XCTAssertEqual(result.accepted?.id, "bl")
            XCTAssertEqual(result.candidates.map(\.id), ["bl"])
        }
        let count = await catalog.searchCount
        XCTAssertEqual(count, 1)
    }

    // MARK: - Concurrency

    func testConcurrencyIsBounded() async throws {
        let catalog = MTFakeCatalog(delay: { _ in 10_000_000 }, fallback: echoCatalog)
        let engine = engine(catalog, limit: 3)
        try await withThrowingTaskGroup(of: OpenShareMatchResult.self) { group in
            for index in 0..<50 {
                group.addTask { try await engine.match(mtTrack("Song \(index)", ["Artist"], ms: 180_000, id: "\(index)")) }
            }
            for try await result in group {
                XCTAssertEqual(result.classification, .exact)
            }
        }
        let maxInFlight = await catalog.maxInFlight
        let count = await catalog.searchCount
        XCTAssertLessThanOrEqual(maxInFlight, 3)
        XCTAssertGreaterThan(maxInFlight, 1)
        XCTAssertEqual(count, 50)
    }

    func testLimiterIsFIFOAndCancellationSafe() async throws {
        let limiter = OpenShareSearchLimiter(limit: 2)
        try await limiter.acquire()
        try await limiter.acquire()
        var free = await limiter.freeSlots
        XCTAssertEqual(free, 0)
        let order = MTRecorder<Int>()
        let waiterA = Task { try await limiter.acquire(); order.record(1) }
        try await Task.sleep(nanoseconds: 20_000_000)
        let cancelled = Task { try await limiter.acquire(); order.record(2) }
        try await Task.sleep(nanoseconds: 20_000_000)
        let waiterB = Task { try await limiter.acquire(); order.record(3) }
        try await Task.sleep(nanoseconds: 20_000_000)
        cancelled.cancel()
        await mtAssertThrowsCancellation { try await cancelled.value }
        await limiter.release()
        try await waiterA.value
        await limiter.release()
        try await waiterB.value
        XCTAssertEqual(order.values, [1, 3])
        await limiter.release()
        await limiter.release()
        // Extra releases never grow the limit.
        await limiter.release()
        free = await limiter.freeSlots
        XCTAssertEqual(free, 2)
        XCTAssertEqual(OpenShareSearchLimiter(limit: 0).limit, 1)
    }

    // MARK: - Retry

    func testRetriesNetworkErrorThenSucceeds() async throws {
        let catalog = MTFakeCatalog(always: [weeknd], failures: [OpenShareError.network("down"), URLError(.timedOut)])
        let slept = MTRecorder<TimeInterval>()
        let engine = engine(catalog, retry: OpenShareRetryPolicy(maxRetries: 3, baseDelay: 0.5, maxDelay: 8, jitter: 0), slept: slept)
        let result = try await engine.match(track())
        XCTAssertEqual(result.accepted?.id, "bl")
        let count = await catalog.searchCount
        XCTAssertEqual(count, 3)
        XCTAssertEqual(slept.values, [0.5, 1])
    }

    func testRateLimitRetryAfterIsHonoured() async throws {
        let failures: [any Error] = [OpenShareError.rateLimited(retryAfterSeconds: 7), OpenShareError.rateLimited(retryAfterSeconds: nil)]
        let catalog = MTFakeCatalog(always: [weeknd], failures: failures)
        let slept = MTRecorder<TimeInterval>()
        let engine = engine(catalog, retry: OpenShareRetryPolicy(maxRetries: 3, baseDelay: 0.5, maxDelay: 8, jitter: 0, maxRetryAfter: 30), slept: slept)
        let started = Date()
        let result = try await engine.match(track())
        XCTAssertEqual(result.classification, .exact)
        // The requested wait, then plain backoff for a limit without one; nothing was really waited.
        XCTAssertEqual(slept.values, [7, 1])
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        let count = await catalog.searchCount
        XCTAssertEqual(count, 3)
    }

    func testRetryAfterBeyondTheCapIsNotWaitedOut() async throws {
        let catalog = MTFakeCatalog(always: [weeknd], failures: [OpenShareError.rateLimited(retryAfterSeconds: 600)])
        let slept = MTRecorder<TimeInterval>()
        let engine = engine(catalog, retry: .default, slept: slept)
        do {
            _ = try await engine.match(track())
            XCTFail("expected an error")
        } catch let error as OpenShareError {
            XCTAssertEqual(error, .rateLimited(retryAfterSeconds: 600))
        }
        XCTAssertEqual(slept.values, [])
        let count = await catalog.searchCount
        XCTAssertEqual(count, 1)
    }

    func testGivesUpAfterMaxRetries() async throws {
        let catalog = MTFakeCatalog(always: [weeknd], failures: Array(repeating: URLError(.timedOut), count: 5))
        let slept = MTRecorder<TimeInterval>()
        let engine = engine(catalog, retry: OpenShareRetryPolicy(maxRetries: 2, baseDelay: 0.25, jitter: 0), slept: slept)
        do {
            _ = try await engine.match(track())
            XCTFail("expected an error")
        } catch let error as OpenShareError {
            guard case .network = error else { return XCTFail("expected .network, got \(error)") }
        }
        let count = await catalog.searchCount
        XCTAssertEqual(count, 3)
        XCTAssertEqual(slept.values, [0.25, 0.5])
    }

    func testPermanentErrorsAreNotRetriedAndAreWrapped() async throws {
        let cases: [(any Error, OpenShareError)] = [
            (OpenShareError.destination("Catalog is closed"), .destination("Catalog is closed")),
            (AdapterFailure(), .destination("Adapter exploded")),
            (URLError(.notConnectedToInternet), OpenShareError.wrap(URLError(.notConnectedToInternet))),
        ]
        for (thrown, expected) in cases {
            let catalog = MTFakeCatalog(always: [weeknd], failures: [thrown])
            let slept = MTRecorder<TimeInterval>()
            do {
                _ = try await engine(catalog, retry: .default, slept: slept).match(track())
                XCTFail("expected an error")
            } catch let error as OpenShareError {
                XCTAssertEqual(error, expected)
            }
            let count = await catalog.searchCount
            XCTAssertEqual(count, 1, "\(thrown)")
            XCTAssertEqual(slept.values, [])
        }
    }

    func testEveryWaiterOfAFailedSharedSearchGetsTheError() async throws {
        let failing = MTFakeCatalog(always: [], failures: [OpenShareError.destination("nope")])
        let engine = engine(failing)
        let (a, b) = (track("a"), track("b"))
        let tasks = [Task { try await engine.match(a) }, Task { try await engine.match(b) }]
        var failures = 0
        var successes = 0
        for task in tasks {
            switch await task.result {
            case .success: successes += 1
            case let .failure(error):
                XCTAssertEqual(error as? OpenShareError, .destination("nope"))
                failures += 1
            }
        }
        // Either both shared the failed request, or the second searched again and found nothing.
        XCTAssertGreaterThanOrEqual(failures, 1)
        XCTAssertEqual(failures + successes, 2)
    }

    // MARK: - Cancellation

    func testCancellationThrowsPromptly() async throws {
        let catalog = MTFakeCatalog(always: [weeknd], delayNanoseconds: 20_000_000_000)
        let engine = engine(catalog)
        let source = track()
        let task = Task { try await engine.match(source) }
        try await Task.sleep(nanoseconds: 50_000_000)
        let started = Date()
        task.cancel()
        await mtAssertThrowsCancellation { try await task.value }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testAlreadyCancelledTaskDoesNotSearch() async throws {
        let catalog = MTFakeCatalog(always: [weeknd])
        let engine = engine(catalog)
        let source = track()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await engine.match(source)
        }
        await mtAssertThrowsCancellation { try await task.value }
        let count = await catalog.searchCount
        XCTAssertEqual(count, 0)
    }

    func testCancelledWaitersDoNotLeakLimiterSlots() async throws {
        let catalog = MTFakeCatalog(delay: { $0.hasPrefix("Slow") ? 20_000_000_000 : 0 }, fallback: echoCatalog)
        let engine = engine(catalog, limit: 2)
        // Two searches hold both slots; four more wait for one.
        let tasks = (0..<6).map { index in
            Task { try await engine.match(mtTrack("Slow \(index)", ["Artist"], ms: 180_000, id: "slow-\(index)")) }
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        let started = Date()
        for task in tasks { task.cancel() }
        for task in tasks { await mtAssertThrowsCancellation { try await task.value } }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        // The tasks are cancelled one after another, so a waiter can be handed a freed slot and begin its
        // search just before its own cancellation arrives. At least the two holders searched; never more than all six.
        let slowSearches = await catalog.searchCount
        XCTAssertGreaterThanOrEqual(slowSearches, 2)
        XCTAssertLessThanOrEqual(slowSearches, 6)

        // Every slot is free again: later matches run, two at a time.
        let fast = MTRecorder<OpenShareMatchClassification>()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<10 {
                group.addTask {
                    fast.record(try await engine.match(mtTrack("Fast \(index)", ["Artist"], ms: 180_000, id: "fast-\(index)")).classification)
                }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(fast.values, Array(repeating: .exact, count: 10))
        // A cancelled search isn't cached either.
        let total = await catalog.searchCount
        XCTAssertEqual(total, slowSearches + 10)
    }

    func testCancellingOneWaiterKeepsTheSharedSearchForTheOthers() async throws {
        let catalog = MTFakeCatalog(always: [weeknd], delayNanoseconds: 200_000_000)
        let engine = engine(catalog)
        let (a, b) = (track("a"), track("b"))
        let first = Task { try await engine.match(a) }
        try await Task.sleep(nanoseconds: 40_000_000)
        let second = Task { try await engine.match(b) }
        try await Task.sleep(nanoseconds: 40_000_000)
        // The waiter that started the request leaves; the other still gets its result.
        first.cancel()
        await mtAssertThrowsCancellation { try await first.value }
        let result = try await second.value
        XCTAssertEqual(result.accepted?.id, "bl")
        let count = await catalog.searchCount
        XCTAssertEqual(count, 1)
    }

    func testCancellationDuringRetryWait() async throws {
        let catalog = MTFakeCatalog(always: [weeknd], failures: [OpenShareError.rateLimited(retryAfterSeconds: 20)])
        let engine = OpenShareMatchingEngine(catalog: catalog, retry: .default)
        let source = track()
        let task = Task { try await engine.match(source) }
        try await Task.sleep(nanoseconds: 80_000_000)
        let started = Date()
        task.cancel()
        await mtAssertThrowsCancellation { try await task.value }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        let count = await catalog.searchCount
        XCTAssertEqual(count, 1)
    }

    func testCallbacksAreSilentAfterCancellation() async throws {
        let catalog = MTFakeCatalog(delay: { $0.hasPrefix("First") ? 250_000_000 : 0 }, fallback: echoCatalog)
        let engine = engine(catalog, limit: 1)
        let events = MTRecorder<String>()
        let first = Task { try await engine.match(mtTrack("First", ["A"], ms: 1_000)) }
        try await Task.sleep(nanoseconds: 40_000_000)
        // Two waiters share the queued "Second" search; one of them gives up.
        let quitter = Task { try await engine.match(mtTrack("Second", ["B"], ms: 1_000, id: "q"), onSearchStarted: { events.record("quitter") }) }
        let stayer = Task { try await engine.match(mtTrack("Second", ["B"], ms: 1_000, id: "s"), onSearchStarted: { events.record("stayer") }) }
        try await Task.sleep(nanoseconds: 40_000_000)
        quitter.cancel()
        await mtAssertThrowsCancellation { try await quitter.value }
        _ = try await first.value
        let result = try await stayer.value
        XCTAssertEqual(result.classification, .exact)
        XCTAssertEqual(events.values, ["stayer"])
    }

    // MARK: - Throughput

    func testThroughputForALongPlaylist() async throws {
        // An instant catalog offering the recording and four near misses per track.
        let catalog = MTFakeCatalog(fallback: { query in
            let source = query.track
            let artists = source.artists.map(\.name)
            return [
                mtCatalog("\(source.id)-live", "\(source.title) (Live)", artists, source.durationMs),
                mtCatalog("\(source.id)-remix", "\(source.title) - Club Remix", artists, (source.durationMs ?? 0) + 30_000),
                mtCatalog("\(source.id)-ok", source.title, artists, source.durationMs, album: source.album?.title),
                mtCatalog("\(source.id)-cover", source.title, ["Tribute Band feat. Someone Else"], source.durationMs),
                mtCatalog("\(source.id)-other", "Another Song Entirely", artists, 123_000),
            ]
        })
        let engine = engine(catalog, limit: 8)
        let tracks = (0..<2_000).map { index in
            mtTrack(
                "Track Número \(index) (feat. Guest \(index % 7))", ["Artist \(index % 97) & The Band", "Guest \(index % 7)"],
                album: "Album \(index % 50)", ms: 180_000 + Int64(index % 60) * 1_000, id: "t\(index)"
            )
        }
        let started = Date()
        let accepted = try await withThrowingTaskGroup(of: (String, String).self) { group in
            for source in tracks {
                group.addTask { (source.id, try await engine.match(source).accepted?.id ?? "nothing accepted") }
            }
            var byTrack: [String: String] = [:]
            for try await (id, acceptedID) in group { byTrack[id] = acceptedID }
            return byTrack
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(accepted.count, 2_000)
        for source in tracks {
            XCTAssertEqual(accepted[source.id], "\(source.id)-ok")
        }
        XCTAssertLessThan(elapsed, 60, "2,000 tracks took \(elapsed) s")
        let maxInFlight = await catalog.maxInFlight
        XCTAssertLessThanOrEqual(maxInFlight, 8)
    }
}
