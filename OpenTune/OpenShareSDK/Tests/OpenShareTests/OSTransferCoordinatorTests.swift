#if canImport(SwiftUI)
import XCTest
@testable import OpenShare
import OpenShareCore
import OpenShareTestSupport

/**
 * The official flow's view model, driven the way the screens drive it: type a link, start,
 * watch the queue, read the results. The engine, document generation and matching are real;
 * only the provider and destination are in-memory.
 */
@MainActor
final class OSTransferCoordinatorTests: XCTestCase {
    private var storage: OpenShareStorage!
    private var completions: CallbackLog!

    /** Records callback invocations from the configuration's closures. */
    @MainActor
    final class CallbackLog {
        var completed: [OpenShareTransferResult] = []
        var updated: [OpenShareTransferResult] = []
        var openedPlaylists: [String] = []
    }

    override func setUp() async throws {
        storage = TestMusic.temporaryStorage()
        completions = CallbackLog()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: storage.rootDirectory)
    }

    private func catalog(_ titles: [String]) -> [OpenShareCatalogTrack] { titles.map { TestMusic.catalogTrack($0) } }

    private func makeCoordinator(
        titles: [String], catalogTitles: [String]? = nil, authenticator: TestAuthenticator? = nil,
        destinationCapabilities: OpenShareDestinationCapabilities = .all, artwork: URL? = nil
    ) -> (OSTransferCoordinator, TestDestination, TestProvider) {
        let provider = TestProvider(playlist: TestMusic.playlist(titles: titles, artwork: artwork), authenticator: authenticator)
        let destination = TestDestination(catalog: catalog(catalogTitles ?? titles), capabilities: destinationCapabilities)
        let log = completions!
        let configuration = OpenShareConfiguration(
            destination: destination, providers: [provider], storage: storage,
            onCompletion: { log.completed.append($0) },
            onResultUpdated: { log.updated.append($0) },
            onOpenPlaylist: { log.openedPlaylists.append($0) }
        )
        let coordinator = OSTransferCoordinator(configuration: configuration, authorizationContext: TestAuthorizationContext())
        return (coordinator, destination, provider)
    }

    /** Waits until [condition] holds on the main actor, failing after a generous timeout. */
    private func wait(_ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("Timed out waiting for \(what)", file: file, line: line)
                return
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    // MARK: Link screen

    func testURLValidationAndProviderDetectionDriveTheLinkScreen() async {
        let (coordinator, _, _) = makeCoordinator(titles: ["A"])
        XCTAssertEqual(coordinator.screen, .link)
        XCTAssertFalse(coordinator.canStart, "nothing entered yet")
        XCTAssertNil(coordinator.urlError)

        coordinator.urlText = "ftp://music.test/playlist/abc"
        XCTAssertFalse(coordinator.canStart)
        XCTAssertNotNil(coordinator.urlError)
        XCTAssertNil(coordinator.detectedProvider)

        coordinator.urlText = "https://unknown.example/playlist/abc"
        XCTAssertFalse(coordinator.canStart)
        XCTAssertNotNil(coordinator.urlError)

        coordinator.urlText = "https://music.test/artist/abc"
        XCTAssertFalse(coordinator.canStart, "a supported host that isn't a playlist link")
        XCTAssertNotNil(coordinator.urlError)

        coordinator.urlText = TestProvider.link()
        XCTAssertEqual(coordinator.detectedProvider, TestProvider.providerID)
        XCTAssertNil(coordinator.urlError)
        XCTAssertTrue(coordinator.canStart)

        coordinator.clearURL()
        XCTAssertFalse(coordinator.canStart)
        XCTAssertEqual(coordinator.preview, .none)
        XCTAssertTrue(coordinator.supportedProvidersText.contains("Test Music"))
    }

    func testPreviewLoadsRealMetadataAndNeverOverwritesATypedName() async {
        let (coordinator, _, _) = makeCoordinator(titles: ["A", "B", "C"])
        coordinator.nameText = "My Name"
        coordinator.urlText = TestProvider.link()
        XCTAssertEqual(coordinator.preview, .loading)

        await wait("the preview") { if case .loaded = coordinator.preview { return true } else { return false } }

        guard case let .loaded(summary) = coordinator.preview else { return XCTFail("no preview") }
        XCTAssertEqual(summary.title, "Road Trip")
        XCTAssertEqual(summary.trackCount, 3)
        XCTAssertEqual(coordinator.sourcePlaylistName, "Road Trip")
        XCTAssertEqual(coordinator.nameText, "My Name", "metadata arriving later must not replace what the user typed")

        coordinator.clearName()
        XCTAssertEqual(coordinator.nameText, "", "clearing restores automatic naming")
        coordinator.editSourceName()
        XCTAssertEqual(coordinator.nameText, "Road Trip", "the detected name can be taken over for editing")
    }

    func testPreviewAsksForSignInInsteadOfReadingWithoutAuthorization() async {
        let authenticator = TestAuthenticator(authorized: false)
        let (coordinator, _, provider) = makeCoordinator(titles: ["A"], authenticator: authenticator)
        coordinator.urlText = TestProvider.link()

        await wait("the sign-in prompt") { coordinator.preview == .needsAuthorization(TestProvider.providerID) }
        XCTAssertEqual(provider.fetchCount, 0)
        XCTAssertTrue(coordinator.canStart, "starting runs the sign-in first")

        await coordinator.connectProvider()
        XCTAssertEqual(authenticator.authorizeCalls, 1)
        guard case .loaded = coordinator.preview else { return XCTFail("preview should load after sign-in") }
    }

    func testCancelledSignInKeepsTheUserOnTheLinkScreenWithoutAnError() async {
        let authenticator = TestAuthenticator(authorized: false, failure: .authorizationCancelled)
        let (coordinator, destination, _) = makeCoordinator(titles: ["A"], authenticator: authenticator)
        coordinator.urlText = TestProvider.link()

        await coordinator.startTransfer()

        XCTAssertEqual(coordinator.screen, .link)
        XCTAssertNil(coordinator.startError)
        XCTAssertTrue(destination.createRequests.isEmpty)
        XCTAssertTrue(completions.completed.isEmpty)
    }

    // MARK: Full flow

    func testFlowMovesThroughTheThreeScreensAndCompletesExactlyOnce() async throws {
        let titles = TestMusic.titles(12)
        let (coordinator, destination, _) = makeCoordinator(titles: titles)
        destination.setSearchDelay(4_000_000)
        coordinator.urlText = TestProvider.link()
        coordinator.nameText = "Summer"

        await coordinator.startTransfer()
        XCTAssertEqual(coordinator.screen, .progress, "starting hands the screen to the engine's state")

        await wait("the queue") { coordinator.rows.count == 12 }
        XCTAssertEqual(coordinator.rows.map(\.item.position), Array(0..<12))
        await wait("the results screen") { coordinator.screen == .finished }

        let result = try XCTUnwrap(coordinator.result)
        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(result.destinationPlaylistName, "Summer")
        XCTAssertEqual(coordinator.counts.done, 12)
        XCTAssertEqual(coordinator.counts.failed, 0)
        XCTAssertTrue(coordinator.rows.allSatisfy { $0.item.state == .done })
        XCTAssertEqual(destination.storedPlaylist(result.destinationPlaylistID)?.trackIDs, catalog(titles).map(\.id))
        XCTAssertEqual(completions.completed.count, 1)
        XCTAssertTrue(completions.updated.isEmpty)
        XCTAssertEqual(completions.completed.first?.transferID, result.transferID)
        XCTAssertTrue(coordinator.canExportDocument)
        XCTAssertTrue(coordinator.transferReport.contains("Transferred 12 of 12 songs"))
    }

    func testQueueRowsReflectEachSongsRealStateAndFiltersFollow() async throws {
        let titles = ["A", "Missing", "B", "Gone"]
        let (coordinator, _, _) = makeCoordinator(titles: titles, catalogTitles: ["A", "B"])
        coordinator.urlText = TestProvider.link()
        await coordinator.startTransfer()
        await wait("the results screen") { coordinator.screen == .finished }

        XCTAssertEqual(coordinator.rows.map(\.item.state), [.done, .error, .done, .error])
        let failedRow = try XCTUnwrap(coordinator.rows.first { $0.item.track.title == "Missing" })
        XCTAssertEqual(failedRow.item.failure?.reason, .notFound)
        XCTAssertNil(failedRow.item.destinationTrack)
        let doneRow = try XCTUnwrap(coordinator.rows.first { $0.item.track.title == "A" })
        XCTAssertEqual(doneRow.item.destinationTrack?.id, "cat-a", "Done carries the track that was really committed")

        coordinator.filter = .failed
        XCTAssertEqual(coordinator.visibleRows.map(\.item.track.title), ["Missing", "Gone"])
        coordinator.filter = .done
        XCTAssertEqual(coordinator.visibleRows.map(\.item.track.title), ["A", "B"])
        coordinator.filter = .queued
        XCTAssertTrue(coordinator.visibleRows.isEmpty)
        coordinator.filter = .active
        XCTAssertTrue(coordinator.visibleRows.isEmpty)
        coordinator.filter = .all
        XCTAssertEqual(coordinator.visibleRows.count, 4)

        XCTAssertEqual(OSQueueFilter.failed.count(in: coordinator.counts), 2)
        XCTAssertEqual(OSQueueFilter.done.count(in: coordinator.counts), 2)
        XCTAssertEqual(coordinator.result?.outcome, .completedWithErrors)
    }

    func testStatusPresentationIsSymbolLabelAndColorForEveryState() {
        let expected: [(OpenShareTrackTransferState, String, String)] = [
            (.queued, "clock", "Queued"),
            (.inProgress, "arrow.triangle.2.circlepath", "In Progress"),
            (.done, "checkmark.circle.fill", "Done"),
            (.error, "exclamationmark.circle.fill", "Error"),
        ]
        for (state, symbol, label) in expected {
            XCTAssertEqual(state.symbolName, symbol)
            XCTAssertEqual(state.label, label)
        }
        XCTAssertEqual(OpenShareTrackTransferState.queued.color, OSColor.queued)
        XCTAssertEqual(OpenShareTrackTransferState.inProgress.color, OSColor.inProgress)
        XCTAssertEqual(OpenShareTrackTransferState.done.color, OSColor.done)
        XCTAssertEqual(OpenShareTrackTransferState.error.color, OSColor.error)
        XCTAssertEqual(Set(OpenShareTrackTransferState.allCases.map(\.symbolName)).count, 4, "no two states share a symbol")
        XCTAssertEqual(OpenShareTransferOutcome.completed.title, "Transfer Complete")
        XCTAssertEqual(OpenShareTransferOutcome.failed.title, "Transfer Failed")
        XCTAssertNotEqual(OpenShareTransferOutcome.completedWithErrors.symbolName, OpenShareTransferOutcome.completed.symbolName)
    }

    func testFailedTransferShowsResultsWithoutClaimingSuccess() async throws {
        let (coordinator, destination, _) = makeCoordinator(titles: ["X", "Y"], catalogTitles: [])
        coordinator.urlText = TestProvider.link()
        await coordinator.startTransfer()
        await wait("the results screen") { coordinator.screen == .finished }

        let result = try XCTUnwrap(coordinator.result)
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertNil(result.destinationPlaylistID)
        XCTAssertTrue(destination.storedPlaylists.isEmpty)
        XCTAssertEqual(completions.completed.count, 1, "a failed transfer still completes exactly once")
        XCTAssertTrue(coordinator.transferReport.contains("Transfer Failed"))
    }

    // MARK: Artwork and naming

    func testCustomArtworkIsHandedToTheDestination() async throws {
        let (coordinator, destination, _) = makeCoordinator(titles: ["A"])
        let cover = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0x03])
        coordinator.artwork = .custom(cover)
        coordinator.urlText = TestProvider.link()
        XCTAssertTrue(coordinator.supportsCustomArtwork)

        await coordinator.startTransfer()
        await wait("the results screen") { coordinator.screen == .finished }

        let request = try XCTUnwrap(destination.createRequests.first)
        XCTAssertEqual(request.artwork?.imageData, cover)
        XCTAssertEqual(request.artwork?.origin, .custom)
        XCTAssertEqual(coordinator.customArtworkData, cover)
        XCTAssertEqual(request.name, "Road Trip", "an empty name field means the original name")
    }

    func testNoArtworkIsRequestedFromADestinationThatCannotStoreIt() async throws {
        let (coordinator, destination, _) = makeCoordinator(titles: ["A"], destinationCapabilities: [.duplicateTracks])
        XCTAssertFalse(coordinator.supportsCustomArtwork)
        coordinator.artwork = .custom(Data([1, 2, 3]))
        coordinator.urlText = TestProvider.link()

        await coordinator.startTransfer()
        await wait("the results screen") { coordinator.screen == .finished }

        XCTAssertNil(try XCTUnwrap(destination.createRequests.first).artwork)
    }

    func testImageProcessingRejectsDataThatIsNotAnImage() {
        XCTAssertNil(OSImageProcessing.playlistCover(from: Data("not an image".utf8)))
        XCTAssertNil(OSImageProcessing.image(from: Data()))
    }

    // MARK: Retry, review, cancel

    func testRetryingOneSongUpdatesTheResultWithoutASecondCompletion() async throws {
        let titles = ["A", "B", "C"]
        let (coordinator, destination, _) = makeCoordinator(titles: titles)
        destination.failInsertion(of: ["cat-b"])
        coordinator.urlText = TestProvider.link()
        await coordinator.startTransfer()
        await wait("the results screen") { coordinator.screen == .finished && coordinator.result != nil }
        let failed = try XCTUnwrap(coordinator.result?.failedTracks.first)
        XCTAssertEqual(coordinator.result?.outcome, .completedWithErrors)

        destination.failInsertion(of: [])
        await coordinator.retry(itemID: failed.id)
        await wait("the retried result") { coordinator.result?.revision == 1 }

        XCTAssertEqual(coordinator.screen, .finished, "a single retry stays on the results screen")
        XCTAssertEqual(coordinator.result?.outcome, .completed)
        XCTAssertTrue(coordinator.busyItemIDs.isEmpty)
        XCTAssertEqual(destination.storedPlaylist(coordinator.result?.destinationPlaylistID)?.trackIDs, ["cat-a", "cat-b", "cat-c"])
        XCTAssertEqual(completions.completed.count, 1, "completion is delivered once per transfer")
        XCTAssertEqual(completions.updated.count, 1)
        XCTAssertEqual(completions.updated.first?.revision, 1)
        XCTAssertEqual(destination.createRequests.count, 1)
    }

    func testChoosingAMatchCommitsItAtTheOriginalPosition() async throws {
        let (coordinator, destination, _) = makeCoordinator(titles: ["A", "Missing", "C"], catalogTitles: ["A", "C"])
        coordinator.urlText = TestProvider.link()
        await coordinator.startTransfer()
        await wait("the results screen") { coordinator.screen == .finished && coordinator.result != nil }
        let failed = try XCTUnwrap(coordinator.result?.failedTracks.first)

        let chosen = OpenShareCatalogTrack(id: "picked", title: "Missing (Album Version)", artists: ["The Testers"])
        await coordinator.resolve(itemID: failed.id, with: chosen)
        await wait("the resolved result") { coordinator.result?.revision == 1 }

        XCTAssertEqual(coordinator.result?.outcome, .completed)
        XCTAssertEqual(destination.storedPlaylist(coordinator.result?.destinationPlaylistID)?.trackIDs, ["cat-a", "picked", "cat-c"])
        XCTAssertEqual(coordinator.item(id: failed.id)?.state, .done)
        XCTAssertEqual(completions.completed.count, 1)
        XCTAssertEqual(completions.updated.count, 1)
    }

    func testCancellingEndsOnTheResultsScreenAsCancelled() async throws {
        let titles = TestMusic.titles(40)
        let (coordinator, destination, _) = makeCoordinator(titles: titles)
        destination.setSearchDelay(20_000_000)
        coordinator.urlText = TestProvider.link()
        await coordinator.startTransfer()
        await wait("some progress") { coordinator.counts.done >= 2 }
        XCTAssertTrue(coordinator.isRunning)

        coordinator.cancelTransfer()
        await wait("the results screen") { coordinator.screen == .finished }

        let result = try XCTUnwrap(coordinator.result)
        XCTAssertEqual(result.outcome, .cancelled)
        XCTAssertFalse(coordinator.isRunning)
        XCTAssertEqual(coordinator.counts.inProgress, 0)
        XCTAssertGreaterThan(result.skippedTrackCount, 0)
        XCTAssertEqual(destination.storedPlaylist(result.destinationPlaylistID)?.trackIDs.count, result.transferredTracks.count)
        XCTAssertEqual(completions.completed.count, 1)
    }

    func testStartingTwiceCreatesOneTransfer() async {
        let (coordinator, destination, _) = makeCoordinator(titles: TestMusic.titles(5))
        coordinator.urlText = TestProvider.link()

        async let first: Void = coordinator.startTransfer()
        async let second: Void = coordinator.startTransfer()
        _ = await (first, second)
        await wait("the results screen") { coordinator.screen == .finished }

        XCTAssertEqual(destination.createRequests.count, 1)
        XCTAssertEqual(destination.storedPlaylists.count, 1)
        XCTAssertEqual(completions.completed.count, 1)
    }

    // MARK: Files, resume, export

    func testOpeningWithAFileTransfersItsPlaylist() async throws {
        let (coordinator, destination, provider) = makeCoordinator(titles: ["A", "B"])
        let document = OpenShareDocument(playlist: TestMusic.playlist(titles: ["A", "B"], name: "From A File"))
        let file = try OpenShareSerialization.encode(document, format: .openShare)
        let url = try OpenShareFileIO.write(file, toDirectory: storage.temporaryDirectory)

        await coordinator.open(.file(url))
        XCTAssertEqual(coordinator.fileDocument?.playlist.title, "From A File")
        XCTAssertTrue(coordinator.canStart)
        XCTAssertEqual(coordinator.sourcePlaylistName, "From A File")

        await coordinator.startTransfer()
        await wait("the results screen") { coordinator.screen == .finished }

        XCTAssertEqual(coordinator.result?.outcome, .completed)
        XCTAssertEqual(provider.fetchCount, 0)
        XCTAssertEqual(destination.storedPlaylists.first?.name, "From A File")
    }

    func testOpeningAnUnreadableFileExplainsWhy() async throws {
        let (coordinator, _, _) = makeCoordinator(titles: ["A"])
        let url = storage.rootDirectory.appendingPathComponent("broken.openshare")
        try FileManager.default.createDirectory(at: storage.rootDirectory, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: url)

        await coordinator.open(.file(url))

        XCTAssertNil(coordinator.fileDocument)
        XCTAssertNotNil(coordinator.startError)
        XCTAssertFalse(coordinator.canStart)
    }

    func testReopeningAFinishedTransferShowsItsResultsWithoutCompletingAgain() async throws {
        let (coordinator, _, _) = makeCoordinator(titles: ["A", "Missing"], catalogTitles: ["A"])
        coordinator.urlText = TestProvider.link()
        await coordinator.startTransfer()
        await wait("the results screen") { coordinator.screen == .finished && coordinator.result != nil }
        let id = try XCTUnwrap(coordinator.result?.transferID)
        // Let the engine record that the completion was delivered.
        try await Task.sleep(nanoseconds: 100_000_000)

        let reopened = OSTransferCoordinator(configuration: coordinator.configuration, authorizationContext: TestAuthorizationContext())
        await reopened.open(.transfer(id: id))

        XCTAssertEqual(reopened.screen, .finished)
        XCTAssertEqual(reopened.result?.transferID, id)
        XCTAssertEqual(reopened.result?.outcome, .completedWithErrors)
        await wait("the queue") { reopened.rows.count == 2 }
        XCTAssertEqual(completions.completed.count, 1, "showing old results is not a completion")
    }

    func testExportProducesEachOfferedFormatFromTheStoredDocument() async throws {
        let (coordinator, _, _) = makeCoordinator(titles: ["A", "B"])
        coordinator.urlText = TestProvider.link()
        await coordinator.startTransfer()
        await wait("the results screen") { coordinator.screen == .finished && coordinator.result != nil }

        for format in OSExportFormat.allCases {
            let file = try await coordinator.exportDocument(as: format.format)
            XCTAssertFalse(file.data.isEmpty, format.title)
            XCTAssertEqual(file.format, format.format)
            let decoded = try OpenShareSerialization.decode(file.data, filename: file.suggestedFilename, format: format.format)
            XCTAssertEqual(decoded.documents.first?.playlist.tracks.map(\.title), ["A", "B"], format.title)
            XCTAssertNotNil(OSExportDocument(file: file).contentType)
        }
        XCTAssertEqual(OSExportFormat.allCases.map(\.title), ["OpenShare", "XML", "CSV", "JSON", "Property List"])
    }

    func testClientIsSharedPerStorageSoATransferHasOneOwner() {
        let (coordinator, _, _) = makeCoordinator(titles: ["A"])
        XCTAssertTrue(coordinator.configuration.client === coordinator.configuration.client)
        XCTAssertTrue(coordinator.client === coordinator.configuration.client)
    }
}
#endif
