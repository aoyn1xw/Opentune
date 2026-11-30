import AVFoundation
import Foundation
import OpenTuneCore
import os

/** Likes, playlists, saved albums, downloads, smart playlists, local imports, and analytics on top of `LibraryStore`. */
@MainActor
final class Library: ObservableObject {
    @Published private(set) var liked: [Song] = []
    @Published private(set) var recent: [Song] = []
    @Published private(set) var historyCount = 0
    @Published private(set) var playlists: [LocalPlaylist] = []
    @Published private(set) var saved: [SavedCollection] = []
    @Published private(set) var savedArtists: [SavedArtist] = []
    @Published private(set) var downloads: [DownloadedSong] = []
    @Published private(set) var searches: [String] = []
    @Published private(set) var smartPlaylists: [SmartPlaylist] = []
    @Published private(set) var folders: [PlaylistFolder] = []
    @Published private(set) var equalizerPresets: [EqualizerPreset] = []
    @Published private(set) var importedTracks: [Song] = []
    @Published private(set) var allLibrarySongs: [Song] = []
    @Published private(set) var automaticCollections: [AutomaticCollection] = []
    @Published private(set) var intelligentMixes: [IntelligentMix] = []
    @Published private(set) var recommendedSongs: [Song] = []
    @Published private(set) var loadingRecommendations = false
    @Published private(set) var listeningStats: ListeningStats

    /** Songs being saved now, with how far along each is, 0 to 1. */
    @Published private(set) var downloading: [String: Double] = [:]

    /**
     * Coalescing state for download progress (D-07): `downloading` is
     * @Published, and a progress event arrives per 2 MiB piece, so
     * publishing every event re-evaluates every view observing `Library`
     * for the whole download. These remember the last published value per
     * videoId so the events loop can publish at most every 250 ms, or when
     * the fraction moved by ≥ 0.02; terminal states always publish.
     */
    private var lastPublishedDownloadProgress: [String: Double] = [:]
    private var lastDownloadProgressEmit: [String: Date] = [:]

    /**
     * Lookup tables rebuilt once per `refresh()`, so rows and sort
     * comparators answer "is this liked / downloaded / how often played" in
     * O(1) instead of scanning the library (or asking the store) per row.
     * Not @Published: they change only together with the published arrays
     * above, which already invalidate the views that read them.
     */
    private(set) var likedIds: Set<String> = []
    private(set) var downloadedIds: Set<String> = []
    private(set) var playCounts: [String: Int] = [:]
    private(set) var lastPlayedDates: [String: Date] = [:]
    private(set) var addedDates: [String: Date] = [:]
    private var playlistsById: [String: LocalPlaylist] = [:]
    /** Counts library refreshes. Views key memoized lists on it, so a sorted list is rebuilt when the library changes and not on every body evaluation. */
    private(set) var revision = 0
    /** The coalesced background pass that rebuilds mixes, collections and statistics. */
    private var derivedRefreshTask: Task<Void, Never>?

