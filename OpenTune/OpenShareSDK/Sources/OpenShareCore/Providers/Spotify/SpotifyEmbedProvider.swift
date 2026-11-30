import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Shared credential-free page fetcher

/**
 * Fetches one public page with a plain browser client: no cookies, no credentials, no
 * `Authorization` header, no stored credentials, no automatic redirects (each hop is
 * validated before it is followed). Used by the credential-free providers to read the
 * public pages a user pasted. It never follows a token, never calls an internal API and
 * never sends anything but a single GET per call; a 429 is waited out once and retried
 * once, then reported as `OpenShareError.rateLimited`.
 */
struct OpenSharePublicPageFetcher: Sendable {
    /** A normal browser user agent, so providers serve the page they serve any browser. */
    static let browserUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = OpenShareHTTPClient.maxRequestTimeout
        configuration.timeoutIntervalForResource = OpenShareHTTPClient.maxRequestTimeout * 2
        return URLSession(configuration: configuration)
    }()

    private let session: URLSession
    private let sleep: OpenShareHTTPClient.Sleeper

    init(
        session: URLSession? = nil,
        sleep: @escaping OpenShareHTTPClient.Sleeper = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) }
    ) {
        self.session = session ?? Self.defaultSession
        self.sleep = sleep
    }

    /**
     * GETs [url] and returns the body (at most [maxBytes]). Redirects are followed by hand
     * (https only, at most `OpenShareLimits.maxRedirects`); a 429 is waited out once and the
     * request retried once. [timeout] bounds a single request. Throws `OpenShareError`;
     * cancellation surfaces as `CancellationError`.
     */
    func data(for url: URL, maxBytes: Int, timeout: TimeInterval = OpenShareHTTPClient.maxRequestTimeout) async throws -> Data {
        var current = url
        var retriedAfterRateLimit = false
        for _ in 0...OpenShareLimits.maxRedirects {
            try Task.checkCancellation()
            if let problem = OpenShareLinkSyntax.hopProblem(current) {
                throw OpenShareError.invalidURL(reason: "The page wasn't fetched because \(problem).")
            }
            var request = URLRequest(url: current, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            request.httpMethod = "GET"
            request.httpShouldHandleCookies = false
            request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")

            let result: (data: Data, response: HTTPURLResponse)
            do {
                result = try await OpenShareTransport.data(for: request, session: session, limit: .fail(max(0, maxBytes)))
            } catch {
                if OpenShareTransport.isCancellation(error) || Task.isCancelled { throw CancellationError() }
                if error is OpenShareTransport.BodyTooLarge { throw OpenShareError.fileTooLarge(limitBytes: Int64(max(0, maxBytes))) }
                if error is OpenShareTransport.NotHTTP { throw OpenShareError.network("The page sent a response that couldn't be read.") }
                throw OpenShareError.wrap(error) { _ in .network("The page couldn't be reached. Try again.") }
            }

            switch result.response.statusCode {
            case 200..<300:
                return result.data
            case 300..<400:
                guard let location = result.response.value(forHTTPHeaderField: "Location"),
                      let next = URL(string: location, relativeTo: current)?.absoluteURL
                else { throw OpenShareError.network("The page was redirected nowhere.") }
                current = next
            case 401, 403:
                throw OpenShareError.privateOrInaccessible("This playlist")
            case 404, 410:
                throw OpenShareError.notFound("This playlist")
            case 429:
                guard !retriedAfterRateLimit else {
                    throw OpenShareError.rateLimited(retryAfterSeconds: Self.retryAfterSeconds(result.response))
                }
                retriedAfterRateLimit = true
                let wait = OpenShareRetryPolicy.parseRetryAfter(result.response.value(forHTTPHeaderField: "Retry-After"))
                if let wait, wait > 30 {
                    throw OpenShareError.rateLimited(retryAfterSeconds: Int(wait.rounded(.up)))
                }
                do {
                    try await sleep(wait ?? 2)
                } catch {
                    throw CancellationError()
                }
            default:
                throw OpenShareError.network("The page failed (HTTP \(result.response.statusCode)). Try again shortly.")
            }
        }
        throw OpenShareError.network("The page was redirected too many times.")
    }

    private static func retryAfterSeconds(_ response: HTTPURLResponse) -> Int? {
        OpenShareRetryPolicy.parseRetryAfter(response.value(forHTTPHeaderField: "Retry-After")).map { Int(min($0, 86_400).rounded(.up)) }
    }
}

