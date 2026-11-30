import Foundation

/** One listen: a song that played long enough to count. */
public struct PlayRecord: Codable, Hashable, Sendable {
    public var song: Song
    public var playedAt: Date
    public var durationListenedMs: Int64?
    public var completed: Bool?

    public init(
        song: Song,
        playedAt: Date = Date(),
        durationListenedMs: Int64? = nil,
        completed: Bool? = nil
    ) {
        self.song = song
        self.playedAt = playedAt
        self.durationListenedMs = durationListenedMs
        self.completed = completed
    }
}

/** One skip event: when a user skipped a song before completion. */
public struct SkipRecord: Codable, Hashable, Sendable {
    public var videoId: String
    public var skippedAt: Date
    public var positionMs: Int64

    public init(videoId: String, skippedAt: Date = Date(), positionMs: Int64) {
        self.videoId = videoId
        self.skippedAt = skippedAt
        self.positionMs = positionMs
    }
}

/** A playlist made on the phone. */
public struct LocalPlaylist: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var songs: [Song]
    public var createdAt: Date
    public var description: String?
    public var folderId: String?
    public var customArtworkPath: String?
    /** The OpenShare transfer that created this playlist, when one did; crash recovery recognises its own playlist by this instead of guessing by name. */
    public var transferID: String?

    public init(
        id: String,
        name: String,
        songs: [Song],
        createdAt: Date,
        description: String? = nil,
        folderId: String? = nil,
        customArtworkPath: String? = nil,
        transferID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.songs = songs
        self.createdAt = createdAt
        self.description = description
        self.folderId = folderId
        self.customArtworkPath = customArtworkPath
        self.transferID = transferID
    }

    /** Up to four different covers, for the playlist's tile. */
    public var covers: [String] {
        // Stops at the fourth distinct cover: this runs per playlist row, and
        // walking a whole 500-song playlist for four URLs made lists stutter.
        var seen = Set<String>()
        var covers: [String] = []
        for song in songs {
            guard let url = song.thumbnailUrl, seen.insert(url).inserted else { continue }
            covers.append(url)
            if covers.count == 4 { break }
        }
        return covers
    }
}

/** A folder for organizing local playlists. */
public struct PlaylistFolder: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var createdAt: Date

    public init(id: String, name: String, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
    }
}

/** A single rule used to dynamically evaluate a `SmartPlaylist`. */
public struct SmartPlaylistRule: Codable, Hashable, Sendable {
    public enum Field: String, Codable, Hashable, CaseIterable, Sendable {
        case artist
        case album
        case genre
        case title
        case duration
        case playCount
        case skipCount
        case isLiked
        case isDownloaded
        case dateAdded
        case lastPlayed
        case releaseYear
        /** Average plays per week over the last 28 days. */
        case listeningFrequency
        /** When the song was first played; "within N days" means recently discovered. */
        case recentlyDiscovered
    }

    public enum Comparison: String, Codable, Hashable, CaseIterable, Sendable {
        case equals
        case notEquals
        case contains
        case notContains
        case greaterThan
        case lessThan
        case atLeast
        case atMost
        case isTrue
        case isFalse
        case withinDays
        case olderThanDays
    }

    public var field: Field
    public var comparison: Comparison
    public var value: String

    public init(field: Field, comparison: Comparison, value: String = "") {
        self.field = field
        self.comparison = comparison
        self.value = value
    }
}

/** A dynamic rule-based playlist evaluated against the user's library. */
public struct SmartPlaylist: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var rules: [SmartPlaylistRule]
    public var matchAll: Bool
    public var createdAt: Date

    public init(
        id: String,
        name: String,
        rules: [SmartPlaylistRule],
        matchAll: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.rules = rules
        self.matchAll = matchAll
        self.createdAt = createdAt
    }
}

