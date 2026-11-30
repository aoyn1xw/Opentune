import XCTest
@testable import OpenShareCore
import OpenShareTestSupport

/**
 * Completeness: what the provider reported versus what actually arrived, and whether the
 * result says so honestly. A partially retrieved playlist must never read as a clean success.
 */
final class TransferCompletenessTests: XCTestCase {
    private var storage: OpenShareStorage!

    override func setUp() {
        storage = TestMusic.temporaryStorage()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: storage.rootDirectory)
    }

    private func catalog(_ titles: [String]) -> [OpenShareCatalogTrack] {
        titles.map { TestMusic.catalogTrack($0) }
    }

    // MARK: Partial retrieval

    func testPartialRetrievalIsReportedAsCompletedWithErrorsNotCompleted() async throws {
        let titles = TestMusic.titles(60)
        let playlist = OpenSharePlaylist(
            title: "Partial",
            source: OpenShareSource(
                provider: PartialRetrievalProvider.providerID, playlistID: "p1",
                url: URL(string: PartialRetrievalProvider.link())
            ),
            tracks: titles.enumerated().map { TestMusic.track($1, position: $0) },
            metadata: ["skippedEpisodes": .number(5), "skippedUnavailable": .number(3)]
        )
        // The provider's own count is the authority, not the number of tracks it handed over.
        let provider = PartialRetrievalProvider(playlist: playlist, reportedTotal: 100)
        let client = OpenShareClient(providers: [provider], storage: storage)
        let destination = TestDestination(catalog: catalog(titles))

        let result = try await client.transfer(from: PartialRetrievalProvider.link(), to: destination)

        XCTAssertEqual(result.outcome, .completedWithErrors, "60 of 100 songs is not a complete transfer")
        XCTAssertEqual(result.totalTracks, 60)
        XCTAssertEqual(result.transferredTracks.count, 60)
        XCTAssertEqual(result.reportedTotalTracks, 100)
        XCTAssertEqual(result.skippedEpisodeCount, 5)
        XCTAssertEqual(result.skippedUnavailableCount, 3)
        XCTAssertTrue(result.retrievalIncomplete)
        XCTAssertFalse(result.reconciliationUnverified)
        XCTAssertEqual(result.failureMessage, "The playlist on Partial Music lists 100 songs, but only 60 could be read.")
        let session = await client.session(id: result.transferID)
        XCTAssertEqual(session?.reportedTotalTracks, 100)
        XCTAssertTrue(session?.retrievalIncomplete == true)
    }

    func testCompleteRetrievalWithSkippedEntriesStillCountsAsComplete() async throws {
        let titles = TestMusic.titles(60)
        let playlist = OpenSharePlaylist(
            title: "Accounted For",
            source: OpenShareSource(
                provider: PartialRetrievalProvider.providerID, playlistID: "p1",
                url: URL(string: PartialRetrievalProvider.link())
            ),
            tracks: titles.enumerated().map { TestMusic.track($1, position: $0) },
            metadata: ["skippedEpisodes": .number(5), "skippedUnavailable": .number(3)]
        )
        // 60 tracks + 5 episodes + 3 unavailable = the reported 68: nothing is missing.
        let provider = PartialRetrievalProvider(playlist: playlist, reportedTotal: 68)
        let client = OpenShareClient(providers: [provider], storage: storage)
        let destination = TestDestination(catalog: catalog(titles))

        let result = try await client.transfer(from: PartialRetrievalProvider.link(), to: destination)

        XCTAssertEqual(result.outcome, .completed)
        XCTAssertFalse(result.retrievalIncomplete)
        XCTAssertNil(result.failureMessage)
    }

    // MARK: The 20,000-track cap

    func testOverLimitPlaylistIsCappedAndTheDroppedCountIsRecorded() async throws {
        let titles = TestMusic.titles(20_001)
        let provider = TestProvider(playlist: TestMusic.playlist(titles: titles))
        let client = OpenShareClient(providers: [provider], storage: storage)
        // Nothing matches: the point is what the transfer records, not what it finds.
        let destination = TestDestination(catalog: [])

        let result = try await client.transfer(from: TestProvider.link(), to: destination)

        XCTAssertEqual(result.totalTracks, 20_000, "the cap still applies, it is just no longer silent")
        XCTAssertEqual(result.truncatedTrackCount, 1)
        XCTAssertTrue(result.retrievalIncomplete)
        XCTAssertTrue(result.failureMessage?.contains("1 song past the 20000-song limit was left out.") == true)
        let url = try XCTUnwrap(result.documentURL)
        let document = try await client.read(url)
        XCTAssertEqual(document.playlist.tracks.count, 20_000)
    }

    // MARK: Repeated tracks

    func testRepeatedTracksKeepTheirSourceIdentifierInTheDocument() async throws {
        let tracks = [
            TestMusic.track("A", position: 0, id: "src-a"),
            TestMusic.track("B", position: 1, id: "src-b"),
            TestMusic.track("A", position: 2, id: "src-a"),
        ]
        let playlist = OpenSharePlaylist(
            title: "Repeats",
            source: OpenShareSource(
                provider: TestProvider.providerID, playlistID: "abc123", url: URL(string: TestProvider.link())
            ),
            tracks: tracks
        )
        let provider = TestProvider(playlist: playlist)
        let client = OpenShareClient(providers: [provider], storage: storage)
        let destination = TestDestination(catalog: catalog(["A", "B"]))

        let result = try await client.transfer(from: TestProvider.link(), to: destination)

        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(result.transferredTracks.count, 3)
        let url = try XCTUnwrap(result.documentURL)
        let document = try await client.read(url)
        XCTAssertEqual(document.playlist.tracks.map(\.title), ["A", "B", "A"])
        XCTAssertEqual(document.playlist.tracks[0].id, "src-a")
        XCTAssertNil(document.playlist.tracks[0].sourceID, "the first occurrence keeps its own id")
        XCTAssertNotEqual(document.playlist.tracks[2].id, "src-a", "occurrences need distinct ids")
        XCTAssertEqual(document.playlist.tracks[2].sourceID, "src-a", "the repeat still says which source track it is")
    }

    // MARK: Final confirmation

    func testFinalizeWithoutDestinationConfirmationFlagsTheResultUnverified() async throws {
        let titles = ["A", "B"]
        let provider = TestProvider(playlist: TestMusic.playlist(titles: titles))
        let client = OpenShareClient(providers: [provider], storage: storage)
        let inner = TestDestination(catalog: catalog(titles))
        let destination = UnreliableConfirmationDestination(inner)
        destination.failTrackIDs = true

        let result = try await client.transfer(from: TestProvider.link(), to: destination)

        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(result.transferredTracks.count, 2)
        XCTAssertTrue(result.reconciliationUnverified, "no confirmation ran, so none may be claimed")
    }

    func testFailedRunKeepsOnlyVerifiedTransfers() async throws {
        let titles = ["A", "B"]
        let provider = TestProvider(playlist: TestMusic.playlist(titles: titles))
        let client = OpenShareClient(providers: [provider], storage: storage)
        let inner = TestDestination(catalog: catalog(titles))
        let destination = UnreliableConfirmationDestination(inner)
        destination.failCommit = true

        let result = try await client.transfer(from: TestProvider.link(), to: destination)

        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(result.transferredTracks.count, 2, "both tracks were confirmed in the playlist before the failure")
        XCTAssertFalse(result.reconciliationUnverified)
        XCTAssertEqual(result.failureMessage, "TestTunes couldn't commit.")
    }

    func testFailedRunWithUnverifiableDestinationFlagsDoneAsUnverified() async throws {
        let titles = ["A", "B"]
        let provider = TestProvider(playlist: TestMusic.playlist(titles: titles))
        let client = OpenShareClient(providers: [provider], storage: storage)
        let inner = TestDestination(catalog: catalog(titles))
        let destination = UnreliableConfirmationDestination(inner)
        destination.failTrackIDs = true
        destination.failCommit = true

        let result = try await client.transfer(from: TestProvider.link(), to: destination)

        XCTAssertEqual(result.outcome, .failed)
        XCTAssertTrue(result.reconciliationUnverified, "neither the final check nor the failure check could confirm anything")
    }
}

