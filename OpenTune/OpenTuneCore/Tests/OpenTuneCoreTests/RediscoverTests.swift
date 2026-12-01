import Foundation
import Testing
@testable import OpenTuneCore

private let rediscoverNow = Date(timeIntervalSince1970: 1_760_000_000)
private let rediscoverDay: TimeInterval = 86_400

private func rediscoverSong(_ id: String, artist: String = "Artist") -> Song {
    Song(videoId: id, title: "Title \(id)", artist: artist, durationText: "3:00")
}

private func rediscoverTrack(
    _ id: String, artist: String = "Artist", plays: Int = 3, completions: Int = 3, skips: Int = 0, first: Double = 90, last: Double,
    liked: Bool = false, repeats: Int = 0, feedback: Int = 0, rediscovered: Double? = nil
) -> TrackMemory {
    TrackMemory(
        song: rediscoverSong(id, artist: artist), plays: plays, completions: completions, skips: skips, listenedMs: Int64(plays) * 180_000,
        firstPlayedAt: rediscoverNow.addingTimeInterval(-first * rediscoverDay),
        lastPlayedAt: rediscoverNow.addingTimeInterval(-last * rediscoverDay), feedback: feedback, isLiked: liked, repeats: repeats,
        rediscoveredAt: rediscovered.map { rediscoverNow.addingTimeInterval(-$0 * rediscoverDay) }
    )
}

private func rediscoverMemory(_ tracks: [TrackMemory]) -> MusicMemorySnapshot {
    var memory = MusicMemorySnapshot()
    for track in tracks { memory.tracks[track.song.videoId] = track }
    memory.totalPlays = tracks.reduce(0) { $0 + $1.plays }
    return memory
}

private func rediscoverCollection(_ kind: RediscoverCollectionKind, in collections: [RediscoverCollection]) -> RediscoverCollection? {
    collections.first { $0.kind == kind }
}

@Test func rediscoverForgottenFavoritesRespectTheThirtyDayThreshold() {
    let memory = rediscoverMemory([
        rediscoverTrack("old1", last: 31, liked: true),
        rediscoverTrack("old2", last: 45),
        rediscoverTrack("old3", last: 80, liked: true),
        rediscoverTrack("recent", last: 29, liked: true),
        rediscoverTrack("skippy", plays: 3, completions: 3, skips: 4, last: 60, liked: true),
        rediscoverTrack("disliked", last: 60, liked: true, feedback: -1),
        rediscoverTrack("barely", plays: 1, completions: 1, last: 60, liked: true),
    ])
    let collections = RediscoverGenerator.collections(memory: memory, now: rediscoverNow)
    let forgotten = rediscoverCollection(.forgottenFavorites, in: collections)
    #expect(Set(forgotten?.songs.map(\.videoId) ?? []) == ["old1", "old2", "old3"])
    #expect(forgotten?.songs.first?.videoId == "old1" || forgotten?.songs.first?.videoId == "old3")
}

@Test func rediscoverNeverShowsEmptyOrPaddedCollections() {
    let twoOnly = rediscoverMemory([
        rediscoverTrack("a", last: 40, liked: true),
        rediscoverTrack("b", last: 50, liked: true),
        rediscoverTrack("fresh1", last: 1),
        rediscoverTrack("fresh2", last: 2),
    ])
    #expect(RediscoverGenerator.collections(memory: twoOnly, now: rediscoverNow).isEmpty)
    #expect(RediscoverGenerator.collections(memory: .empty, now: rediscoverNow).isEmpty)

    var disabled = rediscoverMemory((0..<6).map { rediscoverTrack("d\($0)", last: 50, liked: true) })
    #expect(!RediscoverGenerator.collections(memory: disabled, now: rediscoverNow).isEmpty)
    disabled.isEnabled = false
    #expect(RediscoverGenerator.collections(memory: disabled, now: rediscoverNow).isEmpty)
}

