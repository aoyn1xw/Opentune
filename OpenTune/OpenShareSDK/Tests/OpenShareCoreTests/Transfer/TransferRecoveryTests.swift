import XCTest
@testable import OpenShareCore
import OpenShareTestSupport

/**
 * Interrupted transfers. A "terminated process" is modelled by a destination call that never
 * returns; a second client over the same storage then plays the relaunched app.
 */
final class TransferRecoveryTests: XCTestCase {
    private var storage: OpenShareStorage!

    override func setUp() {
        storage = TestMusic.temporaryStorage()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: storage.rootDirectory)
    }

    private func catalog(_ titles: [String]) -> [OpenShareCatalogTrack] { titles.map { TestMusic.catalogTrack($0) } }

    /** Starts a transfer that stalls inside the destination and waits until it has. */
    private func startAndStall(
        titles: [String], destination: TestDestination, provider: TestProvider
    ) async throws -> String {
        let client = OpenShareClient(providers: [provider], storage: storage)
        var options = OpenShareTransferOptions.automatic
        options.maxConcurrentSearches = 1
        let handle = try await client.startTransfer(from: TestProvider.link(), to: destination, options: options)
        while !destination.hasStalled { try await Task.sleep(nanoseconds: 5_000_000) }
        // Let the journal writes that precede the stalled call land.
        try await Task.sleep(nanoseconds: 50_000_000)
        return handle.id
    }

    func testRelaunchListsTheTransferAsInterruptedNotRunning() async throws {
        let titles = TestMusic.titles(8)
        let destination = TestDestination(catalog: catalog(titles))
        destination.stallInsertions(afterTrackCount: 3)
        let provider = TestProvider(playlist: TestMusic.playlist(titles: titles))
        let id = try await startAndStall(titles: titles, destination: destination, provider: provider)

        let relaunched = OpenShareClient(providers: [provider], storage: storage)
        let resumable = await relaunched.resumableTransfers()

        XCTAssertEqual(resumable.map(\.id), [id])
        XCTAssertEqual(resumable.first?.status, .interrupted)
        XCTAssertEqual(resumable.first?.counts.inProgress, 0)
        // Insertions are batched, so the stall can hit before the third song: what matters is that the count is the playlist's.
        XCTAssertEqual(resumable.first?.counts.done, destination.storedPlaylists.first?.trackIDs.count)
        XCTAssertLessThanOrEqual(resumable.first?.counts.done ?? 99, 3)
        let finished = await relaunched.history().count
        XCTAssertEqual(finished, 0, "an interrupted transfer has not finished")
    }

    func testResumeContinuesInTheSamePlaylistWithoutRefetchingOrDuplicating() async throws {
        let titles = TestMusic.titles(8)
        let destination = TestDestination(catalog: catalog(titles))
        destination.stallInsertions(afterTrackCount: 3)
        let provider = TestProvider(playlist: TestMusic.playlist(titles: titles))
        let id = try await startAndStall(titles: titles, destination: destination, provider: provider)
        XCTAssertLessThanOrEqual(destination.storedPlaylists.first?.trackIDs.count ?? 99, 3)

        destination.removeStalls()
        let relaunched = OpenShareClient(providers: [provider], storage: storage)
        let result = try await relaunched.resumeTransfer(id: id, to: destination).result()

        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(result.revision, 0, "a resumed transfer completes for the first time")
        XCTAssertEqual(destination.storedPlaylists.count, 1)
        XCTAssertEqual(destination.createRequests.count, 1)
        XCTAssertEqual(destination.storedPlaylists.first?.trackIDs, catalog(titles).map(\.id))
        XCTAssertEqual(provider.fetchCount, 1, "the generated document is the input on resume")
    }

    func testInsertionThatLandedBeforeTheCrashIsRecognisedNotRepeated() async throws {
        let titles = TestMusic.titles(6)
        let destination = TestDestination(catalog: catalog(titles))
        // The fourth insertion is applied by the destination, but the SDK never hears back.
        destination.stallInsertions(afterTrackCount: 3, applyingInsertionFirst: true)
        let provider = TestProvider(playlist: TestMusic.playlist(titles: titles))
        let id = try await startAndStall(titles: titles, destination: destination, provider: provider)
        XCTAssertGreaterThan(destination.storedPlaylists.first?.trackIDs.count ?? 0, 3, "the stalled insertion was applied")

        destination.removeStalls()
        let relaunched = OpenShareClient(providers: [provider], storage: storage)
        let result = try await relaunched.resumeTransfer(id: id, to: destination).result()

        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(destination.storedPlaylists.first?.trackIDs, catalog(titles).map(\.id), "no duplicate of the fourth song")
    }

    func testPlaylistCreatedJustBeforeTheCrashIsAdoptedNotCreatedTwice() async throws {
        let titles = TestMusic.titles(4)
        let inner = TestDestination(catalog: catalog(titles))
        // The destination records each creation request's transfer id on the playlist it reports.
        let destination = TransferIDAwareDestination(inner)
        inner.stallPlaylistCreation(afterCreating: true)
        let provider = TestProvider(playlist: TestMusic.playlist(titles: titles))
        let client = OpenShareClient(providers: [provider], storage: storage)
        var options = OpenShareTransferOptions.automatic
        options.maxConcurrentSearches = 1
        let handle = try await client.startTransfer(from: TestProvider.link(), to: destination, options: options)
        while !inner.hasStalled { try await Task.sleep(nanoseconds: 5_000_000) }
        // Let the journal writes that precede the stalled call land.
        try await Task.sleep(nanoseconds: 50_000_000)
        let id = handle.id
        XCTAssertEqual(inner.storedPlaylists.count, 1)

        inner.removeStalls()
        let relaunched = OpenShareClient(providers: [provider], storage: storage)
        let result = try await relaunched.resumeTransfer(id: id, to: destination).result()

        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(inner.storedPlaylists.count, 1, "the playlist from before the crash is reused")
        XCTAssertEqual(inner.storedPlaylists.first?.trackIDs, catalog(titles).map(\.id))
    }

    func testPlaylistWithTheSameNameIsNotAdoptedWithoutATransferID() async throws {
        let titles = TestMusic.titles(4)
        let destination = TestDestination(catalog: catalog(titles))
        destination.stallPlaylistCreation(afterCreating: true)
        let provider = TestProvider(playlist: TestMusic.playlist(titles: titles))
        let id = try await startAndStall(titles: titles, destination: destination, provider: provider)
        XCTAssertEqual(destination.storedPlaylists.count, 1)

        destination.removeStalls()
        let relaunched = OpenShareClient(providers: [provider], storage: storage)
        let result = try await relaunched.resumeTransfer(id: id, to: destination).result()

        XCTAssertEqual(result.outcome, .completed)
        // A playlist that merely shares the attempted name may belong to the user, so the
        // transfer creates its own playlist and leaves the orphaned one untouched.
        XCTAssertEqual(destination.storedPlaylists.count, 2)
        XCTAssertEqual(destination.createRequests.count, 2)
        XCTAssertEqual(destination.storedPlaylists.first?.trackIDs, [], "the orphaned playlist is never written to")
        XCTAssertEqual(destination.storedPlaylists.last?.trackIDs, catalog(titles).map(\.id))
    }

    func testCancelDuringAnInsertDoesNotDuplicateTheTrackOnResume() async throws {
        let titles = TestMusic.titles(6)
        let inner = TestDestination(catalog: catalog(titles))
        let destination = CancellingInsertDestination(inner)
        let provider = TestProvider(playlist: TestMusic.playlist(titles: titles))
        let client = OpenShareClient(providers: [provider], storage: storage)
        var options = OpenShareTransferOptions.automatic
        options.maxConcurrentSearches = 1
        let handle = try await client.startTransfer(from: TestProvider.link(), to: destination, options: options)
        // Wait until the first insertion has landed, then cancel while its confirmation is still in flight.
        while inner.insertCalls.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        await handle.cancel()
        let cancelled = await handle.result()
        XCTAssertEqual(cancelled.outcome, .cancelled)

        // The intent survived the terminal checkpoint: the next run can tell the track is already there.
        let store = TransferSessionStore(storage: storage)
        let loaded = try await XCTUnwrapAsync(await store.load(cancelled.transferID))
        guard case .intent? = loaded.unconfirmed else {
            return XCTFail("the interrupted insertion's intent must survive the terminal checkpoint")
        }

        let relaunched = OpenShareClient(providers: [provider], storage: storage)
        let resumed = try await relaunched.resumeTransfer(id: cancelled.transferID, to: destination).result()

        XCTAssertEqual(resumed.outcome, .completed)
        XCTAssertEqual(inner.storedPlaylists.first?.trackIDs, catalog(titles).map(\.id), "the cancelled insertion must not be added twice")
    }

    func testCrashBeforeThePlaylistExistedCreatesItOnceOnResume() async throws {
        let titles = TestMusic.titles(4)
        let destination = TestDestination(catalog: catalog(titles))
        destination.stallPlaylistCreation(afterCreating: false)
        let provider = TestProvider(playlist: TestMusic.playlist(titles: titles))
        let id = try await startAndStall(titles: titles, destination: destination, provider: provider)
        XCTAssertEqual(destination.storedPlaylists.count, 0)

        destination.removeStalls()
        let relaunched = OpenShareClient(providers: [provider], storage: storage)
        let result = try await relaunched.resumeTransfer(id: id, to: destination).result()

        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(destination.storedPlaylists.count, 1)
    }

    func testTracksRemovedFromThePlaylistAreTransferredAgainOnResume() async throws {
        let titles = TestMusic.titles(6)
        let destination = TestDestination(catalog: catalog(titles))
        destination.stallInsertions(afterTrackCount: 4)
        let provider = TestProvider(playlist: TestMusic.playlist(titles: titles))
        let id = try await startAndStall(titles: titles, destination: destination, provider: provider)
        let playlistID = try XCTUnwrap(destination.storedPlaylists.first?.id)
        if (destination.storedPlaylist(playlistID)?.trackIDs.count ?? 0) > 1 { destination.removeTrack(at: 1, fromPlaylist: playlistID) }

        destination.removeStalls()
        let relaunched = OpenShareClient(providers: [provider], storage: storage)
        let result = try await relaunched.resumeTransfer(id: id, to: destination).result()

        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(destination.storedPlaylist(playlistID)?.trackIDs, catalog(titles).map(\.id))
    }

    func testPlaylistDeletedByTheUserIsRecreatedOnResume() async throws {
        let titles = TestMusic.titles(5)
        let destination = TestDestination(catalog: catalog(titles))
        destination.stallInsertions(afterTrackCount: 2)
        let provider = TestProvider(playlist: TestMusic.playlist(titles: titles))
        let id = try await startAndStall(titles: titles, destination: destination, provider: provider)
        destination.removePlaylist(id: try XCTUnwrap(destination.storedPlaylists.first?.id))

        destination.removeStalls()
        let relaunched = OpenShareClient(providers: [provider], storage: storage)
        let result = try await relaunched.resumeTransfer(id: id, to: destination).result()

        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(destination.storedPlaylists.count, 1)
        XCTAssertEqual(destination.storedPlaylists.first?.trackIDs, catalog(titles).map(\.id))
    }

    func testJournalReplayRestoresOutcomesWrittenAfterTheLastCheckpoint() async throws {
        let store = TransferSessionStore(storage: storage)
        var session = OpenShareTransferSession(
            sourceURL: nil, reference: nil, provider: TestProvider.providerID,
            destination: OpenShareDestinationIdentity(id: "d", displayName: "D"), options: .automatic, customName: nil,
            artworkSelection: .none
        )
        session.items = ["A", "B", "C"].enumerated().map { OpenShareTransferItem(track: TestMusic.track($1, position: $0, id: "t\($0)")) }
        try await store.save(session)
        let a = TestMusic.catalogTrack("A"), c = TestMusic.catalogTrack("C")
        try await store.append([
            .intent(itemIDs: ["t0"], tracks: [a], classifications: [.exact], index: 0),
            .committed(itemIDs: ["t0"]),
            .failed(itemID: "t1", failure: OpenShareTrackFailure(reason: .notFound)),
            .intent(itemIDs: ["t2"], tracks: [c], classifications: [.highConfidence], index: 1),
        ], to: session.id)

        let loaded = try await XCTUnwrapAsync(await store.load(session.id))

        XCTAssertEqual(loaded.session.items.map(\.state), [.done, .error, .queued])
        XCTAssertEqual(loaded.session.items[0].destinationTrack, a)
        XCTAssertEqual(loaded.session.items[0].classification, .exact)
        XCTAssertEqual(loaded.session.items[1].failure?.reason, .notFound)
        guard case let .intent(ids, _, _, index)? = loaded.unconfirmed else { return XCTFail("the unconfirmed intent must be surfaced") }
        XCTAssertEqual(ids, ["t2"])
        XCTAssertEqual(index, 1)

        // A full checkpoint supersedes the journal.
        try await store.save(loaded.session)
        let again = try await XCTUnwrapAsync(await store.load(session.id))
        XCTAssertNil(again.unconfirmed)
        XCTAssertEqual(again.session.items.map(\.state), [.done, .error, .queued])
    }

    func testStorageRefusesNamesThatWouldEscapeItsDirectories() {
        XCTAssertNil(storage.documentURL(fileName: "../evil.openshare"))
        XCTAssertNil(storage.documentURL(fileName: "a/b.openshare"))
        XCTAssertNil(storage.documentURL(fileName: ".hidden"))
        XCTAssertNil(storage.documentURL(fileName: ""))
        XCTAssertNotNil(storage.documentURL(fileName: "abc.openshare"))
    }
}

