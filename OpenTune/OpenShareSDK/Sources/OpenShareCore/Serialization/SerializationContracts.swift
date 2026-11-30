import Foundation

// Serialization contracts. Each format has a codec (in `Formats/`); `OpenShareSerialization`
// routes to them, detects formats and reports what a conversion can't preserve.

/** A playlist file format. Open-ended so applications can register custom codecs. */
public struct OpenShareFileFormat: RawRepresentable, Codable, Hashable, Sendable, CustomStringConvertible {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /** The native `.openshare` document (versioned JSON). */
    public static let openShare = OpenShareFileFormat(rawValue: "openshare")
    /** A plain JSON playlist (title + tracks) for other tools. */
    public static let json = OpenShareFileFormat(rawValue: "json")
    public static let csv = OpenShareFileFormat(rawValue: "csv")
    /** OpenShare's own XML playlist vocabulary. */
    public static let xml = OpenShareFileFormat(rawValue: "xml")
    public static let propertyListXML = OpenShareFileFormat(rawValue: "plist")
    public static let propertyListBinary = OpenShareFileFormat(rawValue: "bplist")
    public static let m3u = OpenShareFileFormat(rawValue: "m3u")
    public static let m3u8 = OpenShareFileFormat(rawValue: "m3u8")
    public static let pls = OpenShareFileFormat(rawValue: "pls")
    public static let xspf = OpenShareFileFormat(rawValue: "xspf")
    public static let plainText = OpenShareFileFormat(rawValue: "txt")
    /** The Music app's "Export Playlist… › XML" / iTunes Library XML. Read-only. */
    public static let appleMusicXML = OpenShareFileFormat(rawValue: "applemusicxml")
}

/** A track or playlist field, for metadata-loss reporting. */
public enum OpenShareField: String, Codable, Hashable, Sendable, CaseIterable {
    case playlistTitle, playlistDescription, playlistSource, playlistArtwork, playlistDates, playlistMetadata
    case trackTitle, trackArtists, trackAlbum, trackDuration, trackISRC, trackSourceID, trackSourceURL
    case trackReleaseDate, trackExplicit, trackRecordingVersion, trackDiscNumber, trackNumber, trackArtwork
    case trackIdentifiers, trackMetadata, transferRecord
}

/** What a format can't carry for a particular document. Empty `lostFields` means nothing present is dropped. */
public struct OpenShareMetadataLossReport: Codable, Hashable, Sendable {
    public var format: OpenShareFileFormat
    /** Fields the document actually uses that [format] can't represent. */
    package var lostFields: [OpenShareField]
    /** Tracks left out entirely (e.g. M3U entries need a media URL; tracks without one are skipped). */
    public var omittedTrackCount: Int
    /** Plain-language notes, e.g. "M3U stores only a title, an artist and a duration per entry." */
    public var notes: [String]

    public init(format: OpenShareFileFormat, lostFields: [OpenShareField] = [], omittedTrackCount: Int = 0, notes: [String] = []) {
        self.format = format
        self.lostFields = lostFields
        self.omittedTrackCount = omittedTrackCount
        self.notes = notes
    }

    package var isLossless: Bool { lostFields.isEmpty && omittedTrackCount == 0 }
}

/** An encoded playlist file, in memory. */
public struct OpenShareEncodedFile: Hashable, Sendable {
    public var data: Data
    public var format: OpenShareFileFormat
    /** A safe file name with the format's extension, derived from the playlist title. */
    public var suggestedFilename: String
    public var lossReport: OpenShareMetadataLossReport

    public init(data: Data, format: OpenShareFileFormat, suggestedFilename: String, lossReport: OpenShareMetadataLossReport) {
        self.data = data
        self.format = format
        self.suggestedFilename = suggestedFilename
        self.lossReport = lossReport
    }
}

/** The playlists read from a file. */
public struct OpenShareDecodedFile: Hashable, Sendable {
    public var format: OpenShareFileFormat
    /** One document per playlist in the file; most formats hold exactly one. */
    public var documents: [OpenShareDocument]
    /** Non-fatal problems, e.g. "Skipped 3 rows without a title (lines 14, 20, 31)". */
    public var warnings: [String]

    public init(format: OpenShareFileFormat, documents: [OpenShareDocument], warnings: [String] = []) {
        self.format = format
        self.documents = documents
        self.warnings = warnings
    }
}

/** Options for encoders that have choices. */
public struct OpenShareEncodingOptions: Hashable, Sendable {
    /** CSV field delimiter. */
    public var csvDelimiter: Character
    /** Pretty-print JSON / XML output. */
    public var prettyPrinted: Bool
    /** Add an integrity digest to `.openshare` output. */
    public var includesIntegrity: Bool

    public init(csvDelimiter: Character = ",", prettyPrinted: Bool = true, includesIntegrity: Bool = true) {
        self.csvDelimiter = csvDelimiter
        self.prettyPrinted = prettyPrinted
        self.includesIntegrity = includesIntegrity
    }

    public static let `default` = OpenShareEncodingOptions()
}

/** Options for decoders that have choices. */
package struct OpenShareDecodingOptions: Hashable, Sendable {
    /** CSV field delimiter; nil detects it (comma, semicolon, tab or pipe). */
    package var csvDelimiter: Character?
    /** Reject `.openshare` documents whose integrity digest doesn't match (otherwise it's a warning). */
    package var requiresValidIntegrity: Bool

    package init(csvDelimiter: Character? = nil, requiresValidIntegrity: Bool = false) {
        self.csvDelimiter = csvDelimiter
        self.requiresValidIntegrity = requiresValidIntegrity
    }

    package static let `default` = OpenShareDecodingOptions()
}

/**
 * Reads and/or writes one playlist file format. Register custom codecs with
 * `OpenShareSerialization.register(_:)`.
 */
package protocol OpenShareFormatCodec: Sendable {
    var format: OpenShareFileFormat { get }
    var displayName: String { get }
    /** Lowercase extensions without the dot; the first is used when writing. */
    var fileExtensions: [String] { get }
    var mimeType: String { get }
    /** Uniform Type Identifier for document pickers and sharing. */
    var typeIdentifier: String { get }
    var canEncode: Bool { get }
    var canDecode: Bool { get }
    /** Fields this format can represent; anything else a document uses is reported as lost. */
    var supportedFields: Set<OpenShareField> { get }

    /** 0 (not this format) … 100 (certainly this format), from the content and optional file name. Must not throw. */
    func detectionScore(data: Data, filename: String?) -> Int
    func decode(_ data: Data, filename: String?, options: OpenShareDecodingOptions) throws -> OpenShareDecodedFile
    /** Encodes one document. Throws `OpenShareError.unsupportedFormat` when `canEncode` is false. */
    func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String])
}
