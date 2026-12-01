import Foundation
import Testing
@testable import OpenTuneCore

private let stationNow = Date(timeIntervalSince1970: 1_760_000_000)

private func stationSong(_ id: String, artist: String = "Artist", genre: String? = nil, title: String? = nil) -> Song {
    Song(videoId: id, title: title ?? "Title \(id)", artist: artist, durationText: "3:30", genre: genre)
}

private func stationSession(_ song: Song, at date: Date, listened: Int64 = 210_000, reason: ListeningSession.EndReason = .finished) -> ListeningSession {
    ListeningSession(song: song, startedAt: date, endedAt: date.addingTimeInterval(210), listenedMs: listened, trackDurationMs: 210_000, endReason: reason)
}

@Test func moodStationKindsExposeTitlesAndSymbols() {
    #expect(MoodStationKind.allCases.map(\.title) == ["Late Night", "Focus", "Workout", "Relax", "Energy", "Chill", "Discovery"])
    for kind in MoodStationKind.allCases {
        #expect(!kind.systemImage.isEmpty)
        #expect(!kind.baseQueries.isEmpty)
    }
}

@Test func moodStationLocalScoreUsesMetadataWithoutAnalysis() {
    let metal = stationSong("m", genre: "Metal")
    let ambient = stationSong("a", genre: "Ambient")
    let plain = stationSong("p")
    for kind in MoodStationKind.allCases {
        for song in [metal, ambient, plain] {
            #expect((0...1).contains(kind.localScore(for: song, analysis: nil, memory: .empty, now: stationNow)))
        }
    }
    #expect(MoodStationKind.workout.localScore(for: metal, analysis: nil, memory: .empty, now: stationNow)
        > MoodStationKind.workout.localScore(for: ambient, analysis: nil, memory: .empty, now: stationNow) + 0.3)
    #expect(MoodStationKind.relax.localScore(for: ambient, analysis: nil, memory: .empty, now: stationNow)
        > MoodStationKind.relax.localScore(for: metal, analysis: nil, memory: .empty, now: stationNow) + 0.3)
    #expect(MoodStationKind.focus.localScore(for: stationSong("t", title: "Piano Study No. 2"), analysis: nil, memory: .empty, now: stationNow)
        > MoodStationKind.focus.localScore(for: plain, analysis: nil, memory: .empty, now: stationNow))
    #expect(abs(MoodStationKind.chill.localScore(for: plain, analysis: nil, memory: .empty, now: stationNow) - 0.5) < 0.001)
}

@Test func moodStationLocalScoreUsesAudioAnalysisWhenAvailable() {
    let song = stationSong("s")
    let intense = TrackAudioAnalysis(videoId: "s", durationSeconds: 210, tempoBPM: 150, energy: 0.9)
    let gentle = TrackAudioAnalysis(videoId: "s", durationSeconds: 210, tempoBPM: 72, energy: 0.15)
    let unknownTempo = TrackAudioAnalysis(videoId: "s", durationSeconds: 210, tempoBPM: nil, energy: 0.9)
    #expect(MoodStationKind.workout.localScore(for: song, analysis: intense, memory: .empty, now: stationNow)
        > MoodStationKind.workout.localScore(for: song, analysis: gentle, memory: .empty, now: stationNow) + 0.3)
    #expect(MoodStationKind.relax.localScore(for: song, analysis: gentle, memory: .empty, now: stationNow)
        > MoodStationKind.relax.localScore(for: song, analysis: intense, memory: .empty, now: stationNow) + 0.3)
    #expect(MoodStationKind.energy.localScore(for: song, analysis: unknownTempo, memory: .empty, now: stationNow) > 0.6)
    #expect(MoodStationKind.discovery.localScore(for: song, analysis: intense, memory: .empty, now: stationNow)
        == MoodStationKind.discovery.localScore(for: song, analysis: nil, memory: .empty, now: stationNow))
}