/** A destination that records each creation request's transfer id on the playlists it reports, as an adapter that stores it would. */
private final class TransferIDAwareDestination: OpenShareDestination, @unchecked Sendable {
    private let inner: TestDestination

    init(_ inner: TestDestination) { self.inner = inner }

    var identity: OpenShareDestinationIdentity { inner.identity }
    var capabilities: OpenShareDestinationCapabilities { inner.capabilities }

    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack] {
        try await inner.searchCatalog(query)
    }

    func playlists() async throws -> [OpenShareDestinationPlaylist] {
        let transferID = inner.createRequests.first?.transferID
        return try await inner.playlists().map { OpenShareDestinationPlaylist(id: $0.id, name: $0.name, transferID: transferID) }
    }

    func createPlaylist(_ request: OpenSharePlaylistCreationRequest) async throws -> OpenShareDestinationPlaylist {
        try await inner.createPlaylist(request)
    }

    func insert(_ tracks: [OpenShareCatalogTrack], at index: Int, intoPlaylist playlistID: String) async throws {
        try await inner.insert(tracks, at: index, intoPlaylist: playlistID)
    }

    func trackIDs(inPlaylist playlistID: String) async throws -> [String] {
        try await inner.trackIDs(inPlaylist: playlistID)
    }

    func deletePlaylist(id: String) async throws { try await inner.deletePlaylist(id: id) }
    func commit(playlistID: String) async throws { try await inner.commit(playlistID: playlistID) }
}

/** A destination whose first insertion applies, then waits (cancellably) for the confirmation that never comes. */
private final class CancellingInsertDestination: OpenShareDestination, @unchecked Sendable {
    private let inner: TestDestination
    /** Stall only the first insertion; later ones return at once. */
    var stallNextInsert = true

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
        if stallNextInsert {
            stallNextInsert = false
            try await Task.sleep(nanoseconds: 10_000_000_000)
        }
    }

    func trackIDs(inPlaylist playlistID: String) async throws -> [String] {
        try await inner.trackIDs(inPlaylist: playlistID)
    }

    func deletePlaylist(id: String) async throws { try await inner.deletePlaylist(id: id) }
    func commit(playlistID: String) async throws { try await inner.commit(playlistID: playlistID) }
}
