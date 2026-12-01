import Foundation
import Testing
@testable import OpenShareCore

@Suite struct PlaylistSyncEngineTests {
    let a = makeTrack("Alpha", "One", seconds: 180)
    let b = makeTrack("Beta", "Two", seconds: 190)
    let c = makeTrack("Gamma", "Three", seconds: 200)
    let d = makeTrack("Delta", "Four", seconds: 210)
    let e = makeTrack("Epsilon", "Five", seconds: 220)

    struct Fixture {
        var storage: OpenShareStorage
        var store: SyncLinkStore
        var engine: PlaylistSyncEngine
        var provider: ScriptedProvider
        var destination: InMemoryDestination
        var playlistID: String
        var link: OpenShareSyncLink
    }

    private func fixture(
        source: [OpenShareTrack], local: [OpenShareTrack], catalog: [OpenShareTrack], policy: OpenShareSyncPolicy = .mirrorSource
    ) async throws -> Fixture {
        let storage = temporaryStorage()
        let store = SyncLinkStore(storage: storage)
        let provider = ScriptedProvider(tracks: source)
        let registry = OpenShareProviderRegistry(providers: [provider])
        let destination = InMemoryDestination()
        destination.addToCatalog(catalog.map { catalogTrack(for: $0) })
        let playlistID = destination.seed(name: "Source", tracks: local.map { catalogTrack(for: $0) })
        let engine = PlaylistSyncEngine(
            registry: registry, store: store, http: nil, searchLimiter: OpenShareSearchLimiter(limit: 4), retry: .none
        )
        let link = OpenShareSyncLink(
            reference: ScriptedProvider.reference, sourceURL: ScriptedProvider.reference.canonicalURL,
            destination: destination.identity, destinationPlaylistID: playlistID, playlistName: "Source", policy: policy,
            snapshot: baseSnapshot(local)
        )
        try await store.save(link)
        return Fixture(
            storage: storage, store: store, engine: engine, provider: provider, destination: destination, playlistID: playlistID,
            link: link
        )
    }

    private func titles(_ fixture: Fixture) -> [String] {
        fixture.destination.playlist(fixture.playlistID)?.tracks.map(\.title) ?? []
    }

    @Test func appliesAdditionsRemovalsAndMovesAfterPreview() async throws {
        let f = try await fixture(source: [d, a, c, e], local: [a, b, c], catalog: [a, b, c, d, e])
        let preview = try await f.engine.preview(linkID: f.link.id, destination: f.destination)
        #expect(preview.plan.additions.count == 2)
        #expect(preview.plan.removals.count == 1)
        #expect(titles(f) == ["Alpha", "Beta", "Gamma"])

        let result = try await f.engine.apply(preview, decisions: OpenShareSyncDecisions(), destination: f.destination)
        #expect(result.outcome == .applied)
        #expect(result.changes.added == 2 && result.changes.removed == 1)
        #expect(titles(f) == ["Delta", "Alpha", "Gamma", "Epsilon"])
        let saved = try #require(await f.store.link(id: f.link.id))
        #expect(saved.snapshot.tracks.map(\.title) == ["Delta", "Alpha", "Gamma", "Epsilon"])
        #expect(saved.snapshot.tracks.filter { !$0.isApplied }.isEmpty)
        #expect(saved.lastOutcome == .applied)

        let again = try await f.engine.preview(linkID: f.link.id, destination: f.destination)
        #expect(again.isUpToDate)
        #expect(await f.store.history(linkID: f.link.id).first?.outcome == .applied)
        try? FileManager.default.removeItem(at: f.storage.rootDirectory)
    }

