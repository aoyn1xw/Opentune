import XCTest
@testable import OpenTuneCore

final class LrcParsingEdgeCaseTests: XCTestCase {
    func testMultipleTimestampsPerLineRepeatTheLyric() {
        let lines = LrcParser.parse("[00:01.00][00:05.00]Chorus\n[00:03.00]Verse", durationMs: 20_000)
        XCTAssertEqual(lines.map(\.text), ["Chorus", "Verse", "Chorus"])
        XCTAssertEqual(lines.map(\.startMs), [1_000, 3_000, 5_000])
        XCTAssertEqual(lines[0].endMs, 3_000)
    }

    func testTimestampsSeparatedBySpacesAndStrayInlineTags() {
        let lines = LrcParser.parse("[00:01.00] [00:02.00] Hello [00:09.00]there", durationMs: 10_000)
        XCTAssertEqual(lines.map(\.text), ["Hello there", "Hello there"])
        XCTAssertEqual(lines.map(\.startMs), [1_000, 2_000])
    }

    func testDuplicateTimestampsMergeIntoOneLineInFileOrder() {
        let lrc = "[00:02.00]Original\n[00:02.00]Translation\n[00:04.00]Next"
        let lines = LrcParser.parse(lrc, durationMs: 10_000)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].text, "Original\nTranslation")
        XCTAssertEqual(lines[0].startMs, 2_000)
        XCTAssertEqual(lines[0].endMs, 4_000)
        XCTAssertNil(lines[0].words)
        XCTAssertEqual(lines.activeIndex(2_500), 0)
    }

    func testDuplicateTimestampWithEmptyLineKeepsTheText() {
        let lines = LrcParser.parse("[00:02.00]\n[00:02.00]Sung\n[00:05.00]After", durationMs: 10_000)
        XCTAssertEqual(lines.map(\.text), ["Sung", "After"])
    }

    func testOffsetTagShiftsLinesAndWordsAndClampsAtZero() {
        let lrc = "[offset:+500]\n[00:00.20]Early\n[00:03.00]<00:03.00>Two <00:03.80>words"
        let lines = LrcParser.parse(lrc, durationMs: 10_000)
        XCTAssertEqual(lines[0].startMs, 0)
        XCTAssertEqual(lines[1].startMs, 2_500)
        XCTAssertEqual(lines[1].words?.map(\.startMs), [2_500, 3_300])

        let negative = LrcParser.parse("[offset:-250]\n[00:01.00]Late", durationMs: 10_000)
        XCTAssertEqual(negative[0].startMs, 1_250)
    }

    func testEnhancedLrcWordTimingsAndMetadataTagsIgnored() {
        let lrc = "[ar:Artist]\n[ti:Title]\n[00:10.00]<00:10.00>One <00:10.40>two <00:11.00>three\n[00:12.00]Plain"
        let lines = LrcParser.parse(lrc, durationMs: 20_000)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].text, "One two three")
        XCTAssertEqual(lines[0].words?.map(\.text), ["One", "two", "three"])
        XCTAssertEqual(lines[0].words?.last?.endMs, 12_000)
        XCTAssertNil(lines[1].words)
    }

    func testLineTextsAndFullText() {
        let synced = Lyrics.synced([LyricLine(startMs: 0, endMs: 1, text: "a"), LyricLine(startMs: 1, endMs: 2, text: "b")], source: "T")
        XCTAssertEqual(synced.lineTexts, ["a", "b"])
        XCTAssertEqual(Lyrics.plain("x\ny", source: "T").fullText, "x\ny")
    }

    func testCandidatesAreRankedSyncedPlainInstrumentalAndDeduplicated() throws {
        let json = try XCTUnwrap(JSON.parse(Data("""
        [{"id":1,"trackName":"Song","artistName":"A","duration":200.0,"plainLyrics":"plain words"},
         {"id":2,"trackName":"Song","artistName":"A","duration":230.0,"syncedLyrics":"[00:01.00]far"},
         {"id":3,"trackName":"Song","artistName":"A","duration":201.0,"syncedLyrics":"[00:01.00]near"},
         {"id":4,"trackName":"Song","artistName":"A","duration":200.0,"instrumental":true},
         {"id":5,"trackName":"Song","artistName":"A","duration":200.0},
         {"id":3,"trackName":"Song","artistName":"A","duration":201.0,"syncedLyrics":"[00:01.00]near"}]
        """.utf8)))
        let candidates = (json.arrayValue ?? []).compactMap { Lrclib.candidate(from: $0, durationMs: 200_000) }
        XCTAssertEqual(candidates.count, 5, "Results with no lyrics and no instrumental flag are dropped")
        let ranked = Lrclib.rankCandidates(candidates, durationMs: 200_000)
        XCTAssertEqual(ranked.map(\.id), [3, 2, 1, 4])
        XCTAssertTrue(ranked[0].hasSyncedLyrics)
        XCTAssertEqual(ranked[0].lrcText, "[00:01.00]near")
        XCTAssertTrue(ranked[3].isInstrumental)
        XCTAssertNil(ranked[3].lyrics)
    }
}

