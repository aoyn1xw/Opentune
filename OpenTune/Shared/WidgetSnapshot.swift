import Foundation

enum OpenTuneAppGroup {
    static let identifier = "group.com.opentune.ios"

    static var defaults: UserDefaults? { UserDefaults(suiteName: identifier) }

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    static var widgetFilesURL: URL? {
        guard let base = containerURL else { return nil }
        let dir = base.appendingPathComponent("Widget", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func widgetFileURL(named name: String?) -> URL? {
        guard let name, !name.isEmpty, let dir = widgetFilesURL else { return nil }
        let url = dir.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

struct WidgetSongSummary: Codable, Equatable, Hashable, Identifiable, Sendable {
    var videoId: String
    var title: String
    var artist: String
    var thumbnailUrl: String?

    var id: String { videoId }

    init(videoId: String, title: String, artist: String, thumbnailUrl: String? = nil) {
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.thumbnailUrl = thumbnailUrl
    }
}

struct WidgetPlaylistSummary: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var trackCount: Int
}

struct WidgetMixSummary: Codable, Equatable, Hashable, Sendable {
    var id: String
    var title: String
    var subtitle: String
    var songs: [WidgetSongSummary]
}

struct WidgetListeningStats: Codable, Equatable, Hashable, Sendable {
    var totalMinutes: Int
    var totalPlays: Int
    var topArtist: String?
    var currentStreakDays: Int

    static let zero = WidgetListeningStats(totalMinutes: 0, totalPlays: 0, topArtist: nil, currentStreakDays: 0)
}

struct WidgetAccentRGB: Codable, Equatable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
}

struct WidgetSnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 2

    var version: Int
    var nowPlaying: WidgetSongSummary?
    var nowPlayingArtworkFile: String?
    var isPlaying: Bool
    var recentSongs: [WidgetSongSummary]
    var favoritePlaylists: [WidgetPlaylistSummary]
    var dailyMix: WidgetMixSummary?
    var stats: WidgetListeningStats
    var recentlyAdded: [WidgetSongSummary]
    var likedCount: Int
    var accentRGB: WidgetAccentRGB?
    var updatedAt: Date

    init(
        nowPlaying: WidgetSongSummary? = nil,
        nowPlayingArtworkFile: String? = nil,
        isPlaying: Bool = false,
        recentSongs: [WidgetSongSummary] = [],
        favoritePlaylists: [WidgetPlaylistSummary] = [],
        dailyMix: WidgetMixSummary? = nil,
        stats: WidgetListeningStats = .zero,
        recentlyAdded: [WidgetSongSummary] = [],
        likedCount: Int = 0,
        accentRGB: WidgetAccentRGB? = nil,
        updatedAt: Date = Date()
    ) {
        self.version = Self.currentVersion
        self.nowPlaying = nowPlaying
        self.nowPlayingArtworkFile = nowPlayingArtworkFile
        self.isPlaying = isPlaying
        self.recentSongs = recentSongs
        self.favoritePlaylists = favoritePlaylists
        self.dailyMix = dailyMix
        self.stats = stats
        self.recentlyAdded = recentlyAdded
        self.likedCount = likedCount
        self.accentRGB = accentRGB
        self.updatedAt = updatedAt
    }

    static let empty = WidgetSnapshot(updatedAt: .distantPast)

    var isEmpty: Bool {
        nowPlaying == nil && recentSongs.isEmpty && favoritePlaylists.isEmpty && dailyMix == nil
            && recentlyAdded.isEmpty && likedCount == 0 && stats.totalPlays == 0
    }

    func hasSameContent(as other: WidgetSnapshot) -> Bool {
        var a = self, b = other
        a.updatedAt = .distantPast
        b.updatedAt = .distantPast
        return a == b
    }

    static let storageKey = "opentune.widget.snapshot.v2"
    static let legacyStorageKey = "opentune.widget.snapshot.v1"

    static func save(_ snapshot: WidgetSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        OpenTuneAppGroup.defaults?.set(data, forKey: storageKey)
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    static func load() -> WidgetSnapshot {
        let stores = [OpenTuneAppGroup.defaults, UserDefaults.standard].compactMap { $0 }
        let decoder = JSONDecoder()
        for store in stores {
            if let data = store.data(forKey: storageKey),
               let snapshot = try? decoder.decode(WidgetSnapshot.self, from: data) {
                return snapshot
            }
        }
        for store in stores {
            if let data = store.data(forKey: legacyStorageKey),
               let legacy = try? decoder.decode(LegacyWidgetSnapshotV1.self, from: data) {
                return legacy.upgraded()
            }
        }
        return .empty
    }
}

private struct LegacyWidgetSnapshotV1: Codable {
    struct Song: Codable {
        let videoId: String
        let title: String
        let artist: String
    }

    var nowPlayingTitle: String?
    var nowPlayingArtist: String?
    var isPlaying: Bool
    var recentSongs: [Song]
    var likedCount: Int
    var totalListeningMinutes: Int
    var dailyMixTitle: String?
    var updatedAt: Date

    func upgraded() -> WidgetSnapshot {
        var nowPlaying: WidgetSongSummary?
        if let title = nowPlayingTitle {
            nowPlaying = WidgetSongSummary(videoId: "", title: title, artist: nowPlayingArtist ?? "")
        }
        return WidgetSnapshot(
            nowPlaying: nowPlaying,
            isPlaying: isPlaying,
            recentSongs: recentSongs.map { WidgetSongSummary(videoId: $0.videoId, title: $0.title, artist: $0.artist) },
            dailyMix: nil,
            stats: WidgetListeningStats(totalMinutes: totalListeningMinutes, totalPlays: 0, topArtist: nil, currentStreakDays: 0),
            likedCount: likedCount,
            updatedAt: updatedAt
        )
    }
}

enum OpenTuneWidgetKind {
    static let nowPlaying = "com.opentune.ios.widget.nowPlaying"
    static let recentlyPlayed = "com.opentune.ios.widget.recentlyPlayed"
    static let listeningStats = "com.opentune.ios.widget.listeningStats"
    static let favoritePlaylists = "com.opentune.ios.widget.favoritePlaylists"
    static let quickPlayback = "com.opentune.ios.widget.quickPlayback"
    static let dailyMix = "com.opentune.ios.widget.dailyMix"
    static let recentlyAdded = "com.opentune.ios.widget.recentlyAdded"
}
