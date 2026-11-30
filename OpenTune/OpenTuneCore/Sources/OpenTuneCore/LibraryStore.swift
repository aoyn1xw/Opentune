import Foundation

/**
 * Liked songs, playlists, saved albums, downloads, recent searches,
 * listening history, smart playlists, EQ presets, and session state,
 * kept on the phone in one JSON file. Nothing leaves the device.
 */
/**
 * An artist the user follows, saved from an artist page. Stored apart from
 * `SavedCollection` (albums/playlists) so the two never mix in the UI.
 */
public struct SavedArtist: Codable, Hashable, Identifiable, Sendable {
    public var id: String { browseId }
    public var browseId: String
    public var name: String
    public var thumbnailUrl: String?

    public init(browseId: String, name: String, thumbnailUrl: String? = nil) {
        self.browseId = browseId
        self.name = name
        self.thumbnailUrl = thumbnailUrl
    }
}

public final class LibraryStore: @unchecked Sendable {
    public static let currentSchemaVersion = 2

    struct Document: Codable {
        var schemaVersion: Int = LibraryStore.currentSchemaVersion
        var liked: [Song] = []
        var history: [PlayRecord] = []
        var playlists: [LocalPlaylist] = []
        var saved: [SavedCollection] = []
        var savedArtists: [SavedArtist] = []
        var downloads: [DownloadedSong] = []
        var searches: [String] = []
        var skips: [SkipRecord] = []
        var folders: [PlaylistFolder] = []
        var smartPlaylists: [SmartPlaylist] = []
        var equalizerPresets: [EqualizerPreset] = []
        var playbackSession: PlaybackSessionState?
        var lyricOffsets: [String: Int64] = [:]
        var importedTracks: [Song] = []
        var songAddedDates: [String: Date] = [:]

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let decodedVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
            liked = try c.decodeIfPresent([Song].self, forKey: .liked) ?? []
            history = try c.decodeIfPresent([PlayRecord].self, forKey: .history) ?? []
            playlists = try c.decodeIfPresent([LocalPlaylist].self, forKey: .playlists) ?? []
            saved = try c.decodeIfPresent([SavedCollection].self, forKey: .saved) ?? []
            savedArtists = try c.decodeIfPresent([SavedArtist].self, forKey: .savedArtists) ?? []
            downloads = try c.decodeIfPresent([DownloadedSong].self, forKey: .downloads) ?? []
            searches = try c.decodeIfPresent([String].self, forKey: .searches) ?? []
            skips = try c.decodeIfPresent([SkipRecord].self, forKey: .skips) ?? []
            folders = try c.decodeIfPresent([PlaylistFolder].self, forKey: .folders) ?? []
            smartPlaylists = try c.decodeIfPresent([SmartPlaylist].self, forKey: .smartPlaylists) ?? []
            equalizerPresets = try c.decodeIfPresent([EqualizerPreset].self, forKey: .equalizerPresets) ?? []
            playbackSession = try c.decodeIfPresent(PlaybackSessionState.self, forKey: .playbackSession)
            lyricOffsets = try c.decodeIfPresent([String: Int64].self, forKey: .lyricOffsets) ?? [:]
            importedTracks = try c.decodeIfPresent([Song].self, forKey: .importedTracks) ?? []
            songAddedDates = try c.decodeIfPresent([String: Date].self, forKey: .songAddedDates) ?? [:]

            if decodedVersion < LibraryStore.currentSchemaVersion {
                migrate(from: decodedVersion)
            } else {
                schemaVersion = decodedVersion
            }
        }