@Test func moodStationLocalScoreLearnsFromMemoryAndStaysNeutralWhenDisabled() {
    var memory = MusicMemorySnapshot()
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let night = stationSong("night", artist: "Night Owl")
    let midnight = calendar.date(from: DateComponents(year: 2025, month: 6, day: 1, hour: 23, minute: 30))!
    for index in 0..<3 {
        memory.record(stationSession(night, at: midnight.addingTimeInterval(Double(index) * 86_400)), calendar: calendar)
    }
    let played = stationSong("played", artist: "Familiar")
    for index in 0..<4 { memory.record(stationSession(played, at: stationNow.addingTimeInterval(-Double(index + 1) * 86_400))) }

    #expect(memory.tracks["night"]?.lateNightPlays == 3)
    let learned = MoodStationKind.lateNight.localScore(for: night, analysis: nil, memory: memory, now: stationNow)
    let baseline = MoodStationKind.lateNight.localScore(for: night, analysis: nil, memory: .empty, now: stationNow)
    #expect(learned > baseline + 0.15)

    #expect(MoodStationKind.discovery.localScore(for: stationSong("new"), analysis: nil, memory: memory, now: stationNow)
        > MoodStationKind.discovery.localScore(for: played, analysis: nil, memory: memory, now: stationNow) + 0.3)

    memory.isEnabled = false
    #expect(MoodStationKind.lateNight.localScore(for: night, analysis: nil, memory: memory, now: stationNow) == baseline)
}

@Test func moodStationBatchMixesFamiliarAndNewWithoutRepeats() {
    let station = MoodStation.builtIn(.chill)
    let library = (0..<20).map { stationSong("lib\($0)", artist: "Lib \($0 % 10)", genre: "Chill") }
        + (0..<5).map { stationSong("loud\($0)", artist: "Loud \($0)", genre: "Metal") }
    let familiar = MoodStationEngine.familiar(for: station, library: library, memory: .empty, now: stationNow)
    #expect(familiar.count == 20)
    #expect(familiar.allSatisfy { $0.genre == "Chill" })

    let discovered = (0..<20).map {
        CatalogCandidate(song: stationSong("new\($0)", artist: "New \($0 % 10)", genre: "Indie"), source: .search(query: "chill indie"), rank: $0, poolSize: 20)
    } + [CatalogCandidate(song: library[0], source: .search(query: "chill indie"), rank: 20, poolSize: 21)]
    let exclude: Set<String> = ["lib1", "new1"]
    let batch = MoodStationEngine.batch(
        for: station, familiar: familiar, discovered: discovered, exclude: exclude, memory: .empty, now: stationNow, seed: 3
    )
    #expect(batch.count == MoodStationEngine.batchSize)
    #expect(Set(batch.map(\.videoId)).count == batch.count)
    #expect(batch.allSatisfy { !exclude.contains($0.videoId) })
    #expect(batch.filter { $0.videoId.hasPrefix("new") }.count == 6)
    #expect(batch.filter { $0.videoId.hasPrefix("lib") }.count == 6)
    let perArtist = Dictionary(grouping: batch, by: \.artist).mapValues(\.count)
    #expect(perArtist.values.allSatisfy { $0 <= MoodStationEngine.maxPerArtist })
    #expect(batch == MoodStationEngine.batch(for: station, familiar: familiar, discovered: discovered, exclude: exclude, memory: .empty, now: stationNow, seed: 3))

    let offline = MoodStationEngine.batch(for: station, familiar: familiar, discovered: [], exclude: [], memory: .empty, now: stationNow)
    #expect(offline.count == MoodStationEngine.batchSize)
    #expect(offline.allSatisfy { $0.videoId.hasPrefix("lib") })
    #expect(MoodStationEngine.batch(for: station, familiar: [], discovered: [], exclude: [], memory: .empty).isEmpty)
}

@Test func moodStationBatchAdaptsToSkipsLikesAndStationFeedback() {
    var station = MoodStation.builtIn(.energy)
    let annoying = (0..<4).map { stationSong("ann\($0)", artist: "Annoying", genre: "Dance") }
    let fine = (0..<12).map { stationSong("ok\($0)", artist: "Fine \($0)", genre: "Dance") }
    let liked = (0..<2).map { stationSong("fav\($0)", artist: "Favorite", genre: "Dance") }
    let candidates = (annoying + fine + liked).enumerated().map {
        CatalogCandidate(song: $1, source: .search(query: "dance pop party"), rank: $0, poolSize: 18)
    }

    var signals = SessionSignals()
    signals.record(.session(stationSession(annoying[0], at: stationNow, listened: 3_000, reason: .skippedNext)))
    #expect(!signals.isBlocked(annoying[1]))
    signals.record(.session(stationSession(annoying[1], at: stationNow, listened: 3_000, reason: .skippedNext)))
    #expect(signals.isBlocked(annoying[2]))
    #expect(signals.consecutiveSkips == 2)
    signals.record(.likeChanged(song: liked[0], liked: true, at: stationNow))
    #expect(signals.adjustment(for: liked[1]) > 0)

    let batch = MoodStationEngine.batch(for: station, familiar: [], discovered: candidates, exclude: [], memory: .empty, signals: signals, now: stationNow, size: 8)
    #expect(batch.count == 8)
    #expect(!batch.contains { $0.artist == "Annoying" })
    #expect(batch.contains { $0.videoId == "fav1" })
    #expect(MoodStationEngine.radioSeeds(for: station, familiar: fine, signals: signals).first?.videoId == "fav0")

    station.blockedArtists = [MusicMemorySnapshot.key("Fine 3")]
    station.blockedIds = ["ok4"]
    let filtered = MoodStationEngine.batch(for: station, familiar: fine, discovered: [], exclude: [], memory: .empty, now: stationNow, size: 12)
    #expect(!filtered.contains { $0.videoId == "ok3" || $0.videoId == "ok4" })
    #expect(filtered.count == 10)
}