    @Test func unmatchedTracksAreRecordedAndRetryable() async throws {
        let f = try await fixture(source: [a, b, d], local: [a, b], catalog: [a, b])
        let preview = try await f.engine.preview(linkID: f.link.id, destination: f.destination)
        let result = try await f.engine.apply(preview, decisions: OpenShareSyncDecisions(), destination: f.destination)
        #expect(result.outcome == .appliedWithFailures)
        #expect(result.failedTracks.map(\.title) == ["Delta"])
        #expect(result.failedTracks.first?.failure?.reason == .notFound)
        #expect(titles(f) == ["Alpha", "Beta"])

        f.destination.addToCatalog([catalogTrack(for: d)])
        let retryPreview = try await f.engine.preview(linkID: f.link.id, destination: f.destination, trigger: .retry)
        #expect(retryPreview.plan.retryCount == 1)
        let retried = try await f.engine.apply(retryPreview, decisions: .retryOnly, destination: f.destination, trigger: .retry)
        #expect(retried.failedTracks.isEmpty)
        #expect(titles(f) == ["Alpha", "Beta", "Delta"])
        try? FileManager.default.removeItem(at: f.storage.rootDirectory)
    }

    @Test func failedWriteLeavesPlaylistIntact() async throws {
        let f = try await fixture(source: [a, d], local: [a, b, c], catalog: [a, b, c, d])
        let preview = try await f.engine.preview(linkID: f.link.id, destination: f.destination)
        f.destination.setFault(.replaceThrows)
        await #expect(throws: OpenShareError.self) {
            try await f.engine.apply(preview, decisions: OpenShareSyncDecisions(), destination: f.destination)
        }
        #expect(titles(f) == ["Alpha", "Beta", "Gamma"])
        let saved = try #require(await f.store.link(id: f.link.id))
        #expect(saved.snapshot.tracks.map(\.title) == ["Alpha", "Beta", "Gamma"])
        #expect(saved.lastOutcome == .failed)
        #expect(await f.store.history(linkID: f.link.id).first?.outcome == .failed)
        try? FileManager.default.removeItem(at: f.storage.rootDirectory)
    }

    @Test func corruptedWriteIsRolledBack() async throws {
        let f = try await fixture(source: [a, d], local: [a, b, c], catalog: [a, b, c, d])
        let preview = try await f.engine.preview(linkID: f.link.id, destination: f.destination)
        f.destination.setFault(.replaceCorrupts)
        do {
            _ = try await f.engine.apply(preview, decisions: OpenShareSyncDecisions(), destination: f.destination)
            Issue.record("apply should have failed")
        } catch let error as OpenShareError {
            guard case .syncFailed = error else {
                Issue.record("unexpected error \(error)")
                return
            }
        }
        #expect(titles(f) == ["Alpha", "Beta", "Gamma"])
        #expect(f.destination.replaceCalls == 2)
        try? FileManager.default.removeItem(at: f.storage.rootDirectory)
    }

    @Test func stalePreviewIsRejected() async throws {
        let f = try await fixture(source: [a, b, d], local: [a, b], catalog: [a, b, d, e])
        let preview = try await f.engine.preview(linkID: f.link.id, destination: f.destination)
        f.destination.mutate(f.playlistID) { $0.tracks.append(catalogTrack(for: e)) }
        await #expect(throws: OpenShareError.self) {
            try await f.engine.apply(preview, decisions: OpenShareSyncDecisions(), destination: f.destination)
        }
        #expect(titles(f) == ["Alpha", "Beta", "Epsilon"])
        try? FileManager.default.removeItem(at: f.storage.rootDirectory)
    }

    @Test func localRenameAfterPreviewPreservesLocalEdit() async throws {
        let f = try await fixture(source: [a, d], local: [a], catalog: [a, d])
        defer { try? FileManager.default.removeItem(at: f.storage.rootDirectory) }
        f.provider.set(title: "Source edit")
        let preview = try await f.engine.preview(linkID: f.link.id, destination: f.destination)
        f.destination.mutate(f.playlistID) { $0.name = "My edit" }
        await #expect(throws: OpenShareError.self) {
            try await f.engine.apply(preview, decisions: OpenShareSyncDecisions(), destination: f.destination)
        }
        #expect(f.destination.playlist(f.playlistID)?.name == "My edit")
        #expect(titles(f) == ["Alpha"])
    }

    @Test func unresolvedConflictsBlockApply() async throws {
        let f = try await fixture(source: [a, b], local: [a, b], catalog: [a, b, e], policy: .ask)
        f.destination.mutate(f.playlistID) { $0.tracks.append(catalogTrack(for: e)) }
        let preview = try await f.engine.preview(linkID: f.link.id, destination: f.destination)
        #expect(preview.plan.unresolvedConflicts.count == 1)
        await #expect(throws: OpenShareError.syncConflictsUnresolved(count: 1)) {
            try await f.engine.apply(preview, decisions: OpenShareSyncDecisions(), destination: f.destination)
        }
        let id = try #require(preview.plan.conflicts.first?.id)
        _ = try await f.engine.apply(preview, decisions: OpenShareSyncDecisions(resolutions: [id: .keepLocal]), destination: f.destination)
        #expect(titles(f) == ["Alpha", "Beta", "Epsilon"])
        let saved = try #require(await f.store.link(id: f.link.id))
        #expect(saved.acknowledgedLocalTrackIDs == [catalogTrack(for: e).id])
        #expect(try await f.engine.preview(linkID: f.link.id, destination: f.destination).isUpToDate)
        try? FileManager.default.removeItem(at: f.storage.rootDirectory)
    }

    @Test func keptLocalRemovalIsRemembered() async throws {
        let f = try await fixture(source: [a, b, c], local: [a, b, c], catalog: [a, b, c], policy: .ask)
        f.destination.mutate(f.playlistID) { $0.tracks.remove(at: 1) }
        let preview = try await f.engine.preview(linkID: f.link.id, destination: f.destination)
        let id = try #require(preview.plan.conflicts.first?.id)
        _ = try await f.engine.apply(preview, decisions: OpenShareSyncDecisions(resolutions: [id: .keepLocal]), destination: f.destination)
        #expect(titles(f) == ["Alpha", "Gamma"])
        #expect(try await f.engine.preview(linkID: f.link.id, destination: f.destination).isUpToDate)
        try? FileManager.default.removeItem(at: f.storage.rootDirectory)
    }

    @Test func metadataChangesAreApplied() async throws {
        let f = try await fixture(source: [a, b], local: [a, b], catalog: [a, b])
        f.provider.set(title: "Renamed")
        let preview = try await f.engine.preview(linkID: f.link.id, destination: f.destination)
        #expect(preview.plan.metadata.map(\.field) == [.name])
        let result = try await f.engine.apply(preview, decisions: OpenShareSyncDecisions(), destination: f.destination)
        #expect(result.changes.metadata == 1)
        #expect(f.destination.playlist(f.playlistID)?.name == "Renamed")
        #expect(result.link.playlistName == "Renamed")
        #expect(try await f.engine.preview(linkID: f.link.id, destination: f.destination).isUpToDate)
        try? FileManager.default.removeItem(at: f.storage.rootDirectory)
    }

    @Test func reportsInaccessibleRateLimitedAndOfflineSources() async throws {
        let f = try await fixture(source: [a], local: [a], catalog: [a])
        let cases: [(OpenShareError, OpenShareSyncOutcome)] = [
            (.privateOrInaccessible("This playlist"), .inaccessible), (.notFound("This playlist"), .inaccessible),
            (.rateLimited(retryAfterSeconds: 120), .rateLimited), (.network("You're offline."), .offline),
        ]
        for (error, outcome) in cases {
            f.provider.set(error: error)
            await #expect(throws: error) { try await f.engine.preview(linkID: f.link.id, destination: f.destination) }
            let saved = try #require(await f.store.link(id: f.link.id))
            #expect(saved.lastOutcome == outcome)
            #expect(saved.lastMessage == error.userMessage)
        }
        #expect(titles(f) == ["Alpha"])
        try? FileManager.default.removeItem(at: f.storage.rootDirectory)
    }

    @Test func missingDestinationPlaylistIsReported() async throws {
        let f = try await fixture(source: [a], local: [a], catalog: [a])
        try await f.destination.deletePlaylist(id: f.playlistID)
        await #expect(throws: OpenShareError.destinationPlaylistMissing(name: "Source")) {
            try await f.engine.preview(linkID: f.link.id, destination: f.destination)
        }
        #expect(await f.store.link(id: f.link.id)?.lastOutcome == .destinationMissing)
        try? FileManager.default.removeItem(at: f.storage.rootDirectory)
    }

    @Test func readsBatchesAndReportsIncompleteSources() async throws {
        let many = (0..<25).map { makeTrack("Song \($0)", "Artist", seconds: 100 + $0) }
        let f = try await fixture(source: many, local: Array(many.prefix(10)), catalog: many)
        f.provider.set(pageSize: 10)
        let preview = try await f.engine.preview(linkID: f.link.id, destination: f.destination)
        #expect(preview.plan.sourceIsComplete)
        #expect(preview.plan.additions.count == 15)

        f.provider.set(tracks: Array(many.dropFirst(2)))
        f.provider.set(batchError: .network("Couldn't reach the service."))
        let partial = try await f.engine.preview(linkID: f.link.id, destination: f.destination)
        #expect(!partial.plan.sourceIsComplete)
        #expect(partial.plan.incompleteReason != nil)
        #expect(partial.plan.removals.isEmpty)
        #expect(partial.plan.sourceTrackCount == 10)
        try? FileManager.default.removeItem(at: f.storage.rootDirectory)
    }

    @Test func backgroundSyncOnlyAppliesAdditionsAndQueuesTheRest() async throws {
        let f = try await fixture(source: [a, c, d], local: [a, b, c], catalog: [a, b, c, d], policy: .mirrorSource)
        let deadline = Date().addingTimeInterval(60)
        #expect(await f.engine.runBackground(destination: f.destination, deadline: deadline, isCancelled: { false }).isEmpty)
        #expect(titles(f) == ["Alpha", "Beta", "Gamma"])

        try await f.store.setSettings(OpenShareSyncSettings(backgroundSyncEnabled: true))
        let entries = await f.engine.runBackground(destination: f.destination, deadline: deadline, isCancelled: { false })
        #expect(entries.count == 1)
        #expect(entries.first?.trigger == .background)
        #expect(entries.first?.changes.added == 1)
        #expect(titles(f) == ["Alpha", "Beta", "Gamma", "Delta"])
        let saved = try #require(await f.store.link(id: f.link.id))
        #expect(saved.pendingReview?.removed == 1)

        let review = try await f.engine.preview(linkID: f.link.id, destination: f.destination)
        #expect(review.plan.removals.map(\.track.title) == ["Beta"])
        #expect(review.plan.additions.isEmpty)
        _ = try await f.engine.apply(review, decisions: OpenShareSyncDecisions(), destination: f.destination)
        #expect(titles(f) == ["Alpha", "Gamma", "Delta"])
        #expect(await f.store.link(id: f.link.id)?.pendingReview == nil)
        try? FileManager.default.removeItem(at: f.storage.rootDirectory)
    }

    @Test func backgroundSyncRespectsAskPolicyCancellationAndDeadline() async throws {
        let f = try await fixture(source: [a, b, d], local: [a, b], catalog: [a, b, d], policy: .ask)
        try await f.store.setSettings(OpenShareSyncSettings(backgroundSyncEnabled: true))
        _ = await f.engine.runBackground(destination: f.destination, deadline: Date().addingTimeInterval(-1), isCancelled: { false })
        #expect(await f.store.link(id: f.link.id)?.lastCheckedAt == nil)
        _ = await f.engine.runBackground(destination: f.destination, deadline: Date().addingTimeInterval(60), isCancelled: { true })
        #expect(await f.store.link(id: f.link.id)?.lastCheckedAt == nil)

        let entries = await f.engine.runBackground(destination: f.destination, deadline: Date().addingTimeInterval(60), isCancelled: { false })
        #expect(entries.map(\.outcome) == [.pendingReview])
        #expect(titles(f) == ["Alpha", "Beta"])
        #expect(await f.store.link(id: f.link.id)?.pendingReview?.added == 1)
        try? FileManager.default.removeItem(at: f.storage.rootDirectory)
    }

    @Test func manualLinkMapsExistingSongsWithoutTouchingThePlaylist() async throws {
        let storage = temporaryStorage()
        let store = SyncLinkStore(storage: storage)
        let provider = ScriptedProvider(tracks: [a, b, d])
        let destination = InMemoryDestination()
        destination.addToCatalog([a, b, d, e].map { catalogTrack(for: $0) })
        let playlistID = destination.seed(name: "Mine", tracks: [a, e, b].map { catalogTrack(for: $0) })
        let engine = PlaylistSyncEngine(registry: OpenShareProviderRegistry(providers: [provider]), store: store, http: nil, retry: .none)
        let link = try await engine.createLink(
            reference: ScriptedProvider.reference, destinationPlaylistID: playlistID, destination: destination, policy: .ask
        )
        #expect(link.snapshot.tracks.map(\.title) == ["Alpha", "Beta"])
        #expect(link.acknowledgedLocalTrackIDs == [catalogTrack(for: e).id])
        #expect(destination.playlist(playlistID)?.tracks.count == 3)
        let preview = try await engine.preview(linkID: link.id, destination: destination)
        #expect(preview.plan.additions.map(\.track.title) == ["Delta"])
        #expect(preview.plan.conflicts.isEmpty)
        await #expect(throws: OpenShareError.self) {
            try await engine.createLink(reference: ScriptedProvider.reference, destinationPlaylistID: playlistID, destination: destination, policy: .ask)
        }
        try? FileManager.default.removeItem(at: storage.rootDirectory)
    }
}