// MARK: - Provider output

/**
 * What reading a Spotify playlist's public embed page produced. The embed page lists at
 * most 100 tracks and carries no total, so a full page (`tracks.count == 100`) only means
 * the playlist *may* contain more; that is `possiblyTruncated`, never a claim of
 * completeness. The transfer engine compares this against what it retrieved.
 */
package struct SpotifyEmbedRetrieval: Sendable, Hashable {
    package var tracks: [OpenShareTrack]
    package var title: String
    package var artwork: OpenShareArtwork?
    /** True when exactly 100 tracks were read — the embed page's cap — or a total was found and fewer tracks were read. */
    package var possiblyTruncated: Bool
    /** A total track count found on the page, when the page states one. Nil in practice: the embed page shows none. */
    package var expectedTotal: Int?

    package init(tracks: [OpenShareTrack], title: String, artwork: OpenShareArtwork? = nil, possiblyTruncated: Bool, expectedTotal: Int? = nil) {
        self.tracks = tracks
        self.title = title
        self.artwork = artwork
        self.possiblyTruncated = possiblyTruncated
        self.expectedTotal = expectedTotal
    }
}

// MARK: - Provider

/**
 * Spotify playlists from their public embed page — no client id, no sign-in, no token.
 *
 * A pasted link is read from `https://open.spotify.com/embed/playlist/{id}`, the page
 * Spotify serves to any browser, plus its public oEmbed endpoint for the title and cover.
 * The embed page lists at most the first 100 tracks (title, artists, `mm:ss` duration, an
 * explicit badge) and no album or ISRC; 100 tracks read therefore means "may contain
 * more", and the playlist metadata carries that flag. Nothing is scraped from the main
 * web player (which needs a session token), no token is extracted from page data, and no
 * internal API is called. The written `.openshare` file is the source of truth from there
 * on; when the page can't be read, or stops looking like a playlist page, the error says
 * so and the file-import fallback is offered instead of a silent partial.
 */
public final class SpotifyEmbedProvider: OpenShareProvider {
    public let id: OpenShareProviderID = .spotify
    public let capabilities: OpenShareProviderCapabilities = [
        .publicPlaylists, .artwork, .explicitFlags, .summaries, .shortLinks,
    ]
    public let authorizationRequirement: OpenShareAuthorizationRequirement = .none
    public var urlPatterns: [OpenShareURLPattern] { SpotifyLinkParser.urlPatterns }

    /** `OpenSharePlaylist.metadata` key: `true` when the embed page may have held more tracks than were read. */
    package static let possiblyTruncatedMetadataKey = "possiblyTruncated"
    /** `OpenSharePlaylist.metadata` key: a total track count stated on the page, when one was found. */
    package static let expectedTotalMetadataKey = "expectedTotal"
    /** Most tracks the embed page lists. */
    package static let embedTrackLimit = 100
    /** Longest embed page read (the page is small; anything larger is not a playlist page). */
    static let maxEmbedPageBytes = 512 * 1024
    /** Longest oEmbed response read. */
    static let maxOEmbedBytes = 64 * 1024

    private let fetcher: OpenSharePublicPageFetcher

    public convenience init(session: URLSession? = nil) {
        self.init(fetcher: OpenSharePublicPageFetcher(session: session))
    }

    init(fetcher: OpenSharePublicPageFetcher) {
        self.fetcher = fetcher
    }

    public func recognize(_ input: String) -> OpenShareLinkRecognition {
        SpotifyLinkParser.recognize(input)
    }

