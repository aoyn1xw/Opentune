import Foundation
import Testing
@testable import OpenTuneCore

private let memoryEpoch = Date(timeIntervalSince1970: 1_750_000_000)

private func memorySong(_ id: String, artist: String = "Artist", genre: String? = nil) -> Song {
    Song(videoId: id, title: "Title \(id)", artist: artist, durationText: "3:20", genre: genre)
}

private func memorySession(
    _ song: Song, at date: Date, listened: Int64 = 200_000, reason: ListeningSession.EndReason = .finished
) -> ListeningSession {
    ListeningSession(
        song: song, startedAt: date, endedAt: date.addingTimeInterval(Double(listened) / 1_000),
        listenedMs: listened, trackDurationMs: 200_000, endReason: reason
    )
}

private func memoryTemporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("music-memory-tests-\(UUID().uuidString)", isDirectory: true)
}

@Test func musicMemoryRecordsPlaysSkipsAndListeningPatterns() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    var memory = MusicMemorySnapshot()
    let song = memorySong("a", artist: "Björk, Someone Else", genre: "Art Pop")
    memory.record(memorySession(song, at: memoryEpoch), calendar: calendar)
    memory.record(memorySession(song, at: memoryEpoch.addingTimeInterval(3_600), listened: 40_000, reason: .skippedNext), calendar: calendar)
    memory.record(memorySession(song, at: memoryEpoch.addingTimeInterval(7_200), listened: 5_000, reason: .skippedNext), calendar: calendar)
    memory.record(memorySession(song, at: memoryEpoch.addingTimeInterval(9_000), listened: 5_000, reason: .stopped), calendar: calendar)

    let track = memory.tracks["a"]
    #expect(track?.plays == 2)
    #expect(track?.completions == 1)
    #expect(track?.skips == 1)
    #expect(track?.repeats == 1)
    #expect(track?.listenedMs == 240_000)
    #expect(memory.totalPlays == 2)
    #expect(memory.totalSkips == 1)
    #expect(memory.hourlyPlays.reduce(0, +) == 2)
    #expect(memory.weekdayPlays.reduce(0, +) == 2)
    let hour = calendar.component(.hour, from: memoryEpoch)
    #expect(memory.hourlyPlays[hour] == 1)
    #expect(memory.artistAffinity[MusicMemorySnapshot.key("bjork")] != nil)
    #expect(memory.topArtists(limit: 3) == ["Björk"])
    #expect(memory.topGenres(limit: 3) == ["Art Pop"])
    #expect(memory.discoveryRate == 0.5)
}

@Test func musicMemoryAffinityDecaysExponentiallyOverTime() {
    var memory = MusicMemorySnapshot()
    for index in 0..<6 {
        memory.record(memorySession(memorySong("a\(index)", artist: "Old Flame"), at: memoryEpoch.addingTimeInterval(Double(index) * 600)))
    }
    let before = memory.artistAffinity["old flame"] ?? 0
    #expect(before > 0.3)

    let later = memoryEpoch.addingTimeInterval(2 * MusicMemorySnapshot.affinityHalfLife)
    memory.record(memorySession(memorySong("b", artist: "New Thing"), at: later))
    let after = memory.artistAffinity["old flame"] ?? 0
    #expect(abs(after - before / 4) < 0.01)
    #expect((memory.artistAffinity["new thing"] ?? 0) > 0)

    var faded = memory
    faded.decayAffinities(to: later.addingTimeInterval(20 * MusicMemorySnapshot.affinityHalfLife))
    #expect(faded.artistAffinity["old flame"] == nil)
    #expect(faded.artistNames["old flame"] == nil)
}

@Test func musicMemoryTrackTableStaysBoundedAndKeepsValuableEntries() {
    var memory = MusicMemorySnapshot()
    let favorite = memorySong("favorite", artist: "Keeper")
    memory.setLiked(true, song: favorite, at: memoryEpoch)
    let total = MusicMemorySnapshot.maxTracks + MusicMemorySnapshot.trackEvictionSlack + 400
    for index in 0..<total {
        memory.record(memorySession(memorySong("s\(index)", artist: "Artist \(index % 900)"), at: memoryEpoch.addingTimeInterval(Double(index) * 240)))
    }
    #expect(memory.tracks.count <= MusicMemorySnapshot.maxTracks + MusicMemorySnapshot.trackEvictionSlack)
    #expect(memory.tracks.count >= MusicMemorySnapshot.maxTracks)
    #expect(memory.tracks["favorite"] != nil)
    #expect(memory.tracks["s0"] == nil)
    #expect(memory.tracks["s\(total - 1)"] != nil)
    #expect(memory.artistAffinity.count <= MusicMemorySnapshot.maxArtists + 40)
    #expect(memory.totalPlays == total)
}

