#if canImport(SwiftUI)
import OpenShareCore
import SwiftUI
import UniformTypeIdentifiers

/** An encoded playlist file handed to the system's export sheet. */
struct OSExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.data]

    var file: OpenShareEncodedFile

    init(file: OpenShareEncodedFile) {
        self.file = file
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: file.data)
    }

    /** The content type to save as: the codec's identifier when the system knows it, otherwise by extension. */
    var contentType: UTType {
        let codec = OpenShareSerialization.codec(for: file.format)
        if let identifier = codec?.typeIdentifier, let type = UTType(identifier) { return type }
        if let ext = codec?.fileExtensions.first, let type = UTType(filenameExtension: ext) { return type }
        return .data
    }
}

/** The formats "Export Open Share File" offers, in menu order. */
enum OSExportFormat: String, CaseIterable, Identifiable {
    case openShare, xml, csv, json, propertyList

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openShare: return "Open Share"
        case .xml: return "XML"
        case .csv: return "CSV"
        case .json: return "JSON"
        case .propertyList: return "Property List"
        }
    }

    var format: OpenShareFileFormat {
        switch self {
        case .openShare: return .openShare
        case .xml: return .xml
        case .csv: return .csv
        case .json: return .json
        case .propertyList: return .propertyListXML
        }
    }
}
#endif