    /** Title, cover and track count from the embed page (oEmbed in parallel for the cover). */
    public func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary {
        let retrieved = try await retrieve(reference)
        return OpenSharePlaylistSummary(
            title: retrieved.title,
            source: OpenShareSource(provider: .spotify, playlistID: reference.id, url: reference.canonicalURL),
            artwork: retrieved.artwork,
            trackCount: retrieved.tracks.count
        )
    }

    /**
     * The playlist's tracks from the embed page, in order. Zero tracks on a page that is
     * recognisably a playlist is an empty playlist; zero tracks on a page that isn't is a
     * layout change, reported as an error rather than a silent partial.
     */
    public func playlist(
        for reference: OpenSharePlaylistReference,
        progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?
    ) async throws -> OpenSharePlaylist {
        let retrieved = try await retrieve(reference)
        progress?(OpenShareRetrievalProgress(loadedTracks: retrieved.tracks.count, totalTracks: retrieved.expectedTotal))
        var metadata: OpenShareMetadata?
        if retrieved.possiblyTruncated { metadata = [Self.possiblyTruncatedMetadataKey: .bool(true)] }
        if let total = retrieved.expectedTotal {
            metadata = (metadata ?? [:]).merging([Self.expectedTotalMetadataKey: .number(Double(total))]) { _, new in new }
        }
        return OpenSharePlaylist(
            id: "spotify:playlist:\(reference.id)",
            title: retrieved.title,
            source: OpenShareSource(provider: .spotify, playlistID: reference.id, url: reference.canonicalURL),
            artwork: retrieved.artwork,
            tracks: retrieved.tracks,
            metadata: metadata
        )
    }

    /** The embed page plus oEmbed in parallel; the page is the authority, oEmbed only adds the cover. */
    func retrieve(_ reference: OpenSharePlaylistReference) async throws -> SpotifyEmbedRetrieval {
        try check(reference)
        let pageURL = URL(string: "https://open.spotify.com/embed/playlist/\(reference.id)")!
        async let pageData = fetcher.data(for: pageURL, maxBytes: Self.maxEmbedPageBytes)
        async let cover = oEmbedCover(for: reference)
        let html: String
        do {
            let data = try await pageData
            guard let text = String(data: data, encoding: .utf8) else { throw Self.layoutChanged }
            html = text
        } catch let error as OpenShareError {
            // A private or deleted playlist answers 404 on the embed page; say that, not "layout changed".
            throw error
        }
        let page = SpotifyEmbedParser.parse(html)
        guard page.isPlaylistPage else { throw Self.layoutChanged }
        // Rows without any duration mean the page changed shape; a page with no rows at
        // all is an empty playlist, which is fine.
        guard page.hasDurations || !page.sawRowShape else { throw Self.layoutChanged }
        let tracks = page.rows.enumerated().map { SpotifyEmbedParser.track($1, position: $0) }
        let expectedTotal = page.expectedTotal
        let possiblyTruncated = tracks.count == Self.embedTrackLimit || (expectedTotal.map { tracks.count < $0 } ?? false)
        return SpotifyEmbedRetrieval(
            tracks: tracks, title: page.title ?? "Untitled playlist", artwork: try? await cover,
            possiblyTruncated: possiblyTruncated, expectedTotal: expectedTotal
        )
    }

    private func check(_ reference: OpenSharePlaylistReference) throws {
        guard reference.provider == .spotify, reference.kind == .playlist else {
            throw OpenShareError.notAPlaylist(reason: "That isn't a Spotify playlist.")
        }
        guard SpotifyLinkParser.isPlaylistID(reference.id) else {
            throw OpenShareError.invalidURL(reason: "That Spotify playlist link isn't complete.")
        }
    }

    /** The embed page stopped looking like a playlist page: fail loudly, never silently partial. */
    static let layoutChanged = OpenShareError.unsupportedFormat(
        "Spotify changed the way its playlist pages are written, so this link can't be read. Import a playlist file instead."
    )

