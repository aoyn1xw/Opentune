import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Provider output

/**
 * What reading an Apple Music playlist's public page produced. The page states its own
 * total ("N Songs" in the description), so `expectedTotal` is usually known and
 * `isPartial` is exact: fewer tracks read than the page states means the transfer is
 * honestly partial, never a silent success. The transfer engine compares this against
 * what it retrieved.
 */
package struct AppleMusicPageRetrieval: Sendable, Hashable {
    package var tracks: [OpenShareTrack]
    package var title: String
    package var description: String?
    package var artwork: OpenShareArtwork?
    /** The "N Songs" total the page states; nil when the page states none. */
    package var expectedTotal: Int?

    package init(
        tracks: [OpenShareTrack], title: String, description: String? = nil, artwork: OpenShareArtwork? = nil,
        expectedTotal: Int? = nil
    ) {
        self.tracks = tracks
        self.title = title
        self.description = description
        self.artwork = artwork
        self.expectedTotal = expectedTotal
    }

    /** True when the page states more tracks than were read. */
    package var isPartial: Bool { expectedTotal.map { tracks.count < $0 } ?? false }
}

// MARK: - Provider

/**
 * Apple Music playlists from their public page — no developer token, no MusicKit App
 * Service, no user permission, no sign-in.
 *
 * A pasted link is read from `https://music.apple.com/…`, the page Apple serves to any
 * browser: the tracklist from the page payload (the `application/ld+json` MusicPlaylist
 * block first, else the page's serialized server-data JSON blob — parsed only, never
 * executed), the total from the page's "N Songs" description, and the cover from
 * `og:image`. Tracks are then enriched from the public iTunes Search API (no key):
 * album, exact duration, explicitness, disc/track numbers and release date — best-effort,
 * never failing the transfer. No token in any page payload is ever read or used, and no
 * internal API (amp-api or anything else) is called. A library playlist (`p.…`) can't be
 * read from a public page and is rejected with a pointer at file export instead.
 */
public final class AppleMusicPageProvider: OpenShareProvider {
    public let id: OpenShareProviderID = .appleMusic
    public let capabilities: OpenShareProviderCapabilities = [
        .publicPlaylists, .albums, .artwork, .descriptions, .explicitFlags, .releaseDates, .summaries,
    ]
    public let authorizationRequirement: OpenShareAuthorizationRequirement = .none
    public var urlPatterns: [OpenShareURLPattern] { AppleMusicLinkParser.urlPatterns }

    /** `OpenSharePlaylist.metadata` key: the "N Songs" total the page stated. */
    package static let expectedTotalMetadataKey = "expectedTotal"
    /** Longest Apple Music page read (the payload is large; anything larger is not a playlist page). */
    static let maxPageBytes = 2 * 1024 * 1024

    private let fetcher: OpenSharePublicPageFetcher
    private let enricher: ITunesSearchEnricher

    public init(session: URLSession? = nil) {
        let fetcher = OpenSharePublicPageFetcher(session: session)
        self.fetcher = fetcher
        self.enricher = ITunesSearchEnricher(fetcher: fetcher)
    }

    init(fetcher: OpenSharePublicPageFetcher) {
        self.fetcher = fetcher
        self.enricher = ITunesSearchEnricher(fetcher: fetcher)
    }

    public func recognize(_ input: String) -> OpenShareLinkRecognition {
        switch AppleMusicLinkParser.recognize(input) {
        case let .playlist(reference) where reference.kind == .libraryPlaylist:
            // A personal library has no public page; only an export can carry it out.
            return .rejected(.privateOrInaccessible(
                "This playlist in your Apple Music library"
            ))
        default:
            return AppleMusicLinkParser.recognize(input)
        }
    }

    /** Title, description, cover and track count from the page (no enrichment for a preview). */
    public func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary {
        let retrieved = try await retrieve(reference, enrich: false)
        return OpenSharePlaylistSummary(
            title: retrieved.title,
            description: retrieved.description,
            source: OpenShareSource(
                provider: .appleMusic, playlistID: reference.id, url: reference.canonicalURL, storefront: reference.storefront
            ),
            artwork: retrieved.artwork,
            trackCount: retrieved.expectedTotal ?? retrieved.tracks.count
        )
    }