        private mutating func migrate(from oldVersion: Int) {
            if oldVersion < 2 {
                // Backfill songAddedDates from downloads and playlists where available.
                for d in downloads where songAddedDates[d.song.videoId] == nil {
                    songAddedDates[d.song.videoId] = d.savedAt
                }
                for p in playlists {
                    for s in p.songs where songAddedDates[s.videoId] == nil {
                        songAddedDates[s.videoId] = p.createdAt
                    }
                }
            }
            schemaVersion = LibraryStore.currentSchemaVersion
        }
    }

    private let file: URL
    private let queue = DispatchQueue(label: "opentune.library")
    private var doc: Document
    /** True when the library file on disk couldn't be decoded at launch. */
    public private(set) var libraryLoadFailed = false
    /** Where the undecodable library file was kept, when it could be preserved. */
    public private(set) var corruptLibraryBackupURL: URL?

    /** How many plays history keeps. */
    public static let historyLimit = 500
    /** How many skips history keeps. */
    public static let skipLimit = 500
    /** The window, in days, that the listening-frequency rule averages plays over. */
    public static let frequencyWindowDays = 28
    /** How many recent searches are kept. */
    public static let searchLimit = 20

    /** Where downloaded songs' files are kept. */
    public let downloadsFolder: URL
    /** The directory the library file and its folders live in. */
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("library.json")
        downloadsFolder = directory.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: downloadsFolder, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: file.path) {
            if let data = try? Data(contentsOf: file), let d = try? JSONDecoder().decode(Document.self, from: data) {
                doc = d
            } else {
                // The file is there but unreadable: never silently throw the library
                // away. Keep the bytes aside and start empty, so the next save can't
                // overwrite every playlist with an empty document.
                doc = Document()
                libraryLoadFailed = true
                corruptLibraryBackupURL = Self.quarantineCorruptFile(at: file, in: directory)
            }
        } else {
            doc = Document()
        }
    }

    /** Moves an undecodable library file aside so it survives; nil when even that failed. */
    private static func quarantineCorruptFile(at file: URL, in directory: URL) -> URL? {
        let backup = directory.appendingPathComponent("library.json.corrupt-\(Int(Date().timeIntervalSince1970))")
        if (try? FileManager.default.moveItem(at: file, to: backup)) != nil { return backup }
        guard let data = try? Data(contentsOf: file) else { return nil }
        do {
            try data.write(to: backup, options: .atomic)
            return backup
        } catch {
            return nil
        }
    }

    public var schemaVersion: Int { queue.sync { doc.schemaVersion } }
    public var liked: [Song] { queue.sync { doc.liked } }
    public var history: [PlayRecord] { queue.sync { doc.history } }
    public var playlists: [LocalPlaylist] { queue.sync { doc.playlists } }
    public var saved: [SavedCollection] { queue.sync { doc.saved } }
    public var savedArtists: [SavedArtist] { queue.sync { doc.savedArtists } }
    public var downloads: [DownloadedSong] { queue.sync { doc.downloads } }
    public var searches: [String] { queue.sync { doc.searches } }
    public var skips: [SkipRecord] { queue.sync { doc.skips } }
    public var folders: [PlaylistFolder] { queue.sync { doc.folders } }
    public var smartPlaylists: [SmartPlaylist] { queue.sync { doc.smartPlaylists } }
    public var importedTracks: [Song] { queue.sync { doc.importedTracks } }

    public var equalizerPresets: [EqualizerPreset] {
        queue.sync { EqualizerPreset.builtInPresets + doc.equalizerPresets }
    }

    // MARK: Likes & History

    public func isLiked(_ videoId: String) -> Bool { queue.sync { doc.liked.contains { $0.videoId == videoId } } }

    /** Likes or unlikes [song]; returns whether it is now liked. */
    @discardableResult
    public func toggleLike(_ song: Song) -> Bool {
        queue.sync {
            if let i = doc.liked.firstIndex(where: { $0.videoId == song.videoId }) {
                doc.liked.remove(at: i)
                save()
                return false
            }
            doc.liked.insert(song, at: 0)
            recordAddedIfNeeded(song.videoId)
            save()
            return true
        }
    }

    public func recordPlay(
        _ song: Song,
        at date: Date = Date(),
        durationListenedMs: Int64? = nil,
        completed: Bool? = nil
    ) {
        queue.sync {
            // Played again soon after: one listen, moved to the top.
            doc.history.removeAll { $0.song.videoId == song.videoId && date.timeIntervalSince($0.playedAt) < 600 }
            doc.history.insert(
                PlayRecord(song: song, playedAt: date, durationListenedMs: durationListenedMs, completed: completed),
                at: 0
            )
            if doc.history.count > Self.historyLimit { doc.history.removeLast(doc.history.count - Self.historyLimit) }
            recordAddedIfNeeded(song.videoId, at: date)
            save()
        }
    }

    public func recordSkip(_ song: Song, at positionMs: Int64, date: Date = Date()) {
        queue.sync {
            doc.skips.insert(SkipRecord(videoId: song.videoId, skippedAt: date, positionMs: positionMs), at: 0)
            if doc.skips.count > Self.skipLimit { doc.skips.removeLast(doc.skips.count - Self.skipLimit) }
            save()
        }
    }

    public func playCount(for videoId: String) -> Int {
        queue.sync { doc.history.filter { $0.song.videoId == videoId }.count }
    }

    public func skipCount(for videoId: String) -> Int {
        queue.sync { doc.skips.filter { $0.videoId == videoId }.count }
    }

    /** When each song first entered the library, by video id. */
    public var songAddedDates: [String: Date] { queue.sync { doc.songAddedDates } }

    public func dateAdded(for videoId: String) -> Date? {
        queue.sync { doc.songAddedDates[videoId] }
    }

    /** Recent distinct songs, newest first. */
    public func recentSongs(limit: Int = 20) -> [Song] {
        var seen = Set<String>()
        return history.map(\.song).filter { seen.insert($0.videoId).inserted }.prefix(limit).map { $0 }
    }

    public func clearHistory() {
        queue.sync {
            doc.history = []
            save()
        }
    }

    /** All unique songs across liked, playlists, downloads, imported tracks, and history. */
    public func allLibrarySongs() -> [Song] {
        queue.sync { collectAllLibrarySongsLocked() }
    }

    private func collectAllLibrarySongsLocked() -> [Song] {
        var seen = Set<String>()
        var result: [Song] = []
        func appendUnique(_ song: Song) {
            if seen.insert(song.videoId).inserted {
                result.append(song)
            }
        }
        doc.liked.forEach(appendUnique)
        doc.importedTracks.forEach(appendUnique)
        doc.downloads.map(\.song).forEach(appendUnique)
        doc.playlists.flatMap(\.songs).forEach(appendUnique)
        doc.history.map(\.song).forEach(appendUnique)
        return result
    }

    // MARK: Playlists & Folders

    /** A new, empty playlist at the top of the list; its id is returned. */
    @discardableResult
    public func createPlaylist(_ name: String, at date: Date = Date()) -> String {
        let id = "pl-" + UUID().uuidString.prefix(8).lowercased()
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        queue.sync {
            doc.playlists.insert(LocalPlaylist(id: id, name: clean.isEmpty ? "New playlist" : clean, songs: [], createdAt: date), at: 0)
            save()
        }
        return id
    }

    public func renamePlaylist(_ id: String, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        editPlaylist(id) { $0.name = clean }
    }

    public func setPlaylistDescription(_ id: String, description: String?) {
        let clean = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        editPlaylist(id) { $0.description = (clean?.isEmpty == false) ? clean : nil }
    }

    public func setPlaylistArtwork(_ id: String, path: String?) {
        editPlaylist(id) { $0.customArtworkPath = path }
    }

    /** Records which transfer created [id]; crash recovery recognises its own playlist by this. */
    public func setPlaylistTransferID(_ transferID: String?, forPlaylist id: String) {
        editPlaylist(id) { $0.transferID = transferID }
    }

    public func movePlaylist(_ playlistId: String, toFolder folderId: String?) {
        editPlaylist(playlistId) { $0.folderId = folderId }
    }

    @discardableResult
    public func duplicatePlaylist(_ id: String, newName: String? = nil, at date: Date = Date()) -> String? {
        queue.sync {
            guard let source = doc.playlists.first(where: { $0.id == id }) else { return nil }
            let newId = "pl-" + UUID().uuidString.prefix(8).lowercased()
            let cleanName = newName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = (cleanName?.isEmpty == false) ? cleanName! : "\(source.name) Copy"
            let copy = LocalPlaylist(
                id: newId,
                name: resolvedName,
                songs: source.songs,
                createdAt: date,
                description: source.description,
                folderId: source.folderId,
                customArtworkPath: source.customArtworkPath
            )
            doc.playlists.insert(copy, at: 0)
            save()
            return newId
        }
    }

    public func deletePlaylist(_ id: String) {
        queue.sync {
            doc.playlists.removeAll { $0.id == id }
            save()
        }
    }

    /** Adds [song] at the end; false when it was already there. */
    @discardableResult
    public func addToPlaylist(_ id: String, _ song: Song) -> Bool {
        queue.sync {
            guard let i = doc.playlists.firstIndex(where: { $0.id == id }) else { return false }
            guard !doc.playlists[i].songs.contains(where: { $0.videoId == song.videoId }) else { return false }
            doc.playlists[i].songs.append(song)
            recordAddedIfNeeded(song.videoId)
            save()
            return true
        }
    }

    /** Adds every song in [songs] the playlist doesn't hold yet, with one save; returns how many were added. */
    @discardableResult
    public func addToPlaylist(_ id: String, songs: [Song]) -> Int {
        queue.sync {
            guard let i = doc.playlists.firstIndex(where: { $0.id == id }) else { return 0 }
            var present = Set(doc.playlists[i].songs.map(\.videoId))
            var added = 0
            for song in songs where present.insert(song.videoId).inserted {
                doc.playlists[i].songs.append(song)
                recordAddedIfNeeded(song.videoId)
                added += 1
            }
            if added > 0 { save() }
            return added
        }
    }

    /** Removes every song whose id is in [videoIds] from the playlist, with one save. */
    public func removeFromPlaylist(_ id: String, videoIds: Set<String>) {
        guard !videoIds.isEmpty else { return }
        editPlaylist(id) { $0.songs.removeAll { videoIds.contains($0.videoId) } }
    }

    public func containsSong(_ playlistId: String, videoId: String) -> Bool {
        queue.sync {
            doc.playlists.first { $0.id == playlistId }?.songs.contains { $0.videoId == videoId } ?? false
        }
    }

    public func duplicateTracks(in playlistId: String) -> [Song] {
        queue.sync {
            guard let playlist = doc.playlists.first(where: { $0.id == playlistId }) else { return [] }
            var seen = Set<String>()
            return playlist.songs.filter { !seen.insert($0.videoId).inserted }
        }
    }

    public func removeFromPlaylist(_ id: String, videoId: String) {
        editPlaylist(id) { $0.songs.removeAll { $0.videoId == videoId } }
    }

    /** The playlist's songs in a new order, as the list's drag left them. */
    public func reorderPlaylist(_ id: String, _ songs: [Song]) {
        editPlaylist(id) { p in
            // Only a reorder: nothing added or lost on the way.
            guard Set(songs.map(\.videoId)) == Set(p.songs.map(\.videoId)), songs.count == p.songs.count else { return }
            p.songs = songs
        }
    }

    /**
     * Replaces a playlist's whole song list with [songs], exactly as given (repeated songs
     * kept). Used by imports, which add, merge and restore whole lists in one write.
     */
    public func setPlaylistSongs(_ id: String, _ songs: [Song], at date: Date = Date()) {
        queue.sync {
            guard let i = doc.playlists.firstIndex(where: { $0.id == id }) else { return }
            doc.playlists[i].songs = songs
            for song in songs { recordAddedIfNeeded(song.videoId, at: date) }
            save()
        }
    }

    /** A new playlist holding exactly [songs] (duplicates kept), written once; its id is returned. */
    @discardableResult
    public func createPlaylist(
        _ name: String, description: String?, songs: [Song], folderId: String?, transferID: String? = nil, at date: Date = Date()
    ) -> String {
        let id = "pl-" + UUID().uuidString.prefix(8).lowercased()
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDescription = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        queue.sync {
            let folder = folderId.flatMap { fid in doc.folders.contains(where: { $0.id == fid }) ? fid : nil }
            doc.playlists.insert(
                LocalPlaylist(
                    id: id, name: clean.isEmpty ? "New playlist" : clean, songs: songs, createdAt: date,
                    description: (cleanDescription?.isEmpty == false) ? cleanDescription : nil, folderId: folder,
                    transferID: transferID
                ),
                at: 0
            )
            for song in songs { recordAddedIfNeeded(song.videoId, at: date) }
            save()
        }
        return id
    }

    /** Likes or unlikes [song] to match [liked]; returns whether anything changed. */
    @discardableResult
    public func setLiked(_ liked: Bool, song: Song) -> Bool {
        queue.sync {
            let index = doc.liked.firstIndex(where: { $0.videoId == song.videoId })
            if liked {
                guard index == nil else { return false }
                doc.liked.insert(song, at: 0)
                recordAddedIfNeeded(song.videoId)
            } else {
                guard let index else { return false }
                doc.liked.remove(at: index)
            }
            save()
            return true
        }
    }

    private func editPlaylist(_ id: String, _ change: (inout LocalPlaylist) -> Void) {
        queue.sync {
            guard let i = doc.playlists.firstIndex(where: { $0.id == id }) else { return }
            change(&doc.playlists[i])
            save()
        }
    }

    @discardableResult
    public func createFolder(_ name: String, at date: Date = Date()) -> String {
        let id = "fld-" + UUID().uuidString.prefix(8).lowercased()
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        queue.sync {
            doc.folders.insert(PlaylistFolder(id: id, name: clean.isEmpty ? "New folder" : clean, createdAt: date), at: 0)
            save()
        }
        return id
    }

    public func renameFolder(_ id: String, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        queue.sync {
            guard let i = doc.folders.firstIndex(where: { $0.id == id }) else { return }
            doc.folders[i].name = clean
            save()
        }
    }

    public func deleteFolder(_ id: String) {
        queue.sync {
            doc.folders.removeAll { $0.id == id }
            for i in doc.playlists.indices where doc.playlists[i].folderId == id {
                doc.playlists[i].folderId = nil
            }
            save()
        }
    }

    // MARK: Smart Playlists

    @discardableResult
    public func createSmartPlaylist(
        _ name: String,
        rules: [SmartPlaylistRule],
        matchAll: Bool = true,
        at date: Date = Date()
    ) -> String {
        let id = "spl-" + UUID().uuidString.prefix(8).lowercased()
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        queue.sync {
            let sp = SmartPlaylist(
                id: id,
                name: clean.isEmpty ? "Smart Playlist" : clean,
                rules: rules,
                matchAll: matchAll,
                createdAt: date
            )
            doc.smartPlaylists.insert(sp, at: 0)
            save()
        }
        return id
    }

    public func updateSmartPlaylist(
        _ id: String,
        name: String? = nil,
        rules: [SmartPlaylistRule]? = nil,
        matchAll: Bool? = nil
    ) {
        queue.sync {
            guard let i = doc.smartPlaylists.firstIndex(where: { $0.id == id }) else { return }
            if let name {
                let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { doc.smartPlaylists[i].name = clean }
            }
            if let rules { doc.smartPlaylists[i].rules = rules }
            if let matchAll { doc.smartPlaylists[i].matchAll = matchAll }
            save()
        }
    }

    public func deleteSmartPlaylist(_ id: String) {
        queue.sync {
            doc.smartPlaylists.removeAll { $0.id == id }
            save()
        }
    }

    public func evaluate(_ smartPlaylist: SmartPlaylist, now: Date = Date()) -> [Song] {
        queue.sync {
            let songs = collectAllLibrarySongsLocked()
            guard !smartPlaylist.rules.isEmpty else { return songs }

            let likedIds = Set(doc.liked.map(\.videoId))
            let downloadedIds = Set(doc.downloads.map(\.song.videoId))
            var playCounts: [String: Int] = [:]
            var lastPlayedMap: [String: Date] = [:]
            var firstPlayedMap: [String: Date] = [:]
            var recentPlays: [String: Int] = [:]
            let frequencyWindowStart = now.addingTimeInterval(-Double(Self.frequencyWindowDays) * 86_400)
            for record in doc.history {
                let vid = record.song.videoId
                playCounts[vid, default: 0] += 1
                if let existing = lastPlayedMap[vid] {
                    if record.playedAt > existing { lastPlayedMap[vid] = record.playedAt }
                } else {
                    lastPlayedMap[vid] = record.playedAt
                }
                if let existing = firstPlayedMap[vid] {
                    if record.playedAt < existing { firstPlayedMap[vid] = record.playedAt }
                } else {
                    firstPlayedMap[vid] = record.playedAt
                }
                if record.playedAt >= frequencyWindowStart && record.playedAt <= now {
                    recentPlays[vid, default: 0] += 1
                }
            }
            var skipCounts: [String: Int] = [:]
            for skip in doc.skips {
                skipCounts[skip.videoId, default: 0] += 1
            }

            return songs.filter { song in
                let results = smartPlaylist.rules.map { rule in
                    matchesRule(
                        rule,
                        song: song,
                        playCount: playCounts[song.videoId] ?? 0,
                        skipCount: skipCounts[song.videoId] ?? 0,
                        isLiked: likedIds.contains(song.videoId),
                        isDownloaded: downloadedIds.contains(song.videoId),
                        dateAdded: doc.songAddedDates[song.videoId],
                        lastPlayed: lastPlayedMap[song.videoId],
                        firstPlayed: firstPlayedMap[song.videoId],
                        playsPerWeek: Double(recentPlays[song.videoId] ?? 0) / (Double(Self.frequencyWindowDays) / 7),
                        now: now
                    )
                }
                return smartPlaylist.matchAll ? results.allSatisfy { $0 } : results.contains(true)
            }
        }
    }

    private func matchesRule(
        _ rule: SmartPlaylistRule,
        song: Song,
        playCount: Int,
        skipCount: Int,
        isLiked: Bool,
        isDownloaded: Bool,
        dateAdded: Date?,
        lastPlayed: Date?,
        firstPlayed: Date?,
        playsPerWeek: Double,
        now: Date
    ) -> Bool {
        switch rule.field {
        case .artist:
            return matchString(song.artist, comparison: rule.comparison, target: rule.value)
        case .album:
            return matchString(song.albumName ?? "", comparison: rule.comparison, target: rule.value)
        case .genre:
            return matchString(song.genre ?? "", comparison: rule.comparison, target: rule.value)
        case .title:
            return matchString(song.title, comparison: rule.comparison, target: rule.value)
        case .duration:
            let seconds = Double(song.durationMs) / 1000.0
            return matchNumber(seconds, comparison: rule.comparison, target: Double(rule.value) ?? 0)
        case .playCount:
            return matchNumber(Double(playCount), comparison: rule.comparison, target: Double(rule.value) ?? 0)
        case .skipCount:
            return matchNumber(Double(skipCount), comparison: rule.comparison, target: Double(rule.value) ?? 0)
        case .releaseYear:
            guard let year = song.releaseYear else { return false }
            return matchNumber(Double(year), comparison: rule.comparison, target: Double(rule.value) ?? 0)
        case .isLiked:
            return matchBool(isLiked, comparison: rule.comparison)
        case .isDownloaded:
            return matchBool(isDownloaded, comparison: rule.comparison)
        case .dateAdded:
            return matchDate(dateAdded, comparison: rule.comparison, daysValue: Double(rule.value) ?? 0, now: now)
        case .lastPlayed:
            return matchDate(lastPlayed, comparison: rule.comparison, daysValue: Double(rule.value) ?? 0, now: now)
        case .listeningFrequency:
            return matchNumber(playsPerWeek, comparison: rule.comparison, target: Double(rule.value) ?? 0)
        case .recentlyDiscovered:
            // Never-played songs haven't been discovered yet, so neither comparison matches them.
            guard firstPlayed != nil else { return false }
            return matchDate(firstPlayed, comparison: rule.comparison, daysValue: Double(rule.value) ?? 0, now: now)
        }
    }

    private func matchString(_ actual: String, comparison: SmartPlaylistRule.Comparison, target: String) -> Bool {
        let a = actual.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
        switch comparison {
        case .equals: return a.caseInsensitiveCompare(t) == .orderedSame
        case .notEquals: return a.caseInsensitiveCompare(t) != .orderedSame
        case .contains: return !t.isEmpty && a.localizedCaseInsensitiveContains(t)
        case .notContains: return t.isEmpty || !a.localizedCaseInsensitiveContains(t)
        default: return false
        }
    }

    private func matchNumber(_ actual: Double, comparison: SmartPlaylistRule.Comparison, target: Double) -> Bool {
        switch comparison {
        case .equals: return actual == target
        case .notEquals: return actual != target
        case .greaterThan: return actual > target
        case .lessThan: return actual < target
        case .atLeast: return actual >= target
        case .atMost: return actual <= target
        default: return false
        }
    }

    private func matchBool(_ actual: Bool, comparison: SmartPlaylistRule.Comparison) -> Bool {
        switch comparison {
        case .isTrue: return actual
        case .isFalse: return !actual
        default: return false
        }
    }

    private func matchDate(_ actual: Date?, comparison: SmartPlaylistRule.Comparison, daysValue: Double, now: Date) -> Bool {
        guard let actual else {
            return comparison == .olderThanDays
        }
        let daysAgo = now.timeIntervalSince(actual) / 86_400.0
        switch comparison {
        case .withinDays: return daysAgo >= 0 && daysAgo <= daysValue
        case .olderThanDays: return daysAgo > daysValue
        default: return false
        }
    }

    // MARK: Saved albums and playlists

    public func isSaved(_ browseId: String) -> Bool { queue.sync { doc.saved.contains { $0.browseId == browseId } } }

    /** Saves or forgets [item]; returns whether it is now saved. */
    @discardableResult
    public func toggleSaved(_ item: SavedCollection) -> Bool {
        queue.sync {
            if let i = doc.saved.firstIndex(where: { $0.browseId == item.browseId }) {
                doc.saved.remove(at: i)
                save()
                return false
            }
            doc.saved.insert(item, at: 0)
            save()
            return true
        }
    }

    // MARK: Saved (followed) artists

    public func isSavedArtist(_ browseId: String) -> Bool { queue.sync { doc.savedArtists.contains { $0.browseId == browseId } } }

    /** Follows or unfollows [artist]; returns whether it is now followed. */
    @discardableResult
    public func toggleSavedArtist(_ artist: SavedArtist) -> Bool {
        queue.sync {
            if let i = doc.savedArtists.firstIndex(where: { $0.browseId == artist.browseId }) {
                doc.savedArtists.remove(at: i)
                save()
                return false
            }
            doc.savedArtists.insert(artist, at: 0)
            save()
            return true
        }
    }

    // MARK: Downloads & Imported Tracks

    public func download(_ videoId: String) -> DownloadedSong? { queue.sync { doc.downloads.first { $0.song.videoId == videoId } } }

    /** The downloaded file for [videoId], when it's there and on disk. */
    public func downloadedFile(_ videoId: String) -> URL? {
        guard let d = download(videoId) else { return nil }
        let url = downloadsFolder.appendingPathComponent(d.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /**
     * Records a finished download. Returns false when the library file
     * couldn't be saved — the audio file is on disk but the record isn't,
     * so the caller must not report the download as done.
     */
    @discardableResult
    public func addDownload(_ d: DownloadedSong) -> Bool {
        queue.sync {
            doc.downloads.removeAll { $0.song.videoId == d.song.videoId }
            doc.downloads.insert(d, at: 0)
            recordAddedIfNeeded(d.song.videoId, at: d.savedAt)
            return save()
        }
    }

    /** Forgets the download and deletes its file. */
    public func removeDownload(_ videoId: String) {
        queue.sync {
            for d in doc.downloads where d.song.videoId == videoId {
                try? FileManager.default.removeItem(at: downloadsFolder.appendingPathComponent(d.fileName))
            }
            doc.downloads.removeAll { $0.song.videoId == videoId }
            save()
        }
    }

    public func addImportedTrack(_ song: Song, at date: Date = Date()) {
        queue.sync {
            doc.importedTracks.removeAll { $0.videoId == song.videoId }
            doc.importedTracks.insert(song, at: 0)
            recordAddedIfNeeded(song.videoId, at: date)
            save()
        }
    }

    /**
     * Replaces an imported track's metadata (title, artist, album, artwork, genre, year)
     * and every copy of it kept in liked songs, playlists, history and the saved session,
     * so the edit shows up everywhere. The file and the track's id never change.
     * Returns false when [song] isn't an imported track.
     */
    @discardableResult
    public func updateImportedTrack(_ song: Song) -> Bool {
        queue.sync {
            guard let i = doc.importedTracks.firstIndex(where: { $0.videoId == song.videoId }) else { return false }
            var updated = song
            // The audio file is owned by the import; an edit can't point it elsewhere.
            updated.localFileName = doc.importedTracks[i].localFileName
            doc.importedTracks[i] = updated
            for j in doc.liked.indices where doc.liked[j].videoId == song.videoId {
                doc.liked[j] = updated
            }
            for p in doc.playlists.indices {
                for k in doc.playlists[p].songs.indices where doc.playlists[p].songs[k].videoId == song.videoId {
                    doc.playlists[p].songs[k] = updated
                }
            }
            for h in doc.history.indices where doc.history[h].song.videoId == song.videoId {
                doc.history[h].song = updated
            }
            if var session = doc.playbackSession {
                for q in session.queue.indices where session.queue[q].videoId == song.videoId {
                    session.queue[q] = updated
                }
                doc.playbackSession = session
            }
            save()
            return true
        }
    }

    /** Groups of different library entries that are the same recording (same normalized title and artist). */
    public func duplicateSongGroups() -> [[Song]] {
        LibraryDuplicates.groups(in: allLibrarySongs())
    }

    public func removeImportedTrack(_ videoId: String) {
        queue.sync {
            doc.importedTracks.removeAll { $0.videoId == videoId }
            save()
        }
    }

    // MARK: Equalizer Presets

    public func saveEqualizerPreset(_ preset: EqualizerPreset) {
        guard !preset.isBuiltIn else { return }
        queue.sync {
            doc.equalizerPresets.removeAll { $0.id == preset.id }
            doc.equalizerPresets.append(preset)
            save()
        }
    }

    public func deleteEqualizerPreset(_ id: String) {
        queue.sync {
            doc.equalizerPresets.removeAll { $0.id == id && !$0.isBuiltIn }
            save()
        }
    }

    public func exportEqualizerPreset(_ preset: EqualizerPreset) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(preset)
    }

    public func importEqualizerPreset(_ data: Data) throws -> EqualizerPreset {
        var preset = try JSONDecoder().decode(EqualizerPreset.self, from: data)
        preset.isBuiltIn = false
        if preset.id.hasPrefix("eq-") || preset.id.isEmpty {
            preset.id = "eq-custom-" + UUID().uuidString.prefix(8).lowercased()
        }
        saveEqualizerPreset(preset)
        return preset
    }

    // MARK: Playback Session & Lyric Offsets

    /**
     * Stores the playback session. Asynchronous on the store's serial queue: the player
     * calls this from the main thread on every track change, and encoding the whole
     * library there stalled scrolling. Reads and writes that follow still see it —
     * they queue behind this block.
     */
    public func saveSession(_ state: PlaybackSessionState) {
        queue.async { [self] in
            doc.playbackSession = state
            save()
        }
    }

    public func loadSession() -> PlaybackSessionState? {
        queue.sync { doc.playbackSession }
    }

    public func clearSession() {
        queue.sync {
            doc.playbackSession = nil
            save()
        }
    }

    public func lyricOffset(for videoId: String) -> Int64 {
        queue.sync { doc.lyricOffsets[videoId] ?? 0 }
    }

    public func setLyricOffset(_ offsetMs: Int64, for videoId: String) {
        queue.sync {
            if offsetMs == 0 {
                doc.lyricOffsets.removeValue(forKey: videoId)
            } else {
                doc.lyricOffsets[videoId] = offsetMs
            }
            save()
        }
    }

    // MARK: Backup & Storage Cleanup

    public func exportBackup() -> Data {
        queue.sync {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return (try? encoder.encode(doc)) ?? Data()
        }
    }

    public func importBackup(_ data: Data) throws {
        let decoded = try JSONDecoder().decode(Document.self, from: data)
        queue.sync {
            doc = decoded
            save()
        }
    }

    public func storageUsageBytes() -> Int64 {
        queue.sync {
            var total: Int64 = 0
            if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
               let size = attrs[.size] as? Int64 {
                total += size
            }
            if let files = try? FileManager.default.contentsOfDirectory(
                at: downloadsFolder,
                includingPropertiesForKeys: [.fileSizeKey],
                options: .skipsHiddenFiles
            ) {
                for url in files {
                    if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                        total += Int64(size)
                    }
                }
            }
            return total
        }
    }

    @discardableResult
    public func cleanupOrphanedDownloads() -> Int {
        queue.sync {
            var removedCount = 0
            let validFileNames = Set(doc.downloads.map(\.fileName))

            if let files = try? FileManager.default.contentsOfDirectory(
                at: downloadsFolder,
                includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles
            ) {
                for url in files where !validFileNames.contains(url.lastPathComponent) {
                    if (try? FileManager.default.removeItem(at: url)) != nil {
                        removedCount += 1
                    }
                }
            }

            let beforeCount = doc.downloads.count
            doc.downloads.removeAll { d in
                !FileManager.default.fileExists(atPath: downloadsFolder.appendingPathComponent(d.fileName).path)
            }
            let missingEntries = beforeCount - doc.downloads.count
            if missingEntries > 0 {
                removedCount += missingEntries
                save()
            }
            return removedCount
        }
    }

    // MARK: Recent searches

    /** Keeps [query] at the top of recent searches, once. */
    public func recordSearch(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        queue.sync {
            doc.searches.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
            doc.searches.insert(q, at: 0)
            if doc.searches.count > Self.searchLimit { doc.searches.removeLast(doc.searches.count - Self.searchLimit) }
            save()
        }
    }

    public func removeSearch(_ query: String) {
        queue.sync {
            doc.searches.removeAll { $0 == query }
            save()
        }
    }

    public func clearSearches() {
        queue.sync {
            doc.searches = []
            save()
        }
    }

    private func recordAddedIfNeeded(_ videoId: String, at date: Date = Date()) {
        if doc.songAddedDates[videoId] == nil {
            doc.songAddedDates[videoId] = date
        }
    }

    /** The error from the last save that failed, if any; nil after a successful save. */
    public var lastSaveError: (any Error)? { queue.sync { _lastSaveError } }
    private var _lastSaveError: (any Error)?

    /**
     * Persists the library now, throwing when it can't be written. Mutations save
     * themselves; use this when the caller must know the write landed.
     */
    public func saveNow() throws {
        let saved = queue.sync { save() }
        guard saved else {
            let error = queue.sync { _lastSaveError }
            throw error ?? NSError(domain: "LibraryStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "The library couldn't be saved."])
        }
    }

    /**
     * The song ids a playlist holds in the file on disk, read fresh; nil when the file
     * can't be read or the playlist isn't in it. A caller that must know a write really
     * landed checks this instead of trusting the in-memory library.
     */
    public func persistedSongIDs(forPlaylist id: String) -> [String]? {
        Self.persistedSongIDs(forPlaylist: id, in: file.deletingLastPathComponent())
    }

    /** As `persistedSongIDs(forPlaylist:)`, for a library kept in [directory]. */
    public static func persistedSongIDs(forPlaylist id: String, in directory: URL) -> [String]? {
        let file = directory.appendingPathComponent("library.json")
        guard let data = try? Data(contentsOf: file), let doc = try? JSONDecoder().decode(Document.self, from: data) else { return nil }
        return doc.playlists.first { $0.id == id }?.songs.map(\.videoId)
    }

    @discardableResult
    private func save() -> Bool {
        if libraryLoadFailed, corruptLibraryBackupURL == nil {
            // The undecodable file is still at library.json and nothing preserved it:
            // don't let a save destroy it.
            _lastSaveError = NSError(domain: "LibraryStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "The library file couldn't be read, and its backup couldn't be written, so nothing was saved."])
            return false
        }
        do {
            let data = try JSONEncoder().encode(doc)
            try data.write(to: file, options: .atomic)
            _lastSaveError = nil
            return true
        } catch {
            _lastSaveError = error
            return false
        }
    }
}
