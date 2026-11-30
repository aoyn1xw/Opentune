import Foundation
import OpenTuneCore

/**
 * The "Add to {playlist}" suggestions, generated ahead of time and kept on disk.
 *
 * Generating them means a catalogue search (and, where available, an on-device
 * model pass), which used to start only when a playlist was opened and scrolled
 * to the bottom — the listener watched a spinner every time. Now:
 *
 * - the last results for every playlist are loaded from the cache file when the
 *   app starts, so a playlist shows its suggestions on the first frame;
 * - `prewarm()` runs once per launch, in the background, and (re)generates the
 *   playlists whose results are missing, older than a day, or used up;
 * - results are real catalogue tracks from Library Intelligence, exactly as
 *   before — nothing here invents content, it only remembers it.
 */
@MainActor
final class PlaylistSuggestionStore: ObservableObject {
    /** One playlist's remembered suggestions. Additive-only, like the library's models. */
    struct Entry: Codable, Equatable {
        var pool: [Song]
        var generatedAt: Date
        /** Which prompt variant produced the newest part of the pool; Refresh rotates it. */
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

    /** How a fresh result is combined with what is already remembered. */
    enum Merge {
        /** Start over with the new result (background prewarm: nobody is looking). */
        case replace
        /** Keep the current order and add new songs after it (the section is on screen). */
        case append
    }

    @Published private(set) var entries: [String: Entry] = [:]
    /** Playlists whose suggestions are being generated right now. */
    @Published private(set) var loading: Set<String> = []

    /** Suggestions older than this are regenerated at the next launch. */
    static let maxAge: TimeInterval = 24 * 3600
    /** A used-up pool is topped up at launch at most this often, so a playlist the catalogue has nothing more for isn't re-queried every launch. */
    private static let retryInterval: TimeInterval = 3600
    /** How many suggestions a playlist section shows at once. */
    static let pageSize = 5
    /** The most playlists prewarmed per launch, newest first. */
    private static let prewarmLimit = 40
    /** The most songs remembered per playlist. */
    private static let poolLimit = 60

    private let library: Library
    private let fileURL: URL
    private var inFlight: [String: Task<Void, Never>] = [:]
    private var didPrewarm = false
    private var saveTask: Task<Void, Never>?

    init(library: Library) {
        self.library = library
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune", isDirectory: true)
        try? FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        fileURL = caches.appendingPathComponent("playlist-suggestions.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        }
    }

    // MARK: - Reading

    /**
     * The remembered suggestions for [playlist] that it doesn't already hold,
     * in order. Alternate versions of a song in the playlist (same title and
     * artist under another id) are never suggested. Songs in [keeping] stay
     * even though they are in the playlist now — the section shows them as
     * "Added" for the rest of the visit.
     */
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

    // MARK: - Generating

    /**
     * Once per launch: generates suggestions for every playlist that has none,
     * whose results are older than `maxAge`, or that has fewer than a page left.
     * Sequential and low priority, so it never competes with launch or playback.
     */
    func prewarm() async {
        guard !didPrewarm else { return }
        didPrewarm = true
        // Let launch, the first screen and session restore settle first.
        try? await Task.sleep(for: .seconds(2))
        guard await NetworkMonitor.shared.isOnline else {
            // Offline at launch: try again the next time something asks.
            didPrewarm = false
            return
        }
        pruneDeletedPlaylists()
        for playlist in library.playlists.prefix(Self.prewarmLimit) where !playlist.songs.isEmpty {
            if Task.isCancelled { return }
            guard let entry = entries[playlist.id] else {
                await generate(for: playlist.id, merge: .replace)
                continue
            }
            let age = Date().timeIntervalSince(entry.generatedAt)
            if age > Self.maxAge {
                await generate(for: playlist.id, merge: .replace)
            } else if candidates(for: playlist).count < Self.pageSize, age > Self.retryInterval {
                // Used up rather than old: the same prompt would return the
                // same songs, so move to the next variant and add to the pool.
                await generate(for: playlist.id, merge: .append, rotate: true)
            }
        }
    }

    /**
     * Generates suggestions for one playlist and remembers them. Calls for a
     * playlist that is already generating join the request in flight.
     * [rotate] moves to the next prompt variant, so Refresh finds different songs.
     */
    func generate(for playlistId: String, merge: Merge, rotate: Bool = false) async {
        if let running = inFlight[playlistId] {
            await running.value
            return
        }
        guard let playlist = library.playlist(playlistId), !playlist.songs.isEmpty else { return }
        let variant = (entries[playlistId]?.variant ?? -1) + (rotate || entries[playlistId] == nil ? 1 : 0)
        let prompt = Self.prompt(for: playlist, variant: max(variant, 0))
        let store = library.intelligenceStore

        loading.insert(playlistId)
        let task = Task { [weak self] in
            // The search itself is nonisolated: network and scoring run off the main actor.
            let result = await LibraryIntelligence.searchWithIntelligence(prompt, in: store)
            let fresh = result.recommendedSongs.isEmpty ? result.matchedSongs : result.recommendedSongs
            guard let self else { return }
            self.loading.remove(playlistId)
            self.inFlight[playlistId] = nil
            // An empty answer (offline, nothing found) never wipes results that are still good.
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

    /** Forgets suggestions for playlists that no longer exist. */
    private func pruneDeletedPlaylists() {
        let alive = Set(library.playlists.map(\.id))
        let stale = entries.keys.filter { !alive.contains($0) }
        guard !stale.isEmpty else { return }
        for id in stale { entries[id] = nil }
        scheduleSave()
    }

    /** Writes the cache file off the main actor, once per burst of changes. */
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

    /** A prompt Library Intelligence can answer from the catalogue. Variants rotate the seed artist so Refresh finds new songs. */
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