@Test func musicMemoryPreferenceReflectsCompletionsSkipsAndFeedback() {
    var memory = MusicMemorySnapshot()
    let loved = memorySong("loved", artist: "Loved Artist")
    let skipped = memorySong("skipped", artist: "Skipped Artist")
    let unknown = memorySong("unknown", artist: "Nobody")
    for index in 0..<5 {
        let at = memoryEpoch.addingTimeInterval(Double(index) * 86_400)
        memory.record(memorySession(loved, at: at))
        memory.record(memorySession(skipped, at: at.addingTimeInterval(600), listened: 4_000, reason: .skippedNext))
    }
    let now = memoryEpoch.addingTimeInterval(6 * 86_400)
    #expect(memory.preference(for: unknown, now: now) == 0.5)
    #expect(memory.preference(for: loved, now: now) > 0.6)
    #expect(memory.preference(for: skipped, now: now) < 0.4)

    let sameArtist = memorySong("other", artist: "Loved Artist")
    #expect(memory.preference(for: sameArtist, now: now) > 0.5)

    memory.setFeedback(-1, song: loved, at: now)
    #expect(memory.preference(for: loved, now: now) < memory.preference(for: sameArtist, now: now) + 0.2)
    #expect(memory.tracks["loved"]?.feedback == -1)
    for value in [memory.preference(for: loved, now: now), memory.preference(for: skipped, now: now)] {
        #expect((0...1).contains(value))
    }
}

@Test func musicMemoryDisabledIsNeutralAndStopsRecording() {
    var memory = MusicMemorySnapshot()
    let song = memorySong("a")
    for index in 0..<4 { memory.record(memorySession(song, at: memoryEpoch.addingTimeInterval(Double(index) * 86_400))) }
    #expect(memory.preference(for: song, now: memoryEpoch) > 0.5)

    memory.isEnabled = false
    let frozen = memory
    #expect(memory.preference(for: song, now: memoryEpoch) == 0.5)
    memory.record(memorySession(memorySong("b"), at: memoryEpoch.addingTimeInterval(10 * 86_400)))
    memory.setLiked(true, song: memorySong("c"), at: memoryEpoch)
    memory.setFeedback(1, song: memorySong("d"), at: memoryEpoch)
    #expect(memory == frozen)
    #expect(MusicMemorySnapshot.empty.preference(for: song, now: memoryEpoch) == 0.5)
}

@Test func musicMemorySeedsOnlyWhatTheLibraryRecorded() {
    var memory = MusicMemorySnapshot()
    let live = memorySong("live")
    memory.record(memorySession(live, at: memoryEpoch))

    let old = memorySong("old", artist: "Old Artist")
    let history = [
        PlayRecord(song: old, playedAt: memoryEpoch.addingTimeInterval(-86_400), durationListenedMs: 180_000, completed: true),
        PlayRecord(song: old, playedAt: memoryEpoch.addingTimeInterval(-2 * 86_400), durationListenedMs: 60_000, completed: false),
        PlayRecord(song: live, playedAt: memoryEpoch.addingTimeInterval(30), durationListenedMs: 200_000, completed: true),
    ]
    let skips = [
        SkipRecord(videoId: "old", skippedAt: memoryEpoch.addingTimeInterval(-3_600), positionMs: 2_000),
        SkipRecord(videoId: "never-seen", skippedAt: memoryEpoch.addingTimeInterval(-3_600), positionMs: 2_000),
    ]
    let applied = memory.seed(history: history, skips: skips, liked: [memorySong("liked")], librarySongs: [old])

    #expect(applied == 3)
    #expect(memory.seededRecords == 3)
    #expect(memory.tracks["old"]?.plays == 2)
    #expect(memory.tracks["old"]?.completions == 1)
    #expect(memory.tracks["old"]?.skips == 1)
    #expect(memory.tracks["old"]?.listenedMs == 240_000)
    #expect(memory.tracks["live"]?.plays == 1)
    #expect(memory.tracks["never-seen"] == nil)
    #expect(memory.tracks["liked"]?.isLiked == true)
    #expect(memory.tracks["liked"]?.plays == 0)
    #expect(memory.totalPlays == 3)
    #expect(memory.livePlays == 1)
}