    private let store: LibraryStore
    private let importedDirectory: URL
    private let importedArtworkDirectory: URL
    private let playlistArtworkDirectory: URL
    /** The persistent download queue; `downloading` mirrors its live progress. */
    private let downloadManager: DownloadManager
    private var cachedFreshCandidates: [Song] = []
    private var cachedPersonalizedMixes: [IntelligentMix] = []
    private var lastPersonalizedRefresh: Date?

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune", isDirectory: true)
        store = LibraryStore(directory: dir)
        importedDirectory = dir.appendingPathComponent("Imported", isDirectory: true)
        importedArtworkDirectory = importedDirectory.appendingPathComponent("Artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: importedDirectory, withIntermediateDirectories: true)
        playlistArtworkDirectory = dir.appendingPathComponent("PlaylistArtwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: importedArtworkDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: playlistArtworkDirectory, withIntermediateDirectories: true)

        listeningStats = AnalyticsEngine.computeStats(from: store)
        downloadManager = DownloadManager.instance(for: store)
        refresh(derivedDelay: .zero)
        // The manager owns the queue; this keeps the published download
        // state in step with it. Failures surface through the job list
        // (DownloadJob.lastError), not a single overwritten string.
        Task {
            for await job in await downloadManager.events {
                switch job.state {
                case .downloading, .resolving, .verifying:
                    // Coalesce (D-07): publish at most every 250 ms, or when
                    // the fraction moved by ≥ 0.02. The first event for a
                    // job always publishes (no last value yet).
                    let now = Date()
                    let lastFraction = lastPublishedDownloadProgress[job.videoId]
                    let lastEmit = lastDownloadProgressEmit[job.videoId]
                    let movedEnough = lastFraction.map { abs(job.progress - $0) >= 0.02 } ?? true
                    let staleEnough = lastEmit.map { now.timeIntervalSince($0) >= 0.25 } ?? true
                    if movedEnough || staleEnough {
                        downloading[job.videoId] = job.progress
                        lastPublishedDownloadProgress[job.videoId] = job.progress
                        lastDownloadProgressEmit[job.videoId] = now
                    }
                default:
                    // Terminal and resting states always publish: the row
                    // must disappear (or show its final state) immediately,
                    // never up to 250 ms late.
                    downloading[job.videoId] = nil
                    lastPublishedDownloadProgress[job.videoId] = nil
                    lastDownloadProgressEmit[job.videoId] = nil
                    if job.state == .completed || job.state == .failed {
                        refresh()
                    }
                }
            }
        }
        // Reconcile the persisted queue: jobs interrupted by termination resume.
        Task {
            await downloadManager.start()
        }

        Task {
            await NetworkMonitor.shared.start()
        }
    }

    // MARK: - Likes & History

    func isLiked(_ song: Song) -> Bool { likedIds.contains(song.videoId) }

    func toggleLike(_ song: Song) {
        store.toggleLike(song)
        refresh()
    }

    /** Settings › Privacy › Record listening history; when off, plays and skips aren't kept. */
    static let recordHistoryKey = "privacy.recordHistory"
    var isRecordingHistory: Bool {
        UserDefaults.standard.object(forKey: Self.recordHistoryKey) as? Bool ?? true
    }

    func recordPlay(_ song: Song, durationListenedMs: Int64? = nil, completed: Bool? = nil) {
        guard isRecordingHistory else { return }
        store.recordPlay(song, durationListenedMs: durationListenedMs, completed: completed)
        refresh()
    }

    func recordSkip(_ song: Song, at positionMs: Int64) {
        guard isRecordingHistory else { return }
        store.recordSkip(song, at: positionMs)
        refresh()
    }

    func playCount(for videoId: String) -> Int {
        playCounts[videoId] ?? 0
    }

    func dateAdded(for videoId: String) -> Date? {
        addedDates[videoId]
    }

    /**
     * The library's own store, for Library Intelligence and the
     * recommendation engine. It serializes its own access, so it is safe to
     * read off the main actor — and unlike a second `LibraryStore` on the
     * same file it is never stale and costs no JSON decode.
     */
    var intelligenceStore: LibraryStore { store }

    func clearHistory() {
        store.clearHistory()
        refresh()
    }

    var history: [PlayRecord] { store.history }

    // MARK: - Playlists & Folders

    @discardableResult
    func createPlaylist(_ name: String, with song: Song? = nil) -> String {
        let id = store.createPlaylist(name)
        if let song { store.addToPlaylist(id, song) }
        refresh()
        return id
    }

    func renamePlaylist(_ id: String, to name: String) {
        store.renamePlaylist(id, to: name)
        refresh()
    }

    func deletePlaylist(_ id: String) {
        let artwork = playlist(id)?.customArtworkPath
        store.deletePlaylist(id)
        removePlaylistArtworkIfUnused(artwork)
        refresh()
    }

    @discardableResult
    func duplicatePlaylist(_ id: String, newName: String? = nil) -> String? {
        let copyId = store.duplicatePlaylist(id, newName: newName)
        refresh()
        return copyId
    }

    func setPlaylistDescription(_ id: String, description: String?) {
        store.setPlaylistDescription(id, description: description)
        refresh()
    }

    func duplicateTracks(in playlistId: String) -> [Song] {
        store.duplicateTracks(in: playlistId)
    }

    /** Drops repeated entries of the same song from a playlist, keeping each first occurrence. */
    func removeDuplicateTracks(in playlistId: String) {
        guard let p = playlist(playlistId) else { return }
        var seen = Set<String>()
        let unique = p.songs.filter { seen.insert($0.videoId).inserted }
        guard unique.count != p.songs.count else { return }
        store.reorderPlaylist(playlistId, unique)
        refresh()
    }

    /** Sets a playlist's custom cover from image data, or clears it with nil. */
    func setPlaylistArtwork(_ id: String, imageData: Data?) throws {
        let previous = playlist(id)?.customArtworkPath
        var newPath: String?
        if let imageData, !imageData.isEmpty {
            let url = playlistArtworkDirectory.appendingPathComponent("\(id)-\(Int(Date().timeIntervalSince1970)).jpg")
            try imageData.write(to: url, options: .atomic)
            newPath = url.lastPathComponent
        }
        store.setPlaylistArtwork(id, path: newPath)
        if previous != newPath { removePlaylistArtworkIfUnused(previous) }
        refresh()
    }

    /** Deletes a cover file once no playlist (duplicates share covers) points at it. */
    private func removePlaylistArtworkIfUnused(_ name: String?) {
        guard let name, !name.isEmpty, !store.playlists.contains(where: { $0.customArtworkPath == name }) else { return }
        try? FileManager.default.removeItem(at: playlistArtworkDirectory.appendingPathComponent((name as NSString).lastPathComponent))
    }

    /** The file URL of a playlist's custom cover, when one is set and on disk. */
    nonisolated static func customArtworkURL(for playlist: LocalPlaylist) -> URL? {
        guard let name = playlist.customArtworkPath, !name.isEmpty else { return nil }
        // Stored as a file name inside the app's own folder, so it survives container moves.
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune/PlaylistArtwork", isDirectory: true)
            .appendingPathComponent((name as NSString).lastPathComponent)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /** Groups of different songs in the library that look like the same recording. */
    var duplicateSongGroups: [[Song]] { store.duplicateSongGroups() }

    /** When a song was last played, from the listening history. */
    func lastPlayed(for videoId: String) -> Date? {
        lastPlayedDates[videoId]
    }

    @discardableResult
    func add(_ song: Song, to playlist: String) -> Bool {
        let added = store.addToPlaylist(playlist, song)
        refresh()
        return added
    }

    func remove(_ videoId: String, from playlist: String) {
        store.removeFromPlaylist(playlist, videoId: videoId)
        refresh()
    }

    func reorder(_ playlist: String, _ songs: [Song]) {
        store.reorderPlaylist(playlist, songs)
        refresh()
    }

    func playlist(_ id: String) -> LocalPlaylist? { playlistsById[id] }

    /** Adds every song in [songs] to a playlist with one refresh, instead of one per song. */
    @discardableResult
    func add(_ songs: [Song], to playlist: String) -> Int {
        let added = store.addToPlaylist(playlist, songs: songs)
        refresh()
        return added
    }

    /** Removes every id in [videoIds] from a playlist with one refresh. */
    func remove(_ videoIds: some Sequence<String>, from playlist: String) {
        store.removeFromPlaylist(playlist, videoIds: Set(videoIds))
        refresh()
    }

    /** Creates a playlist holding [songs] with a single store write and a single refresh. */
    @discardableResult
    func createPlaylist(_ name: String, description: String? = nil, songs: [Song]) -> String {
        // Same rule as adding one by one: a song appears once.
        var seen = Set<String>()
        let unique = songs.filter { seen.insert($0.videoId).inserted }
        let id = store.createPlaylist(name, description: description, songs: unique, folderId: nil, transferID: nil)
        refresh()
        return id
    }

    /** Unlikes every song in [songs] that is liked, with one refresh. */
    func unlike(_ songs: [Song]) {
        for song in songs where likedIds.contains(song.videoId) { store.toggleLike(song) }
        refresh()
    }

    /** Removes every download in [videoIds] with one refresh. */
    func removeDownloads(_ videoIds: [String]) {
        for videoId in videoIds {
            store.removeDownload(videoId)
            Task { await downloadManager.removeJobRecord(videoId) }
        }
        refresh()
    }

    @discardableResult
    func createFolder(_ name: String) -> String {
        let id = store.createFolder(name)
        refresh()
        return id
    }

    func renameFolder(_ id: String, to name: String) {
        store.renameFolder(id, to: name)
        refresh()
    }

    func deleteFolder(_ id: String) {
        store.deleteFolder(id)
        refresh()
    }

    func movePlaylist(_ playlistId: String, toFolder folderId: String?) {
        store.movePlaylist(playlistId, toFolder: folderId)
        refresh()
    }

    // MARK: - Smart Playlists

    @discardableResult
    func createSmartPlaylist(name: String, rules: [SmartPlaylistRule], matchAll: Bool = true) -> String {
        let id = store.createSmartPlaylist(name, rules: rules, matchAll: matchAll)
        refresh()
        return id
    }

    func updateSmartPlaylist(_ playlist: SmartPlaylist) {
        store.updateSmartPlaylist(playlist.id, name: playlist.name, rules: playlist.rules, matchAll: playlist.matchAll)
        refresh()
    }

    func deleteSmartPlaylist(_ id: String) {
        store.deleteSmartPlaylist(id)
        refresh()
    }

    func evaluateSmartPlaylist(_ playlist: SmartPlaylist) -> [Song] {
        store.evaluate(playlist)
    }

    // MARK: - Saved Albums & Playlists

    func isSaved(_ browseId: String) -> Bool { saved.contains { $0.browseId == browseId } }

    func toggleSaved(_ item: SavedCollection) {
        store.toggleSaved(item)
        refresh()
    }

    /** Whether the artist page [browseId] is followed. */
    func isSavedArtist(_ browseId: String) -> Bool { savedArtists.contains { $0.browseId == browseId } }

    /** Follows or unfollows [artist]; the published list refreshes. */
    func toggleSavedArtist(_ artist: SavedArtist) {
        store.toggleSavedArtist(artist)
        refresh()
    }

    // MARK: - Downloads & Offline

    func isDownloaded(_ song: Song) -> Bool { downloadedIds.contains(song.videoId) }

    /** The saved file (or local imported file) and its loudness, for playing without the network. */
    func offline(_ videoId: String) -> (url: URL, loudnessDb: Double?)? {
        if let url = store.downloadedFile(videoId) {
            return (url, store.download(videoId)?.loudnessDb)
        }
        if let imported = importedTracks.first(where: { $0.videoId == videoId }),
           let fileName = imported.localFileName {
            let url = importedDirectory.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: url.path) {
                return (url, nil)
            }
        }
        return nil
    }

    /** Queues [song] to be saved; two download at a time, the rest wait their turn. */
    func download(_ song: Song) {
        guard !song.isLocalTrack, !isDownloaded(song), downloading[song.videoId] == nil else { return }
        downloading[song.videoId] = 0
        Task { [weak self] in
            let job = await self?.downloadManager.enqueue(song)
            if job == nil { self?.downloading[song.videoId] = nil }
        }
    }

    func cancelDownload(_ videoId: String) {
        downloading[videoId] = nil
        lastPublishedDownloadProgress[videoId] = nil
        lastDownloadProgressEmit[videoId] = nil
        Task { await downloadManager.cancel(videoId) }
    }

    func removeDownload(_ videoId: String) {
        store.removeDownload(videoId)
        Task { await downloadManager.removeJobRecord(videoId) }
        refresh()
    }

    /** Every song in [songs] not saved yet, one after another. */
    func downloadAll(_ songs: [Song]) {
        Task { await downloadManager.enqueueAll(songs) }
    }

    /** Every download job, oldest first, for the downloads UI. */
    func downloadJobs() async -> [DownloadJob] { await downloadManager.jobs() }

    /** Queue totals: queued, active, completed, failed, cancelled, paused. */
    func downloadCounts() async -> DownloadManager.Counts { await downloadManager.counts() }

    /** Retries every failed download. */
    func retryFailedDownloads() {
        Task { await downloadManager.retryFailed() }
    }

    /** Cancels every queued, paused and running download. */
    func cancelAllDownloads() {
        downloading.removeAll()
        lastPublishedDownloadProgress.removeAll()
        lastDownloadProgressEmit.removeAll()
        Task { await downloadManager.cancelAll() }
    }

    /** Forgets completed and cancelled download records. */
    func clearFinishedDownloads() {
        Task { await downloadManager.clearFinished() }
    }

    var downloadedBytes: Int64 { downloads.reduce(0) { $0 + $1.bytes } }

    // MARK: - Local Audio Import

    @discardableResult
    func importLocalAudio(from url: URL) async throws -> Song {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }

        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
        let fileId = UUID().uuidString.prefix(8).lowercased()
        let fileName = "local-\(fileId).\(ext)"
        let destURL = importedDirectory.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.copyItem(at: url, to: destURL)

        let asset = AVURLAsset(url: destURL)
        let metadata = (try? await asset.load(.commonMetadata)) ?? []
        let duration = try? await asset.load(.duration)
        let seconds = duration.map { CMTimeGetSeconds($0) } ?? 0
        let durationText: String? = (seconds.isFinite && seconds > 0) ? Self.formatDuration(seconds) : nil

        var title = url.deletingPathExtension().lastPathComponent
        var artist = "Unknown Artist"
        var albumName: String?
        var thumbnailUrl: String?

        for item in metadata {
            guard let key = item.commonKey else { continue }
            switch key {
            case .commonKeyTitle:
                if let value = try? await item.load(.stringValue) {
                    let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { title = clean }
                }
            case .commonKeyArtist:
                if let value = try? await item.load(.stringValue) {
                    let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { artist = clean }
                }
            case .commonKeyAlbumName:
                if let value = try? await item.load(.stringValue) {
                    let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { albumName = clean }
                }
            case .commonKeyArtwork:
                if let data = try? await item.load(.dataValue), !data.isEmpty {
                    let artURL = importedArtworkDirectory.appendingPathComponent("local-\(fileId).jpg")
                    if (try? data.write(to: artURL)) != nil {
                        thumbnailUrl = artURL.absoluteString
                    }
                }
            default:
                break
            }
        }

        let song = Song(
            videoId: "local-\(fileId)",
            title: title,
            artist: artist,
            thumbnailUrl: thumbnailUrl,
            durationText: durationText,
            albumName: albumName,
            localFileName: fileName
        )
        store.addImportedTrack(song)
        refresh()
        return song
    }

