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
final class OpenTuneDestinationAdapter: OpenShareDestination, OpenSharePagedCatalogSearchProvider {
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
        try await searchCatalogPage(query, continuation: nil).tracks
    }

    /**
     * One page of a query, songs only. The engine pages until a match is accepted, so a
     * search never stops at the mixed first page: the songs filter keeps top results,
     * albums and artists from eating the limit, and continuations bring the songs after
     * them. Every call passes `.none` for retries — the matching engine is the only
     * retry layer (`OpenShareRetryPolicy`), so a transient failure is retried three
     * times there instead of three times per layer.
     */
    func searchCatalogPage(_ query: OpenShareCatalogQuery, continuation: String?) async throws -> OpenShareCatalogPage {
        do {
            switch query.kind {
            case .isrc:
                // YouTube Music has no ISRC index and its results carry no ISRCs, so a
                // bare-ISRC search returns nothing useful; the track's candidates were
                // already searched by the text plan, and the scorer corroborates an ISRC
                // from candidate metadata whenever a catalog carries one. Answer empty
                // rather than spending a request on a query that cannot match.
                return OpenShareCatalogPage(tracks: [], continuation: nil)
            case .text, .titleArtistAlbum:
                // Both kinds are text searches; the album plan's text already includes the
                // album, so the same songs-only page answers it.
                if let continuation {
                    let (results, next) = try await search.more(continuation, retry: .none)
                    return OpenShareCatalogPage(
                        tracks: Array(MusicCatalogSearch.songs(from: results).prefix(query.limit)).map(Self.catalogTrack),
                        continuation: next
                    )
                }
                let (results, next) = try await search.page(query.text, params: MusicCatalogSearch.songsParams, retry: .none)
                var songs = MusicCatalogSearch.songs(from: results)
                var token = next
                if songs.isEmpty, token == nil {
                    // The songs filter can come back empty for a query the mixed page
                    // still answers (the Search tab falls back the same way); one mixed
                    // page, songs only.
                    songs = try await search.songs(query.text, retry: .none)
                    token = nil
                }
                return OpenShareCatalogPage(
                    tracks: Array(songs.prefix(query.limit)).map(Self.catalogTrack), continuation: token
                )
            }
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

    // MARK: Recording verification

    /**
     * The shared `RecordingMetadataVerifier`'s verdict for a candidate, so transfer matching
     * and Library Intelligence decide version questions with one procedure instead of two.
     * Synchronous and pure: a field mapping plus the verifier's deterministic rules, never a
     * network call. The candidate is mapped from its decoded `Song` when the payload carries
     * one (the exact mapping the verifier defines); the source is mapped field-by-field from
     * the transfer track. Version flags translate 1:1 — the two `RecordingVersion` option sets
     * share raw values by design.
     */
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

    /** A source track as recording metadata, field by field. The source has no video flag. */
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

    /** A catalog track as recording metadata, used when its `Song` payload is unavailable. */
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

    /** The release year in a "YYYY", "YYYY-MM" or "YYYY-MM-DD" date, or nil when it has none. */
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

