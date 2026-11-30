import Foundation

// OpenTune Transfer · Apple Music: a MusicKit-independent mirror of what the
// app reads from MusicKit, and the rules that turn it into `SourceTrack`s.
// Keeping this Foundation-only lets the normalization be tested on Linux.

/** Apple Music's content advisory for a song or music video. */
public enum AppleMusicContentRating: String, Codable, Hashable, Sendable {
    case explicit, clean
}

/** One playlist entry, library song or catalog song as MusicKit reported it. */
public struct AppleMusicTrackRecord: Sendable, Hashable {
    /** The MusicKit item id: a catalog id ("1440857781") or a library id ("i.ABCD…"). */
    public var id: String
    public var title: String
    public var artistName: String
    public var albumTitle: String?
    public var durationSeconds: Double?
    public var isrc: String?
    public var releaseDate: Date?
    public var contentRating: AppleMusicContentRating?
    public var url: URL?
    public var isMusicVideo: Bool
    /** The catalog id of a library item, when MusicKit exposed one. */
    public var catalogId: String?

    public init(
        id: String, title: String, artistName: String, albumTitle: String? = nil, durationSeconds: Double? = nil,
        isrc: String? = nil, releaseDate: Date? = nil, contentRating: AppleMusicContentRating? = nil, url: URL? = nil,
        isMusicVideo: Bool = false, catalogId: String? = nil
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
        self.isMusicVideo = isMusicVideo
        self.catalogId = catalogId
    }

    /** The Apple Music catalog id: `catalogId`, or `id` itself when it is a catalog id (all digits). */
    public var resolvedCatalogId: String? {
        if let catalogId, AppleMusicNormalizer.isCatalogId(catalogId) { return catalogId }
        return AppleMusicNormalizer.isCatalogId(id) ? id : nil
    }

    /** True when `id` is a personal-library id rather than a catalog id. */
    public var isLibraryItem: Bool { !AppleMusicNormalizer.isCatalogId(id) }
}

public enum AppleMusicNormalizer {
    /** `TrackIdentifiers.providerIds` key for Apple Music catalog ids. */
    public static let catalogKey = "appleMusic"
    /** `TrackIdentifiers.providerIds` key for personal-library ids, which only mean something on that account. */
    public static let libraryKey = "appleMusicLibrary"

    /** Catalog ids are decimal numbers; library ids look like "i.…", "l.…" or "p.…". */
    public static func isCatalogId(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 20 && id.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /**
     * The `SourceTrack` for [record] at 0-based [position]. Music videos are
     * kept (the matcher decides); nothing is invented for missing fields.
     */
    public static func sourceTrack(_ record: AppleMusicTrackRecord, position: Int) -> SourceTrack {
        var providerIds: [String: String] = [:]
        let catalog = record.resolvedCatalogId
        if let catalog { providerIds[catalogKey] = catalog }
        if record.isLibraryItem, !record.id.isEmpty { providerIds[libraryKey] = record.id }

        let title = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = record.albumTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let durationMs: Int64? = record.durationSeconds.flatMap { seconds in
            guard seconds.isFinite, seconds > 0 else { return nil }
            return Int64((seconds * 1000).rounded())
        }
        let explicit: Bool? = record.contentRating.map { $0 == .explicit }

        return SourceTrack(
            id: "\(position)-\(record.id.isEmpty ? (catalog ?? "unknown") : record.id)",
            position: position,
            title: title,
            artists: splitArtistName(record.artistName),
            album: (album?.isEmpty ?? true) ? nil : album,
            durationMs: durationMs,
            releaseDate: record.releaseDate.map(formatReleaseDate),
            isExplicit: explicit,
            identifiers: TrackIdentifiers(isrc: record.isrc, providerIds: providerIds, sourceURL: record.url?.absoluteString)
        )
    }

    /** Tracks for [records] in order, positions 0…, capped at `TransferLimits.maxTracksPerPlaylist`. */
    public static func sourceTracks(_ records: [AppleMusicTrackRecord]) -> [SourceTrack] {
        records.prefix(TransferLimits.maxTracksPerPlaylist).enumerated().map { sourceTrack($1, position: $0) }
    }

    /**
     * Apple Music's combined artist credit as separate artists:
     * "A & B" → [A, B]; "A, B & C" → [A, B, C]; "A feat. B" / "A ft. B" /
     * "A featuring B" → [A, B]. Featured artists stay as their own entries.
     * A comma without an "&" is kept ("Tyler, The Creator"). Names containing
     * " & " themselves (a duo's name) are split; the matcher compares artist
     * sets, so this only widens the search.
     */
    public static func splitArtistName(_ raw: String) -> [String] {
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
    public static func formatReleaseDate(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0)!
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /**
     * An artwork URL template ("…/{w}x{h}bb.jpg") at [size] square. MusicKit's
     * `Artwork.url(width:height:)` does this in the app; this is for stored templates.
     */
    public static func artworkURL(template: String, size: Int) -> String {
        template.replacingOccurrences(of: "{w}", with: "\(size)").replacingOccurrences(of: "{h}", with: "\(size)")
    }

    /** Catalog ids to look up for ISRCs: library tracks without an ISRC, de-duplicated, in order, in batches. */
    public static func catalogIdsMissingISRC(_ records: [AppleMusicTrackRecord], batchSize: Int = 100) -> [[String]] {
        var seen = Set<String>()
        let ids = records.compactMap { r -> String? in
            guard TrackIdentifiers.normalizeISRC(r.isrc) == nil, let c = r.resolvedCatalogId, seen.insert(c).inserted else { return nil }
            return c
        }
        let size = max(1, batchSize)
        return stride(from: 0, to: ids.count, by: size).map { Array(ids[$0..<min($0 + size, ids.count)]) }
    }

    /** [records] with ISRCs filled in from [isrcByCatalogId] where they had none. */
    public static func fillingISRC(_ records: [AppleMusicTrackRecord], from isrcByCatalogId: [String: String]) -> [AppleMusicTrackRecord] {
        guard !isrcByCatalogId.isEmpty else { return records }
        return records.map { r in
            guard TrackIdentifiers.normalizeISRC(r.isrc) == nil, let c = r.resolvedCatalogId, let isrc = isrcByCatalogId[c] else { return r }
            var copy = r
            copy.isrc = isrc
            return copy
        }
    }
}
