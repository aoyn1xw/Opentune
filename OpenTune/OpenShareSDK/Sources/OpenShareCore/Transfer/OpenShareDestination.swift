import Foundation

// The destination side of OpenShare: the consuming application implements
// `OpenShareDestination` over its own catalog search, library and persistence.
// The SDK decides when each operation happens; the adapter only performs it.

/** The destination application, as named in the UI, documents and reports. */
public struct OpenShareDestinationIdentity: Codable, Hashable, Sendable {
    /** A stable identifier, e.g. the bundle identifier. */
    public var id: String
    /** The name users know the application by, e.g. "OpenTune". */
    public var displayName: String

    public init(id: String, displayName: String) {
        self.id = id
        self.displayName = displayName
    }
}

/** What the destination supports. The SDK adapts instead of calling unsupported operations. */
public struct OpenShareDestinationCapabilities: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /** `createPlaylist` stores `OpenSharePlaylistCreationRequest.artwork`. */
    public static let playlistArtwork = OpenShareDestinationCapabilities(rawValue: 1 << 0)
    public static let playlistDescriptions = OpenShareDestinationCapabilities(rawValue: 1 << 1)
    /** `deletePlaylist` is implemented, so a failed or cancelled transfer can be rolled back. */
    public static let rollback = OpenShareDestinationCapabilities(rawValue: 1 << 2)
    /** A playlist may contain the same track more than once. Without it, repeats are reported as errors rather than dropped silently. */
    public static let duplicateTracks = OpenShareDestinationCapabilities(rawValue: 1 << 3)

    public static let all: OpenShareDestinationCapabilities = [.playlistArtwork, .playlistDescriptions, .rollback, .duplicateTracks]
}

/** A playlist in the destination application. */
public struct OpenShareDestinationPlaylist: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /** The transfer that created this playlist, when the destination recorded it; recovery adopts a playlist by this, never by name. */
    public var transferID: String?

    public init(id: String, name: String, transferID: String? = nil) {
        self.id = id
        self.name = name
        self.transferID = transferID
    }
}

/** Playlist cover image data chosen by the user or downloaded from the source. */
public struct OpenSharePlaylistArtwork: Hashable, Sendable {
    /**
     * Encoded image data (JPEG or PNG). Images the user picked are scaled by the official UI to at most
     * `OpenShareLimits.maxArtworkDimension` on the longest edge; source covers arrive as the provider serves them.
     */
    public var imageData: Data
    /** Where the image came from; the SDK sets it when it builds the artwork. */
    package var origin: Origin

    package enum Origin: String, Codable, Hashable, Sendable {
        /** The source playlist's own cover. */
        case source
        /** An image the user picked. */
        case custom
    }

    package init(imageData: Data, origin: Origin) {
        self.imageData = imageData
        self.origin = origin
    }
}

/** Everything the destination needs to create the playlist. */
public struct OpenSharePlaylistCreationRequest: Hashable, Sendable {
    /** The transfer this playlist belongs to; the same value on every retry of the same transfer. */
    public var transferID: String
    /** The final name: the user's choice, or the source playlist's title, made unique per the conflict policy. */
    public var name: String
    public var description: String?
    public var artwork: OpenSharePlaylistArtwork?
    public var source: OpenShareSource

    /** Built by the engine when it is time to create the playlist; adapters only read it. */
    package init(transferID: String, name: String, description: String? = nil, artwork: OpenSharePlaylistArtwork? = nil, source: OpenShareSource) {
        self.transferID = transferID
        self.name = name
        self.description = description
        self.artwork = artwork
        self.source = source
    }
}

/**
 * The consuming application's catalog and library.
 *
 * Call order during a transfer: `searchCatalog` (concurrently, bounded) → `playlists` and
 * `createPlaylist` once, when the first track is ready → `insert` for runs of matched tracks in
 * source order → `trackIDs(inPlaylist:)` and `commit` at the end. `deletePlaylist` is called only
 * to roll back a playlist this transfer created.
 *
 * Throw `OpenShareError` (or any `Error`; it is wrapped) to report failures. Methods may be
 * called from any task; hop to your own actor inside the adapter.
 */
public protocol OpenShareDestination: OpenShareCatalogSearchProvider {
    var identity: OpenShareDestinationIdentity { get }
    var capabilities: OpenShareDestinationCapabilities { get }

    /** The user's existing playlists, to avoid name conflicts and to recognise an interrupted creation. */
    func playlists() async throws -> [OpenShareDestinationPlaylist]

    /**
     * Creates an empty playlist and persists it. Called at most once per transfer.
     * Record `request.transferID` on the created playlist when the destination can: if the
     * process dies inside this call, recovery recognises the playlist by that id instead of
     * guessing by name, and a playlist that merely shares the name is never adopted.
     */
    func createPlaylist(_ request: OpenSharePlaylistCreationRequest) async throws -> OpenShareDestinationPlaylist

    /**
     * Inserts [tracks], in the given order, so the first lands at [index] in the playlist, and persists the change.
     * Either all tracks are inserted or the method throws and none are (the SDK then retries them one by one
     * to isolate the failing track).
     */
    func insert(_ tracks: [OpenShareCatalogTrack], at index: Int, intoPlaylist playlistID: String) async throws

    /** The catalog track ids currently in the playlist, in order; the SDK reconciles its reported states against this. */
    func trackIDs(inPlaylist playlistID: String) async throws -> [String]

    /** Deletes a playlist this transfer created. Only called when `capabilities` contains `.rollback`. */
    func deletePlaylist(id: String) async throws

    /** Called once after the last insertion, for adapters that batch persistence or refresh derived state. */
    func commit(playlistID: String) async throws
}

public extension OpenShareDestination {
    var capabilities: OpenShareDestinationCapabilities { [.duplicateTracks] }

    func deletePlaylist(id: String) async throws {
        throw OpenShareError.destination("\(identity.displayName) can't remove playlists created by a transfer.")
    }

    func commit(playlistID: String) async throws {}
}
