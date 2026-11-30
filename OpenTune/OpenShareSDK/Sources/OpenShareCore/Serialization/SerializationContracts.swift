import Foundation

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

    public static let openShare = OpenShareFileFormat(rawValue: "openshare")
    public static let json = OpenShareFileFormat(rawValue: "json")
    public static let csv = OpenShareFileFormat(rawValue: "csv")
    public static let xml = OpenShareFileFormat(rawValue: "xml")
    public static let propertyListXML = OpenShareFileFormat(rawValue: "plist")
    public static let propertyListBinary = OpenShareFileFormat(rawValue: "bplist")
    public static let m3u = OpenShareFileFormat(rawValue: "m3u")
    public static let m3u8 = OpenShareFileFormat(rawValue: "m3u8")
    public static let pls = OpenShareFileFormat(rawValue: "pls")
    public static let xspf = OpenShareFileFormat(rawValue: "xspf")
    public static let plainText = OpenShareFileFormat(rawValue: "txt")
    public static let appleMusicXML = OpenShareFileFormat(rawValue: "applemusicxml")
}

public enum OpenShareField: String, Codable, Hashable, Sendable, CaseIterable {
    case playlistTitle, playlistDescription, playlistSource, playlistArtwork, playlistDates, playlistMetadata
    case trackTitle, trackArtists, trackAlbum, trackDuration, trackISRC, trackSourceID, trackSourceURL
    case trackReleaseDate, trackExplicit, trackRecordingVersion, trackDiscNumber, trackNumber, trackArtwork
    case trackIdentifiers, trackMetadata, transferRecord
}

public struct OpenShareMetadataLossReport: Codable, Hashable, Sendable {
    public var format: OpenShareFileFormat
    package var lostFields: [OpenShareField]
    public var omittedTrackCount: Int
    public var notes: [String]

    public init(format: OpenShareFileFormat, lostFields: [OpenShareField] = [], omittedTrackCount: Int = 0, notes: [String] = []) {
        self.format = format
        self.lostFields = lostFields
        self.omittedTrackCount = omittedTrackCount
        self.notes = notes
    }

    package var isLossless: Bool { lostFields.isEmpty && omittedTrackCount == 0 }
}

public struct OpenShareEncodedFile: Hashable, Sendable {
    public var data: Data
    public var format: OpenShareFileFormat
    public var suggestedFilename: String
    public var lossReport: OpenShareMetadataLossReport

    public init(data: Data, format: OpenShareFileFormat, suggestedFilename: String, lossReport: OpenShareMetadataLossReport) {
        self.data = data
        self.format = format
        self.suggestedFilename = suggestedFilename
        self.lossReport = lossReport
    }
}

public struct OpenShareDecodedFile: Hashable, Sendable {
    public var format: OpenShareFileFormat
    public var documents: [OpenShareDocument]
    public var warnings: [String]

    public init(format: OpenShareFileFormat, documents: [OpenShareDocument], warnings: [String] = []) {
        self.format = format
        self.documents = documents
        self.warnings = warnings
    }
}

public struct OpenShareEncodingOptions: Hashable, Sendable {
    public var csvDelimiter: Character
    public var prettyPrinted: Bool
    public var includesIntegrity: Bool

    public init(csvDelimiter: Character = ",", prettyPrinted: Bool = true, includesIntegrity: Bool = true) {
        self.csvDelimiter = csvDelimiter
        self.prettyPrinted = prettyPrinted
        self.includesIntegrity = includesIntegrity
    }

    public static let `default` = OpenShareEncodingOptions()
}

package struct OpenShareDecodingOptions: Hashable, Sendable {
    package var csvDelimiter: Character?
    package var requiresValidIntegrity: Bool

    package init(csvDelimiter: Character? = nil, requiresValidIntegrity: Bool = false) {
        self.csvDelimiter = csvDelimiter
        self.requiresValidIntegrity = requiresValidIntegrity
    }

    package static let `default` = OpenShareDecodingOptions()
}

package protocol OpenShareFormatCodec: Sendable {
    var format: OpenShareFileFormat { get }
    var displayName: String { get }
    var fileExtensions: [String] { get }
    var mimeType: String { get }
    var typeIdentifier: String { get }
    var canEncode: Bool { get }
    var canDecode: Bool { get }
    var supportedFields: Set<OpenShareField> { get }

    func detectionScore(data: Data, filename: String?) -> Int
    func decode(_ data: Data, filename: String?, options: OpenShareDecodingOptions) throws -> OpenShareDecodedFile
    func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String])
}
