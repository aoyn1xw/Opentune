import Foundation

// OpenTune Transfer: the interfaces between stages. Providers produce
// `SourcePlaylist`s; the matcher turns `SourceTrack`s into `TrackMatchResult`s
// against an OpenTune catalog; the coordinator checkpoints sessions and writes
// to the library through `TransferLibraryWriting`.

/** A source of playlists (Apple Music, Spotify, a parsed file, a resolved link…). */
public protocol TransferSourceProvider: Sendable {
    var id: TransferProviderID { get }
    /** Current availability and account state; cheap, no network unless needed. */
    func descriptor() async -> TransferProviderDescriptor
    /** Everything the user could choose to import. Tracks may be nil (loaded later). */
    func playlists() async throws -> [SourcePlaylist]
    /** All tracks of [playlist] in source order, following pagination to the end. */
    func tracks(for playlist: SourcePlaylist) async throws -> [SourceTrack]
}

/** OpenTune's catalog as the matcher sees it (YouTube Music search in production). */
public protocol TransferCatalog: Sendable {
    /** Catalog songs for a free-text query, best first. Throws on network failure. */
    func searchSongs(_ query: String) async throws -> [Song]
}

/** Known OpenTune songs keyed by recording id, for ISRC matches (e.g. earlier validated matches). */
public protocol TransferMatchMemory: Sendable {
    func song(forISRC isrc: String) async -> Song?
    func song(forProvider provider: String, id: String) async -> Song?
    func remember(_ song: Song, for track: SourceTrack) async
}

/** Matches one source track; implemented by `TrackMatchingEngine`. */
public protocol TrackMatching: Sendable {
    func match(_ track: SourceTrack) async throws -> TrackMatchResult
}

/**
 * The library operations an import needs. The app's `Library` conforms on the
 * main actor; tests use an in-memory implementation.
 */
@MainActor
public protocol TransferLibraryWriting: AnyObject, Sendable {
    var allPlaylists: [LocalPlaylist] { get }
    func playlist(withID id: String) -> LocalPlaylist?
    /** Creates a playlist with exactly [songs] (duplicates kept as given). Returns its id. */
    func createImportedPlaylist(name: String, description: String?, songs: [Song], folderName: String?) -> String
    /** Sets a playlist's full song list (duplicates kept as given). */
    func setSongs(_ songs: [Song], forPlaylist id: String)
    func deleteImportedPlaylist(id: String)
    func isLiked(_ song: Song) -> Bool
    func setLiked(_ liked: Bool, song: Song)
}

/** Live updates from a running transfer. */
public enum TransferEvent: Sendable {
    case progress(sessionID: String, TransferProgress)
    case sessionUpdated(TransferSession)
    case finished(TransferSession)
}

/** Parsed contents of a playlist file or a pasted text block. */
public struct ParsedImport: Sendable, Hashable {
    public var format: TransferFileFormat
    public var playlists: [SourcePlaylist]
    /** Non-fatal problems, e.g. "Skipped 3 malformed rows (lines 14, 20, 31)". */
    public var warnings: [String]
    /** For CSV: the header row and the mapping that was applied (auto-detected or given). */
    public var csvHeader: [String]?
    public var csvMapping: CSVColumnMapping?
    /** Lines whose title/artist split was a guess (TXT); the UI lets the user swap them. */
    public var ambiguousTrackIDs: Set<String>

    public init(
        format: TransferFileFormat, playlists: [SourcePlaylist], warnings: [String] = [],
        csvHeader: [String]? = nil, csvMapping: CSVColumnMapping? = nil, ambiguousTrackIDs: Set<String> = []
    ) {
        self.format = format
        self.playlists = playlists
        self.warnings = warnings
        self.csvHeader = csvHeader
        self.csvMapping = csvMapping
        self.ambiguousTrackIDs = ambiguousTrackIDs
    }
}

public enum TransferFileFormat: String, Codable, Hashable, Sendable, CaseIterable {
    case csv, json, text, m3u, pls, xspf, appleMusicXML, spotifyExport, zipArchive
}

/** Which CSV column holds which field; nil fields are absent. Indices are 0-based. */
public struct CSVColumnMapping: Codable, Hashable, Sendable {
    public var title: Int?
    public var artist: Int?
    public var album: Int?
    public var duration: Int?
    public var isrc: Int?
    public var playlist: Int?
    public var releaseDate: Int?
    public var sourceIdentifier: Int?

    public init(
        title: Int? = nil, artist: Int? = nil, album: Int? = nil, duration: Int? = nil, isrc: Int? = nil,
        playlist: Int? = nil, releaseDate: Int? = nil, sourceIdentifier: Int? = nil
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.isrc = isrc
        self.playlist = playlist
        self.releaseDate = releaseDate
        self.sourceIdentifier = sourceIdentifier
    }

    public var isUsable: Bool { title != nil }
}

/** Limits that protect against oversized or hostile inputs. */
public enum TransferLimits {
    /** Largest single playlist file read into memory. */
    public static let maxFileBytes: Int64 = 50 * 1024 * 1024
    /** Largest archive accepted (Spotify exports are typically a few MB to a few hundred MB). */
    public static let maxArchiveBytes: Int64 = 512 * 1024 * 1024
    /** Largest total uncompressed size read out of an archive (zip-bomb guard). */
    public static let maxUncompressedArchiveBytes: Int64 = 256 * 1024 * 1024
    /** Most entries examined in an archive. */
    public static let maxArchiveEntries = 10_000
    /** Most tracks in one imported playlist. */
    public static let maxTracksPerPlaylist = 20_000
    /** Most playlists in one import. */
    public static let maxPlaylists = 5_000
}
