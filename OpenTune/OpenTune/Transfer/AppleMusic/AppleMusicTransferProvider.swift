import Foundation
import MusicKit
import OpenTuneCore

/**
 * Reads the user's Apple Music library through MusicKit: library playlists,
 * all library songs and saved (library) albums. Strictly read-only.
 *
 * Requirements: `NSAppleMusicUsageDescription` in Info.plist and the user's
 * permission for library requests (iOS 16+ `MusicLibraryRequest`); catalog
 * lookups (ISRC enrichment) also need the MusicKit app service on the App ID
 * and are skipped silently when they fail.
 *
 * "Favorite Songs": MusicKit has no documented API for favorited / loved
 * songs, so `.favorites` is not offered. If the system lists a "Favorite
 * Songs" playlist in the library, it is imported like any other playlist.
 */
struct AppleMusicTransferProvider: TransferSourceProvider {
    static let librarySongsID = "apple-music-library-songs"
    /** Page size for library requests; MusicKit pages internally, this keeps each batch modest. */
    static let pageSize = 200
    /** Catalog ids per `MusicCatalogResourceRequest` (the Apple Music API allows up to 300). */
    static let catalogBatchSize = 100

    var id: TransferProviderID { .appleMusic }

    static let capabilities: TransferProviderCapabilities = [
        .playlists, .librarySongs, .savedAlbums, .isrc, .artwork, .descriptions, .trackOrder,
    ]

    func descriptor() async -> TransferProviderDescriptor {
        TransferProviderDescriptor(
            id: .appleMusic, displayName: TransferProviderID.appleMusic.displayName, systemImage: "music.note",
            summary: String(localized: "Playlists, songs and albums in your Apple Music library"),
            availability: Self.availability(MusicAuthorization.currentStatus),
            capabilities: Self.capabilities,
            alternative: .file
        )
    }

    static func availability(_ status: MusicAuthorization.Status) -> TransferAvailability {
        switch status {
        case .notDetermined:
            return .requiresAuthorization
        case .denied:
            return .unavailable(reason: String(localized: "Apple Music access is off. Turn it on in Settings › OpenTune, or import an exported playlist file."))
        case .restricted:
            return .unavailable(reason: String(localized: "Apple Music access is restricted on this device (for example by Screen Time or a management profile). You can import an exported playlist file instead."))
        case .authorized:
            return .available
        @unknown default:
            return .unavailable(reason: String(localized: "Apple Music access isn't available. You can import an exported playlist file instead."))
        }
    }

    /** Shows the system permission prompt when it hasn't been answered yet. */
    func requestAuthorization() async -> TransferAvailability {
        let status = MusicAuthorization.currentStatus == .notDetermined
            ? await MusicAuthorization.request()
            : MusicAuthorization.currentStatus
        return Self.availability(status)
    }

    private func requireAuthorized() throws {
        switch MusicAuthorization.currentStatus {
        case .authorized: return
        case .notDetermined: throw TransferError.notAuthorized(provider: .appleMusic)
        default: throw TransferError.authorizationDenied(provider: .appleMusic)
        }
    }

    // MARK: - Listing

    func playlists() async throws -> [SourcePlaylist] {
        try requireAuthorized()
        do {
            var result: [SourcePlaylist] = []

            var playlistRequest = MusicLibraryRequest<Playlist>()
            playlistRequest.limit = Self.pageSize
            let playlists = try await AppleMusicKitMapping.collectAll(
                try await playlistRequest.response().items, cap: TransferLimits.maxPlaylists, batchLimit: Self.pageSize
            )
            result += playlists.map(Self.sourcePlaylist)

            result.append(SourcePlaylist(
                id: Self.librarySongsID, providerID: .appleMusic, kind: .librarySongs,
                name: String(localized: "Library Songs"),
                description: String(localized: "Every song in your Apple Music library")
            ))

            if result.count < TransferLimits.maxPlaylists {
                var albumRequest = MusicLibraryRequest<Album>()
                albumRequest.limit = Self.pageSize
                let albums = try await AppleMusicKitMapping.collectAll(
                    try await albumRequest.response().items, cap: TransferLimits.maxPlaylists - result.count, batchLimit: Self.pageSize
                )
                result += albums.map(Self.sourcePlaylist)
            }
            return result
        } catch {
            throw AppleMusicKitMapping.transferError(error, what: String(localized: "Your Apple Music library"))
        }
    }