    /**
     * oEmbed metadata (title and 300 px cover) for the playlist. Best-effort: any failure
     * degrades to the embed page alone and never fails the transfer.
     */
    private func oEmbedCover(for reference: OpenSharePlaylistReference) async throws -> OpenShareArtwork? {
        guard let canonical = reference.canonicalURL ?? SpotifyLinkParser.canonicalURL(playlistID: reference.id) else { return nil }
        var components = URLComponents(string: "https://open.spotify.com/oembed")
        components?.queryItems = [URLQueryItem(name: "url", value: canonical.absoluteString)]
        guard let url = components?.url else { return nil }
        let data = try await fetcher.data(for: url, maxBytes: Self.maxOEmbedBytes)
        struct OEmbed: Decodable {
            var thumbnail_url: String?
            var thumbnail_width: Int?
            var thumbnail_height: Int?
        }
        guard let decoded = try? JSONDecoder().decode(OEmbed.self, from: data),
              let raw = decoded.thumbnail_url, let thumbnail = URL(string: raw),
              thumbnail.scheme?.lowercased() == "https", thumbnail.host != nil
        else { return nil }
        return OpenShareArtwork(url: thumbnail, width: decoded.thumbnail_width, height: decoded.thumbnail_height)
    }
}

// MARK: - Embed page parser

/**
 * Reads the Spotify embed page's rendered rows. The page lists tracks as numbered rows —
 * number, title, artists, `mm:ss` — with the explicit badge as its own element before the
 * artist names (the rendered text shows it glued to the first artist, e.g. "EOlivia
 * Rodrigo"). The parser works on the page's own text, split at element boundaries, so a
 * restyled page that keeps the same rows still parses; a page that drops the rows yields
 * zero rows and the provider reports a layout change.
 *
 * Fixture note: the tests' HTML mirrors the live page's rendered text as observed
 * 2026-11-30 (numbered rows, artist lines, `mm:ss` durations, `E` badge element).
 */
enum SpotifyEmbedParser {
    struct Row {
        var title: String
        var artists: [String]
        var durationMs: Int64?
        var isExplicit: Bool
    }

    struct Page {
        /** The playlist title from `<title>`, or nil when the page has none. */
        var title: String?
        var rows: [Row]
        /** A "N songs" total stated on the page, when one was found. */
        var expectedTotal: Int?
        /** True when a numbered row was seen, even if it had no readable duration. */
        var sawRowShape: Bool

        /** True when the page is recognisably a playlist page (it has a title). */
        var isPlaylistPage: Bool { title != nil }
        /** True when at least one row carries a duration. */
        var hasDurations: Bool { rows.contains { $0.durationMs != nil } }
    }

    static func parse(_ html: String) -> Page {
        let title = pageTitle(html)
        let lines = textLines(html)
        var rows: [Row] = []
        var sawRowShape = false
        var index = 0
        var lastNumber = 0
        while index < lines.count, rows.count < SpotifyEmbedProvider.embedTrackLimit {
            let line = lines[index]
            guard let (number, rest) = trackStart(line.joined) else {
                index += 1
                continue
            }
            sawRowShape = true
            // Rows run 1, 2, 3…; a smaller number means the list ended.
            guard number > lastNumber else { break }
            var next = index + 1
            var titleText = rest
            if titleText.isEmpty {
                guard next < lines.count else { break }
                titleText = lines[next].joined
                next += 1
            }
            guard next < lines.count else { break }
            let artistLine = lines[next]
            next += 1
            let (artists, isExplicit) = artistsAndExplicit(artistLine.segments)
            guard next < lines.count else { break }
            let durationLine = lines[next].joined
            next += 1
            guard let durationMs = duration(milliseconds: durationLine) else {
                // A row without a readable duration isn't a track row; keep scanning after it.
                index = next
                continue
            }
            guard let cleanTitle = OpenShareProviderText.clean(titleText) else {
                index = next
                continue
            }
            lastNumber = number
            rows.append(Row(title: cleanTitle, artists: artists, durationMs: durationMs, isExplicit: isExplicit))
            index = next
        }
        return Page(title: title, rows: rows, expectedTotal: songTotal(in: lines.map(\.joined).joined(separator: "\n")), sawRowShape: sawRowShape)
    }

