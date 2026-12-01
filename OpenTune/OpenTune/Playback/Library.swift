import AVFoundation
import Foundation
import OpenTuneCore
import os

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
    @Published private(set) var folders: [PlaylistFolder] = []
    @Published private(set) var equalizerPresets: [EqualizerPreset] = []
    @Published private(set) var importedTracks: [Song] = []
    @Published private(set) var allLibrarySongs: [Song] = []
    @Published private(set) var automaticCollections: [AutomaticCollection] = []
    @Published private(set) var intelligentMixes: [IntelligentMix] = []
    @Published private(set) var recommendedSongs: [Song] = []
    @Published private(set) var loadingRecommendations = false
    @Published private(set) var listeningStats: ListeningStats = .empty

    @Published private(set) var downloading: [String: Double] = [:]

    private(set) var likedIds: Set<String> = []
    private(set) var downloadedIds: Set<String> = []
    private(set) var playCounts: [String: Int] = [:]
    private(set) var lastPlayedDates: [String: Date] = [:]
    private(set) var addedDates: [String: Date] = [:]
    private var playlistsById: [String: LocalPlaylist] = [:]
    private var offlineFilesById: [String: (url: URL, loudnessDb: Double?)] = [:]
    private(set) var revision = 0
    private(set) var offlineRevision = 0
    private var derivedRefreshTask: Task<Void, Never>?

    private let store: LibraryStore
    private let importedDirectory: URL
    private let importedArtworkDirectory: URL
    private let playlistArtworkDirectory: URL
    let downloadManager: DownloadManager
    private var cachedFreshCandidates: [Song] = []
    private var cachedPersonalizedMixes: [IntelligentMix] = []
    private var lastPersonalizedRefresh: Date?

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune", isDirectory: true)
        store = LibraryStore(directory: dir)
        DownloadManager.registerPrimaryStore(store)
        importedDirectory = dir.appendingPathComponent("Imported", isDirectory: true)
        importedArtworkDirectory = importedDirectory.appendingPathComponent("Artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: importedDirectory, withIntermediateDirectories: true)
        playlistArtworkDirectory = dir.appendingPathComponent("PlaylistArtwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: importedArtworkDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: playlistArtworkDirectory, withIntermediateDirectories: true)

        downloadManager = DownloadManager.instance(for: store)
        refresh(derivedDelay: .milliseconds(80), triggerSpotlight: false)
        DownloadProgressObserver.shared.attach(library: self, manager: downloadManager)

        Task(priority: .utility) { [weak self] in
            if let cached = await DiscoveryCache.shared.loadSnapshot(allowStale: true) {
                guard let self else { return }
                self.cachedPersonalizedMixes = cached.snapshot.mixes
                self.cachedFreshCandidates = cached.snapshot.freshCandidates
                if self.recommendedSongs.isEmpty {
                    self.recommendedSongs = cached.snapshot.recommendedSongs
                }
                if self.intelligentMixes.isEmpty {
                    self.intelligentMixes = cached.snapshot.mergedMixes
                }
                if cached.isFresh {
                    self.lastPersonalizedRefresh = Date()
                }
            }
        }

        Task(priority: .utility) { [downloadManager] in
            await downloadManager.setAutomaticGate(IntelligentDownloadCoordinator.automaticGate)
            await downloadManager.start()
        }

        Task {
            await NetworkMonitor.shared.start()
        }
    }

    func handleDownloadTerminalState(_ job: DownloadJob) {
        refresh()
        IntelligentDownloadCoordinator.shared.noteTerminal(job)
    }

    func flushPersistence() {
        store.flushSync()
    }

    func isLiked(_ song: Song) -> Bool { likedIds.contains(song.videoId) }

    func toggleLike(_ song: Song) {
        let liked = store.toggleLike(song)
        ListeningEventBus.shared.publish(.likeChanged(song: song, liked: liked, at: Date()))
        refresh()
    }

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

    var intelligenceStore: LibraryStore { store }

    func clearHistory() {
        store.clearHistory()
        ListeningEventBus.shared.publish(.historyCleared(at: Date()))
        refresh()
    }

    var history: [PlayRecord] { store.history }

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

    func removeDuplicateTracks(in playlistId: String) {
        guard let p = playlist(playlistId) else { return }
        var seen = Set<String>()
        let unique = p.songs.filter { seen.insert($0.videoId).inserted }
        guard unique.count != p.songs.count else { return }
        store.reorderPlaylist(playlistId, unique)
        refresh()
    }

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

    private func removePlaylistArtworkIfUnused(_ name: String?) {
        guard let name, !name.isEmpty, !store.playlists.contains(where: { $0.customArtworkPath == name }) else { return }
        try? FileManager.default.removeItem(at: playlistArtworkDirectory.appendingPathComponent((name as NSString).lastPathComponent))
    }

    nonisolated static func customArtworkURL(for playlist: LocalPlaylist) -> URL? {
        guard let name = playlist.customArtworkPath, !name.isEmpty else { return nil }
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune/PlaylistArtwork", isDirectory: true)
            .appendingPathComponent((name as NSString).lastPathComponent)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var duplicateSongGroups: [[Song]] { store.duplicateSongGroups() }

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

    @discardableResult
    func add(_ songs: [Song], to playlist: String) -> Int {
        let added = store.addToPlaylist(playlist, songs: songs)
        refresh()
        return added
    }

    func remove(_ videoIds: some Sequence<String>, from playlist: String) {
        store.removeFromPlaylist(playlist, videoIds: Set(videoIds))
        refresh()
    }

    @discardableResult
    func createPlaylist(_ name: String, description: String? = nil, songs: [Song]) -> String {
        var seen = Set<String>()
        let unique = songs.filter { seen.insert($0.videoId).inserted }
        let id = store.createPlaylist(name, description: description, songs: unique, folderId: nil, transferID: nil)
        refresh()
        return id
    }

    func unlike(_ songs: [Song]) {
        let ids = Set(songs.map(\.videoId)).intersection(likedIds)
        guard !ids.isEmpty else { return }
        store.unlike(videoIds: ids)
        refresh()
    }

    func removeAutomaticDownloads(_ ids: [String]) {
        store.removeDownloads(videoIds: Set(ids), automaticOnly: true)
        refresh()
    }

    func removeDownloads(_ videoIds: [String]) {
        guard !videoIds.isEmpty else { return }
        store.removeDownloads(videoIds: Set(videoIds))
        refresh()
        IntelligentDownloadCoordinator.shared.noteRemovedDownloads(videoIds)
        Task { await downloadManager.cancelAndRemove(videoIds) }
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

    func isSaved(_ browseId: String) -> Bool { saved.contains { $0.browseId == browseId } }

    func toggleSaved(_ item: SavedCollection) {
        store.toggleSaved(item)
        refresh()
    }

    func isSavedArtist(_ browseId: String) -> Bool { savedArtists.contains { $0.browseId == browseId } }

    func toggleSavedArtist(_ artist: SavedArtist) {
        store.toggleSavedArtist(artist)
        refresh()
    }

    func isDownloaded(_ song: Song) -> Bool { downloadedIds.contains(song.videoId) }

    func offline(_ videoId: String) -> (url: URL, loudnessDb: Double?)? {
        guard let candidate = offlineFilesById[videoId] else { return nil }
        guard FileManager.default.fileExists(atPath: candidate.url.path) else {
            return nil
        }
        return candidate
    }

    func download(_ song: Song) {
        guard !song.isLocalTrack, !isDownloaded(song) else { return }
        IntelligentDownloadCoordinator.shared.noteManualDownloads([song.videoId])
        Task { await downloadManager.enqueue(song) }
    }

    func pauseDownload(_ videoId: String) {
        Task { await downloadManager.pause(videoId) }
    }

    func resumeDownload(_ videoId: String) {
        Task { await downloadManager.resume(videoId) }
    }

    func retryDownload(_ videoId: String) {
        Task { await downloadManager.retry(videoId) }
    }

    func cancelDownload(_ videoId: String) {
        Task { await downloadManager.cancel(videoId) }
    }

    func removeDownload(_ videoId: String) {
        store.removeDownload(videoId)
        refresh()
        IntelligentDownloadCoordinator.shared.noteRemovedDownloads([videoId])
        Task { await downloadManager.cancelAndRemove([videoId]) }
    }

    func downloadAll(_ songs: [Song], batchTitle: String? = nil, origin: DownloadOrigin = .manual) {
        guard !songs.isEmpty else { return }
        if origin == .manual {
            IntelligentDownloadCoordinator.shared.noteManualDownloads(songs.map(\.videoId))
        }
        Task {
            await downloadManager.enqueueAll(songs, batchTitle: batchTitle, priority: origin == .automatic ? .low : .normal, origin: origin)
        }
    }

    struct OfflineSources: Sendable {
        var downloads: [DownloadedSong]
        var downloadsFolder: URL
        var imported: [Song]
        var importedFolder: URL
    }

    var offlineSources: OfflineSources {
        OfflineSources(downloads: downloads, downloadsFolder: store.downloadsFolder, imported: importedTracks, importedFolder: importedDirectory)
    }

    func downloadJobs() async -> [DownloadJob] { await downloadManager.jobs() }

    func downloadCounts() async -> DownloadManager.Counts { await downloadManager.counts() }

    func retryFailedDownloads() {
        Task { await downloadManager.retryFailed() }
    }

    func cancelAllDownloads() {
        Task { await downloadManager.cancelAll() }
    }

    func clearFinishedDownloads() {
        Task { await downloadManager.clearFinished() }
    }

    var downloadedBytes: Int64 { downloads.reduce(0) { $0 + $1.bytes } }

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

    func exportBackup() throws -> Data {
        try store.exportBackup()
    }

    func importBackup(_ data: Data) throws {
        try store.importBackup(data)
        refresh()
    }

    var storageUsageBytes: Int64 {
        store.storageUsageBytes() + directoryBytes(at: importedDirectory) + directoryBytes(at: playlistArtworkDirectory)
    }

    var importedBytes: Int64 { directoryBytes(at: importedDirectory) }

    var playlistArtworkBytes: Int64 { directoryBytes(at: playlistArtworkDirectory) }

    func cleanupStorage() {
        Task { await cleanupStorageAsync() }
    }

    func cleanupStorageAsync() async {
        let liveNames = await downloadManager.liveFileNames()
        await downloadManager.removeOrphanPartials()
        store.cleanupOrphanedDownloads(preservingFileNames: liveNames)
        refresh()
    }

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

    nonisolated private static let discoveryLogger = Logger(subsystem: "OpenTune", category: "recommendations")

    func refreshPersonalizedDiscovery(force: Bool = false) async {
        let enabled = UserDefaults.standard.object(forKey: "discovery.personalizationEnabled") as? Bool ?? true
        guard enabled else {
            cachedFreshCandidates = []
            cachedPersonalizedMixes = []
            recommendedSongs = []
            intelligentMixes = await Task.detached(priority: .userInitiated) { [store] in
                RecommendationEngine.generateMixes(from: store)
            }.value
            return
        }
        guard await NetworkMonitor.shared.isOnline else { return }
        if !force {
            if let last = lastPersonalizedRefresh, Date().timeIntervalSince(last) < 900, !recommendedSongs.isEmpty {
                return
            }
            if !(await BackgroundWorkCoordinator.shared.shouldAllowHeavyBackgroundAI()), !intelligentMixes.isEmpty {
                return
            }
        }
        guard !loadingRecommendations else { return }
        loadingRecommendations = true
        defer { loadingRecommendations = false }

        let store = self.store
        let currentRevision = self.revision
        let historyRecords = self.historyCount
        let priority: BackgroundWorkPriority = force ? .userRequested : .aiAndTranslation
        let startedAt = Date()
        let computed = await BackgroundWorkCoordinator.shared.run(lane: .intelligence, priority: priority) {
            await Task.detached(priority: force ? .userInitiated : .utility) { [store] in
                let result = await RecommendationEngine.generatePersonalizedMixes(from: store)
                let recommended = RecommendationEngine.filterNewRecommendations(result.freshRecommendations, excluding: store)
                let merged = Self.mergeMixes(personalized: result.mixes, freshCandidates: result.freshRecommendations, store: store)
                return (mixes: result.mixes, fresh: result.freshRecommendations, recommended: recommended, merged: merged)
            }.value
        }
        let elapsed = Date().timeIntervalSince(startedAt)
        Self.discoveryLogger.debug("Personalized discovery generated in \(elapsed, format: .fixed(precision: 3), privacy: .public)s — \(computed.mixes.count, privacy: .public) mixes, \(computed.fresh.count, privacy: .public) fresh recommendations, \(historyRecords, privacy: .public) history records")
        cachedPersonalizedMixes = computed.mixes
        cachedFreshCandidates = computed.fresh
        if recommendedSongs != computed.recommended { recommendedSongs = computed.recommended }
        if intelligentMixes != computed.merged { intelligentMixes = computed.merged }
        lastPersonalizedRefresh = Date()
        let snapshotPayload = DiscoverySnapshotPayload(
            mixes: computed.mixes,
            freshCandidates: computed.fresh,
            recommendedSongs: computed.recommended,
            mergedMixes: computed.merged,
            libraryRevision: currentRevision,
            historyCount: historyRecords
        )
        Task(priority: .utility) {
            await DiscoveryCache.shared.saveSnapshot(snapshotPayload)
        }
        if derivedRefreshTask != nil { scheduleDerivedRefresh(after: .zero) }
        AppPlaybackBridge.shared.syncWidgetSnapshot()
    }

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

    private func refresh(derivedDelay: Duration = .milliseconds(180), triggerSpotlight: Bool = true) {
        let snap = store.snapshot(recentLimit: 20)
        let downloadsFolder = store.downloadsFolder

        likedIds = Set(snap.liked.map(\.videoId))
        downloadedIds = Set(snap.downloads.map(\.song.videoId))
        playlistsById = Dictionary(snap.playlists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        addedDates = snap.songAddedDates

        var offlineMap: [String: (url: URL, loudnessDb: Double?)] = [:]
        offlineMap.reserveCapacity(snap.downloads.count + snap.importedTracks.count)
        for item in snap.downloads {
            offlineMap[item.song.videoId] = (downloadsFolder.appendingPathComponent(item.fileName), item.loudnessDb)
        }
        for track in snap.importedTracks {
            if let fileName = track.localFileName {
                offlineMap[track.videoId] = (importedDirectory.appendingPathComponent(fileName), nil)
            }
        }
        offlineFilesById = offlineMap

        var counts: [String: Int] = [:]
        var lastPlayed: [String: Date] = [:]
        counts.reserveCapacity(snap.history.count)
        for record in snap.history {
            counts[record.song.videoId, default: 0] += 1
            if lastPlayed[record.song.videoId] == nil { lastPlayed[record.song.videoId] = record.playedAt }
        }
        playCounts = counts
        lastPlayedDates = lastPlayed
        revision &+= 1

        if liked != snap.liked { liked = snap.liked }
        if recent != snap.recent { recent = snap.recent }
        if historyCount != snap.history.count { historyCount = snap.history.count }
        if playlists != snap.playlists { playlists = snap.playlists }
        if saved != snap.saved { saved = snap.saved }
        if savedArtists != snap.savedArtists { savedArtists = snap.savedArtists }
        let offlineChanged = downloads != snap.downloads || importedTracks != snap.importedTracks
        if downloads != snap.downloads { downloads = snap.downloads }
        if searches != snap.searches { searches = snap.searches }
        if folders != snap.folders { folders = snap.folders }
        if equalizerPresets != snap.equalizerPresets { equalizerPresets = snap.equalizerPresets }
        if importedTracks != snap.importedTracks { importedTracks = snap.importedTracks }
        if allLibrarySongs != snap.allLibrarySongs { allLibrarySongs = snap.allLibrarySongs }

        if offlineChanged {
            offlineRevision &+= 1
            OfflineMixStore.shared.downloadedLibraryChanged()
        }

        scheduleDerivedRefresh(after: derivedDelay)
        AppPlaybackBridge.shared.syncWidgetSnapshot()
        if triggerSpotlight {
            SpotlightIndexer.shared.indexLibrary(self)
        }
    }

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