    /**
     * Edits a user-imported track's tags. [artworkData] replaces the cover (stored as a new
     * file so cached images of the old cover aren't reused); [removeArtwork] clears it.
     * The change is written to every copy of the song in the library and published.
     */
    func updateImportedTrack(
        _ videoId: String,
        title: String,
        artist: String,
        album: String?,
        genre: String? = nil,
        releaseYear: Int? = nil,
        artworkData: Data? = nil,
        removeArtwork: Bool = false
    ) throws {
        guard var song = importedTracks.first(where: { $0.videoId == videoId }) else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = album?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanGenre = genre?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty { song.title = cleanTitle }
        song.artist = cleanArtist.isEmpty ? String(localized: "Unknown Artist") : cleanArtist
        song.albumName = (cleanAlbum?.isEmpty == false) ? cleanAlbum : nil
        song.genre = (cleanGenre?.isEmpty == false) ? cleanGenre : nil
        song.releaseYear = releaseYear

        if let artworkData, !artworkData.isEmpty {
            let previous = song.thumbnailUrl.flatMap(URL.init(string:))
            let artURL = importedArtworkDirectory.appendingPathComponent("\(videoId)-\(Int(Date().timeIntervalSince1970)).jpg")
            try artworkData.write(to: artURL, options: .atomic)
            song.thumbnailUrl = artURL.absoluteString
            if let previous, previous.isFileURL, previous != artURL { try? FileManager.default.removeItem(at: previous) }
        } else if removeArtwork {
            if let previous = song.thumbnailUrl.flatMap(URL.init(string:)), previous.isFileURL {
                try? FileManager.default.removeItem(at: previous)
            }
            song.thumbnailUrl = nil
        }

        store.updateImportedTrack(song)
        refresh()
    }

