import Foundation

/** The outcome of converting one input file. */
public struct OpenShareConversionResult: Sendable, Hashable {
    /** The input file. */
    public var source: URL
    /** The files written, one per playlist in the input. */
    public var outputs: [URL]
    /** What each output couldn't preserve, in the order of `outputs`. */
    package var lossReports: [OpenShareMetadataLossReport]
    /** Non-fatal problems reported while reading the input. */
    public var warnings: [String]
    /** Why the file wasn't (fully) converted; nil on success. */
    public var error: OpenShareError?

    /** Creates a result. */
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

/** Batch conversion between playlist file formats. */
package enum OpenShareConverter {
    /** Converts one in-memory document. */
    package static func convert(
        _ document: OpenShareDocument, to format: OpenShareFileFormat, options: OpenShareEncodingOptions = .default
    ) throws -> OpenShareEncodedFile {
        try OpenShareSerialization.encode(document, format: format, options: options)
    }

    /**
     * Converts files (each possibly holding several playlists => several outputs) into [directory];
     * one failing file doesn't stop the rest. Honors Task cancellation: files not yet converted when
     * the task is cancelled are returned with `error == .cancelled`.
     */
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

    /** Exports several documents as separate files into [directory]. Stops at the first failure. */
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
                // A playlist without a title of its own is named after the file it came from.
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
