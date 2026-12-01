import Foundation

public struct OpenShareProviderID: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public var rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }

    public static let spotify = OpenShareProviderID("spotify")
    public static let appleMusic = OpenShareProviderID("appleMusic")
    public static let file = OpenShareProviderID("file")

    public var displayName: String {
        switch self {
        case .spotify: return "Spotify"
        case .appleMusic: return "Apple Music"
        case .file: return "File"
        case .merge: return "Merged Playlists"
        case .library: return "Library"
        default: return rawValue
        }
    }
}

public enum OpenShareJSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([OpenShareJSONValue])
    case object([String: OpenShareJSONValue])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([OpenShareJSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: OpenShareJSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }

    public var stringValue: String? {
        if case let .string(value) = self { return value }
        return nil
    }
}

public typealias OpenShareMetadata = [String: OpenShareJSONValue]

public struct OpenShareIdentifier: Codable, Hashable, Sendable {
    public var provider: OpenShareProviderID
    public var value: String

    public init(provider: OpenShareProviderID, value: String) {
        self.provider = provider
        self.value = value
    }
}

public struct OpenShareArtist: Codable, Hashable, Sendable {
    public var name: String
    public var identifiers: [OpenShareIdentifier]?

    public init(name: String, identifiers: [OpenShareIdentifier]? = nil) {
        self.name = name
        self.identifiers = identifiers
    }
}

public struct OpenShareAlbum: Codable, Hashable, Sendable {
    public var title: String
    public var artists: [OpenShareArtist]?
    public var releaseDate: String?
    public var upc: String?
    public var identifiers: [OpenShareIdentifier]?

    public init(
        title: String, artists: [OpenShareArtist]? = nil, releaseDate: String? = nil, upc: String? = nil,
        identifiers: [OpenShareIdentifier]? = nil
    ) {
        self.title = title
        self.artists = artists
        self.releaseDate = releaseDate
        self.upc = upc
        self.identifiers = identifiers
    }
}

public struct OpenShareArtwork: Codable, Hashable, Sendable {
    public var url: URL
    public var width: Int?
    public var height: Int?

    public init(url: URL, width: Int? = nil, height: Int? = nil) {
        self.url = url
        self.width = width
        self.height = height
    }
}

public struct OpenShareSource: Codable, Hashable, Sendable {
    public var provider: OpenShareProviderID
    public var playlistID: String?
    public var url: URL?
    public var storefront: String?
    public var ownerName: String?

    public init(
        provider: OpenShareProviderID, playlistID: String? = nil, url: URL? = nil, storefront: String? = nil,
        ownerName: String? = nil
    ) {
        self.provider = provider
        self.playlistID = playlistID
        self.url = url
        self.storefront = storefront
        self.ownerName = ownerName
    }
}

public struct OpenShareRecordingVersion: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let live = OpenShareRecordingVersion(rawValue: 1 << 0)
    public static let remix = OpenShareRecordingVersion(rawValue: 1 << 1)
    public static let acoustic = OpenShareRecordingVersion(rawValue: 1 << 2)
    public static let instrumental = OpenShareRecordingVersion(rawValue: 1 << 3)
    public static let remaster = OpenShareRecordingVersion(rawValue: 1 << 4)
    public static let explicit = OpenShareRecordingVersion(rawValue: 1 << 5)
    public static let clean = OpenShareRecordingVersion(rawValue: 1 << 6)
    public static let radioEdit = OpenShareRecordingVersion(rawValue: 1 << 7)
    public static let extended = OpenShareRecordingVersion(rawValue: 1 << 8)
    public static let cover = OpenShareRecordingVersion(rawValue: 1 << 9)
    public static let karaoke = OpenShareRecordingVersion(rawValue: 1 << 10)
    public static let spedUp = OpenShareRecordingVersion(rawValue: 1 << 11)
    public static let slowed = OpenShareRecordingVersion(rawValue: 1 << 12)
    public static let demo = OpenShareRecordingVersion(rawValue: 1 << 13)

    public var names: [String] {
        let all: [(OpenShareRecordingVersion, String)] = [
            (.live, "live"), (.remix, "remix"), (.acoustic, "acoustic"), (.instrumental, "instrumental"),
            (.remaster, "remaster"), (.explicit, "explicit"), (.clean, "clean"), (.radioEdit, "radioEdit"),
            (.extended, "extended"), (.cover, "cover"), (.karaoke, "karaoke"), (.spedUp, "spedUp"),
            (.slowed, "slowed"), (.demo, "demo"),
        ]
        return all.filter { contains($0.0) }.map(\.1)
    }
}

