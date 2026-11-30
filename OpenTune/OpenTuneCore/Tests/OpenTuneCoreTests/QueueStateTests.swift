import XCTest
@testable import OpenTuneCore

/** Deterministic generator so shuffle tests are repeatable. */
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private func song(_ id: String) -> Song {
    Song(videoId: id, title: "Title \(id)", artist: "Artist", durationText: "3:00")
}

private func songs(_ ids: String...) -> [Song] { ids.map(song) }

private extension QueueState {
    var ids: [String] { songs.map(\.videoId) }
    var currentId: String? { current?.videoId }
}

final class QueueStateTests: XCTestCase {
    // MARK: Basics

    func testUpdateSongsRefreshesMetadataWithoutMovingAnything() {
        var q = QueueState(songs: songs("a", "b", "c"), start: 1)
        q.append(song("a"))
        var renamed = song("a")
        renamed.title = "Edited"
        XCTAssertTrue(q.updateSongs([renamed]))
        XCTAssertEqual(q.ids, ["a", "b", "c", "a"])
        XCTAssertEqual(q.currentId, "b")
        XCTAssertEqual(q.songs.filter { $0.videoId == "a" }.map(\.title), ["Edited", "Edited"])
        XCTAssertTrue(q.isManual(song("a")))
        XCTAssertFalse(q.updateSongs([renamed]), "unchanged metadata reports no change")
    }

    func testEmptyQueueIsSafe() {
        var q = QueueState()
        XCTAssertNil(q.current)
        XCTAssertTrue(q.upNext.isEmpty)
        XCTAssertEqual(q.index, 0)
        XCTAssertFalse(q.advance(repeatMode: .all))
        XCTAssertFalse(q.retreat())
        XCTAssertFalse(q.jump(to: 0))
        q.removeUpcoming(at: IndexSet([0, 1]))
        q.moveUpcoming(from: IndexSet([0]), to: 2)
        q.clearUpcoming()
        q.toggleShuffle()
        XCTAssertFalse(q.isShuffled)
        XCTAssertTrue(q.isEmpty)
        XCTAssertNil(q.nextIndex(repeatMode: .all))
    }

    func testReplaceClampsInvalidStart() {
        let q = QueueState(songs: songs("a", "b"), start: 7)
        XCTAssertEqual(q.index, 0)
        XCTAssertEqual(q.currentId, "a")
        var r = QueueState(songs: songs("a", "b", "c"), start: 2)
        XCTAssertEqual(r.currentId, "c")
        r.replace(songs("x"), start: -1)
        XCTAssertEqual(r.currentId, "x")
        XCTAssertFalse(r.isShuffled)
    }

    func testUpNextAndCurrent() {
        let q = QueueState(songs: songs("a", "b", "c"), start: 1)
        XCTAssertEqual(q.currentId, "b")
        XCTAssertEqual(q.upNext.map(\.videoId), ["c"])
    }

    // MARK: Advance / retreat / repeat

    func testAdvanceWithRepeatOffStopsAtEnd() {
        var q = QueueState(songs: songs("a", "b"))
        XCTAssertTrue(q.advance(repeatMode: .off))
        XCTAssertEqual(q.currentId, "b")
        XCTAssertFalse(q.advance(repeatMode: .off))
        XCTAssertEqual(q.currentId, "b")
    }

    func testAdvanceWithRepeatAllWraps() {
        var q = QueueState(songs: songs("a", "b"), start: 1)
        XCTAssertEqual(q.nextIndex(repeatMode: .all), 0)
        XCTAssertTrue(q.advance(repeatMode: .all))
        XCTAssertEqual(q.currentId, "a")
    }

    func testAdvanceWithRepeatOneBehavesLikeOffForSkips() {
        var q = QueueState(songs: songs("a", "b"))
        XCTAssertTrue(q.advance(repeatMode: .one))
        XCTAssertFalse(q.advance(repeatMode: .one))
    }

    func testRetreat() {
        var q = QueueState(songs: songs("a", "b"), start: 1)
        XCTAssertTrue(q.retreat())
        XCTAssertEqual(q.currentId, "a")
        XCTAssertFalse(q.retreat())
        XCTAssertEqual(q.index, 0)
    }

