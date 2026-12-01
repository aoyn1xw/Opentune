import Foundation
import Testing
@testable import OpenTuneCore

private let shuffleEpoch = Date(timeIntervalSince1970: 1_750_000_000)

private func shuffleSong(_ id: String, artist: String, album: String? = nil, genre: String? = nil) -> Song {
    Song(videoId: id, title: "Title \(id)", artist: artist, durationText: "3:00", albumName: album, genre: genre)
}

private func shuffleSession(_ song: Song, at date: Date, listened: Int64 = 180_000, reason: ListeningSession.EndReason = .finished) -> ListeningSession {
    ListeningSession(song: song, startedAt: date, endedAt: date.addingTimeInterval(180), listenedMs: listened, trackDurationMs: 180_000, endReason: reason)
}

private func longestRunViolations(_ songs: [Song], after current: Song? = nil) -> Int {
    var violations = 0
    var run = current == nil ? 0 : 1
    var last = current.map { MusicMemorySnapshot.artistKey(for: $0) }
    for (index, song) in songs.enumerated() {
        let artist = MusicMemorySnapshot.artistKey(for: song)
        run = artist == last ? run + 1 : 1
        last = artist
        if run > IntelligentShuffle.maxConsecutiveByArtist {
            let alternativesRemained = songs[index...].contains { MusicMemorySnapshot.artistKey(for: $0) != artist }
            if alternativesRemained { violations += 1 }
        }
    }
    return violations
}

@Test func intelligentShuffleKeepsEverySongExactlyOnceIncludingDuplicates() {
    var songs = (0..<40).map { shuffleSong("s\($0)", artist: "Artist \($0 % 7)") }
    songs.append(songs[3])
    songs.append(songs[3])
    songs.append(songs[10])
    let ordered = IntelligentShuffle.order(songs, after: nil, memory: .empty, now: shuffleEpoch, seed: 7)
    #expect(ordered.count == songs.count)
    #expect(ordered.map(\.videoId).sorted() == songs.map(\.videoId).sorted())
    #expect(ordered.filter { $0.videoId == "s3" }.count == 3)
    #expect(ordered.map(\.videoId) != songs.map(\.videoId))
    #expect(IntelligentShuffle.order([], after: nil, memory: .empty, seed: 1).isEmpty)
    #expect(IntelligentShuffle.order([songs[0]], after: nil, memory: .empty, seed: 1) == [songs[0]])
}

@Test func intelligentShuffleIsDeterministicForASeed() {
    let songs = (0..<60).map { shuffleSong("s\($0)", artist: "Artist \($0 % 9)") }
    let first = IntelligentShuffle.order(songs, after: nil, memory: .empty, now: shuffleEpoch, seed: 42)
    let second = IntelligentShuffle.order(songs, after: nil, memory: .empty, now: shuffleEpoch, seed: 42)
    let other = IntelligentShuffle.order(songs, after: nil, memory: .empty, now: shuffleEpoch, seed: 43)
    #expect(first == second)
    #expect(first != other)
}

@Test func intelligentShuffleNeverPlaysThreeInARowByOneArtistWhileAlternativesExist() {
    var songs = (0..<14).map { shuffleSong("a\($0)", artist: "Dominant") }
    songs += (0..<10).map { shuffleSong("o\($0)", artist: "Other \($0 % 5)") }
    for seed in UInt64(0)..<60 {
        let ordered = IntelligentShuffle.order(songs, after: nil, memory: .empty, now: shuffleEpoch, seed: seed)
        #expect(longestRunViolations(ordered) == 0)
        #expect(ordered.count == songs.count)
    }

    let current = shuffleSong("current", artist: "Dominant")
    let small = [shuffleSong("a1", artist: "Dominant"), shuffleSong("a2", artist: "Dominant"), shuffleSong("b1", artist: "Else")]
    for seed in UInt64(0)..<30 {
        let ordered = IntelligentShuffle.order(small, after: current, memory: .empty, now: shuffleEpoch, seed: seed)
        #expect(longestRunViolations(ordered, after: current) == 0)
        #expect(ordered.prefix(2).contains { $0.artist == "Else" })
    }

    let onlyOne = (0..<5).map { shuffleSong("x\($0)", artist: "Solo") }
    #expect(IntelligentShuffle.order(onlyOne, after: nil, memory: .empty, seed: 3).count == 5)
}

