import Foundation

// OpenTune Transfer · links: turns a pasted Apple Music, Spotify or YouTube
// (Music) link into a provider, kind and id. Purely syntactic: nothing is
// fetched here, redirects are never followed, and anything that isn't a known
// https host with a well-formed id is refused with a message the user can act on.

/** A pasted link, understood. */
public struct ResolvedPlaylistLink: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable {
        case playlist, album, track
    }

    /** `.appleMusic`, `.spotify` or `.youtubeMusic`. */
    public var provider: TransferProviderID
    public var kind: Kind
    /**
     * The provider's id: Apple "pl.…" / album or song number; Spotify base-62 id;
     * YouTube playlist id without the "VL" prefix, an album browse id ("MPREb_…")
     * for `.album`, or a video id for `.track`.
     */
    public var id: String
    /** Apple Music storefront ("us", "gb", …) from the link, when it had one. */
    public var storefront: String?

    public init(provider: TransferProviderID, kind: Kind, id: String, storefront: String? = nil) {
        self.provider = provider
        self.kind = kind
        self.id = id
        self.storefront = storefront
    }
}

public enum PlaylistURLResolver {
    /** Longest input considered; real share links are far shorter. */
    public static let maxLength = 2048

    static let supportedHint = "Paste a link to an Apple Music, Spotify or YouTube Music playlist or album."

