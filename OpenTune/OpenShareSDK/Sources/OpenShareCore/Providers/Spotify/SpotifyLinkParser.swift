import Foundation

/**
 * Spotify playlist links, read syntactically:
 * `https://open.spotify.com/[intl-xx/][embed/]playlist/{id}`, the legacy
 * `/user/{user}/playlist/{id}`, `spotify:playlist:{id}`, `spotify:user:{user}:playlist:{id}`,
 * and short links on `spotify.link` / `spotify.app.link` (which must be expanded first).
 */
enum SpotifyLinkParser {
    static let webHosts = ["open.spotify.com", "play.spotify.com"]
    static let shortLinkHosts = ["spotify.link", "spotify.app.link"]

    static let urlPatterns: [OpenShareURLPattern] = [
        OpenShareURLPattern(hosts: webHosts, example: "https://open.spotify.com/playlist/…"),
        OpenShareURLPattern(hosts: shortLinkHosts, example: "https://spotify.link/…"),
        OpenShareURLPattern(hosts: [], example: "spotify:playlist:…"),
    ]

    private static let incomplete = OpenShareError.invalidURL(reason: "That Spotify link isn't complete. In Spotify, use Share › Copy link to playlist and paste it again.")
    private static let notPlaylist = OpenShareError.notAPlaylist(reason: "That Spotify link doesn't point to a playlist. In Spotify, use Share › Copy link to playlist.")
    private static let likedSongs = OpenShareError.notAPlaylist(reason: "Spotify's Liked Songs can't be opened from a link. Add the songs to a playlist in Spotify and share that instead.")

    static func recognize(_ input: String) -> OpenShareLinkRecognition {
        let text = OpenShareLinkSyntax.trimmed(input)
        guard !text.isEmpty else { return .notRecognized }
        if text.lowercased().hasPrefix("spotify:") {
            if let problem = OpenShareLinkSyntax.precheck(text, hint: "") { return .rejected(problem) }
            return recognizeURI(text)
        }
        guard case let .success(link) = OpenShareLinkSyntax.parseHTTPS(text, bareHosts: Set(webHosts + shortLinkHosts)) else {
            return .notRecognized
        }
        if webHosts.contains(link.host) { return recognizePath(link.pathSegments) }
        if shortLinkHosts.contains(link.host) {
            guard !link.pathSegments.isEmpty else { return .rejected(notPlaylist) }
            return .shortLink(link.url)
        }
        return .notRecognized
    }

    /** `spotify:playlist:{id}`, `spotify:user:{user}:playlist:{id}`; other types are rejected. */
    private static func recognizeURI(_ uri: String) -> OpenShareLinkRecognition {
        var parts = uri.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        parts.removeFirst()
        if parts.count == 4, parts[0].lowercased() == "user", parts[2].lowercased() == "playlist" {
            parts = Array(parts[2...])
        }
        if parts.first?.lowercased() == "user", parts.last?.lowercased() == "collection" { return .rejected(likedSongs) }
        guard parts.count == 2 else { return .rejected(incomplete) }
        return link(type: parts[0], id: parts[1])
    }

    private static func recognizePath(_ path: [String]) -> OpenShareLinkRecognition {
        var segments = path
        if let first = segments.first?.lowercased(), first.hasPrefix("intl-") { segments.removeFirst() }
        if let first = segments.first?.lowercased(), first == "embed" { segments.removeFirst() }
        if segments.count >= 4, segments[0].lowercased() == "user", segments[2].lowercased() == "playlist" {
            segments = Array(segments[2...])
        }
        if segments.first?.lowercased() == "collection" { return .rejected(likedSongs) }
        guard let type = segments.first else { return .rejected(notPlaylist) }
        guard segments.count >= 2 else {
            return type.lowercased() == "playlist" ? .rejected(incomplete) : .rejected(notPlaylist)
        }
        return link(type: type, id: segments[1])
    }

    private static func link(type rawType: String, id: String) -> OpenShareLinkRecognition {
        let type = rawType.lowercased()
        switch type {
        case "playlist":
            guard isPlaylistID(id), let reference = reference(id: id) else { return .rejected(incomplete) }
            return .playlist(reference)
        case "album", "track", "artist", "show", "episode", "audiobook", "chapter":
            let article = (type == "album" || type == "artist" || type == "episode" || type == "audiobook") ? "an" : "a"
            return .rejected(.notAPlaylist(reason: "That's a link to \(article) \(type) on Spotify, not a playlist. In Spotify, use Share › Copy link to playlist."))
        default:
            return .rejected(notPlaylist)
        }
    }

    /** Spotify ids are 22 base-62 characters. */
    static func isPlaylistID(_ id: String) -> Bool {
        id.utf8.count == 22 && OpenShareLinkSyntax.isAlphanumeric(id)
    }

    static func canonicalURL(playlistID id: String) -> URL? {
        isPlaylistID(id) ? URL(string: "https://open.spotify.com/playlist/\(id)") : nil
    }

    static func reference(id: String) -> OpenSharePlaylistReference? {
        guard let url = canonicalURL(playlistID: id) else { return nil }
        return OpenSharePlaylistReference(provider: .spotify, kind: .playlist, id: id, canonicalURL: url)
    }
}
