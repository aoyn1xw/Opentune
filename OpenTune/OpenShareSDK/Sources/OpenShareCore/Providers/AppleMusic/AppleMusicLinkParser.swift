import Foundation

package enum AppleMusicLinkParser {
    package static let hosts: [String] = ["music.apple.com", "embed.music.apple.com", "geo.music.apple.com", "itunes.apple.com"]

    package static let urlPatterns: [OpenShareURLPattern] = [
        OpenShareURLPattern(hosts: hosts, example: "https://music.apple.com/us/playlist/…/pl.…"),
        OpenShareURLPattern(hosts: hosts, example: "https://music.apple.com/us/album/…/…"),
        OpenShareURLPattern(hosts: hosts, example: "https://music.apple.com/library/playlist/p.…"),
    ]

    private static let copyAgain = "Use Share › Copy Link in Apple Music and paste it again."
    private static let notPlaylist = OpenShareError.notAPlaylist(reason: "That Apple Music link doesn't point to a playlist or album.")

    package static func recognize(_ input: String) -> OpenShareLinkRecognition {
        guard case let .success(link) = OpenShareLinkSyntax.parseHTTPS(input, bareHosts: Set(hosts)), hosts.contains(link.host) else {
            return .notRecognized
        }
        var segments = link.pathSegments
        var storefront: String?
        if let first = segments.first, isStorefront(first) {
            storefront = first.lowercased()
            segments.removeFirst()
        }
        guard let type = segments.first?.lowercased() else { return .rejected(notPlaylist) }
        if type == "library" {
            segments.removeFirst()
            guard segments.first?.lowercased() == "playlist" else {
                return .rejected(.notAPlaylist(reason: "That link opens a part of your Apple Music library that isn't a playlist."))
            }
            guard segments.count >= 2, isLibraryPlaylistID(segments[segments.count - 1]) else { return .rejected(incomplete("playlist")) }
            return playlist(kind: .libraryPlaylist, id: segments[segments.count - 1], storefront: nil, path: ["library", "playlist"])
        }

        var last = segments.count >= 2 ? segments[segments.count - 1] : ""
        if last.hasPrefix("id"), last.utf8.count > 2 { last.removeFirst(2) }
        let slug = segments.count >= 3 ? segments[1] : nil
        switch type {
        case "playlist":
            if isLibraryPlaylistID(last) {
                return playlist(kind: .libraryPlaylist, id: last, storefront: nil, path: ["library", "playlist"])
            }
            guard isCatalogPlaylistID(last) else { return .rejected(incomplete("playlist")) }
            return playlist(kind: .playlist, id: last, storefront: storefront, path: [storefront, "playlist", slug].compactMap { $0 })
        case "album":
            guard isNumericID(last) else { return .rejected(incomplete("album")) }
            if link.queryItems.contains(where: { $0.name == "i" }) {
                return .rejected(.notAPlaylist(reason: "That link points to a single song on an album, not a playlist. Share the album or a playlist instead."))
            }
            return playlist(kind: .album, id: last, storefront: storefront, path: [storefront, "album", slug].compactMap { $0 })
        case "song":
            return .rejected(.notAPlaylist(reason: "That's a link to a single song on Apple Music, not a playlist."))
        case "station", "artist", "music-video", "curator", "room", "radio", "browse", "search", "multi-room", "tv-season", "post":
            let name = type.replacingOccurrences(of: "-", with: " ")
            return .rejected(.notAPlaylist(reason: "Apple Music \(name) links can't be transferred. Paste a playlist or album link."))
        default:
            return .rejected(notPlaylist)
        }
    }

    private static func incomplete(_ what: String) -> OpenShareError {
        .invalidURL(reason: "That Apple Music \(what) link is incomplete. \(copyAgain)")
    }

    private static func playlist(kind: OpenSharePlaylistReference.Kind, id: String, storefront: String?, path: [String]) -> OpenShareLinkRecognition {
        .playlist(OpenSharePlaylistReference(
            provider: .appleMusic, kind: kind, id: id, storefront: storefront,
            canonicalURL: canonicalURL(path: path + [id])
        ))
    }

    private static func canonicalURL(path: [String]) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "music.apple.com"
        let encoded = path.map { segment in
            segment.removingPercentEncoding.flatMap { $0.addingPercentEncoding(withAllowedCharacters: segmentAllowed) } ?? ""
        }
        guard !encoded.contains("") else { return nil }
        components.percentEncodedPath = "/" + encoded.joined(separator: "/")
        return components.url
    }

    private static let segmentAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func isStorefront(_ text: String) -> Bool {
        text.utf8.count == 2 && text.unicodeScalars.allSatisfy(OpenShareLinkSyntax.isASCIILetter)
    }

    package static func isCatalogPlaylistID(_ text: String) -> Bool {
        text.hasPrefix("pl.") && isIDBody(text.dropFirst(3))
    }

    package static func isLibraryPlaylistID(_ text: String) -> Bool {
        text.hasPrefix("p.") && isIDBody(text.dropFirst(2))
    }

    package static func isNumericID(_ text: String) -> Bool {
        (1...20).contains(text.utf8.count) && text.unicodeScalars.allSatisfy(OpenShareLinkSyntax.isASCIIDigit)
    }

    private static func isIDBody(_ body: Substring) -> Bool {
        (1...64).contains(body.utf8.count) && body.unicodeScalars.allSatisfy {
            OpenShareLinkSyntax.isASCIILetter($0) || OpenShareLinkSyntax.isASCIIDigit($0) || $0 == "-"
        }
    }
}
