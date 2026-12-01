import Foundation

public enum OpenShareExportFormat: String, CaseIterable, Identifiable, Hashable, Sendable {
    case openShare, xml, csv, json, propertyList

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .openShare: return "Open Share"
        case .xml: return "XML"
        case .csv: return "CSV"
        case .json: return "JSON"
        case .propertyList: return "Property List"
        }
    }

    public var format: OpenShareFileFormat {
        switch self {
        case .openShare: return .openShare
        case .xml: return .xml
        case .csv: return .csv
        case .json: return .json
        case .propertyList: return .propertyListXML
        }
    }

    public var fileExtension: String {
        OpenShareSerialization.codec(for: format)?.fileExtensions.first ?? format.rawValue
    }

    public var summary: String {
        switch self {
        case .openShare: return "Versioned Open Share document with an integrity digest. Keeps every field."
        case .xml: return "Open Share XML for tools that read structured XML."
        case .csv: return "One row per song, for spreadsheets."
        case .json: return "Plain JSON playlist for scripts and other apps."
        case .propertyList: return "XML property list for Apple developer tools."
        }
    }
}

public extension OpenShareField {
    var displayName: String {
        switch self {
        case .playlistTitle: return "Playlist name"
        case .playlistDescription: return "Playlist description"
        case .playlistSource: return "Playlist source"
        case .playlistArtwork: return "Playlist artwork reference"
        case .playlistDates: return "Playlist dates"
        case .playlistMetadata: return "Extra playlist metadata"
        case .trackTitle: return "Song titles"
        case .trackArtists: return "Artists"
        case .trackAlbum: return "Albums"
        case .trackDuration: return "Durations"
        case .trackISRC: return "ISRC codes"
        case .trackSourceID: return "Source identifiers"
        case .trackSourceURL: return "Source links"
        case .trackReleaseDate: return "Release dates"
        case .trackExplicit: return "Explicit flags"
        case .trackRecordingVersion: return "Version tags"
        case .trackDiscNumber: return "Disc numbers"
        case .trackNumber: return "Track numbers"
        case .trackArtwork: return "Song artwork references"
        case .trackIdentifiers: return "Catalog identifiers"
        case .trackMetadata: return "Extra song metadata"
        case .transferRecord: return "Transfer record"
        }
    }
}

public extension OpenShareMetadataLossReport {
    var lostFieldNames: [String] { lostFields.map(\.displayName) }
    var keepsEverything: Bool { isLossless }
}

public struct OpenShareExportBundle: Hashable, Sendable {
    public struct Failure: Hashable, Sendable, Identifiable {
        public var playlistID: String
        public var playlistName: String
        public var message: String
        public var id: String { playlistID }

        public init(playlistID: String, playlistName: String, message: String) {
            self.playlistID = playlistID
            self.playlistName = playlistName
            self.message = message
        }
    }

    public var files: [OpenShareEncodedFile]
    public var failures: [Failure]

    public init(files: [OpenShareEncodedFile] = [], failures: [Failure] = []) {
        self.files = files
        self.failures = failures
    }
}

public enum OpenShareExporter {
    public static func document(for playlist: OpenSharePlaylist, exportedAt: Date = Date()) -> OpenShareDocument {
        OpenShareDocument(playlist: playlist.renumbered(), exportedAt: exportedAt)
    }

    public static func export(
        _ playlists: [OpenSharePlaylist], format: OpenShareFileFormat, options: OpenShareEncodingOptions = .default,
        exportedAt: Date = Date()
    ) -> OpenShareExportBundle {
        var bundle = OpenShareExportBundle()
        var usedNames = Set<String>()
        for playlist in playlists {
            do {
                var file = try OpenShareSerialization.encode(document(for: playlist, exportedAt: exportedAt), format: format, options: options)
                file.suggestedFilename = uniqueName(file.suggestedFilename, used: &usedNames)
                bundle.files.append(file)
            } catch {
                bundle.failures.append(.init(
                    playlistID: playlist.id, playlistName: playlist.title,
                    message: OpenShareError.wrap(error) { .exportFailed($0) }.userMessage
                ))
            }
        }
        return bundle
    }

    public static func lossReport(for playlists: [OpenSharePlaylist], format: OpenShareFileFormat) -> OpenShareMetadataLossReport {
        var fields: [OpenShareField] = []
        var omitted = 0
        var notes: [String] = []
        for playlist in playlists {
            let report = OpenShareSerialization.lossReport(for: document(for: playlist), format: format)
            for field in report.lostFields where !fields.contains(field) { fields.append(field) }
            omitted += report.omittedTrackCount
            for note in report.notes where !notes.contains(note) { notes.append(note) }
        }
        let order = OpenShareField.allCases
        fields.sort { (order.firstIndex(of: $0) ?? 0) < (order.firstIndex(of: $1) ?? 0) }
        return OpenShareMetadataLossReport(format: format, lostFields: fields, omittedTrackCount: omitted, notes: notes)
    }

    public static func writeTemporaryFiles(_ files: [OpenShareEncodedFile], storage: OpenShareStorage) throws -> [URL] {
        let manager = FileManager.default
        let root = storage.exportDirectory
        guard !files.isEmpty else { return [] }
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            return try files.map { file in
                let url = folder.appendingPathComponent(file.suggestedFilename, isDirectory: false)
                try file.data.write(to: url, options: .atomic)
                return url
            }
        } catch {
            try? manager.removeItem(at: folder)
            throw OpenShareError.exportFailed("The files couldn't be prepared for sharing.")
        }
    }

    public static func removeTemporaryFiles(storage: OpenShareStorage) {
        try? FileManager.default.removeItem(at: storage.exportDirectory)
    }

    static func uniqueName(_ name: String, used: inout Set<String>) -> String {
        let key = name.lowercased()
        if used.insert(key).inserted { return name }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var number = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) (\(number))" : "\(stem) (\(number)).\(ext)"
            if used.insert(candidate.lowercased()).inserted { return candidate }
            number += 1
        }
    }
}