@Test func rediscoverOnlyReturnsSongsThatExistInMemory() {
    var tracks: [TrackMemory] = []
    for index in 0..<12 { tracks.append(rediscoverTrack("f\(index)", artist: "Faded \(index % 2)", plays: 4, last: 50 + Double(index), liked: index % 2 == 0)) }
    for index in 0..<5 { tracks.append(rediscoverTrack("p\(index)", artist: "Past \(index)", plays: 2, completions: 1, first: 300, last: 100)) }
    for index in 0..<4 { tracks.append(rediscoverTrack("o\(index)", artist: "Loop \(index)", plays: 9, last: 30, repeats: 5)) }
    for index in 0..<3 { tracks.append(rediscoverTrack("r\(index)", artist: "Back \(index)", plays: 4, last: 2, rediscovered: 2)) }
    let memory = rediscoverMemory(tracks)
    let collections = RediscoverGenerator.collections(memory: memory, now: rediscoverNow, limit: 10)

    #expect(Set(collections.map(\.kind)) == Set(RediscoverCollectionKind.allCases))
    for collection in collections {
        #expect(collection.songs.count >= RediscoverGenerator.minimumSongs)
        #expect(collection.songs.count <= 10)
        #expect(Set(collection.songs.map(\.videoId)).count == collection.songs.count)
        for song in collection.songs { #expect(memory.tracks[song.videoId]?.song == song) }
    }
    let exclusive = collections.filter { $0.kind != .recentlyRediscovered && $0.kind != .artistsYouUsedToLove }.flatMap { $0.songs.map(\.videoId) }
    #expect(Set(exclusive).count == exclusive.count)
    #expect(collections.map(\.kind) == [.forgottenFavorites, .fromYourPast, .recentlyRediscovered, .artistsYouUsedToLove, .previousObsessions])
}

@Test func rediscoverDetectsSongsThatCameBackAfterALongBreak() {
    var memory = MusicMemorySnapshot()
    let start = rediscoverNow.addingTimeInterval(-60 * rediscoverDay)
    let songs = (0..<3).map { rediscoverSong("back\($0)", artist: "Back \($0)") }
    for song in songs {
        memory.record(ListeningSession(song: song, startedAt: start, endedAt: start.addingTimeInterval(180), listenedMs: 180_000, trackDurationMs: 180_000, endReason: .finished))
    }
    let comeback = rediscoverNow.addingTimeInterval(-3 * rediscoverDay)
    for song in songs {
        memory.record(ListeningSession(song: song, startedAt: comeback, endedAt: comeback.addingTimeInterval(180), listenedMs: 180_000, trackDurationMs: 180_000, endReason: .finished))
    }
    #expect(memory.tracks["back0"]?.rediscoveredAt == comeback)

    let recent = rediscoverCollection(.recentlyRediscovered, in: RediscoverGenerator.collections(memory: memory, now: rediscoverNow))
    #expect(Set(recent?.songs.map(\.videoId) ?? []) == ["back0", "back1", "back2"])

    let muchLater = rediscoverNow.addingTimeInterval(RediscoverGenerator.rediscoveredWithin + rediscoverDay)
    #expect(rediscoverCollection(.recentlyRediscovered, in: RediscoverGenerator.collections(memory: memory, now: muchLater)) == nil)
}

@Test func rediscoverFindsArtistsAndObsessionsThatFadedAway() {
    var tracks: [TrackMemory] = []
    for index in 0..<4 { tracks.append(rediscoverTrack("faded\(index)", artist: "Faded Band", plays: 2, completions: 1, last: 46 + Double(index))) }
    for index in 0..<4 { tracks.append(rediscoverTrack("active\(index)", artist: "Active Band", plays: 5, last: index == 0 ? 1 : 80)) }
    tracks.append(rediscoverTrack("minor", artist: "Minor Band", plays: 2, completions: 1, last: 90))
    for index in 0..<3 { tracks.append(rediscoverTrack("loop\(index)", artist: "Loop \(index)", plays: 8, completions: 2, last: 22, repeats: 3)) }
    tracks.append(rediscoverTrack("stillLooping", artist: "Loop X", plays: 8, last: 20, repeats: 6))
    tracks.append(rediscoverTrack("fewRepeats", artist: "Loop Y", plays: 8, completions: 2, last: 40, repeats: 2))
    var memory = rediscoverMemory(tracks)
    memory.artistNames["faded band"] = "Faded Band"

    let collections = RediscoverGenerator.collections(memory: memory, now: rediscoverNow)
    let artists = rediscoverCollection(.artistsYouUsedToLove, in: collections)
    #expect(artists?.artists == ["Faded Band"])
    #expect(Set(artists?.songs.map(\.videoId) ?? []) == ["faded0", "faded1", "faded2", "faded3"])

    let obsessions = rediscoverCollection(.previousObsessions, in: collections)
    #expect(Set(obsessions?.songs.map(\.videoId) ?? []) == ["loop0", "loop1", "loop2"])
}

@Test func rediscoverFromYourPastUsesFirstPlayAndOlderPlaylists() {
    let playlistSong = rediscoverSong("pl", artist: "Playlist Artist")
    var tracks = [
        rediscoverTrack("old1", plays: 1, completions: 1, first: 200, last: 61),
        rediscoverTrack("old2", plays: 1, completions: 1, first: 400, last: 300),
        rediscoverTrack("tooRecentFirst", plays: 1, completions: 1, first: 170, last: 100),
        rediscoverTrack("stillPlayed", plays: 1, completions: 1, first: 400, last: 10),
    ]
    tracks.append(TrackMemory(
        song: playlistSong, plays: 1, completions: 0, firstPlayedAt: rediscoverNow.addingTimeInterval(-100 * rediscoverDay),
        lastPlayedAt: rediscoverNow.addingTimeInterval(-90 * rediscoverDay)
    ))
    let memory = rediscoverMemory(tracks)
    let unplayed = rediscoverSong("neverPlayed")
    let facts = RediscoverLibraryFacts(playlistSongs: [
        "pl": (playlistSong, rediscoverNow.addingTimeInterval(-365 * rediscoverDay)),
        "neverPlayed": (unplayed, rediscoverNow.addingTimeInterval(-365 * rediscoverDay)),
    ])
    let past = rediscoverCollection(.fromYourPast, in: RediscoverGenerator.collections(memory: memory, library: facts, now: rediscoverNow))
    #expect(past?.songs.map(\.videoId) == ["old2", "old1", "pl"])
}

@Test func rediscoverRefreshesOnlyWhenFingerprintOrAgeChanges() {
    let memory = rediscoverMemory([rediscoverTrack("a", last: 40)])
    let fingerprint = RediscoverGenerator.fingerprint(memory: memory, libraryFingerprint: "lib", now: rediscoverNow)
    let payload = RediscoverPayload(collections: [], fingerprint: fingerprint, generatedAt: rediscoverNow)
    #expect(RediscoverGenerator.needsRefresh(nil, fingerprint: fingerprint, now: rediscoverNow))
    #expect(!RediscoverGenerator.needsRefresh(payload, fingerprint: fingerprint, now: rediscoverNow.addingTimeInterval(3_600)))
    #expect(RediscoverGenerator.needsRefresh(payload, fingerprint: fingerprint, now: rediscoverNow.addingTimeInterval(RediscoverGenerator.maxAge + 1)))
    #expect(RediscoverGenerator.fingerprint(memory: memory, libraryFingerprint: "other", now: rediscoverNow) != fingerprint)
    #expect(RediscoverGenerator.fingerprint(memory: memory, libraryFingerprint: "lib", now: rediscoverNow.addingTimeInterval(600)) == fingerprint
        || Int(rediscoverNow.timeIntervalSince1970 / 86_400) != Int((rediscoverNow.timeIntervalSince1970 + 600) / 86_400))
    var grown = memory
    grown.tracks["b"] = rediscoverTrack("b", last: 1)
    #expect(RediscoverGenerator.fingerprint(memory: grown, libraryFingerprint: "lib", now: rediscoverNow) != fingerprint)
}