    /**
     * The playlist's tracks from the page, enriched from iTunes Search, in order. Zero
     * tracks on a page that is recognisably a playlist is an empty playlist; zero tracks
     * on a page that isn't — or tracks with no durations at all — is a layout change,
     * reported as an error rather than a silent partial.
     */
    public func playlist(
        for reference: OpenSharePlaylistReference,
        progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?
    ) async throws -> OpenSharePlaylist {
        let retrieved = try await retrieve(reference, enrich: true)
        progress?(OpenShareRetrievalProgress(loadedTracks: retrieved.tracks.count, totalTracks: retrieved.expectedTotal))
        var metadata: OpenShareMetadata?
        if let total = retrieved.expectedTotal { metadata = [Self.expectedTotalMetadataKey: .number(Double(total))] }
        return OpenSharePlaylist(
            id: "appleMusic:\(reference.kind.rawValue):\(reference.id)",
            title: retrieved.title,
            description: retrieved.description,
            source: OpenShareSource(
                provider: .appleMusic, playlistID: reference.id, url: reference.canonicalURL, storefront: reference.storefront
            ),
            artwork: retrieved.artwork,
            tracks: retrieved.tracks,
            metadata: metadata
        )
    }

    /** Fetches the canonical page once and parses it; enrichment is best-effort and separate. */
    func retrieve(_ reference: OpenSharePlaylistReference, enrich: Bool) async throws -> AppleMusicPageRetrieval {
        try check(reference)
        guard let url = reference.canonicalURL else {
            throw OpenShareError.invalidURL(reason: "That Apple Music link isn't complete.")
        }
        let data = try await fetcher.data(for: url, maxBytes: Self.maxPageBytes)
        guard let html = String(data: data, encoding: .utf8) else { throw Self.layoutChanged }
        let page = AppleMusicPageParser.parse(html)
        guard page.isPlaylistPage else { throw Self.layoutChanged }
        guard page.hasDurations || page.tracks.isEmpty else { throw Self.layoutChanged }
        var tracks = page.tracks.enumerated().map { AppleMusicPageParser.track($1, position: $0) }
        if enrich, !tracks.isEmpty {
            tracks = await enricher.enrich(tracks, country: reference.storefront?.uppercased() ?? "US")
        }
        return AppleMusicPageRetrieval(
            tracks: tracks, title: page.title ?? "Untitled playlist", description: page.description,
            artwork: page.artwork, expectedTotal: page.expectedTotal
        )
    }

    private func check(_ reference: OpenSharePlaylistReference) throws {
        guard reference.provider == .appleMusic else {
            throw OpenShareError.notAPlaylist(reason: "That isn't an Apple Music link.")
        }
        switch reference.kind {
        case .playlist:
            guard AppleMusicLinkParser.isCatalogPlaylistID(reference.id) else {
                throw OpenShareError.invalidURL(reason: "That Apple Music link is incomplete.")
            }
        case .libraryPlaylist:
            throw OpenShareError.privateOrInaccessible("This playlist in your Apple Music library")
        case .album:
            guard AppleMusicLinkParser.isNumericID(reference.id) else {
                throw OpenShareError.invalidURL(reason: "That Apple Music link is incomplete.")
            }
        }
    }

    /** The page stopped looking like a playlist page: fail loudly, never silently partial. */
    static let layoutChanged = OpenShareError.unsupportedFormat(
        "Apple Music changed the way its playlist pages are written, so this link can't be read. Import a playlist file instead."
    )
}

// MARK: - Page parser

/**
 * Reads an Apple Music playlist page's own payload. First the `application/ld+json`
 * MusicPlaylist/MusicAlbum block, when it carries the full track array; otherwise the
 * page's serialized server-data JSON blob, searched generically for the longest array of
 * track-like objects. Only track fields are ever read — any token in a payload is never
 * looked at, let alone used to call anything. The total comes from the page's "N Songs"
 * description.
 *
 * Fixture note: the tests' JSON-LD and server-data blobs mirror the shapes the live
 * pages expose as observed 2026-11-30 (schema.org MusicPlaylist with MusicRecording
 * tracks; server data as nested JSON with title/subtitle/duration items).
 */
