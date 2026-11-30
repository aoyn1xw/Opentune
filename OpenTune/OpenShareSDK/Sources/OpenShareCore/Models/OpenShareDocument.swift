import Foundation

/**
 * The `.openshare` document: UTF-8 JSON with a versioned schema (see `Documentation/FileFormats.md`).
 *
 * A document never contains credentials, tokens or audio; it is playlist metadata only.
 * Readers ignore keys they don't know, and fields added in later schema versions are optional,
 * so older and newer versions of the SDK can exchange documents.
 */
public struct OpenShareDocument: Codable, Hashable, Sendable {
    /** The value of `format` in every OpenShare document. */
    public static let formatName = "OpenShare"
    /** The schema version this SDK writes. */
    public static let currentSchemaVersion = 1
    public static let fileExtension = "openshare"
    /** Uniform Type Identifier exported for `.openshare` files; conforms to `public.json`. */
    public static let typeIdentifier = "org.openshare.playlist"
    public static let mimeType = "application/vnd.openshare+json"

    public var format: String
    public var schemaVersion: Int
    /** Name and version of the software that wrote the document, e.g. "OpenShareSDK/1.0". */
    public var generator: String?
    public var exportedAt: Date
    public var playlist: OpenSharePlaylist
    /** What happened when this playlist was transferred, when the document records one. */
    public var transfer: OpenShareTransferRecord?
    /** Checksum of the playlist, to detect accidental corruption. Not a signature. */
    public var integrity: OpenShareIntegrity?

    public init(
        playlist: OpenSharePlaylist, exportedAt: Date = Date(), generator: String? = OpenShareDocument.defaultGenerator,
        transfer: OpenShareTransferRecord? = nil, integrity: OpenShareIntegrity? = nil,
        schemaVersion: Int = OpenShareDocument.currentSchemaVersion
    ) {
        self.format = OpenShareDocument.formatName
        self.schemaVersion = schemaVersion
        self.generator = generator
        self.exportedAt = exportedAt
        self.playlist = playlist
        self.transfer = transfer
        self.integrity = integrity
    }

    public static let defaultGenerator = "OpenShareSDK/\(OpenShareSDKInfo.version)"
}

public enum OpenShareSDKInfo {
    public static let version = "1.0.0"
}

/** A digest of the document's playlist. */
public struct OpenShareIntegrity: Codable, Hashable, Sendable {
    /** Always "sha256" in schema version 1. */
    public var algorithm: String
    /** Lowercase hex digest of the canonical playlist encoding (see `OpenShareDocumentIntegrity`). */
    public var digest: String

    public init(algorithm: String = "sha256", digest: String) {
        self.algorithm = algorithm
        self.digest = digest
    }
}

/** A transfer's outcome as recorded inside a document: where it went and which tracks didn't make it. */
public struct OpenShareTransferRecord: Codable, Hashable, Sendable {
    public var transferID: String
    /** The destination application's name, e.g. "OpenTune". */
    public var destination: String
    public var destinationPlaylistID: String?
    public var destinationPlaylistName: String?
    public var completedAt: Date?
    /** `OpenShareTransferOutcome.rawValue`. */
    public var outcome: String?
    /** `OpenShareTrack.id`s that were committed to the destination playlist. */
    public var transferredTrackIDs: [String]
    public var unmatched: [OpenShareUnmatchedRecord]

    public init(
        transferID: String, destination: String, destinationPlaylistID: String? = nil,
        destinationPlaylistName: String? = nil, completedAt: Date? = nil, outcome: String? = nil,
        transferredTrackIDs: [String] = [], unmatched: [OpenShareUnmatchedRecord] = []
    ) {
        self.transferID = transferID
        self.destination = destination
        self.destinationPlaylistID = destinationPlaylistID
        self.destinationPlaylistName = destinationPlaylistName
        self.completedAt = completedAt
        self.outcome = outcome
        self.transferredTrackIDs = transferredTrackIDs
        self.unmatched = unmatched
    }
}

public struct OpenShareUnmatchedRecord: Codable, Hashable, Sendable {
    /** `OpenShareTrack.id` of the track that wasn't transferred. */
    public var trackID: String
    /** `OpenShareTrackFailure.Reason.rawValue`. */
    public var reason: String
    public var message: String?

    public init(trackID: String, reason: String, message: String? = nil) {
        self.trackID = trackID
        self.reason = reason
        self.message = message
    }
}