    func removeImportedTrack(_ videoId: String) {
        if let track = importedTracks.first(where: { $0.videoId == videoId }),
           let fileName = track.localFileName {
            try? FileManager.default.removeItem(at: importedDirectory.appendingPathComponent(fileName))
        }
        let artURL = importedArtworkDirectory.appendingPathComponent("\(videoId).jpg")
        try? FileManager.default.removeItem(at: artURL)
        if let edited = importedTracks.first(where: { $0.videoId == videoId })?.thumbnailUrl.flatMap(URL.init(string:)),
           edited.isFileURL {
            try? FileManager.default.removeItem(at: edited)
        }
        store.removeImportedTrack(videoId)
        refresh()
    }

    // MARK: - Equalizer Presets

    func saveEqualizerPreset(_ preset: EqualizerPreset) {
        store.saveEqualizerPreset(preset)
        refresh()
    }

    func deleteEqualizerPreset(_ id: String) {
        store.deleteEqualizerPreset(id)
        refresh()
    }

    func exportEqualizerPreset(_ preset: EqualizerPreset) -> Data? {
        try? store.exportEqualizerPreset(preset)
    }

    func importEqualizerPreset(_ data: Data) throws -> EqualizerPreset {
        let preset = try store.importEqualizerPreset(data)
        refresh()
        return preset
    }