final class FuzzyMatcherTests: XCTestCase {
    func testSubstringAndDiacritics() {
        XCTAssertTrue(FuzzyMatcher.matches(query: "beyonce", in: ["Halo", "Beyoncé"]))
        XCTAssertTrue(FuzzyMatcher.matches(query: "HALO", in: ["Halo"]))
        XCTAssertEqual(FuzzyMatcher.score(query: "halo", in: ["Halo"]), 0)
    }

    func testTypoTolerance() {
        XCTAssertTrue(FuzzyMatcher.matches(query: "beatels", in: ["Let It Be", "The Beatles"]))
        XCTAssertTrue(FuzzyMatcher.matches(query: "qeen bohemain", in: ["Bohemian Rhapsody", "Queen"]))
        XCTAssertFalse(FuzzyMatcher.matches(query: "metallica", in: ["Bohemian Rhapsody", "Queen"]))
        // Very short tokens must match exactly to avoid noise.
        XCTAssertFalse(FuzzyMatcher.matches(query: "xy", in: ["ab"]))
        XCTAssertFalse(FuzzyMatcher.matches(query: "   ", in: ["anything"]))
    }

    func testRankPutsBetterMatchesFirst() {
        let items = ["Quen Tribute", "Queen", "Unrelated"]
        XCTAssertEqual(FuzzyMatcher.rank(items, query: "queen") { [$0] }, ["Queen", "Quen Tribute"])
    }

    func testLevenshtein() {
        XCTAssertEqual(FuzzyMatcher.levenshtein("kitten", "sitting"), 3)
        XCTAssertEqual(FuzzyMatcher.levenshtein("", "abc"), 3)
        XCTAssertEqual(FuzzyMatcher.levenshtein("abcdef", "uvwxyz", limit: 1), 2)
    }
}

final class LibraryFeatureTests: XCTestCase {
    private func makeStore() -> (LibraryStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (LibraryStore(directory: dir), dir)
    }

    func testBatchPlaylistWritesSkipDuplicatesAndPersist() {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = Song(videoId: "a", title: "A", artist: "X")
        let b = Song(videoId: "b", title: "B", artist: "X")
        let c = Song(videoId: "c", title: "C", artist: "Y")
        let pl = store.createPlaylist("Mix")
        store.addToPlaylist(pl, a)

        // Already present (a) and repeated in the batch (b) are added once.
        XCTAssertEqual(store.addToPlaylist(pl, songs: [a, b, b, c]), 2)
        XCTAssertEqual(store.playlists.first { $0.id == pl }?.songs.map(\.videoId), ["a", "b", "c"])
        XCTAssertEqual(store.persistedSongIDs(forPlaylist: pl), ["a", "b", "c"])
        XCTAssertNotNil(store.songAddedDates["c"])
        XCTAssertEqual(store.addToPlaylist(pl, songs: [a, b]), 0)
        XCTAssertEqual(store.addToPlaylist("missing", songs: [a]), 0)

        store.removeFromPlaylist(pl, videoIds: ["a", "c", "not-there"])
        XCTAssertEqual(store.persistedSongIDs(forPlaylist: pl), ["b"])
    }

    func testCoversAreTheFirstFourDistinctThumbnails() {
        let songs = (0..<8).map { Song(videoId: "v\($0)", title: "T", artist: "A", thumbnailUrl: $0 == 3 ? nil : "u\($0 / 2 == 0 ? 0 : $0)") }
        let playlist = LocalPlaylist(id: "p", name: "P", songs: songs, createdAt: Date())
        XCTAssertEqual(playlist.covers, ["u0", "u2", "u4", "u5"])
    }

    func testSavedSessionIsVisibleToTheNextReadAndOnDisk() {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = Song(videoId: "a", title: "A", artist: "X")
        store.saveSession(PlaybackSessionState(queue: [song], index: 0, position: 12, shuffled: false, repeatMode: "off"))
        // The write is asynchronous on the store's queue; a read queues behind it.
        XCTAssertEqual(store.loadSession()?.position, 12)
        XCTAssertEqual(LibraryStore(directory: dir).loadSession()?.position, 12)
    }

    func testUpdateImportedTrackPropagatesEverywhereAndPersists() throws {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = Song(videoId: "local-1", title: "track01", artist: "Unknown Artist", localFileName: "local-1.m4a")
        store.addImportedTrack(original)
        store.toggleLike(original)
        let pl = store.createPlaylist("Mix")
        store.addToPlaylist(pl, original)
        store.recordPlay(original)
        store.saveSession(PlaybackSessionState(queue: [original], index: 0, position: 3, shuffled: false, repeatMode: "off"))

        var edited = original
        edited.title = "Real Title"
        edited.artist = "Real Artist"
        edited.albumName = "Real Album"
        edited.thumbnailUrl = "file:///art.jpg"
        edited.localFileName = "attempted-change.m4a"
        XCTAssertTrue(store.updateImportedTrack(edited))

        XCTAssertEqual(store.importedTracks.first?.title, "Real Title")
        XCTAssertEqual(store.importedTracks.first?.localFileName, "local-1.m4a", "The file reference can't be edited")
        XCTAssertEqual(store.liked.first?.artist, "Real Artist")
        XCTAssertEqual(store.playlists.first?.songs.first?.albumName, "Real Album")
        XCTAssertEqual(store.history.first?.song.title, "Real Title")
        XCTAssertEqual(store.loadSession()?.queue.first?.title, "Real Title")

        let reopened = LibraryStore(directory: dir)
        XCTAssertEqual(reopened.importedTracks.first?.title, "Real Title")
        XCTAssertEqual(reopened.importedTracks.first?.thumbnailUrl, "file:///art.jpg")

        XCTAssertFalse(store.updateImportedTrack(Song(videoId: "not-imported", title: "x", artist: "y")))
    }

