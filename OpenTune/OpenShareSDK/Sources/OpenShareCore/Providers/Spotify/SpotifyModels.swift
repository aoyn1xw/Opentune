import Foundation

// Wire shapes of the Spotify Web API responses the SDK reads (all fields optional so missing
// or removed fields never fail a whole page), and their normalization into OpenShare models.

enum SpotifyDTO {
    struct Page<Item: Decodable & Sendable>: Decodable, Sendable {
        var items: [Item?]?
        var next: String?
        var total: Int?
    }

    struct Image: Decodable, Sendable {
        var url: String?
        var width: Int?
        var height: Int?
    }

    struct User: Decodable, Sendable {
        var id: String?
        var account_id: String?
        var display_name: String?
    }

    struct Artist: Decodable, Sendable {
        var id: String?
        var name: String?
    }

    struct ExternalIDs: Decodable, Sendable {
        var isrc: String?
    }

    struct AlbumRef: Decodable, Sendable {
        var id: String?
        var name: String?
        var release_date: String?
    }

    /** A TrackObject or an EpisodeObject (told apart by `type`). */
    struct Track: Decodable, Sendable {
        var type: String?
        var id: String?
        var name: String?
        var duration_ms: Int64?
        var explicit: Bool?
        var is_local: Bool?
        var disc_number: Int?
        var track_number: Int?
        var external_ids: ExternalIDs?
        var artists: [Artist]?
        var album: AlbumRef?
    }

    /** PlaylistTrackObject: `item` is current; `track` is the deprecated name (read as a fallback). */
    struct PlaylistItem: Decodable, Sendable {
        var is_local: Bool?
        var item: Track?
        var track: Track?

        var content: Track? { item ?? track }
    }

    struct Count: Decodable, Sendable {
        var total: Int?
    }

    struct Playlist: Decodable, Sendable {
        var id: String?
        var name: String?
        var description: String?
        var images: [Image]?
        var owner: User?
        /** Current name of the item count (a page in Get Playlist; only present for playlists the user owns or collaborates on). */
        var items: Count?
        /** Deprecated name, read as a fallback. */
        var tracks: Count?

        var reportedCount: Int? { items?.total ?? tracks?.total }
    }

    /** Regular error object: `{"error": {"status", "message", "reason"}}`. */
    struct ErrorEnvelope: Decodable, Sendable {
        struct Body: Decodable, Sendable {
            var status: Int?
            var message: String?
            var reason: String?
        }
        var error: Body?
    }
}

/** Tracks read from a Spotify playlist, plus what was left out and why. */
struct SpotifyTrackList: Hashable, Sendable {
    var tracks: [OpenShareTrack] = []
    /** Podcast episodes (and other non-track items) skipped. */
    var skippedEpisodes = 0
    /** Entries Spotify returned as null or without a title (removed or unavailable tracks). */
    var skippedUnavailable = 0
    /** Local files kept as metadata-only tracks. */
    var localFiles = 0
    var reportedTotal: Int?
}

enum SpotifyNormalizer {
    /**
     * Appends one page of playlist entries to [list], up to [cap] tracks in total: tracks get
     * consecutive positions, local files become metadata-only tracks, episodes and nulls are counted and skipped.
     */
    static func append(_ entries: [SpotifyDTO.PlaylistItem?], to list: inout SpotifyTrackList, cap: Int = OpenShareLimits.maxTracksPerPlaylist) {
        for entry in entries {
            guard list.tracks.count < cap else { return }
            guard let content = entry?.content else { list.skippedUnavailable += 1; continue }
            let type = content.type?.lowercased() ?? "track"
            guard type == "track" else { list.skippedEpisodes += 1; continue }
            let isLocal = content.is_local == true || entry?.is_local == true
            if let track = track(content, position: list.tracks.count, isLocal: isLocal) {
                if isLocal { list.localFiles += 1 }
                list.tracks.append(track)
            } else {
                list.skippedUnavailable += 1
            }
        }
    }

