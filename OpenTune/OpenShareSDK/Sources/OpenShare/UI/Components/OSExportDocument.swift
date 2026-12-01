#if canImport(SwiftUI)
import OpenShareCore
import SwiftUI
import UniformTypeIdentifiers

struct OSExportDocument: FileDocument, Identifiable {
    var id: String { file.suggestedFilename }

    static let readableContentTypes: [UTType] = [.data]

    var file: OpenShareEncodedFile

    init(file: OpenShareEncodedFile) {
        self.file = file
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let wrapper = FileWrapper(regularFileWithContents: file.data)
        wrapper.preferredFilename = file.suggestedFilename
        return wrapper
    }

    var contentType: UTType {
        let codec = OpenShareSerialization.codec(for: file.format)
        if let identifier = codec?.typeIdentifier, let type = UTType(identifier) { return type }
        if let ext = codec?.fileExtensions.first, let type = UTType(filenameExtension: ext) { return type }
        return .data
    }
}

typealias OSExportFormat = OpenShareExportFormat
#endif
