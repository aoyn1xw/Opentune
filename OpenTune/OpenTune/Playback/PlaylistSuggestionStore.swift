import Foundation
import OpenTuneCore

@MainActor
final class PlaylistSuggestionStore: ObservableObject {
    struct Entry: Codable, Equatable, Sendable {
        var pool: [Song]
        var generatedAt: Date
        var variant: Int

        init(pool: [Song], generatedAt: Date, variant: Int) {
            self.pool = pool
            self.generatedAt = generatedAt
            self.variant = variant
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            pool = try c.decodeIfPresent([Song].self, forKey: .pool) ?? []
            generatedAt = try c.decodeIfPresent(Date.self, forKey: .generatedAt) ?? .distantPast
            variant = try c.decodeIfPresent(Int.self, forKey: .variant) ?? 0
        }
    }

    enum Merge {
        case replace
        case append
    }

    @Published private(set) var entries: [String: Entry] = [:]
    @Published private(set) var loading: Set<String> = []

    static let maxAge: TimeInterval = 24 * 3600
    private static let retryInterval: TimeInterval = 3600
    static let pageSize = 5
    private static let prewarmLimit = 40
    private static let poolLimit = 60

    private let library: Library
    private let fileURL: URL
    private var initialLoad: Task<[String: Entry], Never>?
    private var inFlight: [String: Task<Void, Never>] = [:]
    private var didPrewarm = false
    private var saveTask: Task<Void, Never>?

    init(library: Library) {
        self.library = library
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune", isDirectory: true)
        let url = caches.appendingPathComponent("playlist-suggestions.json")
        fileURL = url
        initialLoad = Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
            guard let data = try? Data(contentsOf: url) else { return [:] }
            return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
        }
        Task { await loadCachedEntries() }
    }

    private func loadCachedEntries() async {
        guard let task = initialLoad else { return }
        let cached = await task.value
        guard initialLoad != nil else { return }
        initialLoad = nil
        entries = cached
    }

    func candidates(for playlist: LocalPlaylist, keeping: Set<String> = [], excluding: Set<String> = []) -> [Song] {
        guard let pool = entries[playlist.id]?.pool, !pool.isEmpty else { return [] }
        let inPlaylist = Set(playlist.songs.map(\.videoId))
        let inPlaylistKeys = Set(playlist.songs.map { FuzzyMatcher.normalize("\($0.title) \($0.artist)") })
        return pool.filter { song in
            if excluding.contains(song.videoId) { return false }
            if keeping.contains(song.videoId) { return true }
            return !inPlaylist.contains(song.videoId)
                && !inPlaylistKeys.contains(FuzzyMatcher.normalize("\(song.title) \(song.artist)"))
        }
    }

    func isLoading(_ playlistId: String) -> Bool { loading.contains(playlistId) }

    func diskUsageBytes() -> Int64 {
        Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    func clearCache() {
        initialLoad?.cancel()
        initialLoad = nil
        saveTask?.cancel()
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        loading.removeAll()
        entries.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
    }

    func prewarm() async {
        await loadCachedEntries()
        guard !didPrewarm else { return }
        didPrewarm = true
        try? await Task.sleep(for: .seconds(2))
        guard await NetworkMonitor.shared.isOnline else {
            didPrewarm = false
            return
        }
        guard await BackgroundWorkCoordinator.shared.shouldAllowHeavyBackgroundAI() else {
            didPrewarm = false
            return
        }
        pruneDeletedPlaylists()
        for playlist in library.playlists.prefix(Self.prewarmLimit) where !playlist.songs.isEmpty {
            if Task.isCancelled { return }
            guard await BackgroundWorkCoordinator.shared.shouldAllowHeavyBackgroundAI() else { return }
            guard let entry = entries[playlist.id] else {
                await generate(for: playlist.id, merge: .replace, backgroundPrewarm: true)
                continue
            }
            let age = Date().timeIntervalSince(entry.generatedAt)
            if age > Self.maxAge {
                await generate(for: playlist.id, merge: .replace, backgroundPrewarm: true)
            } else if candidates(for: playlist).count < Self.pageSize, age > Self.retryInterval {
                await generate(for: playlist.id, merge: .append, rotate: true, backgroundPrewarm: true)
            }
        }
    }

    func generate(for playlistId: String, merge: Merge, rotate: Bool = false, backgroundPrewarm: Bool = false) async {
        await loadCachedEntries()
        guard !Task.isCancelled else { return }
        if let running = inFlight[playlistId] {
            await running.value
            return
        }
        guard let playlist = library.playlist(playlistId), !playlist.songs.isEmpty else { return }
        let variant = (entries[playlistId]?.variant ?? -1) + (rotate || entries[playlistId] == nil ? 1 : 0)
        let prompt = Self.prompt(for: playlist, variant: max(variant, 0))
        let store = library.intelligenceStore
        let priority: BackgroundWorkPriority = backgroundPrewarm ? .aiAndTranslation : .userRequested

        loading.insert(playlistId)
        let task = Task { [weak self] in
            let result = await Task.detached(priority: backgroundPrewarm ? .utility : .userInitiated) {
                await LibraryIntelligence.searchWithIntelligence(prompt, in: store, priority: priority)
            }.value
            let fresh = result.recommendedSongs.isEmpty ? result.matchedSongs : result.recommendedSongs
            guard !Task.isCancelled, let self else { return }
            self.loading.remove(playlistId)
            self.inFlight[playlistId] = nil
            guard !fresh.isEmpty else { return }
            var pool: [Song]
            switch merge {
            case .replace:
                pool = fresh
            case .append:
                pool = self.entries[playlistId]?.pool ?? []
                let known = Set(pool.map(\.videoId))
                pool.append(contentsOf: fresh.filter { !known.contains($0.videoId) })
            }
            var seen = Set<String>()
            pool = pool.filter { seen.insert($0.videoId).inserted }
            if pool.count > Self.poolLimit { pool = Array(pool.prefix(Self.poolLimit)) }
            self.entries[playlistId] = Entry(pool: pool, generatedAt: Date(), variant: max(variant, 0))
            self.scheduleSave()
        }
        inFlight[playlistId] = task
        await task.value
    }

    private func pruneDeletedPlaylists() {
        let alive = Set(library.playlists.map(\.id))
        let stale = entries.keys.filter { !alive.contains($0) }
        guard !stale.isEmpty else { return }
        for id in stale { entries[id] = nil }
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            let snapshot = self.entries
            let url = self.fileURL
            await Task.detached(priority: .utility) {
                guard let data = try? JSONEncoder().encode(snapshot) else { return }
                try? data.write(to: url, options: .atomic)
            }.value
        }
    }

    private static func prompt(for playlist: LocalPlaylist, variant: Int) -> String {
        let artists = Array(
            Dictionary(grouping: playlist.songs, by: \.artist)
                .sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key }
                .prefix(3)
                .map(\.key)
                .filter { !$0.isEmpty && $0 != "Unknown artist" }
        )
        let description = (playlist.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !artists.isEmpty, variant > 0 {
            return "Songs like \(artists[(variant - 1) % artists.count]) for a playlist called \(playlist.name)"
        }
        var parts = ["Songs like \(artists.isEmpty ? playlist.name : artists.joined(separator: ", "))"]
        if !description.isEmpty {
            parts.append("for a playlist about \(description)")
        }
        return parts.joined(separator: " ")
    }
}
