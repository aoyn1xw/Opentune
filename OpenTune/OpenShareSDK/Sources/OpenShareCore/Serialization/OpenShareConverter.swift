import Foundation

public struct OpenShareConversionResult: Sendable, Hashable {
    public var source: URL
    public var outputs: [URL]
    package var lossReports: [OpenShareMetadataLossReport]
    public var warnings: [String]
    public var error: OpenShareError?

    public init(
        source: URL, outputs: [URL] = [], lossReports: [OpenShareMetadataLossReport] = [], warnings: [String] = [],
        error: OpenShareError? = nil
    ) {
        self.source = source
        self.outputs = outputs
        self.lossReports = lossReports
        self.warnings = warnings
        self.error = error
    }
}

package enum OpenShareConverter {
    package static func convert(
        _ document: OpenShareDocument, to format: OpenShareFileFormat, options: OpenShareEncodingOptions = .default
    ) throws -> OpenShareEncodedFile {
        try OpenShareSerialization.encode(document, format: format, options: options)
    }

    package static func convert(
        files: [URL], to format: OpenShareFileFormat, directory: URL, options: OpenShareEncodingOptions = .default
    ) async -> [OpenShareConversionResult] {
        var results: [OpenShareConversionResult] = []
        results.reserveCapacity(files.count)
        for file in files {
            if Task.isCancelled {
                results.append(OpenShareConversionResult(source: file, error: .cancelled))
                continue
            }
            results.append(convertFile(file, to: format, directory: directory, options: options))
            await Task.yield()
        }
        return results
    }

    package static func export(
        _ documents: [OpenShareDocument], format: OpenShareFileFormat, directory: URL, options: OpenShareEncodingOptions = .default
    ) throws -> [URL] {
        var urls: [URL] = []
        urls.reserveCapacity(documents.count)
        for document in documents {
            let encoded = try OpenShareSerialization.encode(document, format: format, options: options)
            urls.append(try OpenShareFileIO.write(encoded, toDirectory: directory))
        }
        return urls
    }

    private static func convertFile(
        _ file: URL, to format: OpenShareFileFormat, directory: URL, options: OpenShareEncodingOptions
    ) -> OpenShareConversionResult {
        var result = OpenShareConversionResult(source: file)
        do {
            let data = try OpenShareFileIO.read(file)
            let decoded = try OpenShareSerialization.decode(data, filename: file.lastPathComponent)
            result.warnings = decoded.warnings
            if decoded.documents.isEmpty {
                throw OpenShareError.malformedFile("it holds no playlists.")
            }
            for document in decoded.documents {
                if Task.isCancelled { throw OpenShareError.cancelled }
                let encoded = try OpenShareSerialization.encode(document, format: format, options: options)
                let name = document.playlist.title.isEmpty
                    ? OpenShareSerialization.safeFilename(for: file.deletingPathExtension().lastPathComponent, format: format)
                    : encoded.suggestedFilename
                result.outputs.append(try OpenShareFileIO.write(encoded, toDirectory: directory, filename: name))
                result.lossReports.append(encoded.lossReport)
            }
        } catch {
            result.error = OpenShareError.wrap(error) { .malformedFile($0) }
        }
        return result
    }
}