    func testRepeatModeCycle() {
        XCTAssertEqual(RepeatMode.off.next, .all)
        XCTAssertEqual(RepeatMode.all.next, .one)
        XCTAssertEqual(RepeatMode.one.next, .off)
    }

    func testJump() {
        var q = QueueState(songs: songs("a", "b", "c"))
        XCTAssertTrue(q.jump(to: 2))
        XCTAssertEqual(q.currentId, "c")
        XCTAssertFalse(q.jump(to: 3))
        XCTAssertFalse(q.jump(to: -1))
        XCTAssertEqual(q.currentId, "c")
    }

    // MARK: Play next / append

    func testPlayNextInsertsAfterCurrentAndIsManual() {
        var q = QueueState(songs: songs("a", "b", "c"))
        q.playNext(song("x"))
        XCTAssertEqual(q.ids, ["a", "x", "b", "c"])
        XCTAssertEqual(q.currentId, "a")
        XCTAssertTrue(q.isManual(song("x")))
        XCTAssertFalse(q.isManual(song("b")))
    }

    func testPlayNextDuplicateBeforeCurrentKeepsIndexOnPlayingSong() {
        // Bug (a): the removed duplicate sits before the current index.
        var q = QueueState(songs: songs("a", "b", "c", "d"), start: 2)
        XCTAssertEqual(q.currentId, "c")
        q.playNext(song("a"))
        XCTAssertEqual(q.currentId, "c", "index must still point at the playing song")
        XCTAssertEqual(q.ids, ["b", "c", "a", "d"])
        XCTAssertEqual(q.index, 1)
    }

    func testPlayNextDuplicateAfterCurrentMovesIt() {
        var q = QueueState(songs: songs("a", "b", "c", "d"))
        q.playNext(song("d"))
        XCTAssertEqual(q.ids, ["a", "d", "b", "c"])
        XCTAssertEqual(q.currentId, "a")
    }

    func testPlayNextOfPlayingSongKeepsItPlaying() {
        var q = QueueState(songs: songs("a", "b"))
        q.playNext(song("a"))
        XCTAssertEqual(q.ids, ["a", "a", "b"])
        XCTAssertEqual(q.index, 0)
    }

    func testPlayNextOnEmptyQueueStartsIt() {
        var q = QueueState()
        q.playNext(song("x"))
        XCTAssertEqual(q.ids, ["x"])
        XCTAssertEqual(q.currentId, "x")
    }

    func testAppendIsManualAndAtEnd() {
        var q = QueueState(songs: songs("a", "b"))
        q.append(song("z"))
        XCTAssertEqual(q.ids, ["a", "b", "z"])
        XCTAssertTrue(q.isManual(song("z")))
        XCTAssertEqual(q.manualIds, ["z"])
    }

    // MARK: Autoplay vs manual

    func testAppendAutoplayIsNotManualAndSkipsKnown() {
        var q = QueueState(songs: songs("a", "b"))
        q.append(song("m"))
        let added = q.appendAutoplay(songs("b", "r1", "r2", "r1", "m"))
        XCTAssertEqual(added, 2)
        XCTAssertEqual(q.ids, ["a", "b", "m", "r1", "r2"])
        XCTAssertFalse(q.isManual(song("r1")))
        XCTAssertTrue(q.isManual(song("m")))
        XCTAssertEqual(q.appendAutoplay([]), 0)
    }

    func testReplaceClearsManualFlags() {
        var q = QueueState(songs: songs("a"))
        q.append(song("m"))
        q.replace(songs("m", "n"))
        XCTAssertFalse(q.isManual(song("m")))
    }

    // MARK: Remove / move / clear

    func testRemoveUpcomingOffsetsAreRelativeToUpNext() {
        var q = QueueState(songs: songs("a", "b", "c", "d", "e"), start: 1)
        q.removeUpcoming(at: IndexSet([0, 2]))
        XCTAssertEqual(q.ids, ["a", "b", "d"])
        XCTAssertEqual(q.currentId, "b")
    }