    /** One track; nil when it has no usable title. Local files carry no Spotify id, URL or ISRC. */
    static func track(_ dto: SpotifyDTO.Track, position: Int, isLocal: Bool) -> OpenShareTrack? {
        guard let title = OpenShareProviderText.clean(dto.name) else { return nil }
        let spotifyID = isLocal ? nil : validID(dto.id)
        let artists: [OpenShareArtist] = (dto.artists ?? []).compactMap { artist in
            guard let name = OpenShareProviderText.clean(artist.name) else { return nil }
            let id = isLocal ? nil : validID(artist.id)
            return OpenShareArtist(name: name, identifiers: id.map { [OpenShareIdentifier(provider: .spotify, value: $0)] })
        }
        let releaseDate = OpenShareProviderText.clean(dto.album?.release_date)
        let album: OpenShareAlbum? = OpenShareProviderText.clean(dto.album?.name).map { name in
            let albumID = isLocal ? nil : validID(dto.album?.id)
            return OpenShareAlbum(
                title: name, releaseDate: releaseDate,
                identifiers: albumID.map { [OpenShareIdentifier(provider: .spotify, value: $0)] }
            )
        }
        return OpenShareTrack(
            id: "spotify:\(position):\(spotifyID ?? "local")",
            title: title,
            artists: artists,
            album: album,
            durationMs: dto.duration_ms.flatMap { $0 > 0 ? $0 : nil },
            isrc: isLocal ? nil : OpenShareProviderText.normalizedISRC(dto.external_ids?.isrc),
            sourceID: spotifyID,
            sourceURL: spotifyID.flatMap { URL(string: "https://open.spotify.com/track/\($0)") },
            releaseDate: releaseDate,
            isExplicit: dto.explicit,
            discNumber: dto.disc_number.flatMap { $0 > 0 ? $0 : nil },
            trackNumber: dto.track_number.flatMap { $0 > 0 ? $0 : nil },
            position: position
        )
    }

    /** Title, cleaned description, largest image, owner and reported count of a playlist. */
    static func summary(_ dto: SpotifyDTO.Playlist, reference: OpenSharePlaylistReference) -> OpenSharePlaylistSummary {
        OpenSharePlaylistSummary(
            title: OpenShareProviderText.clean(dto.name) ?? "Untitled playlist",
            description: OpenShareProviderText.cleanHTML(dto.description),
            source: OpenShareSource(
                provider: .spotify, playlistID: reference.id,
                url: SpotifyLinkParser.canonicalURL(playlistID: reference.id),
                ownerName: OpenShareProviderText.clean(dto.owner?.display_name) ?? OpenShareProviderText.clean(dto.owner?.id)
            ),
            artwork: artwork(dto.images),
            trackCount: dto.reportedCount.flatMap { $0 >= 0 ? $0 : nil }
        )
    }

    /**
     * The largest image. Spotify lists images widest first and omits sizes for some
     * (user-uploaded covers), so without sizes the first one is used. Https only.
     */
    static func artwork(_ images: [SpotifyDTO.Image]?) -> OpenShareArtwork? {
        let usable: [(url: URL, image: SpotifyDTO.Image)] = (images ?? []).compactMap { image in
            guard let raw = image.url, let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host != nil else { return nil }
            return (url, image)
        }
        guard var best = usable.first else { return nil }
        for candidate in usable.dropFirst() where (candidate.image.width ?? 0) > (best.image.width ?? 0) && best.image.width != nil {
            best = candidate
        }
        return OpenShareArtwork(url: best.url, width: best.image.width, height: best.image.height)
    }

    /** Spotify ids are base-62; anything else is never put in a URL path. */
    static func validID(_ raw: String?) -> String? {
        guard let raw, raw.utf8.count <= 64, OpenShareLinkSyntax.isAlphanumeric(raw) else { return nil }
        return raw
    }
}