    public static func resolve(_ string: String) -> Result<ResolvedPlaylistLink, TransferError> {
        let input = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return .failure(.unsupportedURL("Paste a playlist link first.")) }
        guard input.count <= maxLength else { return .failure(.unsupportedURL("That link is too long to be a playlist link.")) }
        guard !input.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) else {
            return .failure(.unsupportedURL("That doesn't look like a single link. \(supportedHint)"))
        }

        if input.lowercased().hasPrefix("spotify:") { return resolveSpotifyURI(input) }

        // Bare "open.spotify.com/…" pasted without a scheme.
        let lowered = input.lowercased()
        let withScheme: String
        if !lowered.contains("://"), knownHosts.contains(where: { lowered.hasPrefix($0 + "/") }) {
            withScheme = "https://" + input
        } else {
            withScheme = input
        }

        guard let components = URLComponents(string: withScheme), let scheme = components.scheme?.lowercased() else {
            return .failure(.unsupportedURL("That isn't a valid link. \(supportedHint)"))
        }
        guard scheme == "https" else {
            if scheme == "http" {
                return .failure(.unsupportedURL("Only secure (https) links are accepted. \(supportedHint)"))
            }
            return .failure(.unsupportedURL("Links starting with “\(scheme):” aren't supported. \(supportedHint)"))
        }
        guard components.user == nil, components.password == nil else {
            return .failure(.unsupportedURL("That link contains sign-in details, which OpenTune won't open. \(supportedHint)"))
        }
        if let port = components.port, port != 443 {
            return .failure(.unsupportedURL("That link uses an unexpected port. \(supportedHint)"))
        }
        guard let rawHost = components.host, !rawHost.isEmpty else {
            return .failure(.unsupportedURL("That isn't a valid link. \(supportedHint)"))
        }
        var host = rawHost.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        let path = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let query = components.queryItems ?? []

        switch host {
        case "music.apple.com", "embed.music.apple.com", "geo.music.apple.com", "itunes.apple.com":
            return resolveAppleMusic(path: path, query: query)
        case "open.spotify.com", "play.spotify.com":
            return resolveSpotify(path: path)
        case "spotify.link", "spotify.app.link":
            return .failure(.unsupportedURL("Open the short link in a browser and copy the full link"))
        case "music.youtube.com", "www.youtube.com", "youtube.com", "m.youtube.com":
            return resolveYouTube(path: path, query: query)
        case "youtu.be":
            return resolveYouTubeShort(path: path, query: query)
        default:
            return .failure(.unsupportedURL("Links from \(rawHost) aren't supported. \(supportedHint)"))
        }
    }

    static let knownHosts = [
        "music.apple.com", "embed.music.apple.com", "geo.music.apple.com", "itunes.apple.com",
        "open.spotify.com", "play.spotify.com", "music.youtube.com", "www.youtube.com", "youtube.com", "m.youtube.com",
    ]

    // MARK: Apple Music

    /**
     * music.apple.com/{storefront}/playlist/{slug}/pl.{id}, …/playlist/pl.{id},
     * …/album/{slug}/{id}[?i={songId}], …/song/{slug}/{id};
     * music.apple.com/library/playlist/p.{id} is a personal-library link.
     */
    static func resolveAppleMusic(path: [String], query: [URLQueryItem]) -> Result<ResolvedPlaylistLink, TransferError> {
        var segments = path
        var storefront: String?
        if let first = segments.first, isStorefront(first) {
            storefront = first.lowercased()
            segments.removeFirst()
        }
        guard let type = segments.first?.lowercased() else {
            return .failure(.unsupportedURL("That Apple Music link doesn't point to a playlist or album. \(supportedHint)"))
        }
        var last = segments.count >= 2 ? segments[segments.count - 1] : ""
        // Legacy iTunes links write ids as "id1440857781" / "idpl.…".
        if last.hasPrefix("id"), last.count > 2 { last.removeFirst(2) }
        switch type {
        case "library":
            return .failure(.privateOrInaccessible("This personal Apple Music library playlist"))
        case "playlist":
            if last.hasPrefix("p.") {
                return .failure(.privateOrInaccessible("This personal Apple Music library playlist"))
            }
            guard isApplePlaylistId(last) else {
                return .failure(.unsupportedURL("That Apple Music playlist link is incomplete. Use Share › Copy Link in Apple Music and paste it again."))
            }
            return .success(ResolvedPlaylistLink(provider: .appleMusic, kind: .playlist, id: last, storefront: storefront))
        case "album":
            guard isAppleNumericId(last) else {
                return .failure(.unsupportedURL("That Apple Music album link is incomplete. Use Share › Copy Link in Apple Music and paste it again."))
            }
            if let song = query.first(where: { $0.name == "i" })?.value {
                guard isAppleNumericId(song) else {
                    return .failure(.unsupportedURL("That Apple Music song link is incomplete. Use Share › Copy Link in Apple Music and paste it again."))
                }
                return .success(ResolvedPlaylistLink(provider: .appleMusic, kind: .track, id: song, storefront: storefront))
            }
            return .success(ResolvedPlaylistLink(provider: .appleMusic, kind: .album, id: last, storefront: storefront))
        case "song":
            guard isAppleNumericId(last) else {
                return .failure(.unsupportedURL("That Apple Music song link is incomplete. Use Share › Copy Link in Apple Music and paste it again."))
            }
            return .success(ResolvedPlaylistLink(provider: .appleMusic, kind: .track, id: last, storefront: storefront))
        case "station", "artist", "music-video", "curator", "room", "radio", "browse", "search":
            return .failure(.unsupportedURL("Apple Music \(type.replacingOccurrences(of: "-", with: " ")) links can't be imported. \(supportedHint)"))
        default:
            return .failure(.unsupportedURL("That Apple Music link doesn't point to a playlist or album. \(supportedHint)"))
        }
    }

    static func isStorefront(_ s: String) -> Bool {
        s.count == 2 && s.allSatisfy { $0.isASCII && $0.isLetter }
    }

    /** "pl." followed by 1–64 of [A-Za-z0-9-] (public user playlists are "pl.u-…"). */
    static func isApplePlaylistId(_ s: String) -> Bool {
        guard s.hasPrefix("pl.") else { return false }
        let rest = s.dropFirst(3)
        return (1...64).contains(rest.count) && rest.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    static func isAppleNumericId(_ s: String) -> Bool {
        (1...20).contains(s.count) && s.allSatisfy { $0.isASCII && $0.isNumber }
    }

    // MARK: Spotify

    /** open.spotify.com/[intl-xx/][embed/]{playlist|album|track}/{id} and the legacy /user/{u}/playlist/{id}. */
    static func resolveSpotify(path: [String]) -> Result<ResolvedPlaylistLink, TransferError> {
        var segments = path
        if let first = segments.first?.lowercased(), first.hasPrefix("intl-") { segments.removeFirst() }
        if let first = segments.first?.lowercased(), first == "embed" { segments.removeFirst() }
        if segments.count >= 4, segments[0].lowercased() == "user", segments[2].lowercased() == "playlist" {
            segments = Array(segments[2...])
        }
        if let first = segments.first?.lowercased(), first == "collection" {
            return .failure(.unsupportedURL("Spotify's Liked Songs can't be opened from a link. Connect Spotify or import your Spotify data export instead."))
        }
        guard segments.count >= 2 else {
            return .failure(.unsupportedURL("That Spotify link doesn't point to a playlist or album. \(supportedHint)"))
        }
        return spotifyLink(type: segments[0], id: segments[1])
    }

    /** spotify:playlist:{id}, spotify:album:{id}, spotify:track:{id}, spotify:user:{u}:playlist:{id}. */
    static func resolveSpotifyURI(_ uri: String) -> Result<ResolvedPlaylistLink, TransferError> {
        var parts = uri.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        parts.removeFirst()
        if parts.count == 4, parts[0].lowercased() == "user", parts[2].lowercased() == "playlist" {
            parts = Array(parts[2...])
        }
        if parts.first?.lowercased() == "user", parts.last?.lowercased() == "collection" {
            return .failure(.unsupportedURL("Spotify's Liked Songs can't be opened from a link. Connect Spotify or import your Spotify data export instead."))
        }
        guard parts.count == 2 else {
            return .failure(.unsupportedURL("That Spotify link isn't complete. In Spotify, use Share › Copy link to playlist."))
        }
        return spotifyLink(type: parts[0], id: parts[1])
    }

    static func spotifyLink(type rawType: String, id: String) -> Result<ResolvedPlaylistLink, TransferError> {
        let kind: ResolvedPlaylistLink.Kind
        switch rawType.lowercased() {
        case "playlist": kind = .playlist
        case "album": kind = .album
        case "track": kind = .track
        case "artist", "show", "episode", "user", "genre", "concert":
            return .failure(.unsupportedURL("Spotify \(rawType.lowercased()) links can't be imported. \(supportedHint)"))
        default:
            return .failure(.unsupportedURL("That Spotify link doesn't point to a playlist or album. \(supportedHint)"))
        }
        guard isSpotifyId(id) else {
            return .failure(.unsupportedURL("That Spotify link isn't complete. In Spotify, use Share › Copy link to playlist."))
        }
        return .success(ResolvedPlaylistLink(provider: .spotify, kind: kind, id: id))
    }

    /** Spotify ids are 22 base-62 characters. */
    static func isSpotifyId(_ s: String) -> Bool {
        s.count == 22 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    // MARK: YouTube / YouTube Music

    /**
     * music.youtube.com/playlist?list=…, www.youtube.com/playlist?list=…,
     * …/watch?v=…&list=… (the playlist wins), music.youtube.com/browse/MPREb_… (album)
     * and music.youtube.com/browse/VL… (playlist).
     */
    static func resolveYouTube(path: [String], query: [URLQueryItem]) -> Result<ResolvedPlaylistLink, TransferError> {
        let first = path.first?.lowercased()
        let list = query.first(where: { $0.name == "list" })?.value
        switch first {
        case "playlist":
            guard let list else {
                return .failure(.unsupportedURL("That YouTube link is missing its playlist id. Use Share › Copy link and paste it again."))
            }
            return youTubePlaylist(list)
        case "watch":
            if let list { return youTubePlaylist(list) }
            guard let v = query.first(where: { $0.name == "v" })?.value, isYouTubeVideoId(v) else {
                return .failure(.unsupportedURL("That YouTube link doesn't point to a playlist. \(supportedHint)"))
            }
            return .success(ResolvedPlaylistLink(provider: .youtubeMusic, kind: .track, id: v))
        case "browse":
            guard path.count >= 2 else { break }
            let id = path[1]
            if id.hasPrefix("MPREb_"), isYouTubeListId(id) {
                return .success(ResolvedPlaylistLink(provider: .youtubeMusic, kind: .album, id: id))
            }
            if id.hasPrefix("VL") { return youTubePlaylist(id) }
        default:
            break
        }
        return .failure(.unsupportedURL("That YouTube link doesn't point to a playlist or album. \(supportedHint)"))
    }

    static func resolveYouTubeShort(path: [String], query: [URLQueryItem]) -> Result<ResolvedPlaylistLink, TransferError> {
        if let list = query.first(where: { $0.name == "list" })?.value { return youTubePlaylist(list) }
        if let v = path.first, isYouTubeVideoId(v) {
            return .success(ResolvedPlaylistLink(provider: .youtubeMusic, kind: .track, id: v))
        }
        return .failure(.unsupportedURL("That YouTube link doesn't point to a playlist. \(supportedHint)"))
    }

    static func youTubePlaylist(_ raw: String) -> Result<ResolvedPlaylistLink, TransferError> {
        var id = raw
        if id.hasPrefix("VL"), id.count > 2 { id.removeFirst(2) }
        switch id {
        case "LM", "LL":
            return .failure(.privateOrInaccessible("Your YouTube liked music"))
        case "WL":
            return .failure(.privateOrInaccessible("Your YouTube Watch Later list"))
        default:
            break
        }
        guard isYouTubeListId(id) else {
            return .failure(.unsupportedURL("That YouTube playlist link isn't complete. Use Share › Copy link and paste it again."))
        }
        // "RD…" lists are generated mixes that change on every visit (album "RDCLAK…" lists are real playlists).
        if id.hasPrefix("RD"), !id.hasPrefix("RDCLAK") {
            return .failure(.unsupportedURL("YouTube mixes and radios change every time they're opened, so they can't be imported. Save the songs to a playlist first."))
        }
        return .success(ResolvedPlaylistLink(provider: .youtubeMusic, kind: .playlist, id: id))
    }

    static func isYouTubeListId(_ s: String) -> Bool {
        (2...80).contains(s.count) && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    static func isYouTubeVideoId(_ s: String) -> Bool {
        s.count == 11 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}
