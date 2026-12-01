import Foundation
import Testing
@testable import OpenTuneCore

private let offlineNow = Date(timeIntervalSince1970: 1_800_000_000)

private func offlineSong(_ id: String, artist: String? = nil) -> Song {
    Song(videoId: id, title: "Title \(id)", artist: artist ?? "Artist \(id)", durationText: "3:20")
}

private func verifiedTracks(_ ids: [String], artist: (String) -> String? = { _ in nil }) -> [VerifiedLocalTrack] {
    ids.map { VerifiedLocalTrack(song: offlineSong($0, artist: artist($0)), bytes: 4_000_000) }
}

private func disabledMemory() -> MusicMemorySnapshot {
    var memory = MusicMemorySnapshot.empty
    memory.isEnabled = false
    return memory
}

private let neutralMood: OfflineMixGenerator.MoodScore = { _, _ in 0.1 }

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("offline-mix-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct OfflineMixTests {
    @Test func verificationKeepsOnlyCompleteFilesOnDisk() throws {
        let folder = try temporaryFolder()
        let importedFolder = folder.appendingPathComponent("Imported", isDirectory: true)
        try FileManager.default.createDirectory(at: importedFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        func write(_ name: String, bytes: Int, in directory: URL) throws {
            try Data(repeating: 7, count: bytes).write(to: directory.appendingPathComponent(name))
        }
        try write("good.m4a", bytes: 4_096, in: folder)
        try write("short.m4a", bytes: 200, in: folder)
        try write("mismatch.m4a", bytes: 4_096, in: folder)
        try write("busy.m4a", bytes: 4_096, in: folder)
        try write("partial.m4a.part", bytes: 4_096, in: folder)
        try write("unknown-size.m4a", bytes: 2_048, in: folder)
        try write("local-1.mp3", bytes: 3_000, in: importedFolder)

        let downloads = [
            DownloadedSong(song: offlineSong("good"), fileName: "good.m4a", bytes: 4_096, loudnessDb: nil),
            DownloadedSong(song: offlineSong("missing"), fileName: "missing.m4a", bytes: 4_096, loudnessDb: nil),
            DownloadedSong(song: offlineSong("short"), fileName: "short.m4a", bytes: 200, loudnessDb: nil),
            DownloadedSong(song: offlineSong("mismatch"), fileName: "mismatch.m4a", bytes: 9_999, loudnessDb: nil),
            DownloadedSong(song: offlineSong("busy"), fileName: "busy.m4a", bytes: 4_096, loudnessDb: nil),
            DownloadedSong(song: offlineSong("partial"), fileName: "partial.m4a.part", bytes: 4_096, loudnessDb: nil),
            DownloadedSong(song: offlineSong("unknown-size"), fileName: "unknown-size.m4a", bytes: 0, loudnessDb: nil),
            DownloadedSong(song: offlineSong("good"), fileName: "good.m4a", bytes: 4_096, loudnessDb: nil),
        ]
        var importedSong = offlineSong("local-1")
        importedSong.localFileName = "local-1.mp3"
        var importedMissing = offlineSong("local-2")
        importedMissing.localFileName = "local-2.mp3"

        var busyJob = DownloadJob(song: offlineSong("busy"))
        busyJob.state = .downloading
        var doneJob = DownloadJob(song: offlineSong("good"))
        doneJob.state = .completed
        var failedJob = DownloadJob(song: offlineSong("failed"))
        failedJob.state = .failed
        let incomplete = OfflineAvailability.incompleteIds(in: [busyJob, doneJob, failedJob])
        #expect(incomplete == ["busy", "failed"])

        let verified = OfflineAvailability.verify(
            downloads: downloads,
            downloadsFolder: folder,
            imported: [importedSong, importedMissing],
            importedFolder: importedFolder,
            incompleteIds: incomplete
        )
        #expect(verified.map(\.id) == ["good", "unknown-size", "local-1"])
        #expect(verified.first?.bytes == 4_096)
        #expect(verified.last?.isImported == true)
    }

    @Test func fingerprintFollowsTheVerifiedSet() {
        let a = verifiedTracks(["a", "b", "c"])
        let reordered = verifiedTracks(["c", "a", "b"])
        #expect(OfflineAvailability.fingerprint(of: a) == OfflineAvailability.fingerprint(of: reordered))
        #expect(OfflineAvailability.fingerprint(of: a) != OfflineAvailability.fingerprint(of: verifiedTracks(["a", "b"])))
        var resized = a
        resized[0].bytes += 1
        #expect(OfflineAvailability.fingerprint(of: a) != OfflineAvailability.fingerprint(of: resized))
    }

    @Test func offlineMixesAreDeterministicForASeed() {
        let ids = (0..<30).map { "s\($0)" }
        let input = OfflineMixInput(
            tracks: verifiedTracks(ids) { "Artist \(Int($0.dropFirst())! % 6)" },
            memory: disabledMemory(),
            playCounts: ["s1": 9, "s2": 4, "s3": 3, "s4": 3, "s5": 5, "s6": 7],
            lastPlayed: ["s1": offlineNow.addingTimeInterval(-3_600)],
            likedIds: ["s7", "s8"],
            now: offlineNow
        )
        let first = OfflineMixGenerator.generate(input: input, seed: 42, moodScore: neutralMood)
        let second = OfflineMixGenerator.generate(input: input, seed: 42, moodScore: neutralMood)
        #expect(first == second)
        #expect(!first.isEmpty)

        var shuffledInput = input
        shuffledInput.tracks.reverse()
        #expect(OfflineMixGenerator.generate(input: shuffledInput, seed: 42, moodScore: neutralMood) == first)

        let other = OfflineMixGenerator.generate(input: input, seed: 43, moodScore: neutralMood)
        #expect(other.map(\.kind) == first.map(\.kind))
        #expect(other.first?.songs.map(\.videoId) != first.first?.songs.map(\.videoId))
    }

    @Test func offlineMixesContainOnlyVerifiedTracksWithoutDuplicates() {
        let ids = (0..<60).map { "v\($0)" }
        var tracks = verifiedTracks(ids) { "Artist \(Int($0.dropFirst())! % 9)" }
        tracks.append(contentsOf: verifiedTracks(["v0", "v1"]))
        let history = (0..<40).map { PlayRecord(song: offlineSong("v\($0 % 12)"), playedAt: offlineNow.addingTimeInterval(-Double($0) * 86_400 * 3)) }
            + [PlayRecord(song: offlineSong("streamed-only"), playedAt: offlineNow)]
        let input = OfflineMixInput(
            tracks: tracks,
            memory: disabledMemory(),
            history: history,
            likedIds: ["v3", "v4", "streamed-liked"],
            now: offlineNow
        )
        let allowed = Set(ids)
        let mixes = OfflineMixGenerator.generate(input: input, seed: 7) { mood, song in
            mood == .focus && Int(song.videoId.dropFirst())! % 2 == 0 ? 0.9 : 0.2
        }
        #expect(mixes.contains { $0.kind == .personal })
        #expect(mixes.contains { $0.kind == .mood(.focus) })
        for mix in mixes {
            let mixIds = mix.songs.map(\.videoId)
            #expect(Set(mixIds).isSubset(of: allowed))
            #expect(Set(mixIds).count == mixIds.count)
            #expect(mixIds.count >= OfflineMixGenerator.minimumSongs)
            #expect(mixIds.count <= OfflineMixGenerator.maximumSongs)
        }
    }

    @Test func noMixBelowTheMinimumSize() {
        let four = OfflineMixInput(tracks: verifiedTracks(["a", "b", "c", "d"]), memory: disabledMemory(), likedIds: ["a", "b", "c", "d"], now: offlineNow)
        #expect(OfflineMixGenerator.generate(input: four, seed: 1, moodScore: neutralMood).isEmpty)
        #expect(OfflineMixGenerator.mix(.personal, input: four, seed: 1, moodScore: neutralMood) == nil)

        let five = OfflineMixInput(tracks: verifiedTracks(["a", "b", "c", "d", "e"]), memory: disabledMemory(), likedIds: ["a", "b"], now: offlineNow)
        let mixes = OfflineMixGenerator.generate(input: five, seed: 1, moodScore: neutralMood)
        #expect(mixes.map(\.kind) == [.personal, .notPlayedLately])
        #expect(mixes.first?.songs.count == 5)
        #expect(!mixes.contains { $0.kind == .favorites })
    }

    @Test func moodMixesKeepOnlySongsThatScoreForTheMood() {
        let calm = (0..<8).map { "calm\($0)" }
        let loud = (0..<8).map { "loud\($0)" }
        let input = OfflineMixInput(tracks: verifiedTracks(calm + loud), memory: disabledMemory(), now: offlineNow)
        let score: OfflineMixGenerator.MoodScore = { mood, song in
            switch mood {
            case .relax: return song.videoId.hasPrefix("calm") ? 0.9 : 0.1
            case .workout: return song.videoId == "loud0" ? 0.95 : 0.2
            default: return 0.5
            }
        }

        let all = OfflineMixGenerator.generate(input: input, seed: 3, moodScore: score)
        let relax = all.first { $0.kind == .mood(.relax) }
        #expect(relax != nil)
        #expect(Set(relax?.songs.map(\.videoId) ?? []) == Set(calm))
        #expect(!all.contains { $0.kind == .mood(.workout) })
        #expect(!all.contains { $0.kind == .mood(.focus) })

        let onlyRelax = OfflineMixGenerator.generate(input: input, mood: .relax, seed: 3, moodScore: score)
        #expect(onlyRelax.map(\.kind) == [.mood(.relax)])
        #expect(onlyRelax.first?.title == "\(MoodStationKind.relax.title) Offline")
        #expect(OfflineMixGenerator.generate(input: input, mood: .workout, seed: 3, moodScore: score).isEmpty)
    }

    @Test func disabledMemoryFallsBackToLocalPlaysAndLikes() {
        let ids = (0..<12).map { "h\($0)" }
        var history: [PlayRecord] = []
        for index in 0..<30 {
            history.append(PlayRecord(song: offlineSong("h0"), playedAt: offlineNow.addingTimeInterval(-Double(index + 2) * 86_400)))
        }
        for index in 0..<4 {
            history.append(PlayRecord(song: offlineSong("h1"), playedAt: offlineNow.addingTimeInterval(-Double(index + 2) * 86_400)))
        }
        let input = OfflineMixInput(tracks: verifiedTracks(ids), memory: disabledMemory(), history: history, likedIds: ["h2", "h3", "h4", "h5"], now: offlineNow)
        #expect(input.playCounts["h0"] == 30)
        #expect(input.lastPlayed["h0"] == offlineNow.addingTimeInterval(-2 * 86_400))

        let mixes = OfflineMixGenerator.generate(input: input, seed: 11, moodScore: neutralMood)
        let personal = mixes.first { $0.kind == .personal }
        #expect(personal?.subtitle == "Picked from your downloads and listening history")
        #expect(personal?.songs.first?.videoId == "h0")

        let favorites = mixes.first { $0.kind == .favorites }
        #expect(Set(favorites?.songs.map(\.videoId) ?? []) == ["h0", "h1", "h2", "h3", "h4", "h5"])
        #expect(favorites?.songs.first?.videoId == "h0")

        let emptyMemory = OfflineMixInput(tracks: verifiedTracks(ids), memory: .empty, history: history, likedIds: ["h2"], now: offlineNow)
        #expect(OfflineMixGenerator.generate(input: emptyMemory, seed: 11, moodScore: neutralMood).first?.songs.first?.videoId == "h0")
    }

    @Test func notPlayedLatelySkipsRecentlyHeardDownloads() {
        let ids = (0..<10).map { "n\($0)" }
        let input = OfflineMixInput(
            tracks: verifiedTracks(ids),
            memory: disabledMemory(),
            playCounts: ["n0": 2, "n1": 2, "n2": 1],
            lastPlayed: [
                "n0": offlineNow.addingTimeInterval(-2 * 86_400),
                "n1": offlineNow.addingTimeInterval(-29 * 86_400),
                "n2": offlineNow.addingTimeInterval(-90 * 86_400),
            ],
            now: offlineNow
        )
        let mix = OfflineMixGenerator.mix(.notPlayedLately, input: input, seed: 5, moodScore: neutralMood)
        let mixIds = mix?.songs.map(\.videoId) ?? []
        #expect(!mixIds.contains("n0"))
        #expect(!mixIds.contains("n1"))
        #expect(mixIds.first == "n2")
        #expect(mixIds.count == 8)
    }

    @Test func notPlayedLatelyIncludesLikedNeverPlayedDownload() {
        let ids = (0..<8).map { "l\($0)" }
        var memory = MusicMemorySnapshot()
        let unplayedLiked = offlineSong("l0")
        memory.setLiked(true, song: unplayedLiked, at: offlineNow)
        let recentSong = offlineSong("l1")
        memory.record(ListeningSession(
            song: recentSong, startedAt: offlineNow.addingTimeInterval(-3_600),
            endedAt: offlineNow.addingTimeInterval(-3_400), listenedMs: 200_000,
            trackDurationMs: 200_000, endReason: .finished
        ))
        let input = OfflineMixInput(
            tracks: verifiedTracks(ids),
            memory: memory,
            likedIds: ["l0"],
            now: offlineNow
        )
        let mix = OfflineMixGenerator.mix(.notPlayedLately, input: input, seed: 5, moodScore: neutralMood)
        let mixIds = mix?.songs.map(\.videoId) ?? []
        #expect(mixIds.contains("l0"))
        #expect(!mixIds.contains("l1"))
    }

    @Test func artistsAreSpreadWhenPossible() {
        let songs = ["a1", "a2", "a3", "b1", "b2", "c1"].map { offlineSong($0, artist: String($0.prefix(1))) }
        let spread = OfflineMixGenerator.spreadArtists(songs)
        #expect(Set(spread.map(\.videoId)) == Set(songs.map(\.videoId)))
        for (left, right) in zip(spread, spread.dropFirst()) {
            #expect(left.artist != right.artist)
        }
        #expect(OfflineMixGenerator.order(songs, intelligent: false, memory: .empty, now: offlineNow) == songs)
        let intelligent = OfflineMixGenerator.order(songs, intelligent: true, memory: .empty, now: offlineNow)
        #expect(Set(intelligent.map(\.videoId)) == Set(songs.map(\.videoId)))
        #expect(intelligent.count == songs.count)
    }
}
