import Foundation

package enum AppleMusicContentRating: String, Codable, Hashable, Sendable {
    case explicit, clean
}

package struct AppleMusicTrackRecord: Sendable, Hashable {
    package var id: String
    package var title: String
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

    package var resolvedCatalogID: String? {
        if let catalogID, AppleMusicNormalizer.isCatalogID(catalogID) { return catalogID }
        return AppleMusicNormalizer.isCatalogID(id) ? id : nil
    }
}

package enum AppleMusicNormalizer {
    package static let libraryIDKey = "appleMusicLibraryID"

    package static func isCatalogID(_ id: String) -> Bool {
        AppleMusicLinkParser.isNumericID(id)
    }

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

    package static func tracks(_ records: [AppleMusicTrackRecord]) -> [OpenShareTrack] {
        records.prefix(OpenShareLimits.maxTracksPerPlaylist).enumerated().map { track($1, position: $0) }
    }

    package static func splitArtistName(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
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

    package static func normalizedISRC(_ raw: String?) -> String? {
        OpenShareProviderText.normalizedISRC(raw)
    }

    package static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
