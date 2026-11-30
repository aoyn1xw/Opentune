import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import OpenTuneCore

/** Records every search; answers from a table, optionally slowly or with scripted failures. */
private actor CatalogRecorder {
    var queries: [String] = []
    var inFlight = 0
    var maxInFlight = 0
    var failuresLeft: [String: [Error]] = [:]

    func begin(_ query: String) throws {
        queries.append(query)
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        if var errors = failuresLeft[query], !errors.isEmpty {
            let error = errors.removeFirst()
            failuresLeft[query] = errors
            inFlight -= 1
            throw error
        }
    }

    func end() { inFlight -= 1 }
    func setFailures(_ errors: [Error], for query: String) { failuresLeft[query] = errors }
    func count(of query: String) -> Int { queries.filter { $0 == query }.count }
}

private struct FakeCatalog: TransferCatalog {
    let recorder = CatalogRecorder()
    var results: [String: [Song]] = [:]
    var fallback: @Sendable (String) -> [Song] = { _ in [] }
    var delayNanoseconds: UInt64 = 0

    func searchSongs(_ query: String) async throws -> [Song] {
        try await recorder.begin(query)
        if delayNanoseconds > 0 {
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                await recorder.end()
                throw error
            }
        }
        await recorder.end()
        return results[query] ?? fallback(query)
    }
}

/** In-memory `TransferMatchMemory`. */
private actor DictionaryMemory: TransferMatchMemory {
    var byISRC: [String: Song] = [:]
    var byProvider: [String: Song] = [:]
    var remembered: [(Song, SourceTrack)] = []

    func song(forISRC isrc: String) async -> Song? { byISRC[isrc] }
    func song(forProvider provider: String, id: String) async -> Song? { byProvider["\(provider):\(id)"] }
    func remember(_ song: Song, for track: SourceTrack) async { remembered.append((song, track)) }
    func set(isrc: String, _ song: Song) { byISRC[isrc] = song }
    func set(provider: String, id: String, _ song: Song) { byProvider["\(provider):\(id)"] = song }
    var rememberedCount: Int { remembered.count }
}

private let engineWeeknd = mtSong("bl", "Blinding Lights", "The Weeknd", "3:20", album: "After Hours")

final class MatchingEngineTests: XCTestCase {
    private let weeknd = engineWeeknd

    func testISRCFromMemoryIsExactWithoutSearching() async throws {
        let catalog = FakeCatalog()
        let memory = DictionaryMemory()
        await memory.set(isrc: "USUG11904206", weeknd)
        let engine = TrackMatchingEngine(catalog: catalog, memory: memory)
        let result = try await engine.match(mtTrack("Blinding Lights", ["The Weeknd"], isrc: "US-UG1-19-04206"))
        XCTAssertEqual(result.classification, .exact)
        XCTAssertEqual(result.decision, .autoAccepted)
        XCTAssertEqual(result.chosen?.videoId, "bl")
        XCTAssertEqual(result.candidates.first?.reasons, ["Same ISRC"])
        XCTAssertEqual(result.candidates.first?.score, 1)
        let searched = await catalog.recorder.queries
        XCTAssertTrue(searched.isEmpty)
    }

    func testProviderIDFromMemory() async throws {
        let memory = DictionaryMemory()
        await memory.set(provider: "spotify", id: "0VjIjW4GlUZAMYd2vXMi3b", weeknd)
        let engine = TrackMatchingEngine(catalog: FakeCatalog(), memory: memory)
        let result = try await engine.match(mtTrack("Blinding Lights", ["The Weeknd"], providerIds: ["spotify": "0VjIjW4GlUZAMYd2vXMi3b"]))
        XCTAssertEqual(result.classification, .exact)
        XCTAssertEqual(result.chosen?.videoId, "bl")
    }

