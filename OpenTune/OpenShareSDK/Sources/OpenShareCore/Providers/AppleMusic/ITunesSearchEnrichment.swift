import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * Enriches page-parsed Apple Music tracks from the public iTunes Search API
 * (`itunes.apple.com/search`) — no key, no sign-in, one search per track, at most two
 * searches in flight. Best-effort only: a search that fails, times out or finds no good
 * match leaves the track exactly as the page stated it, and enrichment never fails a
 * transfer. Only fields the page didn't supply are filled in; nothing the page stated
 * is overwritten.
 */
struct ITunesSearchEnricher: Sendable {
    /** Most searches in flight at once. */
    static let maxConcurrentSearches = 2
    /** Longest one enrichment search may take (the page fetch gets the full 30 s). */
    static let searchTimeout: TimeInterval = 10
    /** Longest iTunes Search response read. */
    static let maxResponseBytes = 1024 * 1024
    /** A match must score at least this well (title must match, plus artist or duration). */
    static let minimumScore = 4

    private let fetcher: OpenSharePublicPageFetcher

    init(fetcher: OpenSharePublicPageFetcher) {
        self.fetcher = fetcher
    }

    init(session: URLSession? = nil) {
        self.init(fetcher: OpenSharePublicPageFetcher(session: session))
    }

    /** Enriched copies of [tracks], in order; any track that can't be enriched is unchanged. */
    func enrich(_ tracks: [OpenShareTrack], country: String) async -> [OpenShareTrack] {
        let countryCode = Self.countryCode(country)
        var enriched = tracks
        var start = tracks.startIndex
        while start < tracks.endIndex {
            let end = tracks.index(start, offsetBy: Self.maxConcurrentSearches, limitedBy: tracks.endIndex) ?? tracks.endIndex
            await withTaskGroup(of: (Int, OpenShareTrack).self) { group in
                for index in start..<end {
                    group.addTask { (index, await self.enrichOne(tracks[index], country: countryCode)) }
                }
                for await (index, track) in group {
                    enriched[index] = track
                }
            }
            start = end
        }
        return enriched
    }

    /** One track, enriched from its best iTunes Search match — or unchanged. */
    func enrichOne(_ track: OpenShareTrack, country: String) async -> OpenShareTrack {
        guard let match = await bestMatch(for: track, country: country) else { return track }
        var enriched = track
        if enriched.album == nil, let album = match.albumTitle {
            enriched.album = OpenShareAlbum(title: album, releaseDate: match.releaseDate)
        }
        if enriched.durationMs == nil { enriched.durationMs = match.durationMs }
        if enriched.isExplicit == nil { enriched.isExplicit = match.isExplicit }
        if enriched.discNumber == nil { enriched.discNumber = match.discNumber }
        if enriched.trackNumber == nil { enriched.trackNumber = match.trackNumber }
        if enriched.releaseDate == nil { enriched.releaseDate = match.releaseDate }
        if enriched.artwork == nil { enriched.artwork = match.artwork }
        return enriched
    }

    // MARK: Search

    struct Match: Sendable {
        var albumTitle: String?
        var durationMs: Int64?
        var isExplicit: Bool?
        var discNumber: Int?
        var trackNumber: Int?
        var releaseDate: String?
        var artwork: OpenShareArtwork?
    }

    /** The best iTunes Search result for [track], or nil when none scores well enough. */
    func bestMatch(for track: OpenShareTrack, country: String) async -> Match? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        let term = ([track.title] + [track.artists.first?.name]).compactMap { $0 }.joined(separator: " ")
        components?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "5"),
            URLQueryItem(name: "country", value: country),
        ]
        guard let url = components?.url else { return nil }
        guard let data = try? await fetcher.data(for: url, maxBytes: Self.maxResponseBytes, timeout: Self.searchTimeout),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]]
        else { return nil }
        var best: (score: Int, match: Match)?
        for result in results {
            guard let score = score(result, for: track), score >= Self.minimumScore else { continue }
            if score > (best?.score ?? 0) { best = (score, match(result)) }
        }
        return best?.match
    }

    /** Title must match at least loosely; artist and duration add confidence. */
    func score(_ result: [String: Any], for track: OpenShareTrack) -> Int? {
        guard let resultTitle = (result["trackName"] as? String).flatMap({ OpenShareProviderText.clean($0) }) else { return nil }
        let wantedTitle = folded(track.title)
        let foundTitle = folded(resultTitle)
        var score = 0
        if foundTitle == wantedTitle { score += 3 }
        else if !wantedTitle.isEmpty, foundTitle.contains(wantedTitle) || wantedTitle.contains(foundTitle) { score += 1 }
        else { return nil }
        if let wantedArtist = track.artists.first.map({ folded($0.name) }),
           let foundArtist = (result["artistName"] as? String).map({ folded($0) }) {
            if foundArtist == wantedArtist { score += 2 }
            else if foundArtist.contains(wantedArtist) || wantedArtist.contains(foundArtist) { score += 1 }
        }
        if let wanted = track.durationMs,
           let found = (result["trackTimeMillis"] as? NSNumber)?.int64Value, found > 0 {
            let diff = abs(wanted - found)
            if diff <= 5_000 { score += 2 }
            else if diff <= 10_000 { score += 1 }
        }
        return score
    }

    /** Only the fields the search returns, read from one result. */
    func match(_ result: [String: Any]) -> Match {
        var releaseDate: String?
        if let raw = result["releaseDate"] as? String { releaseDate = String(raw.prefix(10)) }
        var artwork: OpenShareArtwork?
        if let raw = result["artworkUrl100"] as? String,
           let url = URL(string: raw.replacingOccurrences(of: "100x100bb.jpg", with: "600x600bb.jpg")),
           url.scheme?.lowercased() == "https" {
            artwork = OpenShareArtwork(url: url, width: 600, height: 600)
        }
        var isExplicit: Bool?
        if let explicitness = (result["trackExplicitness"] as? String)?.lowercased() {
            isExplicit = explicitness == "explicit" ? true : (explicitness == "notexplicit" ? false : nil)
        }
        return Match(
            albumTitle: (result["collectionName"] as? String).flatMap { OpenShareProviderText.clean($0) },
            durationMs: (result["trackTimeMillis"] as? NSNumber).flatMap { $0.int64Value > 0 ? $0.int64Value : nil },
            isExplicit: isExplicit,
            discNumber: (result["discNumber"] as? NSNumber).flatMap { $0.intValue > 0 ? $0.intValue : nil },
            trackNumber: (result["trackNumber"] as? NSNumber).flatMap { $0.intValue > 0 ? $0.intValue : nil },
            releaseDate: releaseDate,
            artwork: artwork
        )
    }

    /** Two ASCII letters, uppercased; anything else is "US". */
    static func countryCode(_ storefront: String) -> String {
        let code = storefront.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.count == 2, code.unicodeScalars.allSatisfy(OpenShareLinkSyntax.isASCIILetter) else { return "US" }
        return code
    }

    /** Lowercased, diacritic- and punctuation-folded for comparison. */
    func folded(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }
}
