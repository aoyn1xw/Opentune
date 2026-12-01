import Foundation
import Testing
@testable import OpenShareCore

@Suite struct PlaylistMergeTests {
    private func source(_ id: String, _ tracks: [OpenShareTrack], unmatched: Set<Int> = [], external: Bool = false) -> OpenShareMergeSource {
        OpenShareMergeSource(
            id: id, title: id, origin: external ? .external(ScriptedProvider.reference) : .library(playlistID: id), tracks: tracks,
            catalogTracks: tracks.enumerated().map { index, track in
                unmatched.contains(index) ? nil : catalogTrack(for: track, id: "cat-\(id)-\(index)")
            },
            failures: Dictionary(uniqueKeysWithValues: unmatched.map { ($0, OpenShareTrackFailure(reason: .notFound)) })
        )
    }

    @Test func identityRules() {
        let studio = makeTrack("Alpha", "One", seconds: 200, isrc: "USAAA0000001")
        #expect(OpenShareTrackIdentity.compare(studio, makeTrack("Alpha", "One", seconds: 203, isrc: "USAAA0000001")).relation == .sameRecording)
        #expect(OpenShareTrackIdentity.compare(studio, makeTrack("Alpha", "One", seconds: 215, isrc: "USAAA0000001")).relation == .different)
        #expect(OpenShareTrackIdentity.compare(makeTrack("Alpha", "One", seconds: 200), makeTrack("alpha", "ONE", seconds: 201)).relation == .sameRecording)
        #expect(OpenShareTrackIdentity.compare(studio, makeTrack("Alpha", "One", seconds: 200, isrc: "USAAA0000002")).relation == .unverified)
        #expect(OpenShareTrackIdentity.compare(makeTrack("Alpha", "One", seconds: 200), makeTrack("Alpha", "One", seconds: 204)).relation == .unverified)
        #expect(OpenShareTrackIdentity.compare(makeTrack("Alpha", "One", seconds: 200), makeTrack("Alpha", "One", seconds: 290)).relation == .different)
        #expect(OpenShareTrackIdentity.compare(makeTrack("Alpha", "One"), makeTrack("Alpha", "Somebody Else")).relation == .different)
        #expect(OpenShareTrackIdentity.compare(makeTrack("Alpha", "One"), makeTrack("Omega", "One")).relation == .different)
        for variant in ["Alpha (Live)", "Alpha - Remix", "Alpha (Instrumental)", "Alpha (Acoustic)"] {
            #expect(OpenShareTrackIdentity.compare(makeTrack("Alpha", "One"), makeTrack(variant, "One")).relation == .versionVariant)
            #expect(OpenShareTrackIdentity.compare(studio, makeTrack(variant, "One", isrc: "USAAA0000001")).relation == .versionVariant)
        }
        #expect(OpenShareTrackIdentity.compare(makeTrack("Alpha", "One", explicit: true), makeTrack("Alpha", "One", explicit: false)).relation == .versionVariant)
        #expect(OpenShareTrackIdentity.compare(makeTrack("Alpha", "One", explicit: false), makeTrack("Alpha", "One", explicit: true)).relation == .versionVariant)
        #expect(OpenShareTrackIdentity.compare(makeTrack("Alpha", "One"), makeTrack("Alpha (Remastered 2011)", "One")).relation == .unverified)
    }

    @Test func concatenatesInSelectionOrderAndDropsCrossPlaylistDuplicates() {
        let a = makeTrack("Alpha", "One"), b = makeTrack("Beta", "Two"), c = makeTrack("Gamma", "Three")
        let plan = PlaylistMergeEngine.plan(sources: [source("first", [a, b]), source("second", [c, a])])
        #expect(plan.entries.map(\.track.title) == ["Alpha", "Beta", "Gamma"])
        #expect(plan.removed.map(\.id) == ["1-1"])
        #expect(plan.totalTrackCount == 4)
        let group = plan.duplicateGroups.first
        #expect(group?.kind == .sameRecording)
        #expect(group?.spansPlaylists == true)
        #expect(group?.isCollapsed == true)
        #expect(group?.reasons.isEmpty == false)

        let kept = PlaylistMergeEngine.plan(
            sources: [source("first", [a, b]), source("second", [c, a])],
            options: OpenShareMergeOptions(expandedGroupIDs: [group?.id ?? ""])
        )
        #expect(kept.entries.count == 4)
        let disabled = PlaylistMergeEngine.plan(
            sources: [source("first", [a, b]), source("second", [c, a])],
            options: OpenShareMergeOptions(removesDuplicatesAcrossPlaylists: false)
        )
        #expect(disabled.entries.map(\.track.title) == ["Alpha", "Beta", "Gamma", "Alpha"])
    }