/** A provider that reports a larger total than the tracks it returns, with some entries skipped. */
private final class PartialRetrievalProvider: OpenShareProvider, @unchecked Sendable {
    static let providerID = OpenShareProviderID("partialmusic")

    let id = providerID
    let displayName = "Partial Music"
    let capabilities: OpenShareProviderCapabilities = [.publicPlaylists, .summaries]
    let urlPatterns = [OpenShareURLPattern(hosts: ["partial.test"], example: "https://partial.test/playlist/…")]
    let authorizationRequirement: OpenShareAuthorizationRequirement = .none

    private let playlist: OpenSharePlaylist
    private let reportedTotal: Int

    init(playlist: OpenSharePlaylist, reportedTotal: Int) {
        self.playlist = playlist
        self.reportedTotal = reportedTotal
    }

    static func link(_ id: String = "p1") -> String { "https://partial.test/playlist/\(id)" }

    func recognize(_ input: String) -> OpenShareLinkRecognition {
        guard let components = URLComponents(string: input), components.host == "partial.test" else { return .notRecognized }
        let path = components.path.split(separator: "/").map(String.init)
        guard path.count == 2, path[0] == "playlist" else {
            return .rejected(.notAPlaylist(reason: "That Partial Music link doesn't point to a playlist."))
        }
        return .playlist(OpenSharePlaylistReference(
            provider: id, id: path[1], canonicalURL: URL(string: "https://partial.test/playlist/\(path[1])")
        ))
    }

    func playlist(
        for reference: OpenSharePlaylistReference, progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?
    ) async throws -> OpenSharePlaylist {
        progress?(OpenShareRetrievalProgress(loadedTracks: playlist.tracks.count, totalTracks: reportedTotal))
        return playlist
    }
}

/** A destination that can fail the final confirmation steps, to prove the result stays honest about them. */
private final class UnreliableConfirmationDestination: OpenShareDestination, @unchecked Sendable {
    private let inner: TestDestination
    var failTrackIDs = false
    var failCommit = false

    init(_ inner: TestDestination) { self.inner = inner }

    var identity: OpenShareDestinationIdentity { inner.identity }
    var capabilities: OpenShareDestinationCapabilities { inner.capabilities }

    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack] {
        try await inner.searchCatalog(query)
    }

    func playlists() async throws -> [OpenShareDestinationPlaylist] { try await inner.playlists() }

    func createPlaylist(_ request: OpenSharePlaylistCreationRequest) async throws -> OpenShareDestinationPlaylist {
        try await inner.createPlaylist(request)
    }

    func insert(_ tracks: [OpenShareCatalogTrack], at index: Int, intoPlaylist playlistID: String) async throws {
        try await inner.insert(tracks, at: index, intoPlaylist: playlistID)
    }

    func trackIDs(inPlaylist playlistID: String) async throws -> [String] {
        if failTrackIDs { throw OpenShareError.destination("TestTunes can't be reached.") }
        return try await inner.trackIDs(inPlaylist: playlistID)
    }

    func deletePlaylist(id: String) async throws { try await inner.deletePlaylist(id: id) }

    func commit(playlistID: String) async throws {
        if failCommit { throw OpenShareError.destination("TestTunes couldn't commit.") }
        try await inner.commit(playlistID: playlistID)
    }
}
