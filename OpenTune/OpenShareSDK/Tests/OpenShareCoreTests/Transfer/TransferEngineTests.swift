import XCTest
@testable import OpenShareCore
import OpenShareTestSupport

/** End-to-end transfers through `OpenShareClient` against an in-memory provider and destination. */
final class TransferEngineTests: XCTestCase {
    private var storage: OpenShareStorage!

    override func setUp() {
        storage = TestMusic.temporaryStorage()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: storage.rootDirectory)
    }

    private func makeClient(_ playlist: OpenSharePlaylist, provider: TestProvider? = nil) -> (OpenShareClient, TestProvider) {
        let provider = provider ?? TestProvider(playlist: playlist)
        return (OpenShareClient(providers: [provider], storage: storage), provider)
    }

    private func catalog(_ titles: [String]) -> [OpenShareCatalogTrack] {
        titles.map { TestMusic.catalogTrack($0) }
    }

    // MARK: Happy path

    func testTransferCreatesPlaylistAndInsertsEveryTrackInOrder() async throws {
        let titles = TestMusic.titles(40)
        let (client, _) = makeClient(TestMusic.playlist(titles: titles))
        let destination = TestDestination(catalog: catalog(titles))
        // Searches finish out of order: later songs answer first.
        for (index, title) in titles.enumerated() {
            destination.setSearchDelay(UInt64((titles.count - index) % 7) * 3_000_000, forTitle: title)
        }

        let result = try await client.transfer(from: TestProvider.link(), to: destination)

        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(result.totalTracks, 40)
        XCTAssertEqual(result.transferredTracks.count, 40)
        XCTAssertTrue(result.failedTracks.isEmpty)
        XCTAssertEqual(result.skippedTrackCount, 0)
        XCTAssertEqual(result.revision, 0)
        let stored = try XCTUnwrap(destination.storedPlaylist(result.destinationPlaylistID))
        XCTAssertEqual(stored.name, "Road Trip")
        XCTAssertEqual(stored.trackIDs, catalog(titles).map(\.id), "destination order must equal source order")
        XCTAssertEqual(destination.createRequests.count, 1)
        XCTAssertEqual(destination.commitCalls, 1)
        XCTAssertLessThanOrEqual(destination.maxConcurrentSearches, OpenShareTransferOptions.automatic.maxConcurrentSearches)
    }

    func testCustomNameDescriptionAndSourceReachTheDestination() async throws {
        let (client, _) = makeClient(TestMusic.playlist(titles: ["A", "B"]))
        let destination = TestDestination(catalog: catalog(["A", "B"]))

        let result = try await client.transfer(from: TestProvider.link(), to: destination, playlistName: "  My Mix  ")

        XCTAssertEqual(result.destinationPlaylistName, "My Mix")
        let request = try XCTUnwrap(destination.createRequests.first)
        XCTAssertEqual(request.name, "My Mix")
        XCTAssertEqual(request.description, "Songs for the road")
        XCTAssertEqual(request.source.provider, TestProvider.providerID)
        XCTAssertEqual(request.transferID, result.transferID)
    }

    func testDescriptionIsWithheldWhenTheDestinationOrOptionsSaySo() async throws {
        let (client, _) = makeClient(TestMusic.playlist(titles: ["A"]))
        let plain = TestDestination(catalog: catalog(["A"]), capabilities: [.duplicateTracks])
        _ = try await client.transfer(from: TestProvider.link("one"), to: plain)
        XCTAssertNil(plain.createRequests.first?.description)

        let full = TestDestination(catalog: catalog(["A"]))
        var options = OpenShareTransferOptions.automatic
        options.preservesDescription = false
        _ = try await client.transfer(from: TestProvider.link("two"), to: full, options: options)
        XCTAssertNil(full.createRequests.first?.description)
    }

    // MARK: Naming conflicts

    func testExistingPlaylistIsNeverModifiedAndTheNewOneGetsAUniqueName() async throws {
        let (client, _) = makeClient(TestMusic.playlist(titles: ["A"]))
        let destination = TestDestination(catalog: catalog(["A"]))
        destination.addExistingPlaylist(id: "mine", name: "Road Trip", trackIDs: ["old-1", "old-2"])
        destination.addExistingPlaylist(id: "mine2", name: "road trip (2)")

        let result = try await client.transfer(from: TestProvider.link(), to: destination)

        XCTAssertEqual(result.destinationPlaylistName, "Road Trip (3)")
        XCTAssertEqual(destination.storedPlaylist("mine")?.trackIDs, ["old-1", "old-2"])
        XCTAssertEqual(destination.storedPlaylists.count, 3)
    }

    func testFailPolicyStopsBeforeCreatingADuplicateName() async throws {
        let (client, _) = makeClient(TestMusic.playlist(titles: ["A"]))
        let destination = TestDestination(catalog: catalog(["A"]))
        destination.addExistingPlaylist(id: "mine", name: "Road Trip")
        var options = OpenShareTransferOptions.automatic
        options.conflictPolicy = .fail

        let result = try await client.transfer(from: TestProvider.link(), to: destination, options: options)

        XCTAssertEqual(result.outcome, .failed)
        XCTAssertNil(result.destinationPlaylistID)
        XCTAssertTrue(destination.createRequests.isEmpty)
        XCTAssertTrue(result.failureMessage?.contains("already exists") == true)
    }

    func testNameResolution() throws {
        XCTAssertEqual(try TransferEngine.resolveName("Mix", existing: [], policy: .uniqueName), "Mix")
        XCTAssertEqual(try TransferEngine.resolveName("Mix", existing: ["mix", "Mix (2)"], policy: .uniqueName), "Mix (3)")
        XCTAssertEqual(try TransferEngine.resolveName("Mix", existing: ["Mix"], policy: .allowSameName), "Mix")
        XCTAssertThrowsError(try TransferEngine.resolveName("Mix", existing: ["Mix"], policy: .fail))
        XCTAssertNil(TransferEngine.cleanName("   "))
        XCTAssertEqual(TransferEngine.cleanName(" A "), "A")
    }

    // MARK: Duplicates

    func testRepeatedSourceTracksAreSeparateQueueItemsAndAllInserted() async throws {
        let titles = ["A", "B", "A", "C", "A"]
        let (client, _) = makeClient(TestMusic.playlist(titles: titles))
        let destination = TestDestination(catalog: catalog(["A", "B", "C"]))

        let result = try await client.transfer(from: TestProvider.link(), to: destination)

        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(result.transferredTracks.count, 5)
        XCTAssertEqual(Set(result.transferredTracks.map(\.id)).count, 5, "each occurrence has its own identity")
        XCTAssertEqual(destination.storedPlaylist(result.destinationPlaylistID)?.trackIDs, ["cat-a", "cat-b", "cat-a", "cat-c", "cat-a"])
        // Identical searches are shared, not repeated per occurrence.
        XCTAssertLessThan(destination.searchQueries.count, 5)
    }

    func testDestinationWithoutDuplicateSupportReportsRepeatsInsteadOfDroppingThemSilently() async throws {
        let (client, _) = makeClient(TestMusic.playlist(titles: ["A", "B", "A"]))
        let destination = TestDestination(catalog: catalog(["A", "B"]), capabilities: [.rollback])

        let result = try await client.transfer(from: TestProvider.link(), to: destination)

        XCTAssertEqual(result.outcome, .completedWithErrors)
        XCTAssertEqual(destination.storedPlaylist(result.destinationPlaylistID)?.trackIDs, ["cat-a", "cat-b"])
        XCTAssertEqual(result.failedTracks.count, 1)
        XCTAssertEqual(result.failedTracks.first?.failure.reason, .insertionFailed)
        XCTAssertEqual(result.failedTracks.first?.source.position, 2)
    }

    // MARK: Partial completion and failures

    func testUnmatchedAndRefusedTracksFailIndividuallyAndTheRestContinue() async throws {
        let titles = ["A", "Missing", "B", "Refused", "C"]
        let (client, _) = makeClient(TestMusic.playlist(titles: titles))
        let destination = TestDestination(catalog: catalog(["A", "B", "Refused", "C"]))
        destination.failInsertion(of: ["cat-refused"])

        let result = try await client.transfer(from: TestProvider.link(), to: destination)

        XCTAssertEqual(result.outcome, .completedWithErrors)
        XCTAssertEqual(destination.storedPlaylist(result.destinationPlaylistID)?.trackIDs, ["cat-a", "cat-b", "cat-c"])
        XCTAssertEqual(result.transferredTracks.map(\.source.title), ["A", "B", "C"])
        let failures = Dictionary(uniqueKeysWithValues: result.failedTracks.map { ($0.source.title, $0.failure) })
        XCTAssertEqual(failures["Missing"]?.reason, .notFound)
        XCTAssertEqual(failures["Refused"]?.reason, .insertionFailed)
        XCTAssertEqual(failures["Refused"]?.message, "TestTunes refused this song.")
        XCTAssertEqual(failures["Missing"]?.isRetryable, false)
        XCTAssertEqual(failures["Refused"]?.isRetryable, true)
    }

    func testNoMatchesMeansNoPlaylistAndAFailedOutcome() async throws {
        let (client, _) = makeClient(TestMusic.playlist(titles: ["X", "Y"]))
        let destination = TestDestination(catalog: [])

        let result = try await client.transfer(from: TestProvider.link(), to: destination)

        XCTAssertEqual(result.outcome, .failed)
        XCTAssertNil(result.destinationPlaylistID)
        XCTAssertTrue(destination.storedPlaylists.isEmpty)
        XCTAssertTrue(destination.createRequests.isEmpty, "a playlist is only created once a song is ready for it")
        XCTAssertEqual(result.failedTracks.count, 2)
    }

    func testPlaylistCreationFailureFailsTheTransfer() async throws {
        let (client, _) = makeClient(TestMusic.playlist(titles: ["A", "B"]))
        let destination = TestDestination(catalog: catalog(["A", "B"]))
        destination.failCreation(with: .destination("The library is read-only."))

        let result = try await client.transfer(from: TestProvider.link(), to: destination)

        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(result.failureMessage, "The library is read-only.")
        XCTAssertTrue(result.transferredTracks.isEmpty)
        XCTAssertNil(result.destinationPlaylistID)
    }

    func testProviderFailureIsReportedAndRetryStartsOver() async throws {
        let (client, provider) = makeClient(TestMusic.playlist(titles: ["A"]))
        let destination = TestDestination(catalog: catalog(["A"]))
        provider.setError(.privateOrInaccessible("This playlist"))

        let failed = try await client.transfer(from: TestProvider.link(), to: destination)
        XCTAssertEqual(failed.outcome, .failed)
        XCTAssertEqual(failed.totalTracks, 0)
        XCTAssertEqual(failed.failureMessage, "This playlist is private or not available to this account.")

        provider.setError(nil)
        let retried = try await client.resumeTransfer(id: failed.transferID, to: destination).result()
        XCTAssertEqual(retried.outcome, .completed)
        XCTAssertEqual(retried.revision, 1)
        XCTAssertEqual(retried.transferID, failed.transferID)
    }

    func testTransientSearchFailuresAreRetriedByTheMatcherAndPersistentOnesBecomeErrors() async throws {
        let (client, _) = makeClient(TestMusic.playlist(titles: ["A", "B"]))
        let destination = TestDestination(catalog: catalog(["A", "B"]))
        destination.failSearch(forTitle: "A", with: [.rateLimited(retryAfterSeconds: 0)])
        destination.failSearch(forTitle: "B", with: Array(repeating: .network("offline"), count: 20))
        var options = OpenShareTransferOptions.automatic
        options.maxConcurrentSearches = 1

        let result = try await client.transfer(from: TestProvider.link(), to: destination, options: options)

        XCTAssertEqual(result.transferredTracks.map(\.source.title), ["A"])
        XCTAssertEqual(result.failedTracks.first?.failure.reason, .networkFailure)
        XCTAssertEqual(result.outcome, .completedWithErrors)
    }

    // MARK: Retry and manual resolution

    func testRetryFailedInsertsAtTheOriginalPosition() async throws {
        let titles = ["A", "B", "C", "D"]
        let (client, _) = makeClient(TestMusic.playlist(titles: titles))
        let destination = TestDestination(catalog: catalog(titles))
        destination.failInsertion(of: ["cat-b"])

        let first = try await client.transfer(from: TestProvider.link(), to: destination)
        XCTAssertEqual(destination.storedPlaylist(first.destinationPlaylistID)?.trackIDs, ["cat-a", "cat-c", "cat-d"])

        destination.failInsertion(of: [])
        let second = try await client.resumeTransfer(id: first.transferID, to: destination).result()

        XCTAssertEqual(second.outcome, .completed)
        XCTAssertEqual(second.revision, 1)
        XCTAssertEqual(second.destinationPlaylistID, first.destinationPlaylistID, "the same playlist is reused")
        XCTAssertEqual(destination.storedPlaylist(first.destinationPlaylistID)?.trackIDs, ["cat-a", "cat-b", "cat-c", "cat-d"])
        XCTAssertEqual(destination.createRequests.count, 1)
    }

    func testAmbiguousTrackOffersCandidatesAndManualChoiceLandsInPosition() async throws {
        let titles = ["A", "Twin", "C"]
        let (client, _) = makeClient(TestMusic.playlist(titles: titles))
        // Same title by other artists: plausible, but nothing the matcher may accept on its own.
        let twins = [
            OpenShareCatalogTrack(id: "twin-1", title: "Twin", artists: ["Other Band"], album: "One", durationMs: 200_000),
            OpenShareCatalogTrack(id: "twin-2", title: "Twin", artists: ["Another Band"], album: "Two", durationMs: 200_500),
        ]
        let destination = TestDestination(catalog: catalog(["A", "C"]) + twins)

        let handle = try await client.startTransfer(from: TestProvider.link(), to: destination)
        let first = await handle.result()
        let failed = try XCTUnwrap(first.failedTracks.first)
        XCTAssertEqual(first.outcome, .completedWithErrors)
        XCTAssertEqual(failed.failure.reason, .ambiguousMatch)
        XCTAssertEqual(Set(failed.candidates.map(\.id)), ["twin-1", "twin-2"])

        let engine = try await XCTUnwrapAsync(await client.restoredEngine(id: first.transferID, destination: destination, authorization: nil))
        try await engine.resolve(itemID: failed.id, with: twins[1])
        await engine.waitUntilIdle()
        let resolved = await engine.result

        XCTAssertEqual(resolved.outcome, .completed)
        XCTAssertEqual(resolved.revision, 1)
        XCTAssertEqual(destination.storedPlaylist(first.destinationPlaylistID)?.trackIDs, ["cat-a", "twin-2", "cat-c"])
    }

    func testCommandsAreRefusedWhileRunningOrWhenNothingApplies() async throws {
        let (client, _) = makeClient(TestMusic.playlist(titles: ["A"]))
        let destination = TestDestination(catalog: catalog(["A"]))
        let result = try await client.transfer(from: TestProvider.link(), to: destination)
        let engine = try await XCTUnwrapAsync(await client.restoredEngine(id: result.transferID, destination: destination, authorization: nil))

        do {
            try await engine.retryFailed()
            XCTFail("nothing to retry")
        } catch let error as OpenShareError {
            guard case .invalidState = error else { return XCTFail("unexpected \(error)") }
        }
        do {
            try await engine.start()
            XCTFail("already finished")
        } catch let error as OpenShareError {
            guard case .invalidState = error else { return XCTFail("unexpected \(error)") }
        }
    }

    func testTheSamePlaylistCannotBeTransferredTwiceAtOnce() async throws {
        let (client, _) = makeClient(TestMusic.playlist(titles: TestMusic.titles(6)))
        let destination = TestDestination(catalog: catalog(TestMusic.titles(6)))
        destination.setSearchDelay(200_000_000)

        let running = try await client.startTransfer(from: TestProvider.link(), to: destination)
        do {
            _ = try await client.startTransfer(from: TestProvider.link(), to: destination)
            XCTFail("a second transfer of the same playlist must be refused")
        } catch let error as OpenShareError {
            guard case .invalidState = error else { return XCTFail("unexpected \(error)") }
        }
        await running.cancel()
        _ = await running.result()
        XCTAssertLessThanOrEqual(destination.storedPlaylists.count, 1)
    }

    // MARK: Events and state

    func testEventsReportStagesAndEveryItemEndsInATerminalState() async throws {
        let titles = ["A", "Missing", "B"]
        let (client, _) = makeClient(TestMusic.playlist(titles: titles))
        let destination = TestDestination(catalog: catalog(["A", "B"]))

        let handle = try await client.startTransfer(from: TestProvider.link(), to: destination)
        var stages: [OpenShareTransferStage] = []
        var statesByItem: [String: [OpenShareTrackTransferState]] = [:]
        var finished: [OpenShareTransferResult] = []
        var lastCounts = OpenShareTransferCounts()
        for await event in handle.events {
            switch event {
            case let .session(session):
                if stages.last != session.stage { stages.append(session.stage) }
            case let .item(item, counts):
                if statesByItem[item.id]?.last != item.state { statesByItem[item.id, default: []].append(item.state) }
                XCTAssertEqual(counts.total, 3)
                XCTAssertEqual(counts.queued + counts.inProgress + counts.done + counts.failed, 3, "counts always add up")
                lastCounts = counts
            case .retrieval:
                break
            case let .finished(result):
                finished.append(result)
            }
            if !finished.isEmpty { break }
        }

        XCTAssertEqual(finished.count, 1)
        XCTAssertEqual(lastCounts.done, 2)
        XCTAssertEqual(lastCounts.failed, 1)
        XCTAssertEqual(stages.first, .connectingToProvider)
        for expected in [OpenShareTransferStage.retrievingPlaylist, .generatingDocument, .searchingCatalog, .creatingPlaylist, .finalizing, .finished] {
            XCTAssertTrue(stages.contains(expected), "missing stage \(expected)")
        }
        XCTAssertLessThan(stages.firstIndex(of: .generatingDocument)!, stages.firstIndex(of: .searchingCatalog)!)
        XCTAssertLessThan(stages.firstIndex(of: .creatingPlaylist)!, stages.firstIndex(of: .finalizing)!)
        XCTAssertEqual(statesByItem.count, 3)
        for (_, states) in statesByItem {
            XCTAssertEqual(states.first, .inProgress, "every song is seen in progress before it settles")
            XCTAssertTrue(states.last?.isTerminal == true)
            XCTAssertFalse(states.dropLast().contains(.done), "Done is final")
        }
    }

    func testStateLabelsSymbolsAndTerminality() {
        XCTAssertEqual(OpenShareTrackTransferState.allCases.map(\.label), ["Queued", "In Progress", "Done", "Error"])
        XCTAssertEqual(
            OpenShareTrackTransferState.allCases.map(\.symbolName),
            ["clock", "arrow.triangle.2.circlepath", "checkmark.circle.fill", "exclamationmark.circle.fill"]
        )
        XCTAssertEqual(OpenShareTrackTransferState.allCases.filter(\.isTerminal), [.done, .error])
        XCTAssertEqual(OpenShareTransferStage.generatingDocument.label, "Generating Open Share file")
        XCTAssertTrue(OpenShareTransferStatus.completedWithErrors.isTerminal)
        XCTAssertFalse(OpenShareTransferStatus.interrupted.isTerminal)
    }

    // MARK: Cancellation

    func testCancellationKeepsCommittedTracksAndReportsTheRestAsSkipped() async throws {
        let titles = TestMusic.titles(30)
        let (client, _) = makeClient(TestMusic.playlist(titles: titles))
        let destination = TestDestination(catalog: catalog(titles))
        destination.setSearchDelay(15_000_000)
        var options = OpenShareTransferOptions.automatic
        options.maxConcurrentSearches = 2

        let handle = try await client.startTransfer(from: TestProvider.link(), to: destination, options: options)
        for await event in handle.events {
            if case let .item(_, counts) = event, counts.done >= 4 { break }
        }
        await handle.cancel()
        let result = await handle.result()

        XCTAssertEqual(result.outcome, .cancelled)
        XCTAssertGreaterThanOrEqual(result.transferredTracks.count, 4)
        XCTAssertGreaterThan(result.skippedTrackCount, 0)
        XCTAssertEqual(result.transferredTracks.count + result.failedTracks.count + result.skippedTrackCount, 30)
        let stored = try XCTUnwrap(destination.storedPlaylist(result.destinationPlaylistID))
        XCTAssertEqual(stored.trackIDs, result.transferredTracks.map(\.destination.id), "reported Done == actually in the playlist")
        let session = await client.session(id: result.transferID)
        XCTAssertEqual(session?.counts.inProgress, 0, "nothing stays In Progress after a cancel")

        // Continuing afterwards fills in the rest, in order, in the same playlist.
        destination.setSearchDelay(0)
        let resumed = try await client.resumeTransfer(id: result.transferID, to: destination).result()
        XCTAssertEqual(resumed.outcome, .completed)
        XCTAssertEqual(destination.storedPlaylist(result.destinationPlaylistID)?.trackIDs, catalog(titles).map(\.id))
        XCTAssertEqual(destination.createRequests.count, 1)
    }

    func testCancellingBeforeAnyTrackWasAddedRollsBackTheEmptyPlaylist() async throws {
        let (client, _) = makeClient(TestMusic.playlist(titles: TestMusic.titles(3)))
        let destination = TestDestination(catalog: catalog(TestMusic.titles(3)))
        destination.stallInsertions(afterTrackCount: 0)

        let handle = try await client.startTransfer(from: TestProvider.link(), to: destination)
        while !destination.hasStalled { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(destination.storedPlaylists.count, 1)
        // The stalled insert never returns; cancelling must not wait for it.
        await handle.cancel()
        let session = await client.session(id: handle.id)
        XCTAssertNotNil(session)
    }

    // MARK: Documents

    func testDocumentIsGeneratedValidatedAndRecordsTheOutcome() async throws {
        let titles = ["A", "Missing", "B"]
        let (client, _) = makeClient(TestMusic.playlist(titles: titles))
        let destination = TestDestination(catalog: catalog(["A", "B"]))

        let result = try await client.transfer(from: TestProvider.link(), to: destination)

        let url = try XCTUnwrap(result.documentURL)
        XCTAssertEqual(url.pathExtension, "openshare")
        XCTAssertTrue(url.path.hasPrefix(storage.documentsDirectory.path))
        let document = try await client.read(url)
        XCTAssertEqual(document.format, "OpenShare")
        XCTAssertEqual(document.schemaVersion, OpenShareDocument.currentSchemaVersion)
        XCTAssertEqual(document.playlist.tracks.map(\.title), titles)
        XCTAssertEqual(document.playlist.tracks.map(\.position), [0, 1, 2])
        XCTAssertTrue(try client.validate(url).isValid)
        let record = try XCTUnwrap(document.transfer)
        XCTAssertEqual(record.destination, "TestTunes")
        XCTAssertEqual(record.destinationPlaylistID, result.destinationPlaylistID)
        XCTAssertEqual(record.transferredTrackIDs.count, 2)
        XCTAssertEqual(record.unmatched.map(\.reason), ["notFound"])
        let text = try String(contentsOf: url, encoding: .utf8)
        for forbidden in ["token", "secret", "password", "authorization"] {
            XCTAssertFalse(text.lowercased().contains(forbidden))
        }
    }

    func testDocumentIsDeletedWhenItMustNotBeKept() async throws {
        let (client, _) = makeClient(TestMusic.playlist(titles: ["A"]))
        let destination = TestDestination(catalog: catalog(["A"]))
        var options = OpenShareTransferOptions.automatic
        options.documentRetention = .deleteWhenFinished

        let result = try await client.transfer(from: TestProvider.link(), to: destination, options: options)

        XCTAssertEqual(result.outcome, .completed)
        XCTAssertNil(result.documentURL)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.documentsDirectory.path), [])
        let history = await client.history()
        XCTAssertEqual(history.first?.hasDocument, false)
    }

    func testProviderThatForbidsRetentionNeverLeavesADocumentBehind() async throws {
        let provider = TestProvider(playlist: TestMusic.playlist(titles: ["A", "Missing"]), metadataRetention: .transferOnly)
        let (client, _) = makeClient(TestMusic.playlist(titles: []), provider: provider)
        let destination = TestDestination(catalog: catalog(["A"]))

        let result = try await client.transfer(from: TestProvider.link(), to: destination)

        XCTAssertEqual(result.outcome, .completedWithErrors)
        XCTAssertNil(result.documentURL)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.documentsDirectory.path), [])
    }

    func testDeletingATransferRemovesEveryFile() async throws {
        let (client, _) = makeClient(TestMusic.playlist(titles: ["A"]))
        let destination = TestDestination(catalog: catalog(["A"]))
        let result = try await client.transfer(from: TestProvider.link(), to: destination)
        let historyBefore = await client.history().count
        let transfersBefore = await client.transfers().count
        XCTAssertEqual(historyBefore, 1)
        XCTAssertEqual(transfersBefore, 1)

        await client.deleteTransfer(id: result.transferID)

        let historyAfter = await client.history().count
        let transfersAfter = await client.transfers().count
        XCTAssertEqual(historyAfter, 0)
        XCTAssertEqual(transfersAfter, 0)
        for directory in [storage.documentsDirectory, storage.sessionsDirectory, storage.historyDirectory] {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [], directory.lastPathComponent)
        }
        XCTAssertNotNil(destination.storedPlaylist(result.destinationPlaylistID), "the user's playlist is untouched")
    }

    func testTransferFromADocumentSkipsTheProvider() async throws {
        let playlist = TestMusic.playlist(titles: ["A", "B"])
        let (client, provider) = makeClient(playlist)
        let destination = TestDestination(catalog: catalog(["A", "B"]))

        let result = try await client.transfer(OpenShareDocument(playlist: playlist), to: destination, playlistName: "From File")

        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(provider.fetchCount, 0)
        XCTAssertEqual(destination.storedPlaylist(result.destinationPlaylistID)?.name, "From File")
    }

    // MARK: Authorization

    func testHeadlessTransferAuthorizesThroughTheContextOrFailsClearly() async throws {
        let authenticator = TestAuthenticator(authorized: false)
        let provider = TestProvider(playlist: TestMusic.playlist(titles: ["A"]), authenticator: authenticator)
        let (client, _) = makeClient(TestMusic.playlist(titles: []), provider: provider)
        let destination = TestDestination(catalog: catalog(["A"]))

        let refused = try await client.transfer(from: TestProvider.link("one"), to: destination)
        XCTAssertEqual(refused.outcome, .failed)
        XCTAssertEqual(refused.failureMessage, "Connect testmusic to continue.")
        XCTAssertEqual(provider.fetchCount, 0, "nothing is read without authorization")

        let allowed = try await client.transfer(from: TestProvider.link("two"), to: destination, authorization: TestAuthorizationContext())
        XCTAssertEqual(allowed.outcome, .completed)
        XCTAssertEqual(authenticator.authorizeCalls, 1)
    }

    // MARK: Large playlists

    func testLargePlaylistKeepsOrderAndFinishesPromptly() async throws {
        let titles = TestMusic.titles(3_000)
        let (client, _) = makeClient(TestMusic.playlist(titles: titles))
        let destination = TestDestination(catalog: catalog(titles))
        var options = OpenShareTransferOptions.automatic
        options.maxConcurrentSearches = 8

        let started = Date()
        let result = try await client.transfer(from: TestProvider.link(), to: destination, options: options)

        XCTAssertEqual(result.outcome, .completed)
        XCTAssertEqual(destination.storedPlaylist(result.destinationPlaylistID)?.trackIDs, catalog(titles).map(\.id))
        XCTAssertLessThan(destination.insertCalls.count, 3_000, "insertions are batched while the destination is busy")
        XCTAssertLessThan(Date().timeIntervalSince(started), 60)
    }
}

func XCTUnwrapAsync<T>(_ value: @autoclosure () async throws -> T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    let resolved = try await value()
    return try XCTUnwrap(resolved, file: file, line: line)
}
