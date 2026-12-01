import Foundation
import Testing
@testable import OpenShareCore

@Suite struct PlaylistDiffTests {
    let a = makeTrack("Alpha", "One", seconds: 180)
    let b = makeTrack("Beta", "Two", seconds: 190)
    let c = makeTrack("Gamma", "Three", seconds: 200)
    let d = makeTrack("Delta", "Four", seconds: 210)
    let e = makeTrack("Epsilon", "Five", seconds: 220)

    private func plan(
        base: [OpenShareTrack], source: [OpenShareTrack], local: [OpenShareTrack], policy: OpenShareSyncPolicy = .ask,
        complete: Bool = true, acknowledged: [String] = [], failing: Set<Int> = []
    ) -> OpenShareSyncPlan {
        OpenSharePlaylistDiff.plan(
            base: baseSnapshot(base, failing: failing), baseLocalName: "Source", source: sourceState(source, complete: complete),
            local: localState(local), policy: policy, acknowledgedLocalTrackIDs: acknowledged
        )
    }

    private func titles(_ composition: OpenShareSyncComposition, _ plan: OpenShareSyncPlan) -> [String] {
        composition.slots.map { slot in
            switch slot {
            case let .existing(localIndex): return plan.local.tracks[localIndex].title
            case let .new(sourceIndex): return "+" + plan.source.entries[sourceIndex].track.title
            }
        }
    }

    @Test func identicalPlaylistsProduceNoChanges() throws {
        let result = plan(base: [a, b, c], source: [a, b, c], local: [a, b, c])
        #expect(result.isEmpty)
        #expect(!result.hasDestructiveChanges)
        #expect(try OpenSharePlaylistDiff.compose(result).slots.count == 3)
    }

    @Test func detectsAdditionsAndPlacesThemInSourceOrder() throws {
        let result = plan(base: [a, b, c], source: [a, d, b, c, e], local: [a, b, c])
        #expect(result.additions.map(\.track.title) == ["Delta", "Epsilon"])
        #expect(result.removals.isEmpty && result.moves.isEmpty && result.conflicts.isEmpty)
        #expect(!result.hasDestructiveChanges)
        let composition = try OpenSharePlaylistDiff.compose(result)
        #expect(titles(composition, result) == ["Alpha", "+Delta", "Beta", "Gamma", "+Epsilon"])
    }

    @Test func detectsRemovals() throws {
        let result = plan(base: [a, b, c], source: [a, c], local: [a, b, c])
        #expect(result.removals.map(\.track.title) == ["Beta"])
        #expect(result.hasDestructiveChanges)
        let composition = try OpenSharePlaylistDiff.compose(result)
        #expect(titles(composition, result) == ["Alpha", "Gamma"])
        #expect(composition.removedLocalIndices == [1])
    }

    @Test func detectsMovesWithMinimalSet() throws {
        let result = plan(base: [a, b, c, d], source: [d, a, b, c], local: [a, b, c, d])
        #expect(result.moves.map(\.title) == ["Delta"])
        #expect(result.moves.first?.toIndex == 0)
        #expect(result.conflicts.isEmpty)
        let composition = try OpenSharePlaylistDiff.compose(result)
        #expect(titles(composition, result) == ["Delta", "Alpha", "Beta", "Gamma"])
        #expect(composition.movedCount == 1)
    }

    @Test func keepsIntentionalDuplicatesAndRemovesOnlyOneOccurrence() throws {
        let entries = OpenSharePlaylistDiff.entries(for: [a, b, a], provider: .spotify)
        #expect(Set(entries.map(\.id)).count == 3)
        #expect(entries[0].key == entries[2].key)

        let unchanged = plan(base: [a, b, a], source: [a, b, a], local: [a, b, a])
        #expect(unchanged.isEmpty)

        let removedOne = plan(base: [a, b, a], source: [a, b], local: [a, b, a])
        #expect(removedOne.removals.count == 1)
        #expect(removedOne.removals.first?.localIndex == 2)
        #expect(titles(try OpenSharePlaylistDiff.compose(removedOne), removedOne) == ["Alpha", "Beta"])

        let addedDuplicate = plan(base: [a, b], source: [a, b, a], local: [a, b])
        #expect(addedDuplicate.additions.count == 1)
        #expect(titles(try OpenSharePlaylistDiff.compose(addedDuplicate), addedDuplicate) == ["Alpha", "Beta", "+Alpha"])
    }