/** A 10-band graphic equalizer preset (in dB). */
public struct EqualizerPreset: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var isBuiltIn: Bool
    public var preampDb: Float
    public var bands: [Float]

    public init(
        id: String,
        name: String,
        isBuiltIn: Bool = false,
        preampDb: Float = 0,
        bands: [Float]
    ) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.preampDb = preampDb
        self.bands = bands
    }

    public static let builtInPresets: [EqualizerPreset] = [
        EqualizerPreset(id: "eq-flat", name: "Flat", isBuiltIn: true, preampDb: 0, bands: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EqualizerPreset(id: "eq-bass-boost", name: "Bass Boost", isBuiltIn: true, preampDb: -2, bands: [6, 5, 4, 2, 1, 0, 0, 0, 0, 0]),
        EqualizerPreset(id: "eq-bass-reducer", name: "Bass Reducer", isBuiltIn: true, preampDb: 0, bands: [-6, -5, -4, -2, 0, 0, 0, 0, 0, 0]),
        EqualizerPreset(id: "eq-treble-boost", name: "Treble Boost", isBuiltIn: true, preampDb: -1, bands: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
        EqualizerPreset(id: "eq-vocal", name: "Vocal Enhancement", isBuiltIn: true, preampDb: -1, bands: [-2, -2, -1, 1, 4, 5, 4, 2, 0, -1]),
        EqualizerPreset(id: "eq-acoustic", name: "Acoustic", isBuiltIn: true, preampDb: 0, bands: [4, 3, 2, 1, 2, 2, 3, 4, 3, 2]),
        EqualizerPreset(id: "eq-electronic", name: "Electronic", isBuiltIn: true, preampDb: -2, bands: [5, 4, 1, 0, -2, 1, 2, 4, 5, 5]),
        EqualizerPreset(id: "eq-classical", name: "Classical", isBuiltIn: true, preampDb: 0, bands: [4, 3, 2, 1, -1, -1, 0, 2, 3, 4]),
        EqualizerPreset(id: "eq-jazz", name: "Jazz", isBuiltIn: true, preampDb: 0, bands: [3, 2, 1, 2, -1, -1, 0, 2, 3, 4]),
        EqualizerPreset(id: "eq-hip-hop", name: "Hip-Hop", isBuiltIn: true, preampDb: -2, bands: [5, 4, 2, 1, -1, -1, 1, 2, 3, 4]),
        EqualizerPreset(id: "eq-rock", name: "Rock", isBuiltIn: true, preampDb: -1, bands: [4, 3, 1, -1, -1, 1, 3, 4, 4, 3]),
        EqualizerPreset(id: "eq-pop", name: "Pop", isBuiltIn: true, preampDb: -1, bands: [-1, 2, 4, 4, 2, 0, -1, 1, 2, 3]),
        EqualizerPreset(id: "eq-dance", name: "Dance", isBuiltIn: true, preampDb: -2, bands: [6, 5, 2, 0, 1, 3, 4, 3, 2, 1]),
        EqualizerPreset(id: "eq-podcast", name: "Podcast", isBuiltIn: true, preampDb: 0, bands: [-4, -3, -1, 2, 4, 5, 4, 2, -1, -3]),
        EqualizerPreset(id: "eq-late-night", name: "Late Night", isBuiltIn: true, preampDb: -2, bands: [3, 2, 1, 0, 1, 2, 2, 1, 0, -1]),
    ]
}

/** Persisted playback queue and position for restoring a session across launches. */
public struct PlaybackSessionState: Codable, Hashable, Sendable {
    public var queue: [Song]
    public var index: Int
    public var position: Double
    public var shuffled: Bool
    public var repeatMode: String
    public var savedAt: Date
    /**
     * The full queue bookkeeping (hand-queued songs, the unshuffled order).
     * Absent from sessions saved before it existed; those restore from the fields above.
     */
    public var queueState: QueueState?

    public init(
        queue: [Song],
        index: Int,
        position: Double,
        shuffled: Bool,
        repeatMode: String,
        savedAt: Date = Date(),
        queueState: QueueState? = nil
    ) {
        self.queue = queue
        self.index = index
        self.position = position
        self.shuffled = shuffled
        self.repeatMode = repeatMode
        self.savedAt = savedAt
        self.queueState = queueState
    }

    private enum CodingKeys: String, CodingKey {
        case queue, index, position, shuffled, repeatMode, savedAt, queueState
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        queue = try c.decode([Song].self, forKey: .queue)
        index = try c.decode(Int.self, forKey: .index)
        position = try c.decode(Double.self, forKey: .position)
        shuffled = try c.decode(Bool.self, forKey: .shuffled)
        repeatMode = try c.decode(String.self, forKey: .repeatMode)
        savedAt = try c.decode(Date.self, forKey: .savedAt)
        // A queue state that fails to decode shouldn't lose the rest of the session.
        queueState = (try? c.decodeIfPresent(QueueState.self, forKey: .queueState)) ?? nil
    }

    /**
     * The queue to restore: the saved queue state when it matches the saved
     * song list, otherwise one rebuilt from the plain fields.
     */
    public var restoredQueue: QueueState {
        if let queueState, queueState.songs.map(\.videoId) == queue.map(\.videoId), !queueState.isEmpty {
            return queueState
        }
        return QueueState(songs: queue, index: index, shuffled: shuffled)
    }
}

/** An album or YouTube Music playlist kept in the library with the heart on its page. */
public struct SavedCollection: Codable, Hashable, Identifiable, Sendable {
    public var browseId: String
    public var title: String
    public var subtitle: String
    public var thumbnailUrl: String?
    public var savedAt: Date

    public var id: String { browseId }

    public init(browseId: String, title: String, subtitle: String, thumbnailUrl: String?, savedAt: Date = Date()) {
        self.browseId = browseId
        self.title = title
        self.subtitle = subtitle
        self.thumbnailUrl = thumbnailUrl
        self.savedAt = savedAt
    }
}

/** A song saved for listening offline: its file sits in the downloads folder under [fileName]. */
public struct DownloadedSong: Codable, Hashable, Identifiable, Sendable {
    public var song: Song
    public var fileName: String
    public var bytes: Int64
    public var loudnessDb: Double?
    public var savedAt: Date

    public var id: String { song.videoId }

    public init(song: Song, fileName: String, bytes: Int64, loudnessDb: Double?, savedAt: Date = Date()) {
        self.song = song
        self.fileName = fileName
        self.bytes = bytes
        self.loudnessDb = loudnessDb
        self.savedAt = savedAt
    }
}
