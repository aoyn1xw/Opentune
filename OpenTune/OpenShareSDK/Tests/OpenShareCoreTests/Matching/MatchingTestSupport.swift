import Foundation
import XCTest
@testable import OpenShareCore

// Shared builders and fakes for the Matching tests. Fixtures live in the test code only.

func mtTrack(
    _ title: String, _ artists: [String], album: String? = nil, ms: Int64? = nil, explicit: Bool? = nil,
    isrc: String? = nil, version: OpenShareRecordingVersion? = nil, id: String? = nil,
    discNumber: Int? = nil, trackNumber: Int? = nil, releaseDate: String? = nil, albumReleaseDate: String? = nil
) -> OpenShareTrack {
    OpenShareTrack(
        id: id ?? "\(title)|\(artists.joined(separator: ","))", title: title, artists: artists.map { OpenShareArtist(name: $0) },
        album: album.map { OpenShareAlbum(title: $0, releaseDate: albumReleaseDate) }, durationMs: ms, isrc: isrc, releaseDate: releaseDate,
        isExplicit: explicit, recordingVersion: version, discNumber: discNumber, trackNumber: trackNumber
    )
}

func mtCatalog(
    _ id: String, _ title: String, _ artists: [String], _ ms: Int64? = nil, album: String? = nil, isrc: String? = nil,
    explicit: Bool? = nil, unofficial: Bool = false, discNumber: Int? = nil, trackNumber: Int? = nil, releaseDate: String? = nil
) -> OpenShareCatalogTrack {
    OpenShareCatalogTrack(
        id: id, title: title, artists: artists, album: album, durationMs: ms, isrc: isrc, isExplicit: explicit,
        isUnofficial: unofficial, discNumber: discNumber, trackNumber: trackNumber, releaseDate: releaseDate
    )
}

/** Records every search; answers from a table or a fallback, optionally slowly or with scripted failures. */
actor MTFakeCatalog: OpenShareCatalogSearchProvider {
    private(set) var queries: [String] = []
    private(set) var inFlight = 0
    private(set) var maxInFlight = 0
    private var failures: [any Error]
    private let results: [String: [OpenShareCatalogTrack]]
    private let fallback: @Sendable (OpenShareCatalogQuery) -> [OpenShareCatalogTrack]
    private let delay: @Sendable (String) -> UInt64

    init(
        results: [String: [OpenShareCatalogTrack]] = [:], failures: [any Error] = [],
        delay: @escaping @Sendable (String) -> UInt64 = { _ in 0 },
        fallback: @escaping @Sendable (OpenShareCatalogQuery) -> [OpenShareCatalogTrack] = { _ in [] }
    ) {
        self.results = results
        self.failures = failures
        self.delay = delay
        self.fallback = fallback
    }

    /** A catalog answering every query with [tracks]. */
    init(always tracks: [OpenShareCatalogTrack], delayNanoseconds: UInt64 = 0, failures: [any Error] = []) {
        self.init(failures: failures, delay: { _ in delayNanoseconds }, fallback: { _ in tracks })
    }

    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack] {
        queries.append(query.text)
        if !failures.isEmpty { throw failures.removeFirst() }
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1 }
        let nanoseconds = delay(query.text)
        if nanoseconds > 0 { try await Task.sleep(nanoseconds: nanoseconds) }
        return results[query.text] ?? fallback(query)
    }

    var searchCount: Int { queries.count }
}

/** Collects values from any thread. */
final class MTRecorder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []

    func record(_ value: Value) {
        lock.lock()
        stored.append(value)
        lock.unlock()
    }

    var values: [Value] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

/** Matches [track] against a catalog that answers every query with [tracks]. */
func mtMatch(
    _ track: OpenShareTrack, _ tracks: [OpenShareCatalogTrack], policy: OpenShareMatchingPolicy = .default
) async throws -> OpenShareMatchResult {
    try await OpenShareMatchingEngine(catalog: MTFakeCatalog(always: tracks), policy: policy, retry: .none).match(track)
}

func mtAssertThrowsCancellation<T: Sendable>(
    _ body: @Sendable () async throws -> T, file: StaticString = #filePath, line: UInt = #line
) async {
    do {
        _ = try await body()
        XCTFail("expected CancellationError", file: file, line: line)
    } catch is CancellationError {
    } catch {
        XCTFail("expected CancellationError, got \(error)", file: file, line: line)
    }
}