enum AppleMusicPageParser {
    /** One track as the page states it; enrichment fills the gaps later. */
    struct PageTrack {
        var title: String
        var artistText: String
        var albumTitle: String?
        var durationMs: Int64?
        var isExplicit: Bool?
        var sourceID: String?
        var releaseDate: String?
    }

    struct Page {
        var title: String?
        var description: String?
        var artwork: OpenShareArtwork?
        var tracks: [PageTrack]
        var expectedTotal: Int?

        var isPlaylistPage: Bool { title != nil }
        var hasDurations: Bool { tracks.contains { $0.durationMs != nil } }
    }

    static func parse(_ html: String) -> Page {
        let meta = Meta(html: html)
        var tracks: [PageTrack] = []
        var title = jsonLDTitleAndTracks(html, into: &tracks)
        if tracks.isEmpty {
            title = blobTitleAndTracks(html, into: &tracks) ?? title
        }
        let description = meta.description
        let expectedTotal = description.flatMap { songTotal(in: $0) }
        let cleanDescription = description.map { stripSongTotal($0) }
        let finalTitle = title ?? meta.title
        return Page(
            title: finalTitle.flatMap { OpenShareProviderText.clean($0) },
            description: cleanDescription.flatMap { OpenShareProviderText.clean($0) },
            artwork: meta.artwork,
            tracks: tracks,
            expectedTotal: expectedTotal
        )
    }

    static func track(_ pageTrack: PageTrack, position: Int) -> OpenShareTrack {
        OpenShareTrack(
            id: "appleMusic:page:\(position)",
            title: pageTrack.title.trimmingCharacters(in: .whitespacesAndNewlines),
            artists: AppleMusicNormalizer.splitArtistName(pageTrack.artistText).map { OpenShareArtist(name: $0) },
            album: pageTrack.albumTitle.flatMap { OpenShareProviderText.clean($0) }.map { OpenShareAlbum(title: $0) },
            durationMs: pageTrack.durationMs,
            sourceID: pageTrack.sourceID,
            releaseDate: pageTrack.releaseDate,
            isExplicit: pageTrack.isExplicit,
            position: position
        )
    }

    // MARK: Meta

    /** The page's `<meta>` description/title/image, read without a parser. */
    struct Meta {
        var description: String?
        var title: String?
        var artwork: OpenShareArtwork?

        init(html: String) {
            var search = html[...]
            while let tag = Meta.nextMetaTag(in: &search) {
                let name = tag.attribute("name") ?? tag.attribute("property")
                guard let rawContent = tag.attribute("content"), !rawContent.isEmpty else { continue }
                // Attribute values are entity-encoded ("R&amp;B" is really "R&B").
                let content = SpotifyEmbedParser.decodeHTMLEntities(rawContent)
                switch name?.lowercased() {
                case "description", "og:description", "twitter:description":
                    if description == nil { description = content }
                case "og:title", "twitter:title":
                    if title == nil { title = Meta.stripSuffix(content) }
                case "og:image", "twitter:image":
                    if artwork == nil, let url = URL(string: content), url.scheme?.lowercased() == "https" {
                        artwork = OpenShareArtwork(url: url)
                    }
                default: break
                }
            }
            if title == nil, let raw = AppleMusicPageParser.pageTitleTag(html) {
                title = Meta.stripSuffix(raw)
            }
        }

        /** "Today's Hits - Playlist - Apple Music" → "Today's Hits". */
        static func stripSuffix(_ text: String) -> String {
            var title = text.trimmingCharacters(in: .whitespacesAndNewlines)
            for suffix in [" - Playlist - Apple Music", " - Album - Apple Music", " - Single - Apple Music", " - Apple Music"] {
                if title.hasSuffix(suffix) { title = String(title.dropLast(suffix.count)) }
            }
            return title
        }