public struct OpenShareTrack: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var artists: [OpenShareArtist]
    public var album: OpenShareAlbum?
    public var durationMs: Int64?
    public var isrc: String?
    public var sourceID: String?
    public var sourceURL: URL?
    public var releaseDate: String?
    public var isExplicit: Bool?
    public var recordingVersion: OpenShareRecordingVersion?
    public var discNumber: Int?
    public var trackNumber: Int?
    public var artwork: OpenShareArtwork?
    public var position: Int
    public var identifiers: [OpenShareIdentifier]?
    public var metadata: OpenShareMetadata?

    public init(
        id: String = UUID().uuidString, title: String, artists: [OpenShareArtist] = [], album: OpenShareAlbum? = nil,
        durationMs: Int64? = nil, isrc: String? = nil, sourceID: String? = nil, sourceURL: URL? = nil,
        releaseDate: String? = nil, isExplicit: Bool? = nil, recordingVersion: OpenShareRecordingVersion? = nil,
        discNumber: Int? = nil, trackNumber: Int? = nil, artwork: OpenShareArtwork? = nil, position: Int = 0,
        identifiers: [OpenShareIdentifier]? = nil, metadata: OpenShareMetadata? = nil
    ) {
        self.id = id
        self.title = title
        self.artists = artists
        self.album = album
        self.durationMs = durationMs
        self.isrc = isrc
        self.sourceID = sourceID
        self.sourceURL = sourceURL
        self.releaseDate = releaseDate
        self.isExplicit = isExplicit
        self.recordingVersion = recordingVersion
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.artwork = artwork
        self.position = position
        self.identifiers = identifiers
        self.metadata = metadata
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        title = try container.decode(String.self, forKey: .title)
        artists = try container.decodeIfPresent([OpenShareArtist].self, forKey: .artists) ?? []
        album = try container.decodeIfPresent(OpenShareAlbum.self, forKey: .album)
        durationMs = try container.decodeIfPresent(Int64.self, forKey: .durationMs)
        isrc = try container.decodeIfPresent(String.self, forKey: .isrc)
        sourceID = try container.decodeIfPresent(String.self, forKey: .sourceID)
        sourceURL = try container.decodeIfPresent(URL.self, forKey: .sourceURL)
        releaseDate = try container.decodeIfPresent(String.self, forKey: .releaseDate)
        isExplicit = try container.decodeIfPresent(Bool.self, forKey: .isExplicit)
        recordingVersion = try container.decodeIfPresent(OpenShareRecordingVersion.self, forKey: .recordingVersion)
        discNumber = try container.decodeIfPresent(Int.self, forKey: .discNumber)
        trackNumber = try container.decodeIfPresent(Int.self, forKey: .trackNumber)
        artwork = try container.decodeIfPresent(OpenShareArtwork.self, forKey: .artwork)
        position = try container.decodeIfPresent(Int.self, forKey: .position) ?? 0
        identifiers = try container.decodeIfPresent([OpenShareIdentifier].self, forKey: .identifiers)
        metadata = try container.decodeIfPresent(OpenShareMetadata.self, forKey: .metadata)
    }

    public var artistText: String { artists.map(\.name).joined(separator: ", ") }
}

public struct OpenSharePlaylist: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var description: String?
    public var source: OpenShareSource
    public var artwork: OpenShareArtwork?
    public var createdAt: Date?
    public var modifiedAt: Date?
    public var tracks: [OpenShareTrack]
    public var metadata: OpenShareMetadata?

    public init(
        id: String = UUID().uuidString, title: String, description: String? = nil, source: OpenShareSource,
        artwork: OpenShareArtwork? = nil, createdAt: Date? = nil, modifiedAt: Date? = nil, tracks: [OpenShareTrack] = [],
        metadata: OpenShareMetadata? = nil
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.source = source
        self.artwork = artwork
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.tracks = tracks
        self.metadata = metadata
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        title = try container.decode(String.self, forKey: .title)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        source = try container.decode(OpenShareSource.self, forKey: .source)
        artwork = try container.decodeIfPresent(OpenShareArtwork.self, forKey: .artwork)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        modifiedAt = try container.decodeIfPresent(Date.self, forKey: .modifiedAt)
        tracks = try container.decodeIfPresent([OpenShareTrack].self, forKey: .tracks) ?? []
        metadata = try container.decodeIfPresent(OpenShareMetadata.self, forKey: .metadata)
    }

    public func renumbered() -> OpenSharePlaylist {
        var copy = self
        for index in copy.tracks.indices { copy.tracks[index].position = index }
        return copy
    }
}

public struct OpenSharePlaylistSummary: Codable, Hashable, Sendable {
    public var title: String
    public var description: String?
    public var source: OpenShareSource
    public var artwork: OpenShareArtwork?
    public var trackCount: Int?

    public init(title: String, description: String? = nil, source: OpenShareSource, artwork: OpenShareArtwork? = nil, trackCount: Int? = nil) {
        self.title = title
        self.description = description
        self.source = source
        self.artwork = artwork
        self.trackCount = trackCount
    }
}