    func testRemoveUpcomingIgnoresOutOfRangeOffsets() {
        var q = QueueState(songs: songs("a", "b"))
        q.removeUpcoming(at: IndexSet([5, 9]))
        XCTAssertEqual(q.ids, ["a", "b"])
        q.removeUpcoming(at: IndexSet([0]))
        XCTAssertEqual(q.ids, ["a"])
        XCTAssertEqual(q.currentId, "a")
        q.removeUpcoming(at: IndexSet([0]))
        XCTAssertEqual(q.ids, ["a"])
    }

    func testRemoveDropsManualFlag() {
        var q = QueueState(songs: songs("a"))
        q.append(song("m"))
        q.removeUpcoming(at: IndexSet([0]))
        XCTAssertFalse(q.isManual(song("m")))
    }

    func testMoveUpcomingUsesOnMoveSemantics() {
        var q = QueueState(songs: songs("now", "a", "b", "c", "d"))
        // Move "a" to after "c" (destination gap 3 in up next a,b,c,d).
        q.moveUpcoming(from: IndexSet([0]), to: 3)
        XCTAssertEqual(q.ids, ["now", "b", "c", "a", "d"])
        // Move "d" to the front.
        q.moveUpcoming(from: IndexSet([3]), to: 0)
        XCTAssertEqual(q.ids, ["now", "d", "b", "c", "a"])
        // Several at once to the end.
        q.moveUpcoming(from: IndexSet([0, 2]), to: 4)
        XCTAssertEqual(q.ids, ["now", "b", "a", "d", "c"])
        XCTAssertEqual(q.currentId, "now")
    }

    func testMoveUpcomingClampsAndIgnoresInvalid() {
        var q = QueueState(songs: songs("now", "a", "b"))
        q.moveUpcoming(from: IndexSet([7]), to: 0)
        XCTAssertEqual(q.ids, ["now", "a", "b"])
        q.moveUpcoming(from: IndexSet([0]), to: 99)
        XCTAssertEqual(q.ids, ["now", "b", "a"])
    }

    func testClearUpcomingKeepsHistoryAndCurrent() {
        var q = QueueState(songs: songs("a", "b", "c", "d"), start: 1)
        q.append(song("m"))
        q.clearUpcoming()
        XCTAssertEqual(q.ids, ["a", "b"])
        XCTAssertEqual(q.currentId, "b")
        XCTAssertTrue(q.manualIds.isEmpty)
        q.clearUpcoming()
        XCTAssertEqual(q.ids, ["a", "b"])
    }

    // MARK: Shuffle

    func testShuffleKeepsCurrentFirstAndAllSongs() {
        var rng = SeededGenerator(state: 42)
        var q = QueueState(songs: songs("a", "b", "c", "d", "e", "f"), start: 2)
        q.toggleShuffle(using: &rng)
        XCTAssertTrue(q.isShuffled)
        XCTAssertEqual(q.index, 0)
        XCTAssertEqual(q.currentId, "c")
        XCTAssertEqual(Set(q.ids), Set(["a", "b", "c", "d", "e", "f"]))
        XCTAssertEqual(q.count, 6)
    }

    func testShuffleKeepsManualUpcomingAhead() {
        // Bug (c): hand-queued songs stay ahead of the shuffled rest.
        var rng = SeededGenerator(state: 7)
        var q = QueueState(songs: songs("a", "b", "c", "d", "e", "f", "g"))
        q.playNext(song("m1"))
        q.append(song("m2"))
        // Order now: a, m1, b, c, d, e, f, g, m2
        q.toggleShuffle(using: &rng)
        XCTAssertEqual(Array(q.ids.prefix(3)), ["a", "m1", "m2"])
        XCTAssertTrue(q.isManual(song("m1")))
        XCTAssertTrue(q.isManual(song("m2")))
    }

    func testUnshuffleRestoresOriginalOrderAndCurrent() {
        var rng = SeededGenerator(state: 1)
        var q = QueueState(songs: songs("a", "b", "c", "d", "e"), start: 1)
        q.toggleShuffle(using: &rng)
        q.advance(repeatMode: .off)
        let playing = q.currentId
        q.toggleShuffle(using: &rng)
        XCTAssertFalse(q.isShuffled)
        XCTAssertEqual(q.ids, ["a", "b", "c", "d", "e"])
        XCTAssertEqual(q.currentId, playing)
        XCTAssertNil(q.originalSongs)
    }