    @Test func detectsMetadataChangesAndRenameConflicts() throws {
        var base = baseSnapshot([a, b])
        base.description = "Old"
        base.artworkURL = URL(string: "https://example.com/1.jpg")
        var source = sourceState([a, b], name: "Renamed")
        source.description = "New"
        source.artworkURL = URL(string: "https://example.com/2.jpg")
        var local = localState([a, b])
        local.description = "Old"
        let clean = OpenSharePlaylistDiff.plan(base: base, baseLocalName: "Source", source: source, local: local, policy: .ask)
        #expect(Set(clean.metadata.map(\.field)) == [.name, .description, .artwork])
        #expect(clean.conflicts.isEmpty)
        let composition = try OpenSharePlaylistDiff.compose(clean, decisions: OpenShareSyncDecisions(skippedMetadata: [.description]))
        #expect(composition.name == "Renamed")
        #expect(!composition.updatesDescription)
        #expect(composition.artworkURL?.absoluteString == "https://example.com/2.jpg")

        local.name = "My Mix"
        local.description = "Mine"
        let conflicted = OpenSharePlaylistDiff.plan(base: base, baseLocalName: "Source", source: source, local: local, policy: .ask)
        #expect(Set(conflicted.conflicts.map(\.kind)) == [.renamedLocally, .descriptionEditedLocally])
        #expect(conflicted.metadata.map(\.field) == [.artwork])
        #expect(throws: OpenShareError.syncConflictsUnresolved(count: 2)) { try OpenSharePlaylistDiff.compose(conflicted) }
        let kept = try OpenSharePlaylistDiff.compose(
            conflicted, decisions: OpenShareSyncDecisions(resolutions: ["name": .keepLocal, "description": .takeSource])
        )
        #expect(kept.name == nil)
        #expect(kept.description == "New" && kept.updatesDescription)

        let withoutArtwork = OpenSharePlaylistDiff.plan(
            base: base, baseLocalName: "Source", source: source, local: localState([a, b]), policy: .ask, supportsArtwork: false,
            supportsDescriptions: false
        )
        #expect(withoutArtwork.metadata.map(\.field) == [.name])
    }

    @Test func customNameMakesSourceRenameAConflict() {
        let result = OpenSharePlaylistDiff.plan(
            base: baseSnapshot([a]), baseLocalName: "My Custom Name", source: sourceState([a], name: "Renamed"),
            local: localState([a], name: "My Custom Name"), policy: .mirrorSource
        )
        #expect(result.conflicts.map(\.kind) == [.renamedLocally])
        #expect(result.conflicts.first?.suggested == .takeSource)
    }

    @Test func threeWayLocalRemovalStillInSourceIsAConflict() throws {
        let result = plan(base: [a, b, c], source: [a, b, c], local: [a, c])
        #expect(result.conflicts.map(\.kind) == [.removedLocally])
        #expect(result.additions.isEmpty && result.removals.isEmpty)
        #expect(result.unresolvedConflicts.count == 1)
        let id = try #require(result.conflicts.first?.id)

        let keep = try OpenSharePlaylistDiff.compose(result, decisions: OpenShareSyncDecisions(resolutions: [id: .keepLocal]))
        #expect(titles(keep, result) == ["Alpha", "Gamma"])
        #expect(keep.excludedEntryIDs.count == 1)

        let take = try OpenSharePlaylistDiff.compose(result, decisions: OpenShareSyncDecisions(resolutions: [id: .takeSource]))
        #expect(titles(take, result) == ["Alpha", "+Beta", "Gamma"])
    }

    @Test func threeWayLocalAdditionIsAConflictUnlessAcknowledged() throws {
        let result = plan(base: [a, b], source: [a, b], local: [a, e, b])
        #expect(result.conflicts.map(\.kind) == [.addedLocally])
        let id = try #require(result.conflicts.first?.id)
        let keep = try OpenSharePlaylistDiff.compose(result, decisions: OpenShareSyncDecisions(resolutions: [id: .keepLocal]))
        #expect(titles(keep, result) == ["Alpha", "Epsilon", "Beta"])
        #expect(keep.keptLocalAdditionIndices == [1])
        let remove = try OpenSharePlaylistDiff.compose(result, decisions: OpenShareSyncDecisions(resolutions: [id: .takeSource]))
        #expect(titles(remove, result) == ["Alpha", "Beta"])

        let acknowledged = plan(base: [a, b], source: [a, b], local: [a, e, b], acknowledged: [catalogTrack(for: e).id])
        #expect(acknowledged.isEmpty)
        #expect(titles(try OpenSharePlaylistDiff.compose(acknowledged), acknowledged) == ["Alpha", "Epsilon", "Beta"])
    }

    @Test func threeWayLocalReorderIsAConflict() throws {
        let result = plan(base: [a, b, c], source: [a, b, c, d], local: [c, a, b])
        #expect(result.conflicts.map(\.kind) == [.reorderedLocally])
        #expect(result.summary.moved == 0)
        let keep = try OpenSharePlaylistDiff.compose(result, decisions: OpenShareSyncDecisions(resolutions: ["order": .keepLocal]))
        #expect(titles(keep, result) == ["Gamma", "+Delta", "Alpha", "Beta"])
        #expect(!keep.usesSourceOrder)
        let take = try OpenSharePlaylistDiff.compose(result, decisions: OpenShareSyncDecisions(resolutions: ["order": .takeSource]))
        #expect(titles(take, result) == ["Alpha", "Beta", "Gamma", "+Delta"])
        #expect(take.usesSourceOrder)
    }

