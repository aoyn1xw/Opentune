import Foundation

// Shared between the OpenTune app (writer) and the OpenTuneWidgets extension (reader).
// The app serialises a small JSON snapshot of real playback and library state into the
// App Group's UserDefaults; widgets and Live Activities only ever read it.

/// App Group identifiers and storage locations used by both targets.
enum OpenTuneAppGroup {
    static let identifier = "group.com.opentune.ios"

    /// The shared UserDefaults suite, or `nil` when the App Group entitlement isn't provisioned.
    static var defaults: UserDefaults? { UserDefaults(suiteName: identifier) }

    /// The shared container directory, or `nil` when the App Group entitlement isn't provisioned
    /// (e.g. unsigned simulator builds).
    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    /// Directory for small files (cached artwork) shared with the widget extension.
    static var widgetFilesURL: URL? {
        guard let base = containerURL else { return nil }
        let dir = base.appendingPathComponent("Widget", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Resolves a file name written by the app into the shared widget directory.
    static func widgetFileURL(named name: String?) -> URL? {
        guard let name, !name.isEmpty, let dir = widgetFilesURL else { return nil }
        let url = dir.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

/// Lightweight track summary persisted for widgets.
struct WidgetSongSummary: Codable, Equatable, Hashable, Identifiable, Sendable {
    var videoId: String
    var title: String
    var artist: String
    /// Remote thumbnail URL string, kept for deep links / future use. Widgets cannot fetch
    /// network images, so rendering uses `WidgetSnapshot.nowPlayingArtworkFile` instead.
    var thumbnailUrl: String?

    var id: String { videoId }

    init(videoId: String, title: String, artist: String, thumbnailUrl: String? = nil) {
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.thumbnailUrl = thumbnailUrl
    }
}

/// A user playlist as shown by the Favorite Playlists widget.
struct WidgetPlaylistSummary: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var trackCount: Int
}

/// The Daily Mix the app computed from listening history (RecommendationEngine).
struct WidgetMixSummary: Codable, Equatable, Hashable, Sendable {
    var id: String
    var title: String
    var subtitle: String
    var songs: [WidgetSongSummary]
}

/// Real listening analytics (AnalyticsEngine) reduced to what widgets display.
struct WidgetListeningStats: Codable, Equatable, Hashable, Sendable {
    var totalMinutes: Int
    var totalPlays: Int
    var topArtist: String?
    var currentStreakDays: Int

    static let zero = WidgetListeningStats(totalMinutes: 0, totalPlays: 0, topArtist: nil, currentStreakDays: 0)
}

/// The user's accent preset as sRGB components, baked into the snapshot by
/// the app so the widget extension (which cannot read the app's standard
/// UserDefaults) can use it. Nil on snapshots written before the app knew
/// to include it; widgets fall back to the default crimson then.
struct WidgetAccentRGB: Codable, Equatable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
}

/// Shared snapshot of playback and library state consumed by `OpenTuneWidgets`.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 2

    var version: Int
    var nowPlaying: WidgetSongSummary?
    /// File name (inside `OpenTuneAppGroup.widgetFilesURL`) of the downscaled artwork for `nowPlaying`.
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

    /// True when nothing has ever been written (fresh install / app never launched).
    var isEmpty: Bool {
        nowPlaying == nil && recentSongs.isEmpty && favoritePlaylists.isEmpty && dailyMix == nil
            && recentlyAdded.isEmpty && likedCount == 0 && stats.totalPlays == 0
    }

    /// Equality ignoring `updatedAt`, used to skip redundant writes and widget reloads.
    func hasSameContent(as other: WidgetSnapshot) -> Bool {
        var a = self, b = other
        a.updatedAt = .distantPast
        b.updatedAt = .distantPast
        return a == b
    }

    // MARK: Storage

    static let storageKey = "opentune.widget.snapshot.v2"
    /// Pre-v2 key, still read for back-compat until the app writes a v2 snapshot.
    static let legacyStorageKey = "opentune.widget.snapshot.v1"

    /// Writes the snapshot. Does not reload widget timelines; the app decides when to do that.
    static func save(_ snapshot: WidgetSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        OpenTuneAppGroup.defaults?.set(data, forKey: storageKey)
        // Mirror into the process's own defaults so the app can still read it back
        // when the App Group entitlement isn't provisioned (unsigned builds).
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

/// The v1 payload layout, decoded only to migrate old data.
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
            // v1 did not store the video id; an empty id is never used for playback deep links.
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

/// Widget kind identifiers, shared so the app can reload specific timelines.
enum OpenTuneWidgetKind {
    static let nowPlaying = "com.opentune.ios.widget.nowPlaying"
    static let recentlyPlayed = "com.opentune.ios.widget.recentlyPlayed"
    static let listeningStats = "com.opentune.ios.widget.listeningStats"
    static let favoritePlaylists = "com.opentune.ios.widget.favoritePlaylists"
    static let quickPlayback = "com.opentune.ios.widget.quickPlayback"
    static let dailyMix = "com.opentune.ios.widget.dailyMix"
    static let recentlyAdded = "com.opentune.ios.widget.recentlyAdded"
}
