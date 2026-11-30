import Foundation

// Wire shapes of the Spotify Web API responses OpenTune reads (all fields optional
// so missing or removed fields never fail a whole page), and their normalization
// into the provider-neutral `SourcePlaylist` / `SourceTrack`.

public enum SpotifyDTO {
    public struct Page<Item: Decodable & Sendable>: Decodable, Sendable {
        public var items: [Item?]?
        public var next: String?
        public var total: Int?
        public var offset: Int?
        public var limit: Int?
    }

    public struct Image: Decodable, Sendable {
        public var url: String?
    }

    public struct User: Decodable, Sendable {
        public var id: String?
        public var account_id: String?
        public var display_name: String?
    }

    public struct Artist: Decodable, Sendable {
        public var name: String?
    }

    public struct ExternalIDs: Decodable, Sendable {
        public var isrc: String?
    }

    public struct Linked: Decodable, Sendable {
        public var id: String?
        public var uri: String?
    }

    public struct AlbumRef: Decodable, Sendable {
        public var name: String?
        public var release_date: String?
    }

    /** A TrackObject, a SimplifiedTrackObject or an EpisodeObject (told apart by `type`). */
    public struct Track: Decodable, Sendable {
        public var type: String?
        public var id: String?
        public var uri: String?
        public var name: String?
        public var duration_ms: Int64?
        public var explicit: Bool?
        public var is_local: Bool?
        public var external_ids: ExternalIDs?
        public var artists: [Artist]?
        public var album: AlbumRef?
        public var linked_from: Linked?
    }

    /** PlaylistTrackObject: `item` is current; `track` is the deprecated name (read as a fallback). */
    public struct PlaylistItem: Decodable, Sendable {
        public var is_local: Bool?
        public var item: Track?
        public var track: Track?

        public var content: Track? { item ?? track }
    }

    public struct Count: Decodable, Sendable {
        public var total: Int?
    }

    public struct Playlist: Decodable, Sendable {
        public var id: String?
        public var name: String?
        public var description: String?
        public var images: [Image]?
        public var owner: User?
        public var collaborative: Bool?
        public var `public`: Bool?
        public var snapshot_id: String?
        /** Current name of the item count (`{href,total}` in lists, a page in Get Playlist). */
        public var items: Count?
        /** Deprecated name, read as a fallback. */
        public var tracks: Count?

        public var reportedCount: Int? { items?.total ?? tracks?.total }
    }

    public struct SavedTrack: Decodable, Sendable {
        public var track: Track?
    }

    public struct Album: Decodable, Sendable {
        public var id: String?
        public var name: String?
        public var release_date: String?
        public var total_tracks: Int?
        public var images: [Image]?
        public var artists: [Artist]?
        public var tracks: Page<Track>?
    }

    public struct SavedAlbum: Decodable, Sendable {
        public var album: Album?
    }

    /** Regular error object: `{"error": {"status", "message", "reason"}}`. */
    public struct ErrorEnvelope: Decodable, Sendable {
        public struct Body: Decodable, Sendable {
            public var status: Int?
            public var message: String?
            public var reason: String?
        }
        public var error: Body?
    }
}

/** The signed-in Spotify user. */
public struct SpotifyUser: Hashable, Sendable, Codable {
    public var id: String
    public var accountID: String?
    public var displayName: String?

    public init(id: String, accountID: String? = nil, displayName: String? = nil) {
        self.id = id
        self.accountID = accountID
        self.displayName = displayName
    }
}

/** Tracks read from a Spotify collection, plus what was left out and why. */
public struct SpotifyTrackList: Hashable, Sendable {
    public var tracks: [SourceTrack]
    /** Podcast episodes (and other non-track items) skipped. */
    public var skippedEpisodes: Int
    /** Entries Spotify returned as null (removed or unavailable tracks). */
    public var skippedUnavailable: Int
    /** Local files kept as metadata-only tracks. */
    public var localFiles: Int
    public var reportedTotal: Int?