@Test func musicMemoryClearingHistoryKeepsOnlyExplicitSignals() {
    var memory = MusicMemorySnapshot()
    let liked = memorySong("liked")
    memory.record(memorySession(liked, at: memoryEpoch))
    memory.record(memorySession(memorySong("plain"), at: memoryEpoch.addingTimeInterval(600)))
    memory.setLiked(true, song: liked, at: memoryEpoch.addingTimeInterval(700))
    memory.clearListeningHistory(at: memoryEpoch.addingTimeInterval(800))

    #expect(memory.tracks.keys.sorted() == ["liked"])
    #expect(memory.tracks["liked"]?.plays == 0)
    #expect(memory.tracks["liked"]?.isLiked == true)
    #expect(memory.totalPlays == 0)
    #expect(memory.artistAffinity.isEmpty)
    #expect(memory.hourlyPlays.allSatisfy { $0 == 0 })
}

@Test func musicMemoryDecodesOlderAndPartialDocuments() throws {
    let partial = #"{"isEnabled":true,"tracks":{"a":{"song":{"videoId":"a","title":"T","artist":"A","isVideo":false}}},"hourlyPlays":[1,2]}"#
    let decoded = try JSONDecoder().decode(MusicMemorySnapshot.self, from: Data(partial.utf8))
    #expect(decoded.tracks["a"]?.plays == 0)
    #expect(decoded.tracks["a"]?.feedback == 0)
    #expect(decoded.hourlyPlays.count == 24)
    #expect(decoded.weekdayPlays.count == 7)
    #expect(decoded.schemaVersion == MusicMemorySnapshot.schemaVersion)

    var memory = MusicMemorySnapshot()
    memory.record(memorySession(memorySong("x", genre: "Jazz"), at: memoryEpoch))
    let roundTrip = try JSONDecoder().decode(MusicMemorySnapshot.self, from: JSONEncoder().encode(memory))
    #expect(roundTrip == memory)
}

@Test func musicMemoryStorePersistsListensToTheBusAndErases() async {
    let directory = memoryTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let bus = ListeningEventBus()
    let store = MusicMemoryStore(directory: directory, bus: bus, debounce: .milliseconds(20))
    store.start()
    let song = memorySong("a", artist: "Bus Artist")
    bus.publish(.session(memorySession(song, at: memoryEpoch)))
    bus.publish(.likeChanged(song: song, liked: true, at: memoryEpoch.addingTimeInterval(300)))

    for await snapshot in await store.updates() where snapshot.tracks["a"]?.isLiked == true && snapshot.totalPlays == 1 { break }
    await store.flush()
    let file = await store.memoryFileURL
    #expect(FileManager.default.fileExists(atPath: file.path))

    let reloaded = MusicMemoryStore(directory: directory, bus: ListeningEventBus())
    let restored = await reloaded.snapshot()
    #expect(restored.tracks["a"]?.plays == 1)
    #expect(restored.tracks["a"]?.isLiked == true)
    #expect(restored == (await store.snapshot()))

    await reloaded.reset()
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(await reloaded.snapshot().tracks.isEmpty)
    #expect(await reloaded.isEnabled)
    #expect(await reloaded.hasSeededFromLibrary)

    await reloaded.handle(.session(memorySession(song, at: memoryEpoch.addingTimeInterval(900))))
    await reloaded.deleteAll()
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(await reloaded.snapshot().isEnabled == false)
    await reloaded.handle(.session(memorySession(song, at: memoryEpoch.addingTimeInterval(1_800))))
    #expect(await reloaded.snapshot().tracks.isEmpty)

    let afterDelete = MusicMemoryStore(directory: directory, bus: ListeningEventBus())
    #expect(await afterDelete.isEnabled == false)
    #expect(await afterDelete.snapshot().preference(for: song, now: memoryEpoch) == 0.5)
    await store.stop()
}