@Suite struct SyncLinkStoreTests {
    @Test func linksPersistAcrossStoreInstances() async throws {
        let storage = temporaryStorage()
        let link = OpenShareSyncLink(
            reference: ScriptedProvider.reference, destination: OpenShareDestinationIdentity(id: "d", displayName: "D"),
            destinationPlaylistID: "pl-1", playlistName: "Mix", policy: .keepLocalAdditions,
            snapshot: baseSnapshot([makeTrack("Alpha", "One")])
        )
        try await SyncLinkStore(storage: storage).save(link)
        try await SyncLinkStore(storage: storage).setSettings(OpenShareSyncSettings(backgroundSyncEnabled: true))
        let reopened = SyncLinkStore(storage: storage)
        let loaded = try #require(await reopened.link(id: link.id))
        #expect(loaded.policy == .keepLocalAdditions)
        #expect(loaded.snapshot.tracks.count == 1)
        #expect(loaded.reference == link.reference)
        #expect(await reopened.settings().backgroundSyncEnabled)
        #expect(await reopened.link(destination: link.destination, playlistID: "pl-1")?.id == link.id)
        try await reopened.remove(id: link.id)
        #expect(await SyncLinkStore(storage: storage).links().isEmpty)
        try? FileManager.default.removeItem(at: storage.rootDirectory)
    }