    // MARK: - Lyric Offsets & Session State

    func lyricOffset(for videoId: String) -> Int64 {
        store.lyricOffset(for: videoId)
    }

    func setLyricOffset(_ offsetMs: Int64, for videoId: String) {
        store.setLyricOffset(offsetMs, for: videoId)
    }

    func saveSession(_ state: PlaybackSessionState) {
        store.saveSession(state)
    }

    func loadSession() -> PlaybackSessionState? {
        store.loadSession()
    }

    // MARK: - Backup & Storage Management

    func exportBackup() -> Data {
        store.exportBackup()
    }

    func importBackup(_ data: Data) throws {
        try store.importBackup(data)
        refresh()
    }

    var storageUsageBytes: Int64 {
        store.storageUsageBytes() + directoryBytes(at: importedDirectory) + directoryBytes(at: playlistArtworkDirectory)
    }

    /** Space used by imported audio files and their covers. */
    var importedBytes: Int64 { directoryBytes(at: importedDirectory) }

    /** Space used by custom playlist covers. */
    var playlistArtworkBytes: Int64 { directoryBytes(at: playlistArtworkDirectory) }

    func cleanupStorage() {
        store.cleanupOrphanedDownloads()
        refresh()
    }

    // MARK: - Recent Searches

    func recordSearch(_ query: String) {
        store.recordSearch(query)
        refresh()
    }

