import Foundation

public struct OpenShareDocument: Codable, Hashable, Sendable {
    public static let formatName = "OpenShare"
    public static let currentSchemaVersion = 1
    public static let fileExtension = "openshare"
    public static let typeIdentifier = "org.openshare.playlist"
    public static let mimeType = "application/vnd.openshare+json"

    public var format: String
    public var schemaVersion: Int
    public var generator: String?
    public var exportedAt: Date
    public var playlist: OpenSharePlaylist
    public var transfer: OpenShareTransferRecord?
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
    public static let version = "1.1.0"
    public static let documentSchemaVersion = OpenShareDocument.currentSchemaVersion
    public static let syncStoreSchemaVersion = 1
}

public struct OpenShareIntegrity: Codable, Hashable, Sendable {
    public var algorithm: String
    public var digest: String

    public init(algorithm: String = "sha256", digest: String) {
        self.algorithm = algorithm
        self.digest = digest
    }
}

public struct OpenShareTransferRecord: Codable, Hashable, Sendable {
    public var transferID: String
    public var destination: String
    public var destinationPlaylistID: String?
    public var destinationPlaylistName: String?
    public var completedAt: Date?
    public var outcome: String?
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
    public var trackID: String
    public var reason: String
    public var message: String?

    public init(trackID: String, reason: String, message: String? = nil) {
        self.trackID = trackID
        self.reason = reason
        self.message = message
    }
}
