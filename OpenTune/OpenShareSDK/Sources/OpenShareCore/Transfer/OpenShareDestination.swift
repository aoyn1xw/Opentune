import Foundation

public struct OpenShareDestinationIdentity: Codable, Hashable, Sendable {
    public var id: String
    public var displayName: String

    public init(id: String, displayName: String) {
        self.id = id
        self.displayName = displayName
    }
}

public struct OpenShareDestinationCapabilities: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let playlistArtwork = OpenShareDestinationCapabilities(rawValue: 1 << 0)
    public static let playlistDescriptions = OpenShareDestinationCapabilities(rawValue: 1 << 1)
    public static let rollback = OpenShareDestinationCapabilities(rawValue: 1 << 2)
    public static let duplicateTracks = OpenShareDestinationCapabilities(rawValue: 1 << 3)

    public static let all: OpenShareDestinationCapabilities = [.playlistArtwork, .playlistDescriptions, .rollback, .duplicateTracks]
}

public struct OpenShareDestinationPlaylist: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var transferID: String?

    public init(id: String, name: String, transferID: String? = nil) {
        self.id = id
        self.name = name
        self.transferID = transferID
    }
}

public struct OpenSharePlaylistArtwork: Hashable, Sendable {
    public var imageData: Data
    package var origin: Origin

    package enum Origin: String, Codable, Hashable, Sendable {
        case source
        case custom
    }

    package init(imageData: Data, origin: Origin) {
        self.imageData = imageData
        self.origin = origin
    }
}

public struct OpenSharePlaylistCreationRequest: Hashable, Sendable {
    public var transferID: String
    public var name: String
    public var description: String?
    public var artwork: OpenSharePlaylistArtwork?
    public var source: OpenShareSource

    package init(transferID: String, name: String, description: String? = nil, artwork: OpenSharePlaylistArtwork? = nil, source: OpenShareSource) {
        self.transferID = transferID
        self.name = name
        self.description = description
        self.artwork = artwork
        self.source = source
    }
}

public protocol OpenShareDestination: OpenShareCatalogSearchProvider {
    var identity: OpenShareDestinationIdentity { get }
    var capabilities: OpenShareDestinationCapabilities { get }

    func playlists() async throws -> [OpenShareDestinationPlaylist]

    func createPlaylist(_ request: OpenSharePlaylistCreationRequest) async throws -> OpenShareDestinationPlaylist

    func insert(_ tracks: [OpenShareCatalogTrack], at index: Int, intoPlaylist playlistID: String) async throws

    func trackIDs(inPlaylist playlistID: String) async throws -> [String]

    func deletePlaylist(id: String) async throws

    func commit(playlistID: String) async throws
}

public extension OpenShareDestination {
    var capabilities: OpenShareDestinationCapabilities { [.duplicateTracks] }

    func deletePlaylist(id: String) async throws {
        throw OpenShareError.destination("\(identity.displayName) can't remove playlists created by a transfer.")
    }

    func commit(playlistID: String) async throws {}
}
