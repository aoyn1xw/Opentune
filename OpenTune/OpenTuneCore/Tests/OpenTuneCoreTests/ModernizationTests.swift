import XCTest
@testable import OpenTuneCore

final class ModernizationTests: XCTestCase {
    func testStructuredNetworkErrorMapping() {
        XCTAssertEqual(StructuredNetworkError.from(Innertube.Failure.noStream), .noStream)
        XCTAssertEqual(StructuredNetworkError.from(Innertube.Failure.badResponse(404)), .notFound)
        XCTAssertEqual(StructuredNetworkError.from(Innertube.Failure.badResponse(429)), .rateLimited(retryAfterSeconds: nil))
        XCTAssertEqual(StructuredNetworkError.from(Innertube.Failure.badResponse(503)), .serverError(statusCode: 503))
        XCTAssertEqual(StructuredNetworkError.from(URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(StructuredNetworkError.from(URLError(.timedOut)), .timeout)
        XCTAssertEqual(StructuredNetworkError.from(CancellationError()), .cancelled)
        XCTAssertFalse(StructuredNetworkError.offline.userMessage.isEmpty)
    }

    func testAsyncRequestDeduplicatorSharesInFlightTask() async throws {
        actor Counter {
            var value = 0
            func increment() -> Int {
                value += 1
                return value
            }
        }
        let counter = Counter()
        let deduplicator = AsyncRequestDeduplicator<String, Int>()

        async let a = deduplicator.execute(key: "same") {
            try await Task.sleep(nanoseconds: 50_000_000)
            return await counter.increment()
        }
        async let b = deduplicator.execute(key: "same") {
            try await Task.sleep(nanoseconds: 50_000_000)
            return await counter.increment()
        }

        let (ra, rb) = try await (a, b)
        XCTAssertEqual(ra, 1)
        XCTAssertEqual(rb, 1)
        let count = await counter.value
        XCTAssertEqual(count, 1)
    }

    func testNetworkMonitorStatusUpdates() async {
        let monitor = NetworkMonitor(initialStatus: NetworkStatus(isConnected: true, connectionType: .wifi))
        let initialOnline = await monitor.isOnline
        XCTAssertTrue(initialOnline)

        await monitor.updateStatus(.offline)
        let afterOffline = await monitor.isOnline
        XCTAssertFalse(afterOffline)

        await monitor.updateStatus(NetworkStatus(isConnected: true, connectionType: .cellular, isExpensive: true))
        let isCellular = await monitor.isCellular
        XCTAssertTrue(isCellular)
    }

    func testLibraryStoreV1ToV2MigrationAndPersistence() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // v1 document without schemaVersion and without durationListenedMs/completed on PlayRecord
        let v1 = """
        {
          "liked": [{"videoId":"v1","title":"Song One","artist":"Artist A","isVideo":false}],
          "history": [{"song":{"videoId":"v1","title":"Song One","artist":"Artist A","isVideo":false},"playedAt":1000}],
          "playlists": [{"id":"pl-1","name":"Favs","songs":[{"videoId":"v1","title":"Song One","artist":"Artist A","isVideo":false}],"createdAt":1000}],
          "saved": [],
          "downloads": [],
          "searches": ["old query"]
        }
        """
        try Data(v1.utf8).write(to: dir.appendingPathComponent("library.json"))

        let store = LibraryStore(directory: dir)
        XCTAssertEqual(store.schemaVersion, 2)
        XCTAssertTrue(store.isLiked("v1"))
        XCTAssertEqual(store.history.count, 1)
        XCTAssertNil(store.history.first?.durationListenedMs)
        XCTAssertEqual(store.playlists.first?.name, "Favs")
        XCTAssertEqual(store.searches, ["old query"])

        // Test new features: folders, playlist description, duplication, skips, EQ, session, lyric offset, backup
        let folderId = store.createFolder("Moods")
        store.movePlaylist("pl-1", toFolder: folderId)
        store.setPlaylistDescription("pl-1", description: "My favorite tracks")
        let dupId = try XCTUnwrap(store.duplicatePlaylist("pl-1", newName: "Favs 2"))
        XCTAssertEqual(store.playlists.first { $0.id == dupId }?.songs.count, 1)

        let song2 = Song(videoId: "v2", title: "Song Two", artist: "Artist B", durationText: "3:00", genre: "Rock", releaseYear: 2022)
        store.recordPlay(song2, at: Date(), durationListenedMs: 180_000, completed: true)
        store.recordSkip(song2, at: 45_000)
        XCTAssertEqual(store.skipCount(for: "v2"), 1)

        store.setLyricOffset(-250, for: "v1")
        XCTAssertEqual(store.lyricOffset(for: "v1"), -250)

        let session = PlaybackSessionState(queue: [song2], index: 0, position: 42.5, shuffled: true, repeatMode: "all")
        store.saveSession(session)
        XCTAssertEqual(store.loadSession()?.position, 42.5)

        // Equalizer presets
        XCTAssertEqual(EqualizerPreset.builtInPresets.count, 15)
        let customEq = EqualizerPreset(id: "custom-1", name: "My EQ", isBuiltIn: false, preampDb: 1.5, bands: [1, 2, 0, 0, -1, 0, 1, 2, 2, 1])
        store.saveEqualizerPreset(customEq)
        let eqData = try store.exportEqualizerPreset(customEq)
        let importedEq = try store.importEqualizerPreset(eqData)
        XCTAssertFalse(importedEq.isBuiltIn)
        XCTAssertEqual(importedEq.name, "My EQ")

        // Smart playlist evaluation
        let spId = store.createSmartPlaylist("Rock Tracks", rules: [
            SmartPlaylistRule(field: .genre, comparison: .equals, value: "Rock")
        ], matchAll: true)
        let sp = try XCTUnwrap(store.smartPlaylists.first { $0.id == spId })
        XCTAssertEqual(store.evaluate(sp).map(\.videoId), ["v2"])

        // Backup & restore
        let backup = store.exportBackup()
        let restoreDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: restoreDir) }
        let restoredStore = LibraryStore(directory: restoreDir)
        try restoredStore.importBackup(backup)
        XCTAssertTrue(restoredStore.isLiked("v1"))
        XCTAssertEqual(restoredStore.lyricOffset(for: "v1"), -250)
        XCTAssertEqual(restoredStore.loadSession()?.shuffled, true)
    }

    func testEnhancedLrcWordTagsOnlyWhenPresentAndLyricsCache() async throws {
        let lrc = "[00:01.00]Plain line\n[00:04.00]<00:04.00>Hello <00:04.50>world"
        let lines = LrcParser.parse(lrc, durationMs: 10_000)
        XCTAssertEqual(lines.count, 2)
        XCTAssertNil(lines[0].words, "Line without word tags must NOT fabricate word timings")
        XCTAssertEqual(lines[1].words?.count, 2)
        XCTAssertEqual(lines[1].words?[0].text, "Hello")
        XCTAssertEqual(lines[1].words?[0].startMs, 4_000)
        XCTAssertEqual(lines[1].words?[0].endMs, 4_500)
        XCTAssertEqual(lines[1].words?[1].text, "world")
        XCTAssertEqual(lines[1].words?[1].startMs, 4_500)

        let lyrics = Lyrics.synced(lines, source: "Test")
        XCTAssertEqual(lyrics.search("hello"), [1])
        if case let .synced(shifted, _) = lyrics.applyingOffset(500) {
            XCTAssertEqual(shifted[0].startMs, 1_500)
            XCTAssertEqual(shifted[1].words?[0].startMs, 4_500)
        } else {
            XCTFail("Expected synced lyrics")
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = LyricsCache(directory: dir, maxMemoryEntries: 2, maxDiskEntries: 5)
        await cache.set(lyrics, for: "vid-1")
        let hit = await cache.get(videoId: "vid-1")
        XCTAssertEqual(hit, lyrics)
    }

    func testRecommendationAnalyticsAndIntelligence() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LibraryStore(directory: dir)
        let now = Date()

        let s1 = Song(videoId: "s1", title: "Midnight Drive", artist: "Synthwave", durationText: "4:00", albumName: "Night", genre: "Electronic")
        let s2 = Song(videoId: "s2", title: "Old Gold", artist: "Classic", durationText: "3:10", albumName: "Retro", genre: "Rock")

        store.toggleLike(s1)
        store.toggleLike(s2)
        store.recordPlay(s1, at: now.addingTimeInterval(-3_600), durationListenedMs: 240_000, completed: true)
        store.recordPlay(s1, at: now.addingTimeInterval(-1_800), durationListenedMs: 240_000, completed: true)
        store.recordPlay(s2, at: now.addingTimeInterval(-40 * 86_400), durationListenedMs: 190_000, completed: true)

        let collections = RecommendationEngine.generateCollections(from: store, now: now)
        XCTAssertTrue(collections.contains { $0.type == .heavyRotation })
        XCTAssertTrue(collections.contains { $0.type == .forgottenFavorites && $0.songs.contains(where: { $0.videoId == "s2" }) })

        let mixes = RecommendationEngine.generateMixes(from: store, now: now)
        XCTAssertTrue(mixes.contains { $0.type == .dailyMix })
        XCTAssertTrue(mixes.contains { $0.type == .favoritesMix })

        let stats = AnalyticsEngine.computeStats(from: store, now: now)
        XCTAssertEqual(stats.totalPlays, 3)
        XCTAssertEqual(stats.uniqueSongsCount, 2)
        XCTAssertEqual(stats.completionRate, 1.0, accuracy: 0.001)
        XCTAssertEqual(stats.topTracks.first?.id, "s1")

        let queryResult = LibraryIntelligence.search("by Synthwave", in: store, now: now)
        XCTAssertEqual(queryResult.matchedSongs.map(\.videoId), ["s1"])

        let forgottenResult = LibraryIntelligence.search("forgotten favorites", in: store, now: now)
        XCTAssertEqual(forgottenResult.matchedSongs.map(\.videoId), ["s2"])
    }

    func testPersonalizedRecommendationsExcludeLibraryAndGeneratePlaylists() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ot-rec-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LibraryStore(directory: dir)
        let now = Date()

        let owned1 = Song(videoId: "owned1", title: "Midnight Drive", artist: "Synthwave", durationText: "4:00", genre: "Electronic")
        let owned2 = Song(videoId: "owned2", title: "Neon Pulse", artist: "Kavinsky", durationText: "3:40", genre: "Electronic")
        let skipped = Song(videoId: "skip1", title: "Bad Track", artist: "Other", durationText: "3:00")

        store.toggleLike(owned1)
        let plId = store.createPlaylist("Favorites")
        _ = store.addToPlaylist(plId, owned2)
        store.recordPlay(owned1, at: now.addingTimeInterval(-3_600), durationListenedMs: 240_000, completed: true)
        store.recordPlay(owned1, at: now.addingTimeInterval(-1_800), durationListenedMs: 240_000, completed: true)
        store.recordSkip(skipped, at: 15_000)

        let fresh1 = Song(videoId: "fresh1", title: "Solaris", artist: "Timecop1983", durationText: "4:15", genre: "Electronic")
        let fresh2 = Song(videoId: "fresh2", title: "Nightcall", artist: "Kavinsky", durationText: "4:18", genre: "Electronic")
        let dupOfOwned1 = Song(videoId: "owned1-alt", title: "Midnight Drive (Official Audio)", artist: "Synthwave - Topic", durationText: "4:00")

        struct MockCatalogSource: RecommendationCatalogSource {
            let radioSongs: [Song]
            let searchSongsResult: [Song]

            func radio(after song: Song) async throws -> [Song] { radioSongs }
            func searchSongs(_ query: String) async throws -> [Song] { searchSongsResult }
        }

        let source = MockCatalogSource(
            radioSongs: [owned1, dupOfOwned1, skipped, fresh1],
            searchSongsResult: [owned2, fresh2, fresh1]
        )

        let (mixes, freshRecommendations) = await RecommendationEngine.generatePersonalizedMixes(
            from: store,
            source: source,
            now: now
        )

        // Strictly unowned tracks only
        let recIds = Set(freshRecommendations.map(\.videoId))
        XCTAssertEqual(recIds, Set(["fresh1", "fresh2"]))
        XCTAssertFalse(recIds.contains("owned1"))
        XCTAssertFalse(recIds.contains("owned2"))
        XCTAssertFalse(recIds.contains("owned1-alt"))
        XCTAssertFalse(recIds.contains("skip1"))

        // Ready-made playlists generated
        XCTAssertTrue(mixes.contains { $0.type == .recommendedForYou })
        XCTAssertTrue(mixes.contains { $0.type == .discoveryMix })
        XCTAssertTrue(mixes.contains { $0.type == .activityMix })
        XCTAssertTrue(mixes.contains { $0.type == .artistRadioMix })

        // LibraryIntelligence generic discovery prompt returns unowned songs + playlists
        let genericResult = await LibraryIntelligence.searchWithIntelligence("new for me", in: store, source: source, now: now)
        XCTAssertTrue(genericResult.matchedSongs.isEmpty)
        XCTAssertEqual(Set(genericResult.recommendedSongs.map(\.videoId)), Set(["fresh1", "fresh2"]))
        XCTAssertFalse(genericResult.generatedPlaylists.isEmpty)

        // LibraryIntelligence mood prompt returns unowned songs + ready-made playlist
        let moodResult = await LibraryIntelligence.searchWithIntelligence("late night chill", in: store, source: source, now: now)
        XCTAssertEqual(Set(moodResult.recommendedSongs.map(\.videoId)), Set(["fresh1", "fresh2"]))
        XCTAssertFalse(moodResult.generatedPlaylists.isEmpty)

        // LibraryIntelligence explicit library filter still returns library matches
        let libraryResult = await LibraryIntelligence.searchWithIntelligence("most played", in: store, source: source, now: now)
        XCTAssertEqual(libraryResult.matchedSongs.map(\.videoId), ["owned1"])
    }
}