    public init(tracks: [SourceTrack] = [], skippedEpisodes: Int = 0, skippedUnavailable: Int = 0, localFiles: Int = 0, reportedTotal: Int? = nil) {
        self.tracks = tracks
        self.skippedEpisodes = skippedEpisodes
        self.skippedUnavailable = skippedUnavailable
        self.localFiles = localFiles
        self.reportedTotal = reportedTotal
    }

    public var skipped: Int { skippedEpisodes + skippedUnavailable }
}

public enum SpotifyNormalizer {
    public static let providerKey = "spotify"
    /** The originally requested track id when Spotify relinked it (`linked_from`). */
    public static let linkedFromKey = "spotify.linkedFrom"
    public static let likedSongsID = "spotify:liked-songs"
    public static let albumIDPrefix = "spotify:album:"

    public static func playlist(_ dto: SpotifyDTO.Playlist, tracks: [SourceTrack]? = nil) -> SourcePlaylist? {
        guard let id = dto.id, !id.isEmpty else { return nil }
        return SourcePlaylist(
            id: id, providerID: .spotify, kind: .playlist,
            name: cleanText(dto.name) ?? "Untitled playlist",
            description: cleanHTML(dto.description),
            artworkURL: dto.images?.first?.url,
            ownerName: cleanText(dto.owner?.display_name) ?? dto.owner?.id,
            reportedTrackCount: dto.reportedCount,
            tracks: tracks
        )
    }

    public static func album(_ dto: SpotifyDTO.Album, tracks: [SourceTrack]? = nil) -> SourcePlaylist? {
        guard let id = dto.id, !id.isEmpty else { return nil }
        let artists = (dto.artists ?? []).compactMap { cleanText($0.name) }
        return SourcePlaylist(
            id: albumIDPrefix + id, providerID: .spotify, kind: .album,
            name: cleanText(dto.name) ?? "Untitled album",
            description: nil,
            artworkURL: dto.images?.first?.url,
            ownerName: artists.isEmpty ? nil : artists.joined(separator: ", "),
            reportedTrackCount: dto.total_tracks ?? dto.tracks?.total,
            tracks: tracks
        )
    }

    /** The Spotify album id inside an album `SourcePlaylist.id`. */
    public static func albumID(fromPlaylistID id: String) -> String? {
        id.hasPrefix(albumIDPrefix) ? String(id.dropFirst(albumIDPrefix.count)) : nil
    }

    /**
     * Appends one page of entries to [list]: tracks get consecutive positions,
     * local files become metadata-only tracks, episodes and nulls are counted and skipped.
     */
    public static func append(
        _ entries: [SpotifyDTO.Track?], isLocalFlags: [Bool?]? = nil, to list: inout SpotifyTrackList,
        albumOverride: SpotifyDTO.AlbumRef? = nil
    ) {
        for (index, entry) in entries.enumerated() {
            guard let entry else { list.skippedUnavailable += 1; continue }
            let type = entry.type?.lowercased() ?? "track"
            guard type == "track" else { list.skippedEpisodes += 1; continue }
            let isLocal = entry.is_local == true || (isLocalFlags?[index] ?? false) == true
            if let track = track(entry, position: list.tracks.count, isLocal: isLocal, albumOverride: albumOverride) {
                if isLocal { list.localFiles += 1 }
                list.tracks.append(track)
            } else {
                list.skippedUnavailable += 1
            }
        }
    }

    public static func append(playlistItems: [SpotifyDTO.PlaylistItem?], to list: inout SpotifyTrackList) {
        append(playlistItems.map { $0?.content }, isLocalFlags: playlistItems.map { $0?.is_local }, to: &list)
    }