    func testOlderDocumentsWithoutNewFieldsStillDecode() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let legacy = """
        {"liked":[{"videoId":"a","title":"A","artist":"B","isVideo":false}],
         "smartPlaylists":[{"id":"spl-1","name":"Old","rules":[{"field":"artist","comparison":"contains","value":"B"}],"matchAll":true,"createdAt":0}]}
        """
        try Data(legacy.utf8).write(to: dir.appendingPathComponent("library.json"))
        let store = LibraryStore(directory: dir)
        XCTAssertEqual(store.liked.count, 1)
        XCTAssertEqual(store.smartPlaylists.first?.rules.first?.field, .artist)
        XCTAssertEqual(store.evaluate(try XCTUnwrap(store.smartPlaylists.first)).map(\.videoId), ["a"])
    }

    func testListeningFrequencyAndRecentlyDiscoveredRules() throws {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let frequent = Song(videoId: "f", title: "Frequent", artist: "A")
        let old = Song(videoId: "o", title: "Old", artist: "B")
        let unplayed = Song(videoId: "u", title: "Unplayed", artist: "C")
        [frequent, old, unplayed].forEach { store.toggleLike($0) }
        for day in (0..<8).reversed() { store.recordPlay(frequent, at: now.addingTimeInterval(-Double(day) * 86_400 - 60)) }
        store.recordPlay(old, at: now.addingTimeInterval(-90 * 86_400))
        store.recordPlay(old, at: now.addingTimeInterval(-2 * 86_400))

        let freqRule = SmartPlaylist(id: "1", name: "Freq", rules: [SmartPlaylistRule(field: .listeningFrequency, comparison: .atLeast, value: "2")])
        XCTAssertEqual(store.evaluate(freqRule, now: now).map(\.videoId), ["f"], "8 plays in 28 days = 2 per week")

        let discovered = SmartPlaylist(id: "2", name: "New", rules: [SmartPlaylistRule(field: .recentlyDiscovered, comparison: .withinDays, value: "30")])
        XCTAssertEqual(store.evaluate(discovered, now: now).map(\.videoId), ["f"], "First play decides discovery; never-played songs don't count")

        let longKnown = SmartPlaylist(id: "3", name: "Known", rules: [SmartPlaylistRule(field: .recentlyDiscovered, comparison: .olderThanDays, value: "30")])
        XCTAssertEqual(store.evaluate(longKnown, now: now).map(\.videoId), ["o"])

        let anyRule = SmartPlaylist(id: "4", name: "Or", rules: [
            SmartPlaylistRule(field: .listeningFrequency, comparison: .atLeast, value: "2"),
            SmartPlaylistRule(field: .playCount, comparison: .equals, value: "0"),
        ], matchAll: false)
        XCTAssertEqual(Set(store.evaluate(anyRule, now: now).map(\.videoId)), ["f", "u"])

        let allRule = SmartPlaylist(id: "5", name: "And", rules: [
            SmartPlaylistRule(field: .isLiked, comparison: .isTrue),
            SmartPlaylistRule(field: .playCount, comparison: .atLeast, value: "2"),
            SmartPlaylistRule(field: .artist, comparison: .contains, value: "B"),
        ])
        XCTAssertEqual(store.evaluate(allRule, now: now).map(\.videoId), ["o"])
    }

    func testSmartPlaylistBuilderUnderstandsNewPhrases() {
        let discovered = LibraryIntelligence.buildSmartPlaylist(from: "recently discovered")
        XCTAssertTrue(discovered.rules.contains { $0.field == .recentlyDiscovered })
        let repeatRules = LibraryIntelligence.buildSmartPlaylist(from: "songs on repeat")
        XCTAssertTrue(repeatRules.rules.contains { $0.field == .listeningFrequency })
    }

    func testDuplicateDetectionAcrossLibrary() {
        let a = Song(videoId: "yt1", title: "Blinding Lights (Official Audio)", artist: "The Weeknd - Topic")
        let b = Song(videoId: "local-2", title: "blinding lights", artist: "The Weeknd", localFileName: "x.m4a")
        let c = Song(videoId: "yt3", title: "Save Your Tears", artist: "The Weeknd")
        let groups = LibraryDuplicates.groups(in: [a, b, c, a])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.map(\.videoId), ["yt1", "local-2"])
    }
}
