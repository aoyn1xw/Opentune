import Foundation
import OpenShare
import OpenTuneCore

final class OpenTuneDestinationAdapter: OpenShareDestination, OpenSharePagedCatalogSearchProvider {
    let identity = OpenShareDestinationIdentity(id: "com.opentune.ios", displayName: "OpenTune")
    let capabilities: OpenShareDestinationCapabilities = .all

    fileprivate let library: Library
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

    fileprivate static var libraryDirectory: URL? {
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

extension OpenTuneDestinationAdapter: OpenSharePlaylistLibrary {
    static let libraryProvider = OpenShareProviderID("opentune")

    func libraryPlaylists() async throws -> [OpenShareLibraryPlaylist] {
        await MainActor.run {
            library.playlists.map { playlist in
                OpenShareLibraryPlaylist(
                    id: playlist.id, name: playlist.name, description: playlist.description, trackCount: playlist.songs.count,
                    artwork: Self.artwork(playlist.covers.first), modifiedAt: nil
                )
            }
        }
    }

    func libraryPlaylist(id: String) async throws -> OpenShareLibraryPlaylistContents {
        let playlist = try await MainActor.run {
            guard let playlist = library.playlist(id) else {
                throw OpenShareError.destination("The playlist is no longer in OpenTune.")
            }
            return playlist
        }
        return OpenShareLibraryPlaylistContents(
            playlist: OpenSharePlaylist(
                id: playlist.id, title: playlist.name, description: playlist.description,
                source: OpenShareSource(provider: Self.libraryProvider, playlistID: playlist.id),
                artwork: Self.artwork(playlist.covers.first), createdAt: playlist.createdAt,
                tracks: playlist.songs.enumerated().map { Self.exportTrack($1, position: $0) }
            ),
            catalogTracks: playlist.songs.map(Self.catalogTrack)
        )
    }

    func replaceTracks(inPlaylist playlistID: String, with tracks: [OpenShareCatalogTrack]) async throws {
        let songs = try tracks.map(Self.song)
        try await MainActor.run {
            guard library.playlist(playlistID) != nil else {
                throw OpenShareError.destination("The playlist is no longer in OpenTune.")
            }
            library.setSongs(songs, forPlaylist: playlistID)
            guard library.playlist(playlistID)?.songs.map(\.videoId) == songs.map(\.videoId) else {
                throw OpenShareError.destination("OpenTune couldn't update the playlist.")
            }
        }
        guard let directory = Self.libraryDirectory,
              LibraryStore.persistedSongIDs(forPlaylist: playlistID, in: directory) == songs.map(\.videoId) else {
            throw OpenShareError.destination("OpenTune couldn't save the playlist.")
        }
    }

    func updatePlaylist(id: String, _ update: OpenSharePlaylistUpdate) async throws {
        try await MainActor.run {
            guard library.playlist(id) != nil else {
                throw OpenShareError.destination("The playlist is no longer in OpenTune.")
            }
            if let name = update.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                library.renamePlaylist(id, to: name)
            }
            if update.updatesDescription {
                library.setPlaylistDescription(id, description: update.description)
            }
            if let artwork = update.artwork {
                do {
                    try library.setPlaylistArtwork(id, imageData: artwork.imageData)
                } catch {
                    throw OpenShareError.destination("OpenTune couldn't save the playlist cover.")
                }
            }
        }
    }

    private static func artwork(_ url: String?) -> OpenShareArtwork? {
        guard let url, let parsed = URL(string: url), parsed.scheme == "https" else { return nil }
        return OpenShareArtwork(url: parsed)
    }

    private static func exportTrack(_ song: Song, position: Int) -> OpenShareTrack {
        let duration = song.durationMs
        var metadata: OpenShareMetadata = [:]
        if let genre = song.genre, !genre.isEmpty { metadata["genre"] = .string(genre) }
        if song.isLocalTrack { metadata["importedFile"] = .bool(true) }
        if song.isVideo { metadata["video"] = .bool(true) }
        var identifiers = [OpenShareIdentifier(provider: libraryProvider, value: song.videoId)]
        if let artistId = song.artistId, !artistId.isEmpty {
            identifiers.append(OpenShareIdentifier(provider: OpenShareProviderID("opentune.artist"), value: artistId))
        }
        return OpenShareTrack(
            id: "\(position)-\(song.videoId)",
            title: song.title,
            artists: OpenShareTrackNormalizer.splitArtists(song.artist).map { OpenShareArtist(name: $0) },
            album: song.albumName.flatMap { name in
                name.isEmpty ? nil : OpenShareAlbum(
                    title: name,
                    identifiers: song.albumId.map { [OpenShareIdentifier(provider: libraryProvider, value: $0)] }
                )
            },
            durationMs: duration > 0 ? duration : nil,
            sourceID: song.videoId,
            sourceURL: song.isLocalTrack ? nil : URL(string: "https://music.youtube.com/watch?v=\(song.videoId)"),
            releaseDate: song.releaseYear.map(String.init),
            isExplicit: song.isExplicit,
            discNumber: song.discNumber,
            trackNumber: song.trackNumber,
            artwork: artwork(song.thumbnailUrl),
            position: position,
            identifiers: identifiers,
            metadata: metadata.isEmpty ? nil : metadata
        )
    }
}