    @Test func intentionalDuplicatesInsideOnePlaylistArePreserved() {
        let a = makeTrack("Alpha", "One"), b = makeTrack("Beta", "Two")
        let sources = [source("first", [a, b, a]), source("second", [a])]
        let plan = PlaylistMergeEngine.plan(sources: sources)
        #expect(plan.entries.map(\.id) == ["0-0", "0-1", "0-2"])
        let strict = PlaylistMergeEngine.plan(sources: sources, options: OpenShareMergeOptions(removesDuplicatesWithinPlaylist: true))
        #expect(strict.entries.map(\.id) == ["0-0", "0-1"])
        let single = PlaylistMergeEngine.plan(sources: [source("first", [a, b, a])])
        #expect(single.entries.count == 3)
        #expect(single.duplicateGroups.first?.spansPlaylists == false)
        #expect(single.duplicateGroups.first?.isCollapsed == false)
    }

    @Test func versionsAreNeverMergedWithoutAnExplicitChoice() {
        let live = makeTrack("Alpha (Live)", "One", seconds: 200)
        let remix = makeTrack("Alpha (Remix)", "One", seconds: 200)
        let instrumental = makeTrack("Alpha (Instrumental)", "One", seconds: 200)
        let clean = makeTrack("Alpha", "One", seconds: 200, explicit: false)
        let explicit = makeTrack("Alpha", "One", seconds: 200, explicit: true)
        let sources = [source("first", [explicit]), source("second", [live, remix, instrumental, clean])]
        let plan = PlaylistMergeEngine.plan(
            sources: sources, options: OpenShareMergeOptions(removesDuplicatesWithinPlaylist: true)
        )
        #expect(plan.entries.count == 5)
        #expect(plan.removed.isEmpty)
        let variants = plan.duplicateGroups.filter { $0.kind == .versionVariant }
        #expect(variants.count == 1)
        #expect(variants.first?.clusters.count == 5)
        #expect(variants.first?.isCollapsed == false)
        #expect(plan.duplicateGroups.filter { $0.kind == .sameRecording }.isEmpty)

        let collapsed = PlaylistMergeEngine.plan(
            sources: sources, options: OpenShareMergeOptions(collapsedGroupIDs: [variants.first?.id ?? ""])
        )
        #expect(collapsed.entries.map(\.id) == ["0-0"])
        #expect(collapsed.removed.count == 4)
    }

    @Test func cleanAndExplicitAreNotMergedThroughAnUnflaggedCopy() {
        let unflagged = makeTrack("Alpha", "One", seconds: 200)
        let explicit = makeTrack("Alpha", "One", seconds: 200, explicit: true)
        let clean = makeTrack("Alpha", "One", seconds: 200, explicit: false)
        let plan = PlaylistMergeEngine.plan(sources: [source("a", [unflagged]), source("b", [explicit]), source("c", [clean])])
        #expect(plan.entries.map(\.id) == ["0-0", "2-0"])
        #expect(plan.removed.map(\.id) == ["1-0"])
        #expect(plan.duplicateGroups.contains { $0.kind == .versionVariant && !$0.isCollapsed && $0.entryIDs.contains("2-0") })
    }

    @Test func sameCatalogSongIsADuplicateEvenWhenMetadataDiffers() {
        let local = makeTrack("Alpha", "One", seconds: 200)
        let external = makeTrack("Alpha - 2011 Remaster", "One", seconds: 204)
        var first = source("first", [local])
        var second = source("second", [external], external: true)
        first.catalogTracks = [catalogTrack(for: local, id: "same")]
        second.catalogTracks = [catalogTrack(for: local, id: "same")]
        let plan = PlaylistMergeEngine.plan(sources: [first, second])
        #expect(plan.entries.count == 1)
        #expect(plan.duplicateGroups.first?.reasons.first == "Same catalog song")
    }

