import Foundation
import OpenShare
import OpenTuneCore

final class OpenTuneDestinationAdapter: OpenShareDestination, OpenSharePagedCatalogSearchProvider {
    let identity = OpenShareDestinationIdentity(id: "com.opentune.ios", displayName: "OpenTune")
    let capabilities: OpenShareDestinationCapabilities = .all

    private let library: Library
    private let search: MusicCatalogSearch
    private static let songCacheLock = NSLock()
    private nonisolated(unsafe) static var decodedSongCache: [String: Song] = [:]

    init(library: Library, search: MusicCatalogSearch = .shared) {
        self.library = library
        self.search = search
    }

    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack] {
        try await searchCatalogPage(query, continuation: nil).tracks
    }

    func searchCatalogPage(_ query: OpenShareCatalogQuery, continuation: String?) async throws -> OpenShareCatalogPage {
        do {
            switch query.kind {
            case .isrc:
                return OpenShareCatalogPage(tracks: [], continuation: nil)
            case .text, .titleArtistAlbum:
                if let continuation {
                    let (results, next) = try await search.more(continuation, retry: .none)
                    return OpenShareCatalogPage(
                        tracks: Array(MusicCatalogSearch.songs(from: results).prefix(query.limit)).map(Self.catalogTrack),
                        continuation: next
                    )
                }
                let (results, next) = try await search.page(query.text, params: MusicCatalogSearch.songsParams, retry: .none)
                let songs = MusicCatalogSearch.songs(from: results)
                return OpenShareCatalogPage(
                    tracks: Array(songs.prefix(query.limit)).map(Self.catalogTrack), continuation: next
                )
            }
        } catch let failure as Innertube.Failure {
            throw Self.error(for: failure)
        }
    }

    static func catalogTrack(_ song: Song) -> OpenShareCatalogTrack {
        songCacheLock.withLock {
            if decodedSongCache.count >= 4_096 {
                decodedSongCache.removeAll(keepingCapacity: true)
            }
            decodedSongCache[song.videoId] = song
        }
        let duration = song.durationMs
        return OpenShareCatalogTrack(
            id: song.videoId,
            title: song.title,
            artists: OpenShareTrackNormalizer.splitArtists(song.artist),
            album: song.albumName,
            durationMs: duration > 0 ? duration : nil,
            isExplicit: song.isExplicit,
            artworkURL: song.thumbnailUrl.flatMap(URL.init(string:)),
            isUnofficial: song.isVideo,
            payload: try? JSONEncoder().encode(song)
        )
    }

    static func song(from track: OpenShareCatalogTrack) throws -> Song {
        if let cached = songCacheLock.withLock({ decodedSongCache[track.id] }) {
            return cached
        }
        guard let payload = track.payload, let song = try? JSONDecoder().decode(Song.self, from: payload), song.videoId == track.id else {
            throw OpenShareError.destination("OpenTune couldn't read the matched song “\(track.title)”.")
        }
        songCacheLock.withLock {
            if decodedSongCache.count >= 4_096 {
                decodedSongCache.removeAll(keepingCapacity: true)
            }
            decodedSongCache[track.id] = song
        }
        return song
    }

    func verifyRecording(source: OpenShareTrack, candidate: OpenShareCatalogTrack) -> OpenShareRecordingVerification? {
        let sourceMetadata = Self.recordingMetadata(from: source)
        let candidateMetadata: RecordingMetadata
        if let song = try? Self.song(from: candidate) {
            candidateMetadata = RecordingMetadata(song: song)
        } else {
            candidateMetadata = Self.recordingMetadata(from: candidate)
        }
        let verification = RecordingMetadataVerifier.verify(sourceMetadata, candidate: candidateMetadata)
        let verdict: OpenShareRecordingVerification.Verdict
        switch verification.verdict {
        case .sameRecording: verdict = .sameRecording
        case .differentRecording: verdict = .differentRecording
        case .unverifiable: verdict = .unverifiable
        case .unsupported: verdict = .unsupported
        }
        return OpenShareRecordingVerification(verdict: verdict, reasons: verification.reasons)
    }

    private static func recordingMetadata(from track: OpenShareTrack) -> RecordingMetadata {
        RecordingMetadata(
            sourceId: track.id,
            title: track.title,
            artists: track.artists.map(\.name),
            album: track.album?.title,
            durationMs: track.durationMs,
            isrc: track.isrc,
            isExplicit: track.isExplicit,
            isVideo: false,
            isUnofficial: false,
            discNumber: track.discNumber,
            trackNumber: track.trackNumber,
            releaseYear: releaseYear(from: track.releaseDate ?? track.album?.releaseDate),
            recordingVersion: track.recordingVersion.flatMap { $0.isEmpty ? nil : RecordingVersion(rawValue: $0.rawValue) }
        )
    }

    private static func recordingMetadata(from track: OpenShareCatalogTrack) -> RecordingMetadata {
        RecordingMetadata(
            sourceId: track.id,
            title: track.title,
            artists: track.artists,
            album: track.album,
            durationMs: track.durationMs,
            isrc: track.isrc,
            isExplicit: track.isExplicit,
            isVideo: false,
            isUnofficial: track.isUnofficial,
            discNumber: track.discNumber,
            trackNumber: track.trackNumber,
            releaseYear: releaseYear(from: track.releaseDate)
        )
    }

    private static func releaseYear(from releaseDate: String?) -> Int? {
        guard let releaseDate, releaseDate.count >= 4, let year = Int(releaseDate.prefix(4)) else { return nil }
        return year
    }

    static func error(for failure: Innertube.Failure) -> OpenShareError {
        switch failure {
        case let .rateLimited(seconds): return .rateLimited(retryAfterSeconds: seconds)
        case let .badResponse(code): return .network("The music catalog answered with an error (\(code)).")
        case .unplayable, .noStream: return .network("The music catalog couldn't be searched.")
        }
    }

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
            guard let directory = Self.libraryDirectory,
                  LibraryStore.persistedSongIDs(forPlaylist: created.id, in: directory) != nil else {
                throw OpenShareError.destination("OpenTune couldn't save the playlist.")
            }
            if let artwork = request.artwork {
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
            library.setSongs(updated, forPlaylist: playlistID)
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
