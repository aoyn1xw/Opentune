import Foundation
import OpenTuneCore

@MainActor
final class MusicMemoryManager: ObservableObject {
    static let shared = MusicMemoryManager()

    @Published private(set) var snapshot = MusicMemorySnapshot.empty
    @Published private(set) var isLoaded = false

    private let store = MusicMemoryStore.shared
    private var observer: Task<Void, Never>?

    private init() {}

    func start() {
        guard observer == nil else { return }
        store.start()
        let store = store
        observer = Task(priority: .utility) { [weak self] in
            for await snapshot in await store.updates() {
                guard let self else { return }
                self.snapshot = snapshot
                self.isLoaded = true
            }
        }
    }

    var isEnabled: Bool { snapshot.isEnabled }

    func feedback(for song: Song) -> Int {
        snapshot.tracks[song.videoId]?.feedback ?? 0
    }

    func setEnabled(_ enabled: Bool) {
        Task { await store.setEnabled(enabled) }
    }

    func setFeedback(_ value: Int, for song: Song) {
        Task { await store.setFeedback(value, for: song) }
    }

    func forgetTrack(_ videoId: String) {
        Task { await store.forgetTrack(videoId) }
    }

    func forgetArtist(_ key: String) {
        Task { await store.forgetArtist(key) }
    }

    func forgetGenre(_ key: String) {
        Task { await store.forgetGenre(key) }
    }

    func reset() {
        Task { await store.reset() }
    }

    func deleteAll() {
        Task { await store.deleteAll() }
    }

    func flush() {
        Task { await store.flush() }
    }
}

enum IntelligenceInputs {
    static let analysisLimit = 300

    static func analyses(for songs: [Song], limit: Int = analysisLimit) async -> [String: TrackAudioAnalysis] {
        var result: [String: TrackAudioAnalysis] = [:]
        for song in songs.prefix(limit) {
            if Task.isCancelled { break }
            if let analysis = await AudioAnalysisStore.shared.cached(song.videoId) { result[song.videoId] = analysis }
        }
        return result
    }

    static func recentlyPlayedIds(in memory: MusicMemorySnapshot, now: Date, within interval: TimeInterval = 3 * 3_600) -> Set<String> {
        guard memory.isEnabled else { return [] }
        var ids = Set<String>()
        for track in memory.tracks.values where track.plays > 0 && now.timeIntervalSince(track.lastPlayedAt) < interval {
            ids.insert(track.song.videoId)
        }
        return ids
    }

    static func isOnline() async -> Bool {
        await NetworkMonitor.shared.isOnline
    }
}