    func removeSearch(_ query: String) {
        store.removeSearch(query)
        refresh()
    }

    func clearSearches() {
        store.clearSearches()
        refresh()
    }

    // MARK: - Helpers

    /** Debug timing for personalized discovery generation (D-08). Read it in
     * Console on a large library to see the real cost; no cost is claimed
     * here — the numbers below are whatever the device actually took. */
    nonisolated private static let discoveryLogger = Logger(subsystem: "OpenTune", category: "recommendations")

    func refreshPersonalizedDiscovery(force: Bool = false) async {
        let enabled = UserDefaults.standard.object(forKey: "discovery.personalizationEnabled") as? Bool ?? true
        guard enabled else {
            cachedFreshCandidates = []
            cachedPersonalizedMixes = []
            recommendedSongs = []
            // Standard mixes are the same CPU work as the personalized path,
            // so they get the same detached treatment (D-08).
            intelligentMixes = await Task.detached(priority: .userInitiated) { [store] in
                RecommendationEngine.generateMixes(from: store)
            }.value
            return
        }
        guard await NetworkMonitor.shared.isOnline else { return }
        if !force, let last = lastPersonalizedRefresh, Date().timeIntervalSince(last) < 600, !recommendedSongs.isEmpty {
            return
        }
        guard !loadingRecommendations else { return }
        loadingRecommendations = true
        defer { loadingRecommendations = false }

        // Mix/recommendation generation iterates the whole history, builds
        // taste profiles, and fuzzy-filters candidates — CPU work that used
        // to run synchronously on the main actor on every tab appear
        // (D-08). It now runs in a detached task and the results are
        // published back to the main actor in one step. `LibraryStore`
        // serializes all access through its own queue, so reading it from
        // a detached task is safe.
        let store = self.store
        let historyRecords = store.history.count
        let startedAt = Date()
        let computed = await Task.detached(priority: .userInitiated) { [store] in
            let result = await RecommendationEngine.generatePersonalizedMixes(from: store)
            let recommended = RecommendationEngine.filterNewRecommendations(result.freshRecommendations, excluding: store)
            let merged = Self.mergeMixes(personalized: result.mixes, freshCandidates: result.freshRecommendations, store: store)
            return (mixes: result.mixes, fresh: result.freshRecommendations, recommended: recommended, merged: merged)
        }.value
        let elapsed = Date().timeIntervalSince(startedAt)
        Self.discoveryLogger.debug("Personalized discovery generated in \(elapsed, format: .fixed(precision: 3), privacy: .public)s — \(computed.mixes.count, privacy: .public) mixes, \(computed.fresh.count, privacy: .public) fresh recommendations, \(historyRecords, privacy: .public) history records")
        cachedPersonalizedMixes = computed.mixes
        cachedFreshCandidates = computed.fresh
        recommendedSongs = computed.recommended
        intelligentMixes = computed.merged
        lastPersonalizedRefresh = Date()
        // A derived pass that started before these results landed would
        // publish mixes built from the old candidates: restart it.
        if derivedRefreshTask != nil { scheduleDerivedRefresh(after: .zero) }
        AppPlaybackBridge.shared.syncWidgetSnapshot()
    }

