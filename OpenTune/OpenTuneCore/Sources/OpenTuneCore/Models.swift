import Foundation

public struct Song: Codable, Hashable, Identifiable, Sendable {
    public var videoId: String
    public var title: String
    public var artist: String
    public var thumbnailUrl: String?
    public var durationText: String?
    public var artistId: String?
    public var albumId: String?
    public var albumName: String?
    public var isVideo: Bool
    public var isExplicit: Bool?
    public var localFileName: String?
    public var genre: String?
    public var releaseYear: Int?
    public var trackNumber: Int? = nil
    public var discNumber: Int? = nil

    public var id: String { videoId }
    public var isLocalTrack: Bool { localFileName != nil }

    public init(
        videoId: String, title: String, artist: String, thumbnailUrl: String? = nil, durationText: String? = nil,
        artistId: String? = nil, albumId: String? = nil, albumName: String? = nil, isVideo: Bool = false, isExplicit: Bool? = nil,
        localFileName: String? = nil, genre: String? = nil, releaseYear: Int? = nil,
        trackNumber: Int? = nil, discNumber: Int? = nil
    ) {
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.thumbnailUrl = thumbnailUrl
        self.durationText = durationText
        self.artistId = artistId
        self.albumId = albumId
        self.albumName = albumName
        self.isVideo = isVideo
        self.isExplicit = isExplicit
        self.localFileName = localFileName
        self.genre = genre
        self.releaseYear = releaseYear
        self.trackNumber = trackNumber
        self.discNumber = discNumber
    }

    public var durationMs: Int64 {
        guard let durationText, !durationText.isEmpty else { return 0 }
        var total: Int64 = 0
        var current: Int64 = 0
        var hasDigit = false
        for byte in durationText.utf8 {
            if byte >= 48 && byte <= 57 {
                current = current * 10 + Int64(byte - 48)
                hasDigit = true
            } else if byte == 58 {
                guard hasDigit else { return 0 }
                total = total * 60 + current
                current = 0
                hasDigit = false
            } else {
                return 0
            }
        }
        guard hasDigit else { return 0 }
        return (total * 60 + current) * 1000
    }
}

public typealias ImportedTrack = Song

public enum BrowseType: String, Codable, Sendable {
    case album, artist, playlist, other

    public static func of(_ browseId: String) -> BrowseType {
        if browseId.hasPrefix("MPRE") || browseId.hasPrefix("VLOLAK") || browseId.hasPrefix("OLAK") { return .album }
        if browseId.hasPrefix("UC") || browseId.hasPrefix("FEmusic_library_privately_owned_artist") { return .artist }
        if browseId.hasPrefix("VL") || browseId.hasPrefix("PL") || browseId.hasPrefix("RD") { return .playlist }
        return .other
    }
}

public struct ShelfItem: Codable, Hashable, Identifiable, Sendable {
    public var title: String
    public var subtitle: String
    public var thumbnailUrl: String?
    public var videoId: String?
    public var browseId: String?
    public var explicit: Bool

    public init(title: String, subtitle: String, thumbnailUrl: String?, videoId: String?, browseId: String?, explicit: Bool = false) {
        self.title = title
        self.subtitle = subtitle
        self.thumbnailUrl = thumbnailUrl
        self.videoId = videoId
        self.browseId = browseId
        self.explicit = explicit
    }

    public var id: String { videoId.map { "v:\($0)" } ?? browseId.map { "b:\($0)" } ?? "t:\(title)" }

    public var type: BrowseType? { browseId.map(BrowseType.of) }

    public var song: Song? {
        videoId.map { Song(videoId: $0, title: title, artist: InnertubeParser.artistFromSubtitle(subtitle), thumbnailUrl: thumbnailUrl, isExplicit: explicit ? true : nil) }
    }
}

public struct HomeShelf: Codable, Hashable, Identifiable, Sendable {
    public var title: String
    public var items: [ShelfItem]
    public var strapline: String = ""
    public var moreBrowseId: String?
    public var moreParams: String?
    public var id: String { title + (items.first?.id ?? "") }

    public init(title: String, items: [ShelfItem], strapline: String = "", moreBrowseId: String? = nil, moreParams: String? = nil) {
        self.title = title
        self.items = items
        self.strapline = strapline
        self.moreBrowseId = moreBrowseId
        self.moreParams = moreParams
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        items = try c.decodeIfPresent([ShelfItem].self, forKey: .items) ?? []
        strapline = try c.decodeIfPresent(String.self, forKey: .strapline) ?? ""
        moreBrowseId = try c.decodeIfPresent(String.self, forKey: .moreBrowseId)
        moreParams = try c.decodeIfPresent(String.self, forKey: .moreParams)
    }
}

