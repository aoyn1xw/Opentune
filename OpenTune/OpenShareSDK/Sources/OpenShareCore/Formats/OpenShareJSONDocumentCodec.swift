import Foundation

/**
 * The native `.openshare` document: UTF-8 JSON of `OpenShareDocument` with sorted keys and ISO-8601
 * dates. Lossless. Reading goes through `OpenShareDocumentMigrator`, so older schema versions load
 * and newer ones are read best-effort.
 */
package struct OpenShareJSONDocumentCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec {
    /** Creates the codec. */
    package init() {}

    package var format: OpenShareFileFormat { .openShare }
    package var displayName: String { "Open Share" }
    package var fileExtensions: [String] { [OpenShareDocument.fileExtension] }
    package var mimeType: String { OpenShareDocument.mimeType }
    package var typeIdentifier: String { OpenShareDocument.typeIdentifier }
    package var canEncode: Bool { true }
    package var canDecode: Bool { true }
    package var supportedFields: Set<OpenShareField> { Set(OpenShareField.allCases) }

    package func detectionScore(data: Data, filename: String?) -> Int {
        let ext = OpenShareCodecSupport.fileExtension(filename)
        let sample = OpenShareCodecSupport.sniffText(data)
        let startsObject = sample.first { !$0.isWhitespace } == "{"
        if startsObject, Self.declaresOpenShareFormat(sample) { return 100 }
        if ext == OpenShareDocument.fileExtension { return startsObject ? 85 : 40 }
        return 0
    }

    package func decode(_ data: Data, filename: String?, options: OpenShareDecodingOptions) throws -> OpenShareDecodedFile {
        let decoded = try OpenShareDocumentMigrator.decode(data)
        let finished = try OpenShareNativeDocument.finish(decoded.document, options: options)
        return OpenShareDecodedFile(format: .openShare, documents: [finished.document], warnings: decoded.warnings + finished.warnings)
    }

    package func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String]) {
        let prepared = try OpenShareNativeDocument.prepare(document, includesIntegrity: options.includesIntegrity)
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if options.prettyPrinted { formatting.insert(.prettyPrinted) }
        encoder.outputFormatting = formatting
        encoder.dateEncodingStrategy = .iso8601
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        do {
            return (try encoder.encode(prepared), 0, [])
        } catch {
            throw OpenShareError.unsupportedFormat("The playlist couldn't be written as an Open Share document.")
        }
    }

    package func lossPreview(for document: OpenShareDocument) -> (omittedTrackCount: Int, notes: [String]) {
        (0, [])
    }

    /** `"format": "OpenShare"` near the start of a JSON text. */
    static func declaresOpenShareFormat(_ sample: String) -> Bool {
        guard let key = sample.range(of: "\"format\"") else { return false }
        let rest = sample[key.upperBound...].drop { $0.isWhitespace }
        guard rest.first == ":" else { return false }
        return rest.dropFirst().drop { $0.isWhitespace }.hasPrefix("\"\(OpenShareDocument.formatName)\"")
    }
}

/** Steps shared by the codecs that store a whole `OpenShareDocument` (`.openshare`, property lists). */
enum OpenShareNativeDocument {
    /** Before writing: no credentials, positions in order, a fresh integrity digest when asked for. */
    static func prepare(_ document: OpenShareDocument, includesIntegrity: Bool) throws -> OpenShareDocument {
        let credentials = OpenShareDocumentValidator.credentialIssues(in: document)
        if !credentials.isEmpty {
            throw OpenShareError.validationFailed(credentials.map(OpenShareDocumentValidator.describe))
        }
        var prepared = document
        prepared.format = OpenShareDocument.formatName
        prepared.playlist = document.playlist.renumbered()
        prepared.integrity = includesIntegrity ? OpenShareDocumentIntegrity.digest(for: prepared.playlist) : nil
        return prepared
    }

    /**
     * After reading: checks the integrity digest (a warning, or an error when required), puts positions
     * in order and validates. Validation errors throw `OpenShareError.validationFailed`.
     */
    static func finish(_ document: OpenShareDocument, options: OpenShareDecodingOptions) throws -> (document: OpenShareDocument, warnings: [String]) {
        var document = document
        var warnings: [String] = []
        let verified = OpenShareDocumentIntegrity.verify(document)
        if !verified {
            let message = "The integrity digest doesn't match the playlist; the document was changed or damaged after it was written."
            if options.requiresValidIntegrity { throw OpenShareError.validationFailed([message]) }
            warnings.append(message)
        } else if document.integrity == nil, options.requiresValidIntegrity {
            throw OpenShareError.validationFailed(["The document has no integrity digest."])
        }
        let tracks = document.playlist.tracks
        if tracks.indices.contains(where: { tracks[$0].position != $0 }) {
            document.playlist = document.playlist.renumbered()
            if verified, document.integrity != nil {
                document.integrity = OpenShareDocumentIntegrity.digest(for: document.playlist)
            }
            warnings.append("Track positions didn't match the track order and were renumbered.")
        }
        let report = OpenShareDocumentValidator.validate(document, checkingIntegrity: false)
        if !report.isValid {
            throw OpenShareError.validationFailed(report.errors.map(OpenShareDocumentValidator.describe))
        }
        warnings.append(contentsOf: report.warnings.filter { $0.path != "schemaVersion" }.map(OpenShareDocumentValidator.describe))
        return (document, warnings)
    }
}