    /**
     * Merges freshly generated personalized mixes with the standard mixes.
     * Static and nonisolated so mix generation can run in a detached task
     * (D-08); `LibraryStore` serializes its own access, so reading it off
     * the main actor is safe. `refresh()` reaches it through the
     * coalesced background pass (`scheduleDerivedRefresh`), never on the
     * main actor.
     */
    private nonisolated static func mergeMixes(personalized: [IntelligentMix], freshCandidates: [Song], store: LibraryStore) -> [IntelligentMix] {
        let standard = RecommendationEngine.generateMixes(from: store, candidateTracks: freshCandidates)
        guard !personalized.isEmpty else { return standard }
        let unownedOnlyTypes: Set<IntelligentMixType> = [
            .recommendedForYou, .discoveryMix, .activityMix, .artistRadioMix, .genreExplorerMix
        ]
        var merged: [IntelligentMix] = []
        for var mix in personalized {
            if unownedOnlyTypes.contains(mix.type) {
                mix.songs = RecommendationEngine.filterNewRecommendations(mix.songs, excluding: store)
            }
            if !mix.songs.isEmpty {
                merged.append(mix)
            }
        }
        for mix in standard where !merged.contains(where: { $0.id == mix.id }) {
            merged.append(mix)
        }
        return merged
    }