    @Test func policiesSuggestResolutions() throws {
        let mirror = plan(base: [a, b, c], source: [a, b, c], local: [a, e, c], policy: .mirrorSource)
        #expect(mirror.conflicts.count == 2)
        #expect(mirror.conflicts.allSatisfy { $0.suggested == .takeSource })
        #expect(titles(try OpenSharePlaylistDiff.compose(mirror), mirror) == ["Alpha", "+Beta", "Gamma"])

        let keepLocal = plan(base: [a, b, c], source: [a, b, c, d], local: [a, e, c], policy: .keepLocalAdditions)
        #expect(keepLocal.conflicts.allSatisfy { $0.suggested == .keepLocal })
        #expect(titles(try OpenSharePlaylistDiff.compose(keepLocal), keepLocal) == ["Alpha", "Epsilon", "Gamma", "+Delta"])

        let ask = plan(base: [a, b, c], source: [a, b, c], local: [a, e, c], policy: .ask)
        #expect(ask.unresolvedConflicts.count == 2)
        #expect(throws: OpenShareError.syncConflictsUnresolved(count: 2)) { try OpenSharePlaylistDiff.compose(ask) }
    }

    @Test func additionsOnlyModeNeverRemovesOrReorders() throws {
        let result = plan(base: [a, b, c], source: [c, a, d], local: [a, b, e, c], policy: .mirrorSource)
        #expect(!result.removals.isEmpty && !result.moves.isEmpty && !result.conflicts.isEmpty)
        let composition = try OpenSharePlaylistDiff.compose(result, decisions: .additionsOnly)
        #expect(titles(composition, result) == ["Alpha", "+Delta", "Beta", "Epsilon", "Gamma"])
        #expect(composition.removedLocalIndices.isEmpty)
        #expect(composition.movedCount == 0)
        #expect(!composition.changesMetadata)
    }

    @Test func incompleteSourceSuppressesRemovalsAndMoves() throws {
        let result = plan(base: [a, b, c, d], source: [b, a, e], local: [a, b, c, d], complete: false)
        #expect(result.removals.isEmpty)
        #expect(result.moves.isEmpty)
        #expect(result.additions.map(\.track.title) == ["Epsilon"])
        #expect(!result.sourceIsComplete)
        let composition = try OpenSharePlaylistDiff.compose(result)
        #expect(titles(composition, result) == ["Alpha", "+Epsilon", "Beta", "Gamma", "Delta"])
    }

    @Test func failedTracksAreRetriedAndRetryOnlyIgnoresNewSongs() throws {
        let result = plan(base: [a, b, c], source: [a, b, c, d], local: [a, c], failing: [1])
        #expect(result.additions.map(\.track.title) == ["Beta", "Delta"])
        #expect(result.additions.map(\.isRetry) == [true, false])
        #expect(result.retryCount == 1)
        #expect(result.conflicts.isEmpty)
        let retry = try OpenSharePlaylistDiff.compose(result, decisions: .retryOnly)
        #expect(titles(retry, result) == ["Alpha", "+Beta", "Gamma"])
    }

    @Test func excludedTracksStayRemoved() throws {
        var base = baseSnapshot([a, b, c])
        base.tracks[1].destinationTrackID = nil
        base.tracks[1].excludedLocally = true
        let result = OpenSharePlaylistDiff.plan(
            base: base, baseLocalName: "Source", source: sourceState([a, b, c]), local: localState([a, c]), policy: .mirrorSource
        )
        #expect(result.isEmpty)
    }

    @Test func longestIncreasingSubsequenceIsMaximal() {
        #expect(OpenSharePlaylistDiff.longestIncreasingSubsequence([3, 0, 1, 2]) == [1, 2, 3])
        #expect(OpenSharePlaylistDiff.longestIncreasingSubsequence([0, 1, 2]).count == 3)
        #expect(OpenSharePlaylistDiff.longestIncreasingSubsequence([]).isEmpty)
        #expect(OpenSharePlaylistDiff.longestIncreasingSubsequence([2, 1, 0]).count == 1)
    }

    @Test func syncKeysPreferStableIdentifiers() {
        let withID = makeTrack("Alpha", "One", sourceID: "abc")
        #expect(OpenShareTrackIdentity.syncKey(for: withID, provider: .appleMusic) == "id:appleMusic:abc")
        let withISRC = makeTrack("Alpha", "One", isrc: "us-aaa-00-00001")
        #expect(OpenShareTrackIdentity.syncKey(for: withISRC, provider: .spotify) == "isrc:USAAA0000001")
        let live = makeTrack("Alpha (Live)", "One")
        let studio = makeTrack("Alpha", "One")
        #expect(OpenShareTrackIdentity.syncKey(for: live, provider: .spotify) != OpenShareTrackIdentity.syncKey(for: studio, provider: .spotify))
        #expect(OpenShareTrackIdentity.syncKey(for: studio, provider: .spotify) == OpenShareTrackIdentity.syncKey(for: makeTrack("alpha", "ONE"), provider: .spotify))
    }
}
