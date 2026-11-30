import Foundation
import OpenShare
import OpenTuneCore

/**
 * OpenTune as an OpenShare destination. The SDK decides what happens and when; this adapter only
 * performs it with OpenTune's own services:
 *
 * - catalog search → `MusicCatalogSearch`, the service behind the Search tab;
 * - playlists → `Library` (and through it `LibraryStore`, which persists every change).
 *
 * Nothing here keeps a second copy of the library.
 */
final class OpenTuneDestinationAdapter: OpenShareDestination {
    let identity = OpenShareDestinationIdentity(id: "com.opentune.ios", displayName: "OpenTune")
    /** Covers, descriptions and repeated songs are all stored; a playlist a transfer created can be removed again. */
    let capabilities: OpenShareDestinationCapabilities = .all

    private let library: Library
    private let search: MusicCatalogSearch

    init(library: Library, search: MusicCatalogSearch = .shared) {
        self.library = library
        self.search = search
    }

    // MARK: Catalog

    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack] {
        do {
            return try await search.songs(query.text).prefix(query.limit).map(Self.catalogTrack)
        } catch let failure as Innertube.Failure {
            throw Self.error(for: failure)
        }
    }

    /** A catalog song as OpenShare sees it. The song itself rides along as the payload, so inserting needs no second lookup. */
    static func catalogTrack(_ song: Song) -> OpenShareCatalogTrack {
        let duration = song.durationMs
        return OpenShareCatalogTrack(
            id: song.videoId,
            title: song.title,
            artists: OpenShareTrackNormalizer.splitArtists(song.artist),
            album: song.albumName,
            durationMs: duration > 0 ? duration : nil,
            isExplicit: song.isExplicit,
            artworkURL: song.thumbnailUrl.flatMap(URL.init(string:)),
            // A music-video upload rather than the catalogue recording: never accepted as an exact match.
            isUnofficial: song.isVideo,
            payload: try? JSONEncoder().encode(song)
        )
    }

    static func song(from track: OpenShareCatalogTrack) throws -> Song {
        guard let payload = track.payload, let song = try? JSONDecoder().decode(Song.self, from: payload), song.videoId == track.id else {
            throw OpenShareError.destination("OpenTune couldn't read the matched song “\(track.title)”.")
        }
        return song
    }

    static func error(for failure: Innertube.Failure) -> OpenShareError {
        switch failure {
        case let .rateLimited(seconds): return .rateLimited(retryAfterSeconds: seconds)
        case let .badResponse(code): return .network("The music catalog answered with an error (\(code)).")
        case .unplayable, .noStream: return .network("The music catalog couldn't be searched.")
        }
    }

    // MARK: Playlists

    /** Where `Library` keeps library.json; the disk checks read the same file the store writes. */
    private static var libraryDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("OpenTune", isDirectory: true)
    }

    func playlists() async throws -> [OpenShareDestinationPlaylist] {
        await MainActor.run {
            library.playlists.map { playlist in
                OpenShareDestinationPlaylist(id: playlist.id, name: playlist.name, transferID: playlist.transferID)
            }
        }
    }

    func createPlaylist(_ request: OpenSharePlaylistCreationRequest) async throws -> OpenShareDestinationPlaylist {
        try await MainActor.run {
            let id = library.createImportedPlaylist(
                name: request.name, description: request.description, songs: [], folderName: nil,
                transferID: request.transferID
            )
            guard let created = library.playlist(id) else {
                throw OpenShareError.destination("OpenTune couldn't create the playlist.")
            }
            // The playlist must be on disk, not just in memory, before the engine may call it created.
            guard let directory = Self.libraryDirectory,
                  LibraryStore.persistedSongIDs(forPlaylist: created.id, in: directory) != nil else {
                throw OpenShareError.destination("OpenTune couldn't save the playlist.")
            }
            if let artwork = request.artwork {
                // A cover that can't be stored isn't worth failing the transfer for: the playlist shows its songs' covers.
                try? library.setPlaylistArtwork(id, imageData: artwork.imageData)
            }
            return OpenShareDestinationPlaylist(id: created.id, name: created.name, transferID: request.transferID)
        }
    }

    func insert(_ tracks: [OpenShareCatalogTrack], at index: Int, intoPlaylist playlistID: String) async throws {
        let songs = try tracks.map(Self.song)
        try await MainActor.run {
            guard let playlist = library.playlist(playlistID) else {
                throw OpenShareError.destination("The playlist was removed from OpenTune during the transfer.")
            }
            guard index >= 0, index <= playlist.songs.count else {
                throw OpenShareError.destination("The playlist changed in OpenTune during the transfer.")
            }
            var updated = playlist.songs
            updated.insert(contentsOf: songs, at: index)
            // One store write and one library refresh per batch, repeats kept as given.
            library.setSongs(updated, forPlaylist: playlistID)
            // Done means on disk: re-read the file and compare the whole list, instead of
            // trusting the in-memory library (a failed store write looks identical there).
            guard let directory = Self.libraryDirectory,
                  LibraryStore.persistedSongIDs(forPlaylist: playlistID, in: directory) == updated.map(\.videoId) else {
                throw OpenShareError.destination("OpenTune couldn't save the songs to the playlist.")
            }
        }
    }

    func trackIDs(inPlaylist playlistID: String) async throws -> [String] {
        try await MainActor.run {
            guard let playlist = library.playlist(playlistID) else {
                throw OpenShareError.destination("The playlist is no longer in OpenTune.")
            }
            return playlist.songs.map(\.videoId)
        }
    }

    func deletePlaylist(id: String) async throws {
        await MainActor.run {
            library.deletePlaylist(id)
        }
    }
}

