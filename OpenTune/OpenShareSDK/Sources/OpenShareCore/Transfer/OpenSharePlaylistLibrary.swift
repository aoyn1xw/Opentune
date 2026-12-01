import Foundation

public struct OpenShareLibraryPlaylist: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var description: String?
    public var trackCount: Int
    public var artwork: OpenShareArtwork?
    public var modifiedAt: Date?

    public init(
        id: String, name: String, description: String? = nil, trackCount: Int, artwork: OpenShareArtwork? = nil,
        modifiedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.trackCount = trackCount
        self.artwork = artwork
        self.modifiedAt = modifiedAt
    }
}

public struct OpenShareLibraryPlaylistContents: Hashable, Sendable {
    public var playlist: OpenSharePlaylist
    public var catalogTracks: [OpenShareCatalogTrack]

    public init(playlist: OpenSharePlaylist, catalogTracks: [OpenShareCatalogTrack]) {
        self.playlist = playlist
        self.catalogTracks = catalogTracks
    }
}

public struct OpenSharePlaylistUpdate: Hashable, Sendable {
    public var name: String?
    public var description: String?
    public var updatesDescription: Bool
    public var artwork: OpenSharePlaylistArtwork?

    public init(name: String? = nil, description: String? = nil, updatesDescription: Bool = false, artwork: OpenSharePlaylistArtwork? = nil) {
        self.name = name
        self.description = description
        self.updatesDescription = updatesDescription
        self.artwork = artwork
    }

    public var isEmpty: Bool { name == nil && !updatesDescription && artwork == nil }
}

public protocol OpenSharePlaylistLibrary: OpenShareDestination {
    func libraryPlaylists() async throws -> [OpenShareLibraryPlaylist]

    func libraryPlaylist(id: String) async throws -> OpenShareLibraryPlaylistContents

    func replaceTracks(inPlaylist playlistID: String, with tracks: [OpenShareCatalogTrack]) async throws

    func updatePlaylist(id: String, _ update: OpenSharePlaylistUpdate) async throws
}

public extension OpenSharePlaylistLibrary {
    func replaceTracks(inPlaylist playlistID: String, with tracks: [OpenShareCatalogTrack]) async throws {
        throw OpenShareError.unsupportedOperation("\(identity.displayName) doesn't let Open Share reorder or remove songs in a playlist.")
    }

    func updatePlaylist(id: String, _ update: OpenSharePlaylistUpdate) async throws {
        throw OpenShareError.unsupportedOperation("\(identity.displayName) doesn't let Open Share change playlist details.")
    }
}

public extension OpenShareDestination {
    var playlistLibrary: (any OpenSharePlaylistLibrary)? { self as? any OpenSharePlaylistLibrary }

    func requirePlaylistLibrary() throws -> any OpenSharePlaylistLibrary {
        guard let library = playlistLibrary else {
            throw OpenShareError.unsupportedOperation("\(identity.displayName) doesn't share its playlists with Open Share.")
        }
        return library
    }
}

public extension OpenSharePlaylistArtwork {
    static func custom(_ imageData: Data) -> OpenSharePlaylistArtwork {
        OpenSharePlaylistArtwork(imageData: imageData, origin: .custom)
    }

    var isCustom: Bool { origin == .custom }
}