@Test func musicMemoryIgnoresDuplicatePlaybackNotifications() async {
    let directory = memoryTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let bus = ListeningEventBus()
    let store = MusicMemoryStore(directory: directory, bus: bus, debounce: .milliseconds(20))
    store.start()
    let song = memorySong("dup", artist: "Duplicate Artist")
    let session = memorySession(song, at: memoryEpoch)
    bus.publish(.session(session))
    bus.publish(.session(session))

    for await snapshot in await store.updates() where snapshot.tracks["dup"]?.plays == 1 { break }
    try? await Task.sleep(for: .milliseconds(150))
    let afterDuplicate = await store.snapshot()
    #expect(afterDuplicate.tracks["dup"]?.plays == 1)
    #expect(afterDuplicate.totalPlays == 1)

    bus.publish(.session(memorySession(song, at: memoryEpoch.addingTimeInterval(300))))
    for await snapshot in await store.updates() where snapshot.tracks["dup"]?.plays == 2 { break }
    #expect(await store.snapshot().tracks["dup"]?.plays == 2)
    await store.stop()
}

@Test func musicMemoryStoreMigratesLibraryHistoryExactlyOnce() async {
    let directory = memoryTemporaryDirectory()
    let libraryDirectory = memoryTemporaryDirectory()
    defer {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: libraryDirectory)
    }
    let library = LibraryStore(directory: libraryDirectory)
    let song = memorySong("h", artist: "History Artist")
    library.recordPlay(song, at: memoryEpoch, durationListenedMs: 190_000, completed: true)
    library.recordPlay(memorySong("i"), at: memoryEpoch.addingTimeInterval(3_600), durationListenedMs: 90_000, completed: false)
    library.recordSkip(song, at: 3_000, date: memoryEpoch.addingTimeInterval(7_200))
    _ = library.toggleLike(song)

    let store = MusicMemoryStore(directory: directory, bus: ListeningEventBus(), debounce: .milliseconds(10))
    let first = await store.migrateIfNeeded(from: library)
    let second = await store.migrateIfNeeded(from: library)
    let snapshot = await store.snapshot()
    #expect(first == 3)
    #expect(second == 0)
    #expect(snapshot.totalPlays == 2)
    #expect(snapshot.tracks["h"]?.skips == 1)
    #expect(snapshot.tracks["h"]?.isLiked == true)
    #expect(snapshot.totalPlays <= LibraryStore.historyLimit)
    await store.flush()

    let reopened = MusicMemoryStore(directory: directory, bus: ListeningEventBus())
    #expect(await reopened.migrateIfNeeded(from: library) == 0)
    #expect(await reopened.snapshot().totalPlays == 2)
}

@Test func musicMemoryDoesNotRewindDecayAndPersistsSameTimestampLike() async {
    var snapshot = MusicMemorySnapshot()
    let recent = memoryEpoch
    let song = memorySong("decay-keep", artist: "Keep Artist")
    snapshot.record(memorySession(song, at: recent))
    let initialAffinity = snapshot.artistAffinity["keep artist"] ?? 0
    #expect(initialAffinity > 0)

    // A backdated event >24h older must not rewind decayedAt and trigger massive decay later.
    snapshot.decayAffinities(to: recent.addingTimeInterval(-365 * 86_400))
    snapshot.decayAffinities(to: recent.addingTimeInterval(3_600))
    #expect((snapshot.artistAffinity["keep artist"] ?? 0) == initialAffinity)

    let directory = memoryTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let bus = ListeningEventBus()
    let store = MusicMemoryStore(directory: directory, bus: bus, debounce: .milliseconds(10))
    await store.handle(.session(memorySession(song, at: recent)))
    let beforeLike = await store.snapshot()
    let endedAt = beforeLike.updatedAt

    // Like change at exact same timestamp as updatedAt must still publish & persist.
    await store.handle(.likeChanged(song: song, liked: true, at: endedAt))
    #expect(await store.snapshot().tracks[song.videoId]?.isLiked == true)
    await store.flush()
    let reopened = MusicMemoryStore(directory: directory, bus: ListeningEventBus())
    #expect(await reopened.snapshot().tracks[song.videoId]?.isLiked == true)
}