    static func sourcePlaylist(_ playlist: Playlist) -> SourcePlaylist {
        SourcePlaylist(
            id: playlist.id.rawValue, providerID: .appleMusic, kind: .playlist, name: playlist.name,
            description: AppleMusicKitMapping.nonEmpty(playlist.standardDescription) ?? AppleMusicKitMapping.nonEmpty(playlist.shortDescription),
            artworkURL: AppleMusicKitMapping.artworkURL(playlist.artwork),
            ownerName: AppleMusicKitMapping.nonEmpty(playlist.curatorName)
        )
    }

    static func sourcePlaylist(_ album: Album) -> SourcePlaylist {
        SourcePlaylist(
            id: album.id.rawValue, providerID: .appleMusic, kind: .album, name: album.title,
            artworkURL: AppleMusicKitMapping.artworkURL(album.artwork),
            ownerName: AppleMusicKitMapping.nonEmpty(album.artistName),
            reportedTrackCount: album.trackCount > 0 ? album.trackCount : nil
        )
    }

    // MARK: - Tracks

    func tracks(for playlist: SourcePlaylist) async throws -> [SourceTrack] {
        try requireAuthorized()
        let cap = TransferLimits.maxTracksPerPlaylist
        var records: [AppleMusicTrackRecord]
        do {
            switch playlist.kind {
            case .librarySongs, .likedSongs:
                var request = MusicLibraryRequest<MusicKit.Song>()
                request.limit = Self.pageSize
                let songs = try await AppleMusicKitMapping.collectAll(try await request.response().items, cap: cap, batchLimit: Self.pageSize)
                records = songs.map(AppleMusicKitMapping.record)
            case .album:
                var request = MusicLibraryRequest<Album>()
                request.filter(matching: \.id, equalTo: MusicItemID(playlist.id))
                guard let album = try await request.response().items.first else {
                    throw TransferError.notFound(String(localized: "The album “\(playlist.name)”"))
                }
                let detailed = try await album.with([.tracks])
                let tracks = try await AppleMusicKitMapping.collectAll(detailed.tracks, cap: cap)
                records = tracks.map(AppleMusicKitMapping.record)
            case .playlist:
                var request = MusicLibraryRequest<Playlist>()
                request.filter(matching: \.id, equalTo: MusicItemID(playlist.id))
                guard let found = try await request.response().items.first else {
                    throw TransferError.notFound(String(localized: "The playlist “\(playlist.name)”"))
                }
                records = try await Self.playlistRecords(found, cap: cap)
            }
        } catch {
            throw AppleMusicKitMapping.transferError(error, what: String(localized: "“\(playlist.name)”"))
        }
        try Task.checkCancellation()
        records = await Self.enrichISRC(records)
        return AppleMusicNormalizer.sourceTracks(records)
    }

    /**
     * A playlist's items in order, duplicates kept: its entries (iOS 16+), or
     * its tracks when entries come back empty or can't be loaded.
     */
    static func playlistRecords(_ playlist: Playlist, cap: Int) async throws -> [AppleMusicTrackRecord] {
        do {
            let withEntries = try await playlist.with([.entries])
            let entries = try await AppleMusicKitMapping.collectAll(withEntries.entries, cap: cap)
            if !entries.isEmpty { return entries.map(AppleMusicKitMapping.record) }
        } catch is CancellationError {
            throw TransferError.cancelled
        } catch {
            // Fall through to `.tracks`, which every OS version provides.
        }
        try Task.checkCancellation()
        let withTracks = try await playlist.with([.tracks])
        return try await AppleMusicKitMapping.collectAll(withTracks.tracks, cap: cap).map(AppleMusicKitMapping.record)
    }

    /**
     * Fills missing ISRCs from the catalog for items with a known catalog id.
     * Best effort: any failure (no catalog access, offline, rate-limited) stops
     * enrichment and the records are returned as they were.
     */
    static func enrichISRC(_ records: [AppleMusicTrackRecord]) async -> [AppleMusicTrackRecord] {
        let batches = AppleMusicNormalizer.catalogIdsMissingISRC(records, batchSize: catalogBatchSize)
        guard !batches.isEmpty else { return records }
        var isrcs: [String: String] = [:]
        for batch in batches {
            if Task.isCancelled { break }
            do {
                let request = MusicCatalogResourceRequest<MusicKit.Song>(matching: \.id, memberOf: batch.map { MusicItemID($0) })
                for song in try await request.response().items {
                    if let isrc = song.isrc { isrcs[song.id.rawValue] = isrc }
                }
            } catch {
                break
            }
        }
        return AppleMusicNormalizer.fillingISRC(records, from: isrcs)
    }
}
