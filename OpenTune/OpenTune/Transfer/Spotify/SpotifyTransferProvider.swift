import Foundation
import OpenTuneCore

/**
 * Spotify as a transfer source: the user's playlists, Liked Songs and saved
 * albums, read through the Web API with the signed-in account.
 */
struct SpotifyTransferProvider: TransferSourceProvider {
    let id: TransferProviderID = .spotify
    let auth: SpotifyAuthService

    init(auth: SpotifyAuthService) {
        self.auth = auth
    }

    func descriptor() async -> TransferProviderDescriptor {
        await auth.descriptor()
    }

    /** Liked Songs first, then playlists (owned, collaborative, followed), then saved albums (tracks loaded). */
    func playlists() async throws -> [SourcePlaylist] {
        let api = try await auth.authorizedAPI()
        let likedCount = try await api.savedTracksCount()
        var result: [SourcePlaylist] = [
            SourcePlaylist(
                id: SpotifyNormalizer.likedSongsID, providerID: .spotify, kind: .likedSongs, name: "Liked Songs",
                ownerName: await auth.displayName, reportedTrackCount: likedCount
            ),
        ]
        result.append(contentsOf: try await api.playlists())
        result.append(contentsOf: try await api.savedAlbums())
        return result
    }

    func tracks(for playlist: SourcePlaylist) async throws -> [SourceTrack] {
        let api = try await auth.authorizedAPI()
        switch playlist.kind {
        case .likedSongs, .librarySongs:
            return try await api.savedTracks().tracks
        case .album:
            if let tracks = playlist.tracks { return tracks }
            guard let albumID = SpotifyNormalizer.albumID(fromPlaylistID: playlist.id) else {
                throw TransferError.notFound("This album")
            }
            return try await api.albumTracks(albumID: albumID, albumName: playlist.name).tracks
        case .playlist:
            do {
                return try await api.playlistItems(id: playlist.id).tracks
            } catch {
                throw SpotifyConfiguration.mapPlaylistReadError(error, name: playlist.name)
            }
        }
    }
}

/** Link imports can use the provider directly (same as `SpotifyPlaylistLinkLoader`). */
extension SpotifyTransferProvider: SpotifyPlaylistLoading {
    func playlist(id: String) async throws -> SourcePlaylist {
        try await SpotifyPlaylistLinkLoader(auth: auth).playlist(id: id)
    }
}

/**
 * Loads a Spotify playlist from a link or id for link imports. Needs a signed-in
 * Spotify account; when direct Spotify access isn't available in this build it
 * throws `.providerUnavailable` pointing at the Spotify data export.
 */
struct SpotifyPlaylistLinkLoader: Sendable {
    let auth: SpotifyAuthService

    init(auth: SpotifyAuthService) {
        self.auth = auth
    }

    /** The Spotify playlist id in a link (`open.spotify.com/playlist/…`), URI or bare id. */
    static func playlistID(from link: String) -> String? {
        SpotifyLink.playlistID(from: link)
    }

    /** Metadata (name, description, owner, artwork) plus all tracks in order. */
    func playlist(id: String) async throws -> SourcePlaylist {
        let api = try await auth.authorizedAPI()
        var playlist = try await api.playlist(id: id)
        do {
            let list = try await api.playlistItems(id: id)
            playlist.tracks = list.tracks
            if playlist.reportedTrackCount == nil { playlist.reportedTrackCount = list.reportedTotal }
        } catch {
            throw SpotifyConfiguration.mapPlaylistReadError(error, name: playlist.name)
        }
        return playlist
    }

    /** Like `playlist(id:)`, from a pasted link. */
    func playlist(link: String) async throws -> SourcePlaylist {
        guard let id = SpotifyLink.playlistID(from: link) else {
            throw TransferError.unsupportedURL("That doesn't look like a Spotify playlist link.")
        }
        return try await playlist(id: id)
    }
}