    @Test func unmatchedExternalTracksAreReportedNotSaved() {
        let a = makeTrack("Alpha", "One"), b = makeTrack("Beta", "Two"), c = makeTrack("Gamma", "Three")
        let plan = PlaylistMergeEngine.plan(sources: [source("first", [a]), source("ext", [b, c], unmatched: [1], external: true)])
        #expect(plan.entries.map(\.track.title) == ["Alpha", "Beta"])
        #expect(plan.unmatched.map(\.track.title) == ["Gamma"])
        #expect(plan.unmatched.first?.failure?.reason == .notFound)
    }

    @Test func orderingModes() {
        let tracks = [makeTrack("Zulu", "Beatles"), makeTrack("alpha", "Zappa"), makeTrack("Mike", "abba"), makeTrack("Bravo", "Beatles")]
        let sources = [source("first", Array(tracks.prefix(2))), source("second", Array(tracks.suffix(2)))]
        #expect(PlaylistMergeEngine.plan(sources: sources).entries.map(\.track.title) == ["Zulu", "alpha", "Mike", "Bravo"])
        #expect(PlaylistMergeEngine.plan(sources: sources, options: OpenShareMergeOptions(ordering: .title)).entries.map(\.track.title)
            == ["alpha", "Bravo", "Mike", "Zulu"])
        #expect(PlaylistMergeEngine.plan(sources: sources, options: OpenShareMergeOptions(ordering: .artist)).entries.map(\.track.title)
            == ["Mike", "Bravo", "Zulu", "alpha"])
    }

    @Test func savesAsNewPlaylistAndRollsBackOnFailure() async throws {
        let a = makeTrack("Alpha", "One"), b = makeTrack("Beta", "Two"), c = makeTrack("Gamma", "Three")
        let destination = InMemoryDestination()
        let first = destination.seed(name: "First", tracks: [a, b].map { catalogTrack(for: $0) })
        let second = destination.seed(name: "Merged", tracks: [c, a].map { catalogTrack(for: $0) })
        let sources = [
            try await PlaylistMergeEngine.librarySource(playlistID: first, destination: destination),
            try await PlaylistMergeEngine.librarySource(playlistID: second, destination: destination),
        ]
        let plan = PlaylistMergeEngine.plan(sources: sources)
        #expect(plan.entries.count == 3)
        let result = try await PlaylistMergeEngine.save(plan, name: "Merged", artwork: .custom(Data([1, 2, 3])), to: destination)
        #expect(result.playlistName == "Merged (2)")
        #expect(result.addedTrackCount == 3 && result.removedDuplicateCount == 1)
        let saved = try #require(destination.playlist(result.playlistID))
        #expect(saved.tracks.map(\.title) == ["Alpha", "Beta", "Gamma"])
        #expect(saved.artwork == Data([1, 2, 3]))
        #expect(destination.playlist(first)?.tracks.count == 2)

        destination.setFault(.insertThrows)
        let before = try await destination.playlists().count
        await #expect(throws: OpenShareError.self) { try await PlaylistMergeEngine.save(plan, name: "Broken", to: destination) }
        #expect(try await destination.playlists().count == before)
        await #expect(throws: OpenShareError.nothingToMerge) {
            try await PlaylistMergeEngine.save(PlaylistMergeEngine.plan(sources: []), name: "Empty", to: destination)
        }
    }

    @Test func externalSourcesAreMatchedThroughTheMatchingEngine() async throws {
        let a = makeTrack("Alpha", "One", seconds: 180), live = makeTrack("Alpha (Live)", "One", seconds: 180)
        let b = makeTrack("Beta", "Two", seconds: 190)
        let provider = ScriptedProvider(tracks: [a, live, b])
        let destination = InMemoryDestination()
        destination.addToCatalog([catalogTrack(for: a), catalogTrack(for: b)])
        let storage = temporaryStorage()
        let client = OpenShareClient(providers: [provider], storage: storage)
        let external = try await client.mergeSource(from: "https://open.spotify.com/playlist/abc", matchingIn: destination)
        #expect(external.catalogTracks.map { $0?.title } == ["Alpha", nil, "Beta"])
        #expect(external.failures[1] != nil)
        let local = try await client.mergeSource(
            libraryPlaylistID: destination.seed(name: "Local", tracks: [catalogTrack(for: a)]), in: destination
        )
        let plan = client.mergePlan(sources: [local, external])
        #expect(plan.entries.map(\.track.title) == ["Alpha", "Beta"])
        #expect(plan.unmatched.map(\.track.title) == ["Alpha (Live)"])
        try? FileManager.default.removeItem(at: storage.rootDirectory)
    }
}