@Test func intelligentShuffleSpreadsAlbumsWhenItCan() {
    let songs = [
        shuffleSong("a1", artist: "A", album: "One"), shuffleSong("a2", artist: "A", album: "One"),
        shuffleSong("b1", artist: "B", album: "Two"), shuffleSong("c1", artist: "C", album: "Three"),
    ]
    let spread = IntelligentShuffle.spread(songs)
    #expect(spread.map(\.videoId) == ["a1", "b1", "a2", "c1"])
}

@Test func intelligentShuffleFavorsPreferredAndCoolsDownRecentAndSkippedTracks() {
    var memory = MusicMemorySnapshot()
    let loved = shuffleSong("loved", artist: "Loved")
    let skipped = shuffleSong("skipped", artist: "Skipped")
    let recent = shuffleSong("recent", artist: "Recent")
    let now = shuffleEpoch.addingTimeInterval(40 * 86_400)
    for index in 0..<6 {
        let at = shuffleEpoch.addingTimeInterval(Double(index) * 86_400)
        memory.record(shuffleSession(loved, at: at))
        memory.record(shuffleSession(skipped, at: at.addingTimeInterval(900), listened: 3_000, reason: .skippedNext))
        memory.record(shuffleSession(recent, at: at.addingTimeInterval(1_800)))
    }
    memory.record(shuffleSession(recent, at: now.addingTimeInterval(-1_800)))

    #expect(IntelligentShuffle.weight(for: loved, memory: memory, now: now) > IntelligentShuffle.weight(for: skipped, memory: memory, now: now) * 2)
    #expect(IntelligentShuffle.weight(for: recent, memory: memory, now: now) < IntelligentShuffle.weight(for: loved, memory: memory, now: now) * 0.5)

    let filler = (0..<27).map { shuffleSong("f\($0)", artist: "Filler \($0)") }
    let songs = filler + [loved, skipped, recent]
    var lovedPosition = 0
    var skippedPosition = 0
    var recentPosition = 0
    let rounds = 400
    for seed in 0..<rounds {
        let ordered = IntelligentShuffle.order(songs, after: nil, memory: memory, now: now, seed: UInt64(seed)).map(\.videoId)
        lovedPosition += ordered.firstIndex(of: "loved") ?? 0
        skippedPosition += ordered.firstIndex(of: "skipped") ?? 0
        recentPosition += ordered.firstIndex(of: "recent") ?? 0
    }
    #expect(Double(lovedPosition) / Double(rounds) < Double(skippedPosition) / Double(rounds) - 4)
    #expect(Double(lovedPosition) / Double(rounds) < Double(recentPosition) / Double(rounds) - 4)
}

@Test func intelligentShuffleWithDisabledMemoryIsUnweighted() {
    var memory = MusicMemorySnapshot()
    let song = shuffleSong("a", artist: "A")
    for index in 0..<5 { memory.record(shuffleSession(song, at: shuffleEpoch.addingTimeInterval(Double(index) * 86_400))) }
    memory.isEnabled = false
    #expect(IntelligentShuffle.weight(for: song, memory: memory, now: shuffleEpoch) == 1)
    #expect(IntelligentShuffle.weight(for: shuffleSong("b", artist: "B"), memory: memory, now: shuffleEpoch) == 1)

    let songs = (0..<30).map { shuffleSong("s\($0)", artist: "Artist \($0 % 6)") }
    let disabled = IntelligentShuffle.order(songs, after: nil, memory: memory, now: shuffleEpoch, seed: 11)
    let empty = IntelligentShuffle.order(songs, after: nil, memory: .empty, now: shuffleEpoch, seed: 11)
    #expect(disabled == empty)
}

@Test func intelligentShuffleHandlesLargeQueues() {
    let songs = (0..<5_000).map { shuffleSong("s\($0)", artist: "Artist \($0 % 40)", genre: "Genre \($0 % 5)") }
    let ordered = IntelligentShuffle.order(songs, after: nil, memory: .empty, now: shuffleEpoch, seed: 5)
    #expect(ordered.count == songs.count)
    #expect(Set(ordered.map(\.videoId)).count == songs.count)
    #expect(longestRunViolations(ordered) == 0)
}