        /** The next `<meta …>` tag's attribute text, or nil. */
        static func nextMetaTag(in search: inout Substring) -> String? {
            guard let open = search.range(of: "<meta", options: .caseInsensitive),
                  let close = search[open.upperBound...].firstIndex(of: ">")
            else { return nil }
            let attributes = String(search[open.upperBound..<close])
            search = search[search.index(after: close)...]
            return attributes
        }
    }

    static func pageTitleTag(_ html: String) -> String? {
        guard let open = html.range(of: "<title", options: .caseInsensitive),
              let closeAngle = html[open.upperBound...].firstIndex(of: ">"),
              let close = html[closeAngle...].range(of: "</title", options: .caseInsensitive)
        else { return nil }
        return SpotifyEmbedParser.decodeHTMLEntities(String(html[html.index(after: closeAngle)..<close.lowerBound]))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /** "70 Songs" / "1 Song" in a description → the total. */
    static func songTotal(in text: String) -> Int? {
        var search = text[...]
        while let range = search.range(of: "Song", options: .caseInsensitive) {
            let digits = search[..<range.lowerBound].reversed().prefix(while: { $0.isNumber })
            if let value = Int(String(digits.reversed())), value > 0 {
                let after = search[range.upperBound...]
                if after.hasPrefix("s") || after.first?.isWhitespace == true || after.first == "." || after.isEmpty { return value }
            }
            search = search[range.upperBound...]
        }
        return nil
    }

    /** The description without its trailing "N Songs…" sentence. */
    static func stripSongTotal(_ text: String) -> String {
        guard let range = text.range(of: "Song", options: .caseInsensitive) else { return text }
        let digits = text[..<range.lowerBound].reversed().prefix(while: { $0.isNumber })
        guard !digits.isEmpty else { return text }
        var cut = text[..<text.index(range.lowerBound, offsetBy: -digits.count)]
        while cut.last == " " || cut.last == "." { cut = cut.dropLast() }
        return String(cut)
    }

    // MARK: JSON-LD

    /** The MusicPlaylist/MusicAlbum block's name and tracks; nil when there is no usable block. */
    static func jsonLDTitleAndTracks(_ html: String, into tracks: inout [PageTrack]) -> String? {
        var search = html[...]
        while let block = nextScriptBlock(in: &search, type: "application/ld+json") {
            guard let json = try? JSONSerialization.jsonObject(with: Data(block.utf8)) else { continue }
            if let found = findPlaylist(in: json, into: &tracks) { return found }
        }
        return nil
    }

    /** Recursively finds a MusicPlaylist/MusicAlbum object and reads its tracks. */
    static func findPlaylist(in value: Any, into tracks: inout [PageTrack]) -> String? {
        if let dict = value as? [String: Any] {
            let type = (dict["@type"] as? String)?.lowercased() ?? ""
            if type == "musicplaylist" || type == "musicalbum" {
                let name = dict["name"] as? String
                if let rawTracks = dict["track"] {
                    tracks = readTrackArray(rawTracks)
                    if !tracks.isEmpty { return name }
                }
            }
            for child in dict.values {
                if let found = findPlaylist(in: child, into: &tracks) { return found }
            }
        } else if let array = value as? [Any] {
            for child in array {
                if let found = findPlaylist(in: child, into: &tracks) { return found }
            }
        }
        return nil
    }

    /** A MusicRecording array (or an ItemList of them) → page tracks. */
    static func readTrackArray(_ value: Any) -> [PageTrack] {
        var items: [Any] = []
        if let array = value as? [Any] { items = array }
        else if let dict = value as? [String: Any], let elements = dict["itemListElement"] as? [Any] { items = elements }
        else { return [] }
        return items.compactMap { item -> PageTrack? in
            var recording = item
            if let wrapper = item as? [String: Any], let inner = wrapper["item"] { recording = inner }
            guard let dict = recording as? [String: Any] else { return nil }
            return recordingTrack(dict)
        }
    }

    /** One MusicRecording: name, artist, ISO 8601 duration, album. */
    static func recordingTrack(_ dict: [String: Any]) -> PageTrack? {
        guard let title = (dict["name"] as? String).flatMap({ OpenShareProviderText.clean($0) }) else { return nil }
        var artistText = ""
        if let artist = dict["byArtist"] {
            artistText = artistNames(artist).joined(separator: ", ")
        }
        let album: String?
        if let inAlbum = dict["inAlbum"] as? [String: Any] { album = inAlbum["name"] as? String }
        else if let inAlbum = dict["inAlbum"] as? String { album = inAlbum }
        else { album = nil }
        var durationMs: Int64?
        if let duration = dict["duration"] as? String { durationMs = iso8601DurationMs(duration) ?? clockDurationMs(duration) }
        return PageTrack(
            title: title, artistText: artistText, albumTitle: album, durationMs: durationMs,
            sourceID: (dict["identifier"] as? String) ?? (dict["url"] as? String)
        )
    }

    /** byArtist as a name, an object with one, or a list of them. */
    static func artistNames(_ value: Any) -> [String] {
        if let name = value as? String { return [name] }
        if let dict = value as? [String: Any], let name = dict["name"] as? String { return [name] }
        if let array = value as? [Any] { return array.flatMap { artistNames($0) } }
        return []
    }

    // MARK: Server-data blob

    /** The serialized server-data blob's title and tracks; nil when no blob yields tracks. */
    static func blobTitleAndTracks(_ html: String, into tracks: inout [PageTrack]) -> String? {
        var search = html[...]
        var best: (title: String?, tracks: [PageTrack])?
        while let block = nextScriptBlock(in: &search, type: nil) {
            let trimmed = block.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let json = jsonInScript(trimmed) else { continue }
            var candidate: [PageTrack] = []
            let title = findTrackArray(in: json, into: &candidate)
            if candidate.count > (best?.tracks.count ?? 0) { best = (title, candidate) }
        }
        guard let best, !best.tracks.isEmpty else { return nil }
        tracks = best.tracks
        return best.title
    }

    /** The JSON object inside a script block (an assignment's `{…}` or a bare object). */
    static func jsonInScript(_ script: String) -> Any? {
        guard let open = script.firstIndex(of: "{"), let close = script.lastIndex(of: "}"), open <= close else { return nil }
        let text = String(script[open...close])
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data, options: [.allowFragments])
        else { return nil }
        return json
    }