    func testUnshuffleKeepsAdditionsAndDropsRemovals() {
        // Bug (b): additions while shuffled survive, removed songs don't come back.
        var rng = SeededGenerator(state: 99)
        var q = QueueState(songs: songs("a", "b", "c", "d", "e"))
        q.toggleShuffle(using: &rng)
        XCTAssertEqual(q.currentId, "a")
        q.playNext(song("pn"))
        q.append(song("ap"))
        q.appendAutoplay(songs("r1"))
        // Remove "c" wherever it is in up next.
        let cOffset = q.upNext.firstIndex { $0.videoId == "c" }! - q.upNext.startIndex
        q.removeUpcoming(at: IndexSet([cOffset]))
        XCTAssertFalse(q.ids.contains("c"))

        q.toggleShuffle(using: &rng)
        XCTAssertEqual(q.ids, ["a", "pn", "b", "d", "e", "ap", "r1"])
        XCTAssertEqual(q.currentId, "a")
        XCTAssertTrue(q.isManual(song("pn")))
        XCTAssertTrue(q.isManual(song("ap")))
        XCTAssertFalse(q.isManual(song("r1")))
    }

    func testUnshuffleAfterPlayNextOfAnotherSong() {
        var rng = SeededGenerator(state: 5)
        var q = QueueState(songs: songs("a", "b", "c", "d"))
        q.toggleShuffle(using: &rng)
        q.advance(repeatMode: .off)
        let playing = q.currentId!
        q.playNext(song("x"))
        q.toggleShuffle(using: &rng)
        let at = q.ids.firstIndex(of: playing)!
        XCTAssertEqual(q.ids[at + 1], "x", "play-next stays right after the song it was queued behind")
        XCTAssertEqual(q.currentId, playing)
        XCTAssertEqual(q.ids.filter { $0 != "x" }, ["a", "b", "c", "d"])
    }

    func testShuffleWhenPlayingSongRemovedViaPlayNextDuplicate() {
        var rng = SeededGenerator(state: 3)
        var q = QueueState(songs: songs("a", "b", "c"), start: 2)
        q.toggleShuffle(using: &rng)
        q.playNext(song("a")) // "a" moves; it's not the playing song
        q.toggleShuffle(using: &rng)
        XCTAssertEqual(q.currentId, "c")
        XCTAssertEqual(q.ids.sorted(), ["a", "b", "c"])
        XCTAssertEqual(q.ids[q.index + 1], "a")
    }

    // MARK: Undo (snapshot is the value itself)

    func testUndoSnapshotRestoresEverything() {
        var rng = SeededGenerator(state: 11)
        var q = QueueState(songs: songs("a", "b", "c"))
        q.append(song("m"))
        q.toggleShuffle(using: &rng)
        let snapshot = q
        q.clearUpcoming()
        XCTAssertEqual(q.count, 1)
        q = snapshot
        XCTAssertEqual(q.count, 4)
        XCTAssertTrue(q.isShuffled)
        XCTAssertTrue(q.isManual(song("m")))
        q.toggleShuffle(using: &rng)
        XCTAssertEqual(q.ids, ["a", "b", "c", "m"])
    }

    // MARK: Codable / session

    func testQueueStateRoundTrip() throws {
        var rng = SeededGenerator(state: 21)
        var q = QueueState(songs: songs("a", "b", "c", "d"), start: 1)
        q.append(song("m"))
        q.toggleShuffle(using: &rng)
        let data = try JSONEncoder().encode(q)
        var decoded = try JSONDecoder().decode(QueueState.self, from: data)
        XCTAssertEqual(decoded, q)
        decoded.append(song("n"))
        XCTAssertEqual(Set(decoded.entries.map(\.id)).count, decoded.count, "ids stay unique after decoding")
        decoded.toggleShuffle(using: &rng)
        XCTAssertEqual(decoded.ids, ["a", "b", "c", "d", "m", "n"])
        XCTAssertEqual(decoded.currentId, "b")
    }