@Test func moodStationDiscoveryOnlyOffersUnplayedMusic() {
    var memory = MusicMemorySnapshot()
    let heard = stationSong("heard", artist: "Known")
    memory.record(stationSession(heard, at: stationNow.addingTimeInterval(-86_400)))
    let station = MoodStation.builtIn(.discovery)
    let discovered = [heard, stationSong("fresh1", artist: "X"), stationSong("fresh2", artist: "Y")].enumerated().map {
        CatalogCandidate(song: $1, source: .radio(seed: heard), rank: $0, poolSize: 3)
    }
    let batch = MoodStationEngine.batch(for: station, familiar: [heard], discovered: discovered, exclude: [], memory: memory, now: stationNow)
    #expect(Set(batch.map(\.videoId)) == ["fresh1", "fresh2"])
    #expect(MoodStationEngine.familiar(for: station, library: [heard], memory: memory, now: stationNow).isEmpty)
    #expect(MoodStationEngine.newShare(for: station, memory: memory) == 1)
    #expect(MoodStationEngine.queries(for: station, memory: memory, round: 0).first == "Known similar artists")
}

@Test func moodStationQueriesRotateAndCustomStationsUseTheirDescription() {
    let focus = MoodStation.builtIn(.focus)
    let first = MoodStationEngine.queries(for: focus, memory: .empty, round: 0)
    let second = MoodStationEngine.queries(for: focus, memory: .empty, round: 1)
    #expect(first.count == 3)
    #expect(first != second)
    #expect(Set(first + second).isSubset(of: Set(MoodStationKind.focus.baseQueries)))

    let custom = MoodStation.custom(prompt: "  rainy day jazz  ", now: stationNow)
    #expect(custom.isCustom)
    #expect(custom.name == "Rainy Day Jazz")
    #expect(custom.prompt == "rainy day jazz")
    #expect(custom.queries.contains { $0.localizedCaseInsensitiveContains("jazz") })
    #expect(!MoodStationEngine.queries(for: custom, memory: .empty, round: 0).isEmpty)
    let jazz = stationSong("j", genre: "Jazz", title: "Rainy Night")
    let rock = stationSong("r", genre: "Rock")
    #expect(custom.score(for: jazz, analysis: nil, memory: .empty, now: stationNow) > custom.score(for: rock, analysis: nil, memory: .empty, now: stationNow) + 0.2)
}

@Test func moodStationLibraryPersistsCustomStationsAdditively() throws {
    var library = MoodStationLibrary()
    #expect(library.all.count == MoodStationKind.allCases.count)
    var custom = MoodStation.custom(prompt: "sunday morning soul", now: stationNow)
    library.update(custom)
    custom.name = "Sunday"
    library.update(custom)
    var chill = MoodStation.builtIn(.chill)
    chill.blockedArtists = ["someone"]
    library.update(chill)
    #expect(library.custom.map(\.name) == ["Sunday"])
    #expect(library.station("chill")?.blockedArtists == ["someone"])
    #expect(library.all.count == MoodStationKind.allCases.count + 1)

    let decoded = try JSONDecoder().decode(MoodStationLibrary.self, from: JSONEncoder().encode(library))
    #expect(decoded == library)
    let legacy = try JSONDecoder().decode(MoodStationLibrary.self, from: Data(#"{"custom":[{"id":"custom-1","prompt":"x"}]}"#.utf8))
    #expect(legacy.custom.first?.name == "Station")
    #expect(legacy.custom.first?.queries.isEmpty == true)

    library.remove(custom.id)
    library.remove("chill")
    #expect(library.custom.isEmpty)
    #expect(library.station("chill") != nil)
}