    /**
     * Recursively finds the longest array of track-like objects (a string `name`/`title`
     * plus an artist field). Only track fields are read; keys that could carry a token
     * (`token`, `accessToken`, …) are never looked at.
     */
    static func findTrackArray(in value: Any, into tracks: inout [PageTrack]) -> String? {
        if let array = value as? [Any] {
            let read = array.compactMap { blobTrack($0) }
            if !read.isEmpty, read.count >= max(1, array.count / 2) {
                // A real tracklist: most entries are tracks, not a mixed bag.
                if read.count > tracks.count { tracks = read }
            }
            for child in array {
                if let found = findTrackArray(in: child, into: &tracks) { return found }
            }
            return nil
        }
        if let dict = value as? [String: Any] {
            var title: String?
            if let name = dict["name"] as? String, dict["track"] != nil || dict["tracks"] != nil { title = name }
            for child in dict.values {
                if let found = findTrackArray(in: child, into: &tracks) { title = title ?? found }
            }
            return title
        }
        return nil
    }

    /** One server-data track item: title, artist, duration (clock, ISO or number), album, explicit flag. */
    static func blobTrack(_ value: Any) -> PageTrack? {
        guard let dict = value as? [String: Any],
              let title = ((dict["title"] as? String) ?? (dict["name"] as? String)).flatMap({ OpenShareProviderText.clean($0) })
        else { return nil }
        var artistText = ""
        if let artist = dict["artist"] ?? dict["artistName"] ?? dict["byArtist"] {
            artistText = artistNames(artist).joined(separator: ", ")
        } else if let subtitle = dict["subtitle"] as? String {
            artistText = subtitle
        }
        var durationMs: Int64?
        if let duration = dict["duration"] as? String {
            durationMs = clockDurationMs(duration) ?? iso8601DurationMs(duration)
        } else if let duration = dict["durationText"] as? String {
            durationMs = clockDurationMs(duration)
        } else if let millis = dict["trackTimeMillis"] as? NSNumber {
            durationMs = millis.int64Value > 0 ? millis.int64Value : nil
        } else if let millis = dict["durationMs"] as? NSNumber {
            durationMs = millis.int64Value > 0 ? millis.int64Value : nil
        } else if let seconds = dict["durationSeconds"] as? NSNumber {
            durationMs = seconds.doubleValue > 0 ? Int64((seconds.doubleValue * 1000).rounded()) : nil
        } else if let seconds = dict["duration"] as? NSNumber {
            // A bare number: the CSV codec's rule — at least 10 000 is milliseconds, else seconds.
            durationMs = seconds.doubleValue >= 10_000 ? Int64(seconds.doubleValue) : Int64((seconds.doubleValue * 1000).rounded())
        }
        var isExplicit: Bool?
        if let flag = dict["isExplicit"] as? Bool { isExplicit = flag }
        else if let flag = dict["explicit"] as? Bool { isExplicit = flag }
        else if let rating = dict["contentRating"] as? String { isExplicit = rating.lowercased() == "explicit" ? true : nil }
        else if let explicitness = dict["trackExplicitness"] as? String {
            isExplicit = explicitness.lowercased() == "explicit" ? true : (explicitness.lowercased() == "notexplicit" ? false : nil)
        }
        let album = (dict["album"] as? String) ?? (dict["albumName"] as? String) ?? (dict["collectionName"] as? String)
        var sourceID: String?
        if let id = dict["id"] as? String { sourceID = id }
        else if let id = dict["id"] as? NSNumber { sourceID = id.stringValue }
        else if let id = dict["trackId"] as? NSNumber { sourceID = id.stringValue }
        return PageTrack(
            title: title, artistText: artistText, albumTitle: album, durationMs: durationMs,
            isExplicit: isExplicit, sourceID: sourceID,
            releaseDate: (dict["releaseDate"] as? String).flatMap { String($0.prefix(10)) }
        )
    }