    /**
     * Mirrors the store into the published state. Only the cheap part runs
     * here: array copies and the O(1) lookup tables. Everything derived —
     * collections, mixes, statistics — is CPU work over the whole history,
     * so it runs once per burst of changes in a detached task
     * (`scheduleDerivedRefresh`) instead of on the main actor per mutation.
     */
    private func refresh(derivedDelay: Duration = .milliseconds(120)) {
        let history = store.history
        let playlists = store.playlists
        let liked = store.liked
        let downloads = store.downloads

        likedIds = Set(liked.map(\.videoId))
        downloadedIds = Set(downloads.map(\.song.videoId))
        playlistsById = Dictionary(playlists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        addedDates = store.songAddedDates
        var counts: [String: Int] = [:]
        var lastPlayed: [String: Date] = [:]
        counts.reserveCapacity(history.count)
        // History is newest first, so the first record seen for a song is its latest play.
        for record in history {
            counts[record.song.videoId, default: 0] += 1
            if lastPlayed[record.song.videoId] == nil { lastPlayed[record.song.videoId] = record.playedAt }
        }
        playCounts = counts
        lastPlayedDates = lastPlayed
        revision &+= 1

        self.liked = liked
        recent = store.recentSongs(limit: 20)
        historyCount = history.count
        self.playlists = playlists
        saved = store.saved
        savedArtists = store.savedArtists
        self.downloads = downloads
        searches = store.searches
        smartPlaylists = store.smartPlaylists
        folders = store.folders
        equalizerPresets = store.equalizerPresets
        importedTracks = store.importedTracks
        allLibrarySongs = store.allLibrarySongs()
        scheduleDerivedRefresh(after: derivedDelay)
        AppPlaybackBridge.shared.syncWidgetSnapshot()
        SpotlightIndexer.shared.indexLibrary(self)
    }

    /**
     * Rebuilds collections, mixes, recommendation filters and statistics off
     * the main actor and publishes them in one step. Restarting cancels the
     * pass in flight, so a burst of mutations (a bulk add, an import) costs
     * one rebuild; a cancelled pass never publishes.
     */
    private func scheduleDerivedRefresh(after delay: Duration) {
        derivedRefreshTask?.cancel()
        derivedRefreshTask = Task { [weak self, store] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            let fresh = self.cachedFreshCandidates
            let recommended = self.recommendedSongs
            let personalized = self.cachedPersonalizedMixes
            let derived = await Task.detached(priority: .userInitiated) {
                let filteredFresh = RecommendationEngine.filterNewRecommendations(fresh, excluding: store)
                return (
                    collections: RecommendationEngine.generateCollections(from: store),
                    fresh: filteredFresh,
                    recommended: RecommendationEngine.filterNewRecommendations(recommended, excluding: store),
                    mixes: Self.mergeMixes(personalized: personalized, freshCandidates: filteredFresh, store: store),
                    stats: AnalyticsEngine.computeStats(from: store)
                )
            }.value
            guard !Task.isCancelled else { return }
            self.cachedFreshCandidates = derived.fresh
            if self.automaticCollections != derived.collections { self.automaticCollections = derived.collections }
            if self.recommendedSongs != derived.recommended { self.recommendedSongs = derived.recommended }
            if self.intelligentMixes != derived.mixes { self.intelligentMixes = derived.mixes }
            if self.listeningStats != derived.stats { self.listeningStats = derived.stats }
            self.derivedRefreshTask = nil
            AppPlaybackBridge.shared.syncWidgetSnapshot()
        }
    }

    private func directoryBytes(at url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

// MARK: - OpenShare destination writes

/**
 * The playlist writes OpenShare's destination adapter makes. Each one is a
 * single store write and a single refresh, so a large import doesn't
 * recompute the library per song.
 */
extension Library {
    func createImportedPlaylist(name: String, description: String?, songs: [Song], folderName: String?, transferID: String? = nil) -> String {
        var folderId: String?
        if let folderName {
            let clean = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                if let existing = store.folders.first(where: { $0.name.compare(clean, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
                    folderId = existing.id
                } else {
                    folderId = store.createFolder(clean)
                }
            }
        }
        let id = store.createPlaylist(name, description: description, songs: songs, folderId: folderId, transferID: transferID)
        refresh()
        return id
    }

    func setSongs(_ songs: [Song], forPlaylist id: String) {
        store.setPlaylistSongs(id, songs)
        refresh()
    }
}