    static func track(_ row: Row, position: Int) -> OpenShareTrack {
        OpenShareTrack(
            id: "spotify:embed:\(position)",
            title: row.title,
            artists: row.artists.map { OpenShareArtist(name: $0) },
            durationMs: row.durationMs,
            isExplicit: row.isExplicit ? true : nil,
            recordingVersion: row.isExplicit ? [.explicit] : nil,
            position: position
        )
    }

    // MARK: Lines

    /** One visible line: its text segments, split where elements divide them. */
    struct Line {
        var segments: [String]
        var joined: String { segments.joined() }
    }

    /** Removes whole `<script>…</script>` / `<style>…</style>` blocks (case-insensitive). */
    static func stripElementBlocks(_ html: String, tags: [String]) -> String {
        var text = html
        for tag in tags {
            var search = text.startIndex
            while let open = text.range(of: "<\(tag)", options: .caseInsensitive, range: search..<text.endIndex) {
                guard let openAngle = text[open.lowerBound...].firstIndex(of: ">"),
                      let close = text.range(of: "</\(tag)", options: .caseInsensitive, range: openAngle..<text.endIndex),
                      let closeAngle = text[close.lowerBound...].firstIndex(of: ">")
                else { break }
                text.removeSubrange(open.lowerBound...closeAngle)
                search = open.lowerBound
            }
        }
        return text
    }

    /** The page's visible text as lines, keeping element boundaries as segment breaks. */
    static func textLines(_ html: String) -> [Line] {
        var text = html
        // Embedded scripts and styles are data, not visible rows; drop them first so a
        // JSON payload that mentions a number or a duration can't invent tracks.
        text = stripElementBlocks(text, tags: ["script", "style"])
        // Block elements start a new line; <br> too.
        text = text.replacingOccurrences(
            of: #"</?(div|li|h[1-6]|p|section|article|header|footer|main|ul|ol|tr|td|th|br|hr)[^>]*>"#,
            with: "\n", options: [.regularExpression, .caseInsensitive]
        )
        // Every other tag is a segment break inside a line.
        text = text.replacingOccurrences(of: "<[^>]*>", with: "\u{1}", options: [.regularExpression, .caseInsensitive])
        text = decodeHTMLEntities(text)
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { raw in
            Line(segments: raw.split(separator: "\u{1}", omittingEmptySubsequences: false).map { segment in
                segment.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty })
        }.filter { !$0.segments.isEmpty }
    }

    /** The `<title>` text, without Spotify's suffixes, or nil. */
    static func pageTitle(_ html: String) -> String? {
        guard let open = html.range(of: "<title", options: .caseInsensitive),
              let closeAngle = html[open.upperBound...].firstIndex(of: ">"),
              let close = html[closeAngle...].range(of: "</title", options: .caseInsensitive)
        else { return nil }
        var title = String(html[html.index(after: closeAngle)..<close.lowerBound])
        title = decodeHTMLEntities(title).trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" - Spotify | Spotify", " | Spotify", " - Spotify"] where title.hasSuffix(suffix) {
            title = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return OpenShareProviderText.clean(title)
    }

    /** A "N songs" total stated on the page, when one is present (best-effort; usually none). */
    static func songTotal(in text: String) -> Int? {
        var search = text[...]
        while let range = search.range(of: "Song", options: .caseInsensitive) {
            let before = search[..<range.lowerBound]
            let digits = before.reversed().prefix(while: { $0.isNumber })
            if let value = Int(String(digits.reversed())), value > 0 {
                // Only "N Song(s)"; "Songs" plural is the usual wording, singular for one.
                let after = search[range.upperBound...]
                if after.hasPrefix("s") || after.first?.isWhitespace == true || after.isEmpty { return value }
            }
            search = search[range.upperBound...]
        }
        return nil
    }

    // MARK: Rows