    func testSearchMatchIsAutoAcceptedAndRemembered() async throws {
        var catalog = FakeCatalog()
        catalog.fallback = { _ in [mtSong("live", "Blinding Lights (Live)", "The Weeknd", "3:20"), engineWeeknd] }
        let memory = DictionaryMemory()
        let engine = TrackMatchingEngine(catalog: catalog, memory: memory)
        let result = try await engine.match(mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040, isrc: "USUG11904206"))
        XCTAssertEqual(result.classification, .exact)
        XCTAssertEqual(result.decision, .autoAccepted)
        XCTAssertEqual(result.chosen?.videoId, "bl")
        XCTAssertEqual(result.candidates.map(\.song.videoId), ["bl", "live"])
        let remembered = await memory.rememberedCount
        XCTAssertEqual(remembered, 1)
        let queries = await catalog.recorder.queries
        XCTAssertEqual(queries, ["Blinding Lights The Weeknd"])
    }

    func testUncertainResultsArePendingAndNotRemembered() async throws {
        var catalog = FakeCatalog()
        catalog.fallback = { _ in [mtSong("live", "Blinding Lights (Live)", "The Weeknd", "3:20")] }
        let memory = DictionaryMemory()
        let engine = TrackMatchingEngine(catalog: catalog, memory: memory)
        let result = try await engine.match(mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040))
        XCTAssertEqual(result.classification, .potential)
        XCTAssertEqual(result.decision, .pending)
        XCTAssertNil(result.chosen)
        let remembered = await memory.rememberedCount
        XCTAssertEqual(remembered, 0)
    }

    func testNothingFoundIsUnavailablePendingAfterAtMostTwoQueries() async throws {
        let catalog = FakeCatalog()
        let engine = TrackMatchingEngine(catalog: catalog)
        let result = try await engine.match(mtTrack("Song (feat. Guest) [Live]", ["Main", "Guest"]))
        XCTAssertEqual(result.classification, .unavailable)
        XCTAssertEqual(result.decision, .pending)
        XCTAssertTrue(result.candidates.isEmpty)
        let queries = await catalog.recorder.queries
        XCTAssertEqual(queries, ["Song live Main", "Song (feat. Guest) [Live] Main, Guest"])
    }

    func testUnsupportedWithoutTitle() async throws {
        let engine = TrackMatchingEngine(catalog: FakeCatalog())
        let result = try await engine.match(mtTrack(" ", ["X"]))
        XCTAssertEqual(result.classification, .unsupported)
    }

    func testAtMostFiveCandidatesSortedByScore() async throws {
        var catalog = FakeCatalog()
        catalog.fallback = { _ in
            (0..<8).map { mtSong("c\($0)", "Blinding Lights", "Artist \($0)", "3:\(10 + $0)") } + [engineWeeknd]
        }
        let engine = TrackMatchingEngine(catalog: catalog)
        let result = try await engine.match(mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040))
        XCTAssertEqual(result.candidates.count, 5)
        XCTAssertEqual(result.candidates.first?.song.videoId, "bl")
        XCTAssertEqual(result.candidates.map(\.score), result.candidates.map(\.score).sorted(by: >))
    }

    func testIdenticalQueriesHitCatalogOnce() async throws {
        var catalog = FakeCatalog()
        catalog.fallback = { _ in [engineWeeknd] }
        catalog.delayNanoseconds = 50_000_000
        let engine = TrackMatchingEngine(catalog: catalog)
        let a = mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040, id: "a")
        let b = mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040, id: "b")
        async let first = engine.match(a)
        async let second = engine.match(b)
        let (ra, rb) = try await (first, second)
        XCTAssertEqual(ra.chosen?.videoId, "bl")
        XCTAssertEqual(rb.chosen?.videoId, "bl")
        // Later: from the cache.
        let rc = try await engine.match(mtTrack("blinding lights", ["the weeknd"], ms: 200_040, id: "c"))
        XCTAssertEqual(rc.chosen?.videoId, "bl")
        let queries = await catalog.recorder.queries
        XCTAssertEqual(queries.count, 1, "\(queries)")
    }

    func testConcurrencyIsBounded() async throws {
        var catalog = FakeCatalog()
        catalog.fallback = { query in [mtSong(query, String(query.dropLast(" Artist".count)), "Artist", "3:00")] }
        catalog.delayNanoseconds = 20_000_000
        let engine = TrackMatchingEngine(catalog: catalog, maxConcurrentSearches: 3)
        try await withThrowingTaskGroup(of: TrackMatchResult.self) { group in
            for index in 0..<24 {
                group.addTask { try await engine.match(mtTrack("Song \(index)", ["Artist"], ms: 180_000, id: "\(index)")) }
            }
            for try await result in group {
                XCTAssertEqual(result.decision, .autoAccepted)
            }
        }
        let maxInFlight = await catalog.recorder.maxInFlight
        XCTAssertLessThanOrEqual(maxInFlight, 3)
        XCTAssertGreaterThan(maxInFlight, 1)
    }

    func testCancellationStopsPromptly() async throws {
        var catalog = FakeCatalog()
        catalog.delayNanoseconds = 20_000_000_000
        let engine = TrackMatchingEngine(catalog: catalog)
        let task = Task { try await engine.match(mtTrack("Blinding Lights", ["The Weeknd"])) }
        try await Task.sleep(nanoseconds: 50_000_000)
        let started = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
            XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        }
    }

    func testCancelledWhileWaitingForLimiter() async throws {
        var catalog = FakeCatalog()
        catalog.delayNanoseconds = 20_000_000_000
        let engine = TrackMatchingEngine(catalog: catalog, maxConcurrentSearches: 1)
        let blocker = Task { try await engine.match(mtTrack("First", ["A"])) }
        try await Task.sleep(nanoseconds: 30_000_000)
        let waiter = Task { try await engine.match(mtTrack("Second", ["B"])) }
        try await Task.sleep(nanoseconds: 30_000_000)
        let started = Date()
        waiter.cancel()
        await XCTAssertThrowsCancellation { try await waiter.value }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        blocker.cancel()
        await XCTAssertThrowsCancellation { try await blocker.value }
        let queries = await catalog.recorder.queries
        XCTAssertEqual(queries, ["First A"])
    }

    func testRetriesTransientErrorThenSucceeds() async throws {
        var catalog = FakeCatalog()
        catalog.fallback = { _ in [engineWeeknd] }
        await catalog.recorder.setFailures([URLError(.timedOut), StructuredNetworkError.serverError(statusCode: 503)], for: "Blinding Lights The Weeknd")
        let engine = TrackMatchingEngine(catalog: catalog, retry: RetryPolicy(maxRetries: 3, baseDelay: 0.01, maxDelay: 0.02, jitter: 0))
        let result = try await engine.match(mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040))
        XCTAssertEqual(result.chosen?.videoId, "bl")
        let count = await catalog.recorder.count(of: "Blinding Lights The Weeknd")
        XCTAssertEqual(count, 3)
    }

    func testDoesNotRetryPermanentErrors() async throws {
        let catalog = FakeCatalog()
        await catalog.recorder.setFailures([URLError(.notConnectedToInternet)], for: "Blinding Lights The Weeknd")
        let engine = TrackMatchingEngine(catalog: catalog, retry: RetryPolicy(maxRetries: 3, baseDelay: 0.01, jitter: 0))
        do {
            _ = try await engine.match(mtTrack("Blinding Lights", ["The Weeknd"]))
            XCTFail("expected an error")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }
        let count = await catalog.recorder.count(of: "Blinding Lights The Weeknd")
        XCTAssertEqual(count, 1)
    }

    func testGivesUpAfterMaxRetries() async throws {
        let catalog = FakeCatalog()
        await catalog.recorder.setFailures(Array(repeating: URLError(.timedOut), count: 5), for: "Blinding Lights The Weeknd")
        let engine = TrackMatchingEngine(catalog: catalog, retry: RetryPolicy(maxRetries: 2, baseDelay: 0.01, jitter: 0))
        do {
            _ = try await engine.match(mtTrack("Blinding Lights", ["The Weeknd"]))
            XCTFail("expected an error")
        } catch is URLError {}
        let count = await catalog.recorder.count(of: "Blinding Lights The Weeknd")
        XCTAssertEqual(count, 3)
    }

    func testManualSearchScoresAgainstTrack() async throws {
        var catalog = FakeCatalog()
        catalog.results["weeknd blinding"] = [mtSong("live", "Blinding Lights (Live)", "The Weeknd", "3:20"), weeknd, weeknd]
        let engine = TrackMatchingEngine(catalog: catalog)
        let candidates = try await engine.search("weeknd blinding", for: mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040))
        XCTAssertEqual(candidates.map(\.song.videoId), ["bl", "live"])
        let empty = try await engine.search("   ", for: mtTrack("X", ["Y"]))
        XCTAssertTrue(empty.isEmpty)
    }

    func testYouTubeMusicCatalogKeepsSongsInOrderDeduped() async throws {
        let a = mtSong("a", "A", "X")
        let b = mtSong("b", "B", "X")
        let browse = BrowseItem(browseId: "MPREb_1", title: "Album", subtitle: "X", thumbnailUrl: nil, type: .album, explicit: false)
        let catalog = YouTubeMusicTransferCatalog { _ in [.topTrack(b), .browse(browse), .track(a), .track(b)] }
        let songs = try await catalog.searchSongs("q")
        XCTAssertEqual(songs.map(\.videoId), ["b", "a"])
    }
}

private func XCTAssertThrowsCancellation<T>(_ body: () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await body()
        XCTFail("expected CancellationError", file: file, line: line)
    } catch is CancellationError {
    } catch {
        XCTFail("expected CancellationError, got \(error)", file: file, line: line)
    }
}