public struct BrowseItem: Codable, Hashable, Identifiable, Sendable {
    public var browseId: String
    public var title: String
    public var subtitle: String
    public var thumbnailUrl: String?
    public var type: BrowseType
    public var explicit: Bool
    public var id: String { browseId }

    public init(browseId: String, title: String, subtitle: String, thumbnailUrl: String?, type: BrowseType, explicit: Bool) {
        self.browseId = browseId
        self.title = title
        self.subtitle = subtitle
        self.thumbnailUrl = thumbnailUrl
        self.type = type
        self.explicit = explicit
    }
}

public enum SearchResult: Codable, Hashable, Identifiable, Sendable {
    case topTrack(Song)
    case track(Song)
    case browse(BrowseItem)

    public var id: String {
        switch self {
        case let .topTrack(s): return "top:\(s.videoId)"
        case let .track(s): return "v:\(s.videoId)"
        case let .browse(b): return "b:\(b.browseId)"
        }
    }
}

public struct ArtistPage: Codable, Hashable, Sendable {
    public var name: String?
    public var thumbnailUrl: String?
    public var description: String?
    public var subscriberCountText: String?
    public var monthlyListenerCount: String?
    public var songs: [Song]
    public var moreSongsBrowseId: String?
    public var shelves: [HomeShelf]

    public init(
        name: String? = nil,
        thumbnailUrl: String? = nil,
        description: String? = nil,
        subscriberCountText: String? = nil,
        monthlyListenerCount: String? = nil,
        songs: [Song] = [],
        moreSongsBrowseId: String? = nil,
        shelves: [HomeShelf] = []
    ) {
        self.name = name
        self.thumbnailUrl = thumbnailUrl
        self.description = description
        self.subscriberCountText = subscriberCountText
        self.monthlyListenerCount = monthlyListenerCount
        self.songs = songs
        self.moreSongsBrowseId = moreSongsBrowseId
        self.shelves = shelves
    }
}

public struct CollectionPage: Codable, Hashable, Sendable {
    public var title: String
    public var subtitle: String
    public var thumbnailUrl: String?
    public var description: String?
    public var songs: [Song]

    public init(title: String, subtitle: String, thumbnailUrl: String?, description: String?, songs: [Song]) {
        self.title = title
        self.subtitle = subtitle
        self.thumbnailUrl = thumbnailUrl
        self.description = description
        self.songs = songs
    }
}

public enum Art {
    public static let row = 160
    public static let card = 480
    public static let header = 720
    public static let player = 1200

    public static func bucket(for requestedPixels: Int?) -> Int {
        guard let px = requestedPixels, px > 0 else { return card }
        if px <= row { return row }
        if px <= card { return card }
        if px <= header { return header }
        return player
    }
}

public enum ArtworkURL {
    public static func rewrite(_ raw: String, pixels px: Int) -> String {
        let utf8 = Array(raw.utf8)
        let count = utf8.count
        guard count >= 5 else { return raw }
        var i = 0
        while i + 4 <= count {
            if utf8[i] == 119 {
                var j = i + 1
                while j < count && utf8[j] >= 48 && utf8[j] <= 57 { j += 1 }
                if j > i + 1 && j + 2 < count && utf8[j] == 45 && utf8[j + 1] == 104 {
                    var k = j + 2
                    while k < count && utf8[k] >= 48 && utf8[k] <= 57 { k += 1 }
                    if k > j + 2 {
                        let prefix = String(decoding: utf8[0..<i], as: UTF8.self)
                        let suffix = String(decoding: utf8[k..<count], as: UTF8.self)
                        return "\(prefix)w\(px)-h\(px)\(suffix)"
                    }
                }
            }
            i += 1
        }
        return raw
    }

    public static func declaredMaxPixels(in raw: String) -> Int? {
        let utf8 = Array(raw.utf8)
        let count = utf8.count
        guard count >= 5 else { return nil }
        var i = 0
        while i + 4 <= count {
            if utf8[i] == 119 {
                var j = i + 1
                var w = 0
                while j < count && utf8[j] >= 48 && utf8[j] <= 57 {
                    w = w * 10 + Int(utf8[j] - 48)
                    j += 1
                }
                if j > i + 1 && j + 2 < count && utf8[j] == 45 && utf8[j + 1] == 104 {
                    var k = j + 2
                    var h = 0
                    while k < count && utf8[k] >= 48 && utf8[k] <= 57 {
                        h = h * 10 + Int(utf8[k] - 48)
                        k += 1
                    }
                    if k > j + 2 {
                        return max(w, h)
                    }
                }
            }
            i += 1
        }
        return nil
    }
}

public extension Optional where Wrapped == String {
    func artworkAt(_ px: Int) -> URL? {
        guard let self, !self.isEmpty else { return nil }
        return URL(string: ArtworkURL.rewrite(self, pixels: px))
    }
}