    /** A track row starts with "N." (or a bare "N" on its own line); the rest is the title, if any. */
    static func trackStart(_ text: String) -> (number: Int, rest: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let dot = trimmed.firstIndex(of: ".") {
            let head = String(trimmed[..<dot])
            guard let number = Int(head), number > 0 else { return nil }
            let rest = String(trimmed[trimmed.index(after: dot)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (number, rest.trimmingCharacters(in: CharacterSet(charactersIn: "# ")))
        }
        if let number = Int(trimmed), number > 0 { return (number, "") }
        return nil
    }

    /**
     * The artists line: the explicit badge is its own element ("E") before the names, or —
     * when the page glued it to the first name — a leading "E" on a multi-word name
     * ("EOlivia Rodrigo"). A name that merely starts with E ("EADÉLA", "Elton John") is
     * left alone: the badge is only stripped when removing it leaves a capitalised name.
     */
    static func artistsAndExplicit(_ segments: [String]) -> (artists: [String], isExplicit: Bool) {
        var segments = segments
        var isExplicit = false
        if segments.count > 1, segments[0] == "E" {
            isExplicit = true
            segments.removeFirst()
        } else if segments.count == 1, segments[0].count > 1, segments[0].first == "E" {
            let rest = String(segments[0].dropFirst())
            // "EOlivia Rodrigo" → badge + "Olivia Rodrigo"; "EEminem" → badge + "Eminem".
            // "EADÉLA" (one word) and "Elton John" (E + lowercase) are names, not badges.
            if rest.contains(" "), rest.first?.isUppercase == true {
                isExplicit = true
                segments[0] = rest
            } else if segments[0].hasPrefix("EE"), segments[0].dropFirst(2).first?.isUppercase == true {
                isExplicit = true
                segments[0] = rest
            }
        }
        let text = segments.joined()
        let artists = text.split(separator: ",", omittingEmptySubsequences: true).compactMap { part in
            OpenShareProviderText.clean(String(part))
        }
        return (artists, isExplicit)
    }

    /** "mm:ss" (or "h:mm:ss") → milliseconds; nil when it isn't a duration. */
    static func duration(milliseconds text: String) -> Int64? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard parts.count == 2 || parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let seconds = Int64(parts.last!), seconds < 60
        else { return nil }
        if parts.count == 2, let minutes = Int64(parts[0]) {
            return (minutes * 60 + seconds) * 1000
        }
        if parts.count == 3, let hours = Int64(parts[0]), let minutes = Int64(parts[1]), minutes < 60 {
            return ((hours * 3600) + (minutes * 60) + seconds) * 1000
        }
        return nil
    }

    /** "&amp;", "&lt;", "&#39;", "&#x27;" and friends, decoded. */
    static func decodeHTMLEntities(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] == "&", let semi = text[index...].firstIndex(of: ";"),
                  text.distance(from: index, to: semi) <= 10
            else {
                result.append(text[index])
                index = text.index(after: index)
                continue
            }
            let entity = String(text[text.index(after: index)..<semi])
            switch entity {
            case "amp": result.append("&")
            case "lt": result.append("<")
            case "gt": result.append(">")
            case "quot": result.append("\"")
            case "apos", "#39", "#x27", "#X27": result.append("'")
            case "nbsp": result.append(" ")
            case "copy": result.append("©")
            case "reg": result.append("®")
            case "hellip": result.append("…")
            case "mdash": result.append("—")
            case "ndash": result.append("–")
            case "lsquo": result.append("‘")
            case "rsquo": result.append("’")
            case "ldquo": result.append("“")
            case "rdquo": result.append("”")
            default:
                if entity.hasPrefix("#x") || entity.hasPrefix("#X"),
                   let value = UInt32(entity.dropFirst(2), radix: 16), let scalar = Unicode.Scalar(value) {
                    result.append(Character(scalar))
                } else if entity.hasPrefix("#"), let value = UInt32(entity.dropFirst()), let scalar = Unicode.Scalar(value) {
                    result.append(Character(scalar))
                } else {
                    result.append("&\(entity);")
                }
            }
            index = text.index(after: semi)
        }
        return result
    }
}