    func testQueueStateDecodingRepairsBadData() throws {
        let json = """
        {"entries":[{"id":3,"song":{"videoId":"a","title":"A","artist":"X","isVideo":false},"isManual":true},
                    {"id":3,"song":{"videoId":"b","title":"B","artist":"X","isVideo":false},"isManual":false}],
         "index":9,"isShuffled":true,"originalOrder":[42,1]}
        """
        let q = try JSONDecoder().decode(QueueState.self, from: Data(json.utf8))
        XCTAssertEqual(q.index, 0)
        XCTAssertEqual(Set(q.entries.map(\.id)).count, 2)
        XCTAssertTrue(q.isShuffled)
        XCTAssertEqual(q.originalOrder.count, 2)
        XCTAssertTrue(q.isManual(song("a")))
    }

    func testSessionStateDecodesLegacyJSONWithoutQueueState() throws {
        let legacy = """
        {"queue":[{"videoId":"a","title":"A","artist":"X","isVideo":false},
                  {"videoId":"b","title":"B","artist":"X","isVideo":false}],
         "index":1,"position":12.5,"shuffled":true,"repeatMode":"all","savedAt":0}
        """
        let state = try JSONDecoder().decode(PlaybackSessionState.self, from: Data(legacy.utf8))
        XCTAssertNil(state.queueState)
        XCTAssertEqual(state.index, 1)
        XCTAssertEqual(state.position, 12.5)
        let restored = state.restoredQueue
        XCTAssertEqual(restored.ids, ["a", "b"])
        XCTAssertEqual(restored.currentId, "b")
        XCTAssertTrue(restored.isShuffled)
    }

    func testSessionStateRoundTripKeepsManualAndOriginalOrder() throws {
        var rng = SeededGenerator(state: 8)
        var q = QueueState(songs: songs("a", "b", "c", "d"))
        q.append(song("m"))
        q.toggleShuffle(using: &rng)
        let state = PlaybackSessionState(
            queue: q.songs, index: q.index, position: 3, shuffled: q.isShuffled,
            repeatMode: RepeatMode.off.rawValue, queueState: q
        )
        let decoded = try JSONDecoder().decode(PlaybackSessionState.self, from: JSONEncoder().encode(state))
        var restored = decoded.restoredQueue
        XCTAssertEqual(restored, q)
        XCTAssertTrue(restored.isManual(song("m")))
        restored.toggleShuffle(using: &rng)
        XCTAssertEqual(restored.ids, ["a", "b", "c", "d", "m"])
    }

    func testSessionStateIgnoresMismatchedQueueState() {
        let stale = QueueState(songs: songs("x", "y"))
        let state = PlaybackSessionState(
            queue: songs("a", "b"), index: 1, position: 0, shuffled: false, repeatMode: "off", queueState: stale
        )
        XCTAssertEqual(state.restoredQueue.ids, ["a", "b"])
        XCTAssertEqual(state.restoredQueue.currentId, "b")
    }

    func testSessionStateSurvivesCorruptQueueState() throws {
        let json = """
        {"queue":[{"videoId":"a","title":"A","artist":"X","isVideo":false}],
         "index":0,"position":0,"shuffled":false,"repeatMode":"off","savedAt":0,"queueState":"garbage"}
        """
        let state = try JSONDecoder().decode(PlaybackSessionState.self, from: Data(json.utf8))
        XCTAssertNil(state.queueState)
        XCTAssertEqual(state.restoredQueue.ids, ["a"])
    }

    func testRebuildFromSavedPartsWithOriginalOrder() {
        let q = QueueState(
            songs: songs("c", "a", "b"), index: 0, shuffled: true,
            originalOrder: songs("a", "b", "c"), manualIds: ["b"]
        )
        XCTAssertTrue(q.isManual(song("b")))
        var u = q
        u.toggleShuffle()
        XCTAssertEqual(u.ids, ["a", "b", "c"])
        XCTAssertEqual(u.currentId, "c")
    }
}