    /** One track; nil when it has no usable title. */
    public static func track(_ dto: SpotifyDTO.Track, position: Int, isLocal: Bool, albumOverride: SpotifyDTO.AlbumRef? = nil) -> SourceTrack? {
        guard let title = cleanText(dto.name) else { return nil }
        let artists = (dto.artists ?? []).compactMap { cleanText($0.name) }
        let album = albumOverride ?? dto.album
        var providerIds: [String: String] = [:]
        var sourceURL: String?
        let spotifyID = isLocal ? nil : validID(dto.id)
        if let spotifyID {
            providerIds[providerKey] = spotifyID
            sourceURL = "https://open.spotify.com/track/\(spotifyID)"
        }
        if !isLocal, let original = validID(dto.linked_from?.id), original != spotifyID {
            providerIds[linkedFromKey] = original
        }
        let id = spotifyID.map { "\(position):\($0)" } ?? "\(position):local"
        return SourceTrack(
            id: id, position: position, title: title, artists: artists,
            album: cleanText(album?.name),
            durationMs: dto.duration_ms.flatMap { $0 > 0 ? $0 : nil },
            releaseDate: cleanText(album?.release_date),
            isExplicit: dto.explicit,
            identifiers: TrackIdentifiers(isrc: isLocal ? nil : dto.external_ids?.isrc, providerIds: providerIds, sourceURL: sourceURL)
        )
    }

    /** Spotify ids are base62; anything else isn't used in a URL path. */
    public static func validID(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw.count <= 64, raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return raw
    }

    /** Trims and collapses whitespace; nil when empty. */
    public static func cleanText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    /**
     * Plain text from a Spotify playlist description, which can contain HTML tags
     * (`<a href=…>`) and entities (`&amp;`, `&#x27;`, `&#39;`, `&#x2F;`). Tags are
     * removed first, then entities decoded, so encoded markup stays literal text.
     */
    public static func cleanHTML(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        var stripped = ""
        stripped.reserveCapacity(raw.count)
        let chars = Array(raw)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            // A tag starts with "<" followed by a letter, "/" or "!"; a lone "<" is text.
            if ch == "<", i + 1 < chars.count, chars[i + 1].isLetter || chars[i + 1] == "/" || chars[i + 1] == "!",
               let close = chars[(i + 1)...].firstIndex(of: ">") {
                stripped.append(" ")
                i = close + 1
                continue
            }
            stripped.append(ch)
            i += 1
        }
        return cleanText(decodeEntities(stripped))
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "copy": "©", "reg": "®", "trade": "™",
    ]

    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            let ch = text[index]
            guard ch == "&", let semicolon = text[index...].prefix(12).firstIndex(of: ";") else {
                result.append(ch)
                index = text.index(after: index)
                continue
            }
            let name = String(text[text.index(after: index)..<semicolon])
            if let decoded = decodeEntity(name) {
                result.append(decoded)
                index = text.index(after: semicolon)
            } else {
                result.append(ch)
                index = text.index(after: index)
            }
        }
        return result
    }

    private static func decodeEntity(_ name: String) -> String? {
        if let named = namedEntities[name.lowercased()] { return named }
        guard name.hasPrefix("#") else { return nil }
        let body = name.dropFirst()
        let value: UInt32?
        if body.first == "x" || body.first == "X" {
            value = UInt32(body.dropFirst(), radix: 16)
        } else {
            value = UInt32(body, radix: 10)
        }
        guard let value, let scalar = Unicode.Scalar(value), value != 0 else { return nil }
        return String(Character(scalar))
    }
}

/** Spotify playlist ids from user input. */
public enum SpotifyLink {
    /**
     * The playlist id in a raw id, a `spotify:playlist:<id>` URI, or an
     * `https://open.spotify.com/[intl-xx/]playlist/<id>` link; nil otherwise.
     */
    public static func playlistID(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = SpotifyNormalizer.validID(trimmed) { return id }
        if trimmed.lowercased().hasPrefix("spotify:playlist:") {
            return SpotifyNormalizer.validID(String(trimmed.dropFirst("spotify:playlist:".count)))
        }
        guard let url = URL(string: trimmed), let host = url.host?.lowercased(),
              host == "open.spotify.com" || host == "play.spotify.com" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard let index = parts.firstIndex(of: "playlist"), index + 1 < parts.count else { return nil }
        return SpotifyNormalizer.validID(parts[index + 1])
    }
}