    @Test func decodingIsAdditive() throws {
        let json = """
        {"id":"L1","reference":{"provider":"spotify","kind":"playlist","id":"abc"},
         "destination":{"id":"d","displayName":"D"},"destinationPlaylistID":"pl-1",
         "snapshot":{"tracks":[{"id":"k#0"}]},"futureField":42}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let link = try decoder.decode(OpenShareSyncLink.self, from: Data(json.utf8))
        #expect(link.policy == .ask)
        #expect(link.includedInBackgroundSync)
        #expect(link.acknowledgedLocalTrackIDs.isEmpty)
        #expect(link.snapshot.isComplete)
        #expect(link.snapshot.tracks.first?.key == "k#0")
        #expect(link.snapshot.tracks.first?.excludedLocally == false)
        #expect(link.pendingReview == nil)
        let minimal = try decoder.decode(OpenShareSyncLink.self, from: Data("""
        {"id":"L2","reference":{"provider":"spotify","kind":"playlist","id":"abc"},
         "destination":{"id":"d","displayName":"D"},"destinationPlaylistID":"pl-2"}
        """.utf8))
        #expect(minimal.snapshot.tracks.isEmpty)
        let entry = try decoder.decode(OpenShareSyncHistoryEntry.self, from: Data("""
        {"linkID":"L1","date":"2026-01-01T00:00:00Z","outcome":"applied"}
        """.utf8))
        #expect(entry.trigger == .manual)
        #expect(entry.changes.isEmpty)
        #expect(try decoder.decode(OpenShareSyncSettings.self, from: Data("{}".utf8)).backgroundSyncEnabled == false)
    }

    @Test func historyIsBoundedAndNewestFirst() async {
        let storage = temporaryStorage()
        let store = SyncLinkStore(storage: storage)
        let start = Date(timeIntervalSince1970: 1_000_000)
        for index in 0..<(OpenShareLimits.maxSyncHistoryEntries + 25) {
            await store.appendHistory(OpenShareSyncHistoryEntry(
                linkID: index.isMultiple(of: 2) ? "even" : "odd", playlistName: "Mix", date: start.addingTimeInterval(Double(index)),
                trigger: .manual, outcome: .upToDate
            ))
        }
        let all = await SyncLinkStore(storage: storage).history()
        #expect(all.count == OpenShareLimits.maxSyncHistoryEntries)
        #expect(all.first?.date == start.addingTimeInterval(Double(OpenShareLimits.maxSyncHistoryEntries + 24)))
        #expect(await store.history(linkID: "odd").allSatisfy { $0.linkID == "odd" })
        await store.clearHistory()
        #expect(await SyncLinkStore(storage: storage).history().isEmpty)
        try? FileManager.default.removeItem(at: storage.rootDirectory)
    }

    @Test func completedURLTransferCreatesALink() async throws {
        let storage = temporaryStorage()
        let a = makeTrack("Alpha", "One", seconds: 180)
        let b = makeTrack("Beta", "Two", seconds: 190)
        let c = makeTrack("Gamma", "Three", seconds: 200)
        let provider = ScriptedProvider(tracks: [a, b, c])
        let destination = InMemoryDestination()
        destination.addToCatalog([a, c].map { catalogTrack(for: $0) })
        let client = OpenShareClient(providers: [provider], storage: storage)
        let result = try await client.transfer(from: "https://open.spotify.com/playlist/abc", to: destination)
        #expect(result.outcome == .completedWithErrors)
        let link = try #require(await client.syncLink(forTransfer: result.transferID))
        #expect(link.destinationPlaylistID == result.destinationPlaylistID)
        #expect(link.snapshot.tracks.map(\.isApplied) == [true, false, true])
        #expect(link.failedTrackCount == 1)
        #expect(link.policy == .ask)
        #expect(await client.hasBackgroundSyncWork(for: destination) == false)

        destination.addToCatalog([catalogTrack(for: b)])
        let retried = try await client.retryFailedSyncTracks(linkID: link.id, in: destination)
        #expect(retried.failedTracks.isEmpty)
        #expect(destination.playlist(link.destinationPlaylistID)?.tracks.map(\.title) == ["Alpha", "Beta", "Gamma"])

        let document = OpenShareExporter.document(for: OpenSharePlaylist(title: "File", source: OpenShareSource(provider: .file), tracks: [a]))
        let fileResult = try await client.transfer(document, to: destination)
        #expect(await client.syncLink(forTransfer: fileResult.transferID) == nil)
        try? FileManager.default.removeItem(at: storage.rootDirectory)
    }
}
