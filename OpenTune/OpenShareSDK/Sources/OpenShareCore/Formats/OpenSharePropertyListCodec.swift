import Foundation

/**
 * An `OpenShareDocument` as a property list (XML or binary) via `PropertyListEncoder`. Lossless,
 * except that XML property lists store dates to the second.
 *
 * An Apple Music / iTunes library export is also an XML property list; it has top-level "Tracks"
 * and "Playlists" keys and is read by `OpenShareAppleMusicXMLCodec` instead.
 */
package struct OpenSharePropertyListCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec {
    /** True for the binary ("bplist00") variant. */
    package var binary: Bool

    /** Creates the XML or the binary property-list codec. */
    package init(binary: Bool) {
        self.binary = binary
    }

    package var format: OpenShareFileFormat { binary ? .propertyListBinary : .propertyListXML }
    package var displayName: String { binary ? "Property List (binary)" : "Property List (XML)" }
    package var fileExtensions: [String] { binary ? ["bplist"] : ["plist"] }
    package var mimeType: String { binary ? "application/x-bplist" : "application/x-plist" }
    package var typeIdentifier: String { binary ? "com.apple.binary-property-list" : "com.apple.xml-property-list" }
    package var canEncode: Bool { true }
    package var canDecode: Bool { true }
    package var supportedFields: Set<OpenShareField> { Set(OpenShareField.allCases) }

    static let binaryMagic = Array("bplist".utf8)

    static func isBinaryPropertyList(_ data: Data) -> Bool {
        data.count >= 8 && Array(data.prefix(6)) == binaryMagic
    }

    /** True for an XML property list with the top-level keys of an Apple Music / iTunes library. */
    static func looksLikeAppleMusicLibrary(_ sample: String) -> Bool {
        sample.contains("<plist") && sample.contains("<key>Tracks</key>")
            && (sample.contains("<key>Playlists</key>") || sample.contains("<key>Major Version</key>") || sample.contains("<key>Track ID</key>"))
    }

    package func detectionScore(data: Data, filename: String?) -> Int {
        let isBinary = Self.isBinaryPropertyList(data)
        if binary { return isBinary ? 95 : 0 }
        if isBinary { return 0 }
        let sample = OpenShareCodecSupport.sniffText(data)
        guard sample.contains("<plist") else {
            return OpenShareCodecSupport.fileExtension(filename) == "plist" && sample.first { !$0.isWhitespace } == "<" ? 40 : 0
        }
        return Self.looksLikeAppleMusicLibrary(sample) ? 20 : 88
    }

    package func decode(_ data: Data, filename: String?, options: OpenShareDecodingOptions) throws -> OpenShareDecodedFile {
        let isBinary = Self.isBinaryPropertyList(data)
        if !isBinary, OpenShareXMLSupport.declaresEntities(data) {
            throw OpenShareError.malformedFile("it declares XML entities, which Open Share doesn't read.")
        }
        let document: OpenShareDocument
        do {
            document = try PropertyListDecoder().decode(OpenShareDocument.self, from: data)
        } catch let error as DecodingError {
            if case .dataCorrupted = error, (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) == nil {
                throw OpenShareError.malformedFile("it isn't a valid property list.")
            }
            throw OpenShareError.malformedFile("it isn't an Open Share property list: \(OpenShareCodecSupport.describe(error))")
        } catch {
            throw OpenShareError.malformedFile("it isn't a valid property list.")
        }
        // "OpenShare" here is the literal on-disk format value every .openshare file must
        // contain, so the message quotes it verbatim — an intentional exception to the
        // "Open Share" user-facing naming rule. Do not "fix" the spelling here.
        guard document.format == OpenShareDocument.formatName else {
            throw OpenShareError.malformedFile("its format is “\(String(document.format.prefix(40)))”, not “\(OpenShareDocument.formatName)”.")
        }
        var warnings: [String] = []
        if document.schemaVersion > OpenShareDocument.currentSchemaVersion {
            warnings.append(
                "This document uses schema version \(document.schemaVersion); this version of Open Share understands up to \(OpenShareDocument.currentSchemaVersion). Newer fields were ignored."
            )
        }
        let finished = try OpenShareNativeDocument.finish(document, options: options)
        return OpenShareDecodedFile(format: isBinary ? .propertyListBinary : .propertyListXML, documents: [finished.document], warnings: warnings + finished.warnings)
    }

    package func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String]) {
        let prepared = try OpenShareNativeDocument.prepare(document, includesIntegrity: options.includesIntegrity)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = binary ? .binary : .xml
        do {
            return (try encoder.encode(prepared), 0, [])
        } catch {
            throw OpenShareError.unsupportedFormat("The playlist couldn't be written as a property list.")
        }
    }

    package func lossPreview(for document: OpenShareDocument) -> (omittedTrackCount: Int, notes: [String]) {
        (0, [])
    }
}
