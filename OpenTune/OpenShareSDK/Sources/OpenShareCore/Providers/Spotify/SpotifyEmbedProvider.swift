import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct OpenSharePublicPageFetcher: Sendable {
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

    func data(
        for url: URL, maxBytes: Int, timeout: TimeInterval = OpenShareHTTPClient.maxRequestTimeout,
        body: Data? = nil, headers: [String: String] = [:]
    ) async throws -> Data {
        var current = url
        var activeBody = body
        var activeHeaders = headers
        var retriedAfterRateLimit = false
        for _ in 0...OpenShareLimits.maxRedirects {
            try Task.checkCancellation()
            if let problem = OpenShareLinkSyntax.hopProblem(current) {
                throw OpenShareError.invalidURL(reason: "The page wasn't fetched because \(problem).")
            }
            var request = URLRequest(url: current, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            request.httpMethod = activeBody == nil ? "GET" : "POST"
            request.httpBody = activeBody
            request.httpShouldHandleCookies = false
            request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
            for (field, value) in activeHeaders { request.setValue(value, forHTTPHeaderField: field) }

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
                if next.host?.lowercased() != current.host?.lowercased()
                    || next.scheme?.lowercased() != current.scheme?.lowercased()
                    || next.port != current.port {
                    activeHeaders = activeHeaders.filter { $0.key.caseInsensitiveCompare("Authorization") != .orderedSame }
                }
                if result.response.statusCode == 301 || result.response.statusCode == 302 || result.response.statusCode == 303 {
                    activeBody = nil
                }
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

package struct SpotifyEmbedRetrieval: Sendable, Hashable {
    package var tracks: [OpenShareTrack]
    package var title: String
    package var artwork: OpenShareArtwork?
    package var possiblyTruncated: Bool
    package var expectedTotal: Int?
    package var sourceCursor: Int?

    package init(
        tracks: [OpenShareTrack], title: String, artwork: OpenShareArtwork? = nil, possiblyTruncated: Bool,
        expectedTotal: Int? = nil, sourceCursor: Int? = nil
    ) {
        self.tracks = tracks
        self.title = title
        self.artwork = artwork
        self.possiblyTruncated = possiblyTruncated
        self.expectedTotal = expectedTotal
        self.sourceCursor = sourceCursor
    }
}

public final class SpotifyEmbedProvider: OpenShareProvider {
    public let id: OpenShareProviderID = .spotify
    public let capabilities: OpenShareProviderCapabilities = [
        .publicPlaylists, .artwork, .explicitFlags, .summaries, .shortLinks, .batches,
    ]
    public let authorizationRequirement: OpenShareAuthorizationRequirement = .none
    public var urlPatterns: [OpenShareURLPattern] { SpotifyLinkParser.urlPatterns }

    package static let possiblyTruncatedMetadataKey = "possiblyTruncated"
    package static let expectedTotalMetadataKey = "expectedTotal"
    package static let embedTrackLimit = 100
    package static let nextBatchOffsetMetadataKey = "nextBatchOffset"
    static let maxBatchBytes = 4 * 1024 * 1024
    static let batchQueryHash = "bb67e0af06e8d6f52b531f97468ee4acd44cd0f82b988e15c2ea47b1148efc77"
    static let batchEndpoint = URL(string: "https://api-partner.spotify.com/pathfinder/v2/query")!
    static let maxEmbedPageBytes = 512 * 1024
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

    public func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary {
        let retrieved = try await retrieve(reference)
        return OpenSharePlaylistSummary(
            title: retrieved.title,
            source: OpenShareSource(provider: .spotify, playlistID: reference.id, url: reference.canonicalURL),
            artwork: retrieved.artwork,
            trackCount: retrieved.tracks.count
        )
    }

    public func playlist(
        for reference: OpenSharePlaylistReference,
        progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?
    ) async throws -> OpenSharePlaylist {
        let retrieved = try await retrieve(reference)
        progress?(OpenShareRetrievalProgress(loadedTracks: retrieved.tracks.count, totalTracks: retrieved.expectedTotal))
        var metadata: OpenShareMetadata?
        if retrieved.possiblyTruncated {
            metadata = [
                Self.possiblyTruncatedMetadataKey: .bool(true),
                Self.nextBatchOffsetMetadataKey: .number(Double(retrieved.sourceCursor ?? retrieved.tracks.count)),
            ]
        }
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
            throw error
        }
        let page = SpotifyEmbedParser.parse(html)
        guard page.isPlaylistPage else { throw Self.layoutChanged }
        guard page.hasDurations || !page.sawRowShape else { throw Self.layoutChanged }
        let tracks = page.rows.enumerated().map { SpotifyEmbedParser.track($1, position: $0) }
        let expectedTotal = page.expectedTotal
        let possiblyTruncated = tracks.count == Self.embedTrackLimit || (expectedTotal.map { tracks.count < $0 } ?? false)
        return SpotifyEmbedRetrieval(
            tracks: tracks, title: page.title ?? "Untitled playlist", artwork: try? await cover,
            possiblyTruncated: possiblyTruncated, expectedTotal: expectedTotal, sourceCursor: page.lastRowNumber
        )
    }

    public func playlistBatch(for reference: OpenSharePlaylistReference, offset: Int, limit: Int) async throws -> OpenSharePlaylistBatch {
        try check(reference)
        let pageURL = URL(string: "https://open.spotify.com/embed/playlist/\(reference.id)")!
        let pageData = try await fetcher.data(for: pageURL, maxBytes: Self.maxEmbedPageBytes)
        guard let html = String(data: pageData, encoding: .utf8), let token = SpotifyBatchParser.sessionToken(in: html) else {
            throw Self.batchUnavailable
        }
        let start = max(0, offset)
        let count = min(max(1, limit), Self.embedTrackLimit)
        let query: [String: Any] = [
            "operationName": "fetchPlaylist",
            "variables": ["uri": "spotify:playlist:\(reference.id)", "offset": start, "limit": count, "enableWatchFeedEntrypoint": false],
            "extensions": ["persistedQuery": ["version": 1, "sha256Hash": Self.batchQueryHash]],
        ]
        let body = try JSONSerialization.data(withJSONObject: query)
        let data: Data
        do {
            data = try await fetcher.data(
                for: Self.batchEndpoint, maxBytes: Self.maxBatchBytes, body: body,
                headers: [
                    "Authorization": "Bearer \(token)",
                    "Content-Type": "application/json;charset=UTF-8",
                    "Accept": "application/json",
                    "app-platform": "WebPlayer",
                ]
            )
        } catch let error as OpenShareError {
            switch error {
            case .rateLimited, .network: throw error
            default: throw Self.batchUnavailable
            }
        }
        guard let page = SpotifyBatchParser.parse(data, offset: start) else { throw Self.batchUnavailable }
        let consumed = start + page.itemCount
        let more = page.itemCount > 0 && (page.total.map { consumed < $0 } ?? (page.itemCount == count))
        return OpenSharePlaylistBatch(tracks: page.tracks, totalTracks: page.total, nextOffset: more ? consumed : nil)
    }

    static let batchUnavailable = OpenShareError.unsupportedFormat(
        "Spotify didn't allow the rest of this playlist to be read. Import a playlist file to bring over the remaining songs."
    )

    private func check(_ reference: OpenSharePlaylistReference) throws {
        guard reference.provider == .spotify, reference.kind == .playlist else {
            throw OpenShareError.notAPlaylist(reason: "That isn't a Spotify playlist.")
        }
        guard SpotifyLinkParser.isPlaylistID(reference.id) else {
            throw OpenShareError.invalidURL(reason: "That Spotify playlist link isn't complete.")
        }
    }

    static let layoutChanged = OpenShareError.unsupportedFormat(
        "Spotify changed the way its playlist pages are written, so this link can't be read. Import a playlist file instead."
    )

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

enum SpotifyBatchParser {
    struct Page {
        var tracks: [OpenShareTrack]
        var itemCount: Int
        var total: Int?
    }

    static func sessionToken(in html: String) -> String? {
        guard let marker = html.range(of: "\"accessToken\":\"") else { return nil }
        let tail = html[marker.upperBound...]
        guard let end = tail.firstIndex(of: "\"") else { return nil }
        let token = String(tail[..<end])
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard token.count >= 32, token.count <= 512, token.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return token
    }

    static func parse(_ data: Data, offset: Int) -> Page? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let playlist = (root["data"] as? [String: Any])?["playlistV2"] as? [String: Any],
              let content = playlist["content"] as? [String: Any],
              let items = content["items"] as? [[String: Any]] else { return nil }
        var tracks: [OpenShareTrack] = []
        for (index, item) in items.enumerated() {
            guard let wrapper = item["itemV2"] as? [String: Any],
                  let track = wrapper["data"] as? [String: Any],
                  track["__typename"] as? String == "Track",
                  let rawTitle = track["name"] as? String,
                  let title = OpenShareProviderText.clean(rawTitle) else { continue }
            let artistItems = (track["artists"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
            let artists = artistItems.compactMap { (($0["profile"] as? [String: Any])?["name"] as? String).flatMap(OpenShareProviderText.clean) }
            let durationMs = ((track["trackDuration"] as? [String: Any])?["totalMilliseconds"] as? NSNumber)?.int64Value
            let isExplicit = ((track["contentRating"] as? [String: Any])?["label"] as? String) == "EXPLICIT"
            let albumName = ((track["albumOfTrack"] as? [String: Any])?["name"] as? String).flatMap(OpenShareProviderText.clean)
            let position = offset + index
            tracks.append(OpenShareTrack(
                id: "spotify:embed:\(position)",
                title: title,
                artists: artists.map { OpenShareArtist(name: $0) },
                album: albumName.map { OpenShareAlbum(title: $0) },
                durationMs: durationMs.flatMap { $0 > 0 ? $0 : nil },
                isExplicit: isExplicit ? true : nil,
                recordingVersion: isExplicit ? [.explicit] : nil,
                position: position
            ))
        }
        let total = (content["totalCount"] as? NSNumber)?.intValue
        return Page(tracks: tracks, itemCount: items.count, total: total)
    }
}

enum SpotifyEmbedParser {
    struct Row {
        var title: String
        var artists: [String]
        var durationMs: Int64?
        var isExplicit: Bool
    }

    struct Page {
        var title: String?
        var rows: [Row]
        var expectedTotal: Int?
        var sawRowShape: Bool
        var lastRowNumber: Int?

        var isPlaylistPage: Bool { title != nil }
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
        return Page(
            title: title, rows: rows, expectedTotal: songTotal(in: lines.map(\.joined).joined(separator: "\n")),
            sawRowShape: sawRowShape, lastRowNumber: lastNumber > 0 ? lastNumber : nil
        )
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

    struct Line {
        var segments: [String]
        var joined: String { segments.joined() }
    }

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

    static func textLines(_ html: String) -> [Line] {
        var text = html
        text = stripElementBlocks(text, tags: ["script", "style"])
        text = text.replacingOccurrences(
            of: #"</?(div|li|h[1-6]|p|section|article|header|footer|main|ul|ol|tr|td|th|br|hr)[^>]*>"#,
            with: "\n", options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(of: "<[^>]*>", with: "\u{1}", options: [.regularExpression, .caseInsensitive])
        text = decodeHTMLEntities(text)
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { raw in
            Line(segments: raw.split(separator: "\u{1}", omittingEmptySubsequences: false).map { segment in
                segment.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty })
        }.filter { !$0.segments.isEmpty }
    }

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

    static func songTotal(in text: String) -> Int? {
        var search = text[...]
        while let range = search.range(of: "Song", options: .caseInsensitive) {
            let before = search[..<range.lowerBound]
            let digits = before.reversed().prefix(while: { $0.isNumber })
            if let value = Int(String(digits.reversed())), value > 0 {
                let after = search[range.upperBound...]
                if after.hasPrefix("s") || after.first?.isWhitespace == true || after.isEmpty { return value }
            }
            search = search[range.upperBound...]
        }
        return nil
    }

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

    static func artistsAndExplicit(_ segments: [String]) -> (artists: [String], isExplicit: Bool) {
        var segments = segments
        var isExplicit = false
        if segments.count > 1, segments[0] == "E" {
            isExplicit = true
            segments.removeFirst()
        } else if segments.count == 1, segments[0].count > 1, segments[0].first == "E" {
            let rest = String(segments[0].dropFirst())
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
