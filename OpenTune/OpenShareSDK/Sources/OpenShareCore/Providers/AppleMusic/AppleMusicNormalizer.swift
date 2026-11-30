import Foundation

/** Apple Music's content advisory for a song or music video. */
package enum AppleMusicContentRating: String, Codable, Hashable, Sendable {
    case explicit, clean
}

/**
 * One playlist or album track as read from the public Apple Music page: a plain mirror, so the
 * mapping into `OpenShareTrack` can be tested without a network fetch (and on Linux).
 */
package struct AppleMusicTrackRecord: Sendable, Hashable {
    /** The page item id: a catalog id ("1440857781") or a library id ("i.ABCD…"). */
    package var id: String
    package var title: String
    /** The combined artist credit, e.g. "A, B & C". */
    package var artistName: String
    package var albumTitle: String?
    package var durationSeconds: Double?
    package var isrc: String?
    package var releaseDate: Date?
    package var contentRating: AppleMusicContentRating?
    package var url: URL?
    package var discNumber: Int?
    package var trackNumber: Int?
    package var artwork: OpenShareArtwork?
    /** The catalog id of a library item, when the page exposed one. */
    package var catalogID: String?

    package init(
        id: String, title: String, artistName: String, albumTitle: String? = nil, durationSeconds: Double? = nil,
        isrc: String? = nil, releaseDate: Date? = nil, contentRating: AppleMusicContentRating? = nil, url: URL? = nil,
        discNumber: Int? = nil, trackNumber: Int? = nil, artwork: OpenShareArtwork? = nil, catalogID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.durationSeconds = durationSeconds
        self.isrc = isrc
        self.releaseDate = releaseDate
        self.contentRating = contentRating
        self.url = url
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.artwork = artwork
        self.catalogID = catalogID
    }

    /** The Apple Music catalog id: `catalogID`, or `id` itself when it is a catalog id (all digits). */
    package var resolvedCatalogID: String? {
        if let catalogID, AppleMusicNormalizer.isCatalogID(catalogID) { return catalogID }
        return AppleMusicNormalizer.isCatalogID(id) ? id : nil
    }
}

/** The rules that turn Apple Music metadata into OpenShare models. Nothing is invented for missing fields. */
package enum AppleMusicNormalizer {
    /** `OpenShareTrack.metadata` key holding a personal-library id, which only means something on that account. */
    package static let libraryIDKey = "appleMusicLibraryID"

    /** Catalog ids are decimal numbers; library ids look like "i.…", "l.…" or "p.…". */
    package static func isCatalogID(_ id: String) -> Bool {
        AppleMusicLinkParser.isNumericID(id)
    }

    /**
     * The `OpenShareTrack` for [record] at 0-based [position]. Entries the catalog no longer
     * offers keep whatever metadata they have; `sourceID` is set only for a real catalog id.
     */
    package static func track(_ record: AppleMusicTrackRecord, position: Int) -> OpenShareTrack {
        let catalog = record.resolvedCatalogID
        let album = OpenShareProviderText.clean(record.albumTitle)
        let releaseDate = record.releaseDate.map(formatReleaseDate)
        let durationMs: Int64? = record.durationSeconds.flatMap { seconds in
            guard seconds.isFinite, seconds > 0, seconds < 1_000_000 else { return nil }
            return Int64((seconds * 1000).rounded())
        }
        var metadata: OpenShareMetadata?
        if !record.id.isEmpty, !isCatalogID(record.id) {
            metadata = [libraryIDKey: .string(record.id)]
        }
        return OpenShareTrack(
            id: "appleMusic:\(position):\(record.id.isEmpty ? (catalog ?? "unknown") : record.id)",
            title: record.title.trimmingCharacters(in: .whitespacesAndNewlines),
            artists: splitArtistName(record.artistName).map { OpenShareArtist(name: $0) },
            album: album.map { OpenShareAlbum(title: $0, releaseDate: releaseDate) },
            durationMs: durationMs,
            isrc: normalizedISRC(record.isrc),
            sourceID: catalog,
            sourceURL: record.url,
            releaseDate: releaseDate,
            isExplicit: record.contentRating.map { $0 == .explicit },
            discNumber: record.discNumber.flatMap { $0 > 0 ? $0 : nil },
            trackNumber: record.trackNumber.flatMap { $0 > 0 ? $0 : nil },
            artwork: record.artwork,
            position: position,
            metadata: metadata
        )
    }

    /** Tracks for [records] in order, positions 0…, capped at `OpenShareLimits.maxTracksPerPlaylist`. */
    package static func tracks(_ records: [AppleMusicTrackRecord]) -> [OpenShareTrack] {
        records.prefix(OpenShareLimits.maxTracksPerPlaylist).enumerated().map { track($1, position: $0) }
    }

    /**
     * Apple Music's combined artist credit as separate artists:
     * "A & B" → [A, B]; "A, B & C" → [A, B, C]; "A feat. B" / "A ft. B" /
     * "A featuring B" → [A, B]. Featured artists stay as their own entries.
     * A comma without an "&" is kept ("Tyler, The Creator"). Names containing
     * " & " themselves (a duo's name) are split; the matcher compares artist
     * sets, so this only widens the search.
     */
    package static func splitArtistName(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        // Parenthesised features: "A (feat. B)" → "A feat. B".
        var text = trimmed.replacingOccurrences(
            of: #"[\(\[]\s*(feat\.?|ft\.?|featuring|with)\s+([^\)\]]+)[\)\]]"#,
            with: " feat. $2", options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(
            of: #"\s+(feat\.?|ft\.?|featuring)\s+"#, with: "\u{1F}", options: [.regularExpression, .caseInsensitive]
        )
        var seen = Set<String>()
        var result: [String] = []
        for segment in text.split(separator: "\u{1F}") {
            // Apple writes several artists as "A & B" or "A, B & C"; a comma alone
            // ("Tyler, The Creator") is part of one name.
            let parts: [String]
            if segment.range(of: #"\s&\s"#, options: .regularExpression) != nil {
                parts = String(segment)
                    .replacingOccurrences(of: #"\s+&\s+"#, with: "\u{1F}", options: .regularExpression)
                    .replacingOccurrences(of: #"\s*,\s+"#, with: "\u{1F}", options: .regularExpression)
                    .split(separator: "\u{1F}").map(String.init)
            } else {
                parts = [String(segment)]
            }
            for part in parts {
                let name = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { continue }
                result.append(name)
            }
        }
        return result.isEmpty ? [trimmed] : result
    }

    /** "2011-01-21": the day in UTC, which is how Apple Music publishes release dates. */
    package static func formatReleaseDate(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        func padded(_ value: Int, _ width: Int) -> String {
            let text = String(max(0, value))
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        return "\(padded(c.year ?? 0, 4))-\(padded(c.month ?? 0, 2))-\(padded(c.day ?? 0, 2))"
    }

    /** "us-rc1-76-07839" → "USRC17607839"; nil unless it is 12 alphanumerics in ISRC shape. */
    package static func normalizedISRC(_ raw: String?) -> String? {
        OpenShareProviderText.normalizedISRC(raw)
    }

    /** Trimmed text, or nil when nothing is left. */
    package static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