    // MARK: Script blocks

    /** The next `<script …>…</script>` block's contents; [type] filters by its type attribute, nil takes any. */
    static func nextScriptBlock(in search: inout Substring, type: String?) -> String? {
        while let open = search.range(of: "<script", options: .caseInsensitive) {
            guard let closeAngle = search[open.upperBound...].firstIndex(of: ">"),
                  let close = search[closeAngle...].range(of: "</script", options: .caseInsensitive)
            else { return nil }
            let tag = String(search[open.lowerBound..<closeAngle])
            let body = String(search[search.index(after: closeAngle)..<close.lowerBound])
            search = search[close.upperBound...]
            if let type {
                guard tag.range(of: type, options: .caseInsensitive) != nil else { continue }
            }
            return body
        }
        return nil
    }

    // MARK: Durations

    /** "PT3M28S" → milliseconds. */
    static func iso8601DurationMs(_ text: String) -> Int64? {
        guard text.hasPrefix("PT") else { return nil }
        let body = String(text.dropFirst(2))
        var total: Double = 0
        var number = ""
        for char in body {
            if char.isNumber || char == "." {
                number.append(char)
            } else if char == "H" || char == "M" || char == "S" {
                guard let value = Double(number) else { return nil }
                total += value * (char == "H" ? 3600 : char == "M" ? 60 : 1)
                number = ""
            } else {
                return nil
            }
        }
        guard number.isEmpty, total > 0 else { return nil }
        return Int64((total * 1000).rounded())
    }

    /** "3:28" or "1:02:33" → milliseconds. */
    static func clockDurationMs(_ text: String) -> Int64? {
        SpotifyEmbedParser.duration(milliseconds: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

// MARK: - Meta attribute helper

extension String {
    /** The value of attribute [name] in a tag's attribute text (`name="…"` or `name='…'`). */
    func attribute(_ name: String) -> String? {
        guard let range = self.range(of: "\(name)=", options: .caseInsensitive) else { return nil }
        var rest = self[range.upperBound...]
        while rest.first == " " { rest = rest.dropFirst() }
        guard let quote = rest.first, quote == "\"" || quote == "'" else { return nil }
        rest = rest.dropFirst()
        guard let close = rest.firstIndex(of: quote) else { return nil }
        return String(rest[..<close])
    }
}
