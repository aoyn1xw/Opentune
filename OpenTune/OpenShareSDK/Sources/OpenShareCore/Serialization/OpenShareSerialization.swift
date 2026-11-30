import Foundation

/**
 * A codec that can say what it would leave out for a document without encoding it.
 * `OpenShareSerialization.lossReport(for:format:)` uses it for conversion previews; codecs
 * that don't adopt it are previewed by encoding.
 */
package protocol OpenShareLossPreviewingCodec: OpenShareFormatCodec {
    /** Tracks the format can't hold at all, and plain-language notes about partial loss. */
    func lossPreview(for document: OpenShareDocument) -> (omittedTrackCount: Int, notes: [String])
}

package extension OpenShareFileFormat {
    /** Spotify's "Download your data" account export (`Playlist1.json`, `YourLibrary.json`). Read-only. */
    static let spotifyExport = OpenShareFileFormat(rawValue: "spotifyexport")
}

/** Routes to codecs, detects formats, reports loss. Thread-safe. */
package enum OpenShareSerialization {
    /** The codecs that ship with the SDK, in detection tie-break order. */
    package static let builtInCodecs: [any OpenShareFormatCodec] = [
        OpenShareJSONDocumentCodec(),
        OpenShareStandardJSONCodec(),
        OpenShareCSVCodec(),
        OpenShareXMLCodec(),
        OpenSharePropertyListCodec(binary: false),
        OpenSharePropertyListCodec(binary: true),
        OpenShareM3UCodec(utf8Variant: false),
        OpenShareM3UCodec(utf8Variant: true),
        OpenSharePLSCodec(),
        OpenShareXSPFCodec(),
        OpenSharePlainTextCodec(),
        OpenShareAppleMusicXMLCodec(),
        OpenShareSpotifyExportCodec(),
    ]

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var custom: [any OpenShareFormatCodec] = []

        func snapshot() -> [any OpenShareFormatCodec] {
            lock.lock()
            defer { lock.unlock() }
            return custom
        }

        func register(_ codec: any OpenShareFormatCodec) {
            lock.lock()
            defer { lock.unlock() }
            custom.removeAll { $0.format == codec.format }
            custom.append(codec)
        }

        func remove(_ format: OpenShareFileFormat) {
            lock.lock()
            defer { lock.unlock() }
            custom.removeAll { $0.format == format }
        }
    }

    private static let registry = Registry()

    /** Built-in codecs + registered custom ones (custom registrations with the same format replace built-ins). */
    package static var codecs: [any OpenShareFormatCodec] {
        let custom = registry.snapshot()
        guard !custom.isEmpty else { return builtInCodecs }
        var out = builtInCodecs
        for codec in custom {
            if let index = out.firstIndex(where: { $0.format == codec.format }) {
                out[index] = codec
            } else {
                out.append(codec)
            }
        }
        return out
    }

    /** Adds a codec, replacing any codec (built-in or custom) for the same format. */
    package static func register(_ codec: any OpenShareFormatCodec) {
        registry.register(codec)
    }

    /** Removes a custom codec; a built-in codec for the format becomes active again. */
    package static func unregister(_ format: OpenShareFileFormat) {
        registry.remove(format)
    }

    /** The codec handling [format], if any. */
    package static func codec(for format: OpenShareFileFormat) -> (any OpenShareFormatCodec)? {
        codecs.first { $0.format == format }
    }

    /** Formats that can be written. */
    package static var encodableFormats: [OpenShareFileFormat] { codecs.filter(\.canEncode).map(\.format) }
    /** Formats that can be read. */
    package static var decodableFormats: [OpenShareFileFormat] { codecs.filter(\.canDecode).map(\.format) }

    /**
     * Extension first (when unambiguous and content agrees), then content scoring. nil when nothing recognises it.
     *
     * Every decodable codec scores the content and the file name; an extension that only one format
     * uses wins unless the content carries another format's signature (an OpenShare document saved as
     * `.json`, an Apple Music library saved as `.xml`, …).
     */
    package static func detectFormat(data: Data, filename: String?) -> OpenShareFileFormat? {
        guard !data.isEmpty else { return nil }
        let ext = OpenShareCodecSupport.fileExtension(filename)
        var best: (format: OpenShareFileFormat, score: Int, matchesExtension: Bool)?
        for codec in codecs where codec.canDecode {
            let score = min(100, codec.detectionScore(data: data, filename: filename))
            guard score > 0 else { continue }
            let matches = !ext.isEmpty && codec.fileExtensions.contains(ext)
            if let current = best {
                if score > current.score || (score == current.score && matches && !current.matchesExtension) {
                    best = (codec.format, score, matches)
                }
            } else {
                best = (codec.format, score, matches)
            }
        }
        return best?.format
    }

    /** The first format registered for a file extension ("m3u8", ".csv", "JSON"); nil when none uses it. */
    package static func format(forFileExtension ext: String) -> OpenShareFileFormat? {
        var normalized = ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while normalized.hasPrefix(".") { normalized.removeFirst() }
        guard !normalized.isEmpty else { return nil }
        return codecs.first { $0.fileExtensions.contains(normalized) }?.format
    }

    /**
     * Decodes; format nil => detect. Enforces `OpenShareLimits` (maxFileBytes, maxTracksPerPlaylist, maxPlaylistsPerFile).
     * Throws `OpenShareError` (.unsupportedFormat / .malformedFile / .fileTooLarge / .validationFailed).
     * Nothing a file refers to (URLs, paths) is ever opened.
     *
     * Decode is validated, not trusted: nesting depth is checked before parsing, and every decoded
     * document is run through `OpenShareDocumentValidator` (structure, URLs, credentials — including
     * credential-looking values in free-text fields). Only `.openshare` documents carry an integrity
     * digest, and that stays opt-in through `options.requiresValidIntegrity`.
     */
    package static func decode(
        _ data: Data, filename: String? = nil, format: OpenShareFileFormat? = nil, options: OpenShareDecodingOptions = .default
    ) throws -> OpenShareDecodedFile {
        if Int64(data.count) > OpenShareLimits.maxFileBytes { throw OpenShareError.fileTooLarge(limitBytes: OpenShareLimits.maxFileBytes) }
        if data.isEmpty { throw OpenShareError.malformedFile("it's empty.") }
        try validateNestingDepth(data)
        guard let resolved = format ?? detectFormat(data: data, filename: filename) else {
            throw OpenShareError.unsupportedFormat("This file isn't a playlist format Open Share can read.")
        }
        guard let codec = codec(for: resolved), codec.canDecode else {
            throw OpenShareError.unsupportedFormat("Open Share can't read “\(resolved.rawValue)” files.")
        }
        var decoded: OpenShareDecodedFile
        do {
            decoded = try codec.decode(data, filename: filename, options: options)
        } catch let error as OpenShareError {
            throw error
        } catch {
            throw OpenShareError.malformedFile(OpenShareCodecSupport.describe(error))
        }
        if decoded.documents.count > OpenShareLimits.maxPlaylistsPerFile {
            throw OpenShareError.validationFailed([
                "The file holds \(decoded.documents.count) playlists; the limit is \(OpenShareLimits.maxPlaylistsPerFile).",
            ])
        }
        for index in decoded.documents.indices {
            let count = decoded.documents[index].playlist.tracks.count
            if count > OpenShareLimits.maxTracksPerPlaylist {
                throw OpenShareError.validationFailed([
                    "A playlist in the file has \(count) tracks; the limit is \(OpenShareLimits.maxTracksPerPlaylist).",
                ])
            }
            let tracks = decoded.documents[index].playlist.tracks
            if tracks.indices.contains(where: { tracks[$0].position != $0 }) {
                decoded.documents[index].playlist = decoded.documents[index].playlist.renumbered()
            }
            let report = OpenShareDocumentValidator.validate(decoded.documents[index], checkingIntegrity: false)
            if !report.isValid {
                throw OpenShareError.validationFailed(report.errors.map(OpenShareDocumentValidator.describe))
            }
        }
        return decoded
    }

    /**
     * Refuses input nested deeper than `OpenShareLimits.maxNestingDepth` before any parser sees it:
     * deeply nested JSON or XML can exhaust the stack in a recursive decoder. JSON is scanned
     * string-aware; XML is scanned tag-aware (comments, CDATA and processing instructions don't
     * nest). Binary property lists are not text-scanned — their depth is bounded by the file-size cap.
     */
    static func validateNestingDepth(_ data: Data) throws {
        var index = data.startIndex
        while index < data.endIndex, data[index] == 0x20 || data[index] == 0x09 || data[index] == 0x0A || data[index] == 0x0D {
            index = data.index(after: index)
        }
        guard index < data.endIndex else { return }
        switch data[index] {
        case 0x7B, 0x5B:
            try validateJSONNestingDepth(data)
        case 0x3C:
            if data.prefix(7) == Data("bplist0".utf8) { return }
            try validateXMLNestingDepth(data)
        default:
            return
        }
    }

    private static func validateJSONNestingDepth(_ data: Data) throws {
        var depth = 0
        var inString = false
        var escaped = false
        for byte in data {
            if inString {
                if escaped { escaped = false } else if byte == 0x5C { escaped = true } else if byte == 0x22 { inString = false }
                continue
            }
            switch byte {
            case 0x22: inString = true
            case 0x7B, 0x5B:
                depth += 1
                if depth > OpenShareLimits.maxNestingDepth {
                    throw OpenShareError.malformedFile("it's nested too deeply.")
                }
            case 0x7D, 0x5D:
                depth = max(0, depth - 1)
            default: break
            }
        }
    }

    private static func validateXMLNestingDepth(_ data: Data) throws {
        var depth = 0
        var index = data.startIndex
        while index < data.endIndex {
            guard data[index] == 0x3C else { index = data.index(after: index); continue }
            // Find the end of this tag, honouring quotes (attribute values may contain ">").
            var cursor = data.index(after: index)
            var quote: UInt8?
            var tagEnd = data.endIndex
            while cursor < data.endIndex {
                let byte = data[cursor]
                if let q = quote {
                    if byte == q { quote = nil }
                } else if byte == 0x22 || byte == 0x27 {
                    quote = byte
                } else if byte == 0x3E {
                    tagEnd = cursor
                    break
                }
                cursor = data.index(after: cursor)
            }
            guard tagEnd < data.endIndex else { break }
            let afterOpen = data.index(after: index)
            guard afterOpen < data.endIndex else { break }
            switch data[afterOpen] {
            case 0x2F: // </close>
                depth = max(0, depth - 1)
            case 0x21, 0x3F: // <! …> (comment, CDATA, doctype) or <? …> (processing instruction): no nesting
                break
            default:
                // <open> nests; <open/> doesn't.
                if data[data.index(before: tagEnd)] != 0x2F {
                    depth += 1
                    if depth > OpenShareLimits.maxNestingDepth {
                        throw OpenShareError.malformedFile("it's nested too deeply.")
                    }
                }
            }
            index = data.index(after: tagEnd)
        }
    }

    /** Encodes one document. Throws `.unsupportedFormat` for unknown or read-only formats and `.validationFailed` when the document holds credentials. */
    package static func encode(
        _ document: OpenShareDocument, format: OpenShareFileFormat, options: OpenShareEncodingOptions = .default
    ) throws -> OpenShareEncodedFile {
        guard let codec = codec(for: format) else {
            throw OpenShareError.unsupportedFormat("Open Share doesn't know the “\(format.rawValue)” format.")
        }
        guard codec.canEncode else {
            throw OpenShareError.unsupportedFormat("\(codec.displayName) files can be read but not written.")
        }
        let credentials = OpenShareDocumentValidator.credentialIssues(in: document)
        if !credentials.isEmpty {
            throw OpenShareError.validationFailed(credentials.map(OpenShareDocumentValidator.describe))
        }
        let result: (data: Data, omittedTrackCount: Int, notes: [String])
        do {
            result = try codec.encode(document, options: options)
        } catch let error as OpenShareError {
            throw error
        } catch {
            throw OpenShareError.unsupportedFormat("The playlist couldn't be written as \(codec.displayName).")
        }
        let report = OpenShareMetadataLossReport(
            format: format, lostFields: lostFields(for: document, codec: codec), omittedTrackCount: result.omittedTrackCount,
            notes: result.notes
        )
        return OpenShareEncodedFile(
            data: result.data, format: format, suggestedFilename: safeFilename(for: document.playlist.title, format: format),
            lossReport: report
        )
    }

    /** What [format] would drop for this specific document, without encoding (conversion preview). */
    package static func lossReport(for document: OpenShareDocument, format: OpenShareFileFormat) -> OpenShareMetadataLossReport {
        guard let codec = codec(for: format), codec.canEncode else {
            return OpenShareMetadataLossReport(
                format: format, lostFields: fieldsUsed(by: document).sorted(by: fieldOrder),
                omittedTrackCount: document.playlist.tracks.count, notes: ["This format can't be written."]
            )
        }
        let lost = lostFields(for: document, codec: codec)
        if let previewing = codec as? any OpenShareLossPreviewingCodec {
            let preview = previewing.lossPreview(for: document)
            return OpenShareMetadataLossReport(format: format, lostFields: lost, omittedTrackCount: preview.omittedTrackCount, notes: preview.notes)
        }
        // A custom codec without a preview: encoding is the only way to know.
        if let encoded = try? codec.encode(document, options: .default) {
            return OpenShareMetadataLossReport(format: format, lostFields: lost, omittedTrackCount: encoded.omittedTrackCount, notes: encoded.notes)
        }
        return OpenShareMetadataLossReport(format: format, lostFields: lost)
    }

    /** The fields a document actually carries a value for. A format loses a field only if the document uses it. */
    package static func fieldsUsed(by document: OpenShareDocument) -> Set<OpenShareField> {
        var used = Set<OpenShareField>()
        let playlist = document.playlist
        if !playlist.title.isEmpty { used.insert(.playlistTitle) }
        if let description = playlist.description, !description.isEmpty { used.insert(.playlistDescription) }
        let source = playlist.source
        if source.provider != .file || source.playlistID != nil || source.url != nil || source.storefront != nil || source.ownerName != nil {
            used.insert(.playlistSource)
        }
        if playlist.artwork != nil { used.insert(.playlistArtwork) }
        if playlist.createdAt != nil || playlist.modifiedAt != nil { used.insert(.playlistDates) }
        if let metadata = playlist.metadata, !metadata.isEmpty { used.insert(.playlistMetadata) }
        if document.transfer != nil { used.insert(.transferRecord) }
        let trackFieldCount = 15
        var trackFields = Set<OpenShareField>()
        for track in playlist.tracks {
            if !track.title.isEmpty { trackFields.insert(.trackTitle) }
            if !track.artists.isEmpty { trackFields.insert(.trackArtists) }
            if track.album != nil { trackFields.insert(.trackAlbum) }
            if track.durationMs != nil { trackFields.insert(.trackDuration) }
            if track.isrc != nil { trackFields.insert(.trackISRC) }
            if track.sourceID != nil { trackFields.insert(.trackSourceID) }
            if track.sourceURL != nil { trackFields.insert(.trackSourceURL) }
            if track.releaseDate != nil { trackFields.insert(.trackReleaseDate) }
            if track.isExplicit != nil { trackFields.insert(.trackExplicit) }
            if track.recordingVersion != nil { trackFields.insert(.trackRecordingVersion) }
            if track.discNumber != nil { trackFields.insert(.trackDiscNumber) }
            if track.trackNumber != nil { trackFields.insert(.trackNumber) }
            if track.artwork != nil { trackFields.insert(.trackArtwork) }
            if let identifiers = track.identifiers, !identifiers.isEmpty { trackFields.insert(.trackIdentifiers) }
            if let metadata = track.metadata, !metadata.isEmpty { trackFields.insert(.trackMetadata) }
            if trackFields.count == trackFieldCount { break }
        }
        return used.union(trackFields)
    }

    /**
     * A file name safe on every platform: no path separators, control chars, leading dots, reserved names;
     * length-capped; falls back to "Playlist". Includes the format's extension.
     */
    package static func safeFilename(for title: String, format: OpenShareFileFormat) -> String {
        let ext = codec(for: format)?.fileExtensions.first ?? format.rawValue
        return safeFilename(stem: title, fileExtension: ext)
    }

    /** The file name fallback when a title has no usable characters. */
    static let fallbackFileStem = "Playlist"

    static func safeFilename(stem: String, fileExtension: String) -> String {
        let cleanStem = sanitizedFileStem(stem)
        let ext = String(fileExtension.lowercased().unicodeScalars.filter {
            ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9")
        }.prefix(16))
        return ext.isEmpty ? cleanStem : "\(cleanStem).\(ext)"
    }

    /** Sanitizes a whole file name ("My: List.csv" → "My List.csv"), keeping a plain extension when it has one. */
    static func sanitizedFilename(_ name: String, defaultExtension: String) -> String {
        let ns = name as NSString
        let ext = ns.pathExtension
        let extensionIsPlain = !ext.isEmpty && ext.utf8.count <= 16 && ext.unicodeScalars.allSatisfy {
            ($0 >= "a" && $0 <= "z") || ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9")
        }
        if extensionIsPlain {
            return safeFilename(stem: ns.deletingPathExtension, fileExtension: ext)
        }
        return safeFilename(stem: name, fileExtension: defaultExtension)
    }

    private static let reservedFileStems: Set<String> = {
        var names: Set<String> = ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"]
        for i in 0...9 {
            names.insert("COM\(i)")
            names.insert("LPT\(i)")
        }
        return names
    }()

    static func sanitizedFileStem(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = true
        for u in raw.precomposedStringWithCanonicalMapping.unicodeScalars {
            var replacement: Unicode.Scalar? = u
            switch u.value {
            case 0x00...0x1F, 0x7F...0x9F: replacement = " "
            case 0x2F, 0x5C, 0x3A, 0x2A, 0x3F, 0x22, 0x3C, 0x3E, 0x7C: replacement = " "
            // Separators that look like "/" or ":" in file browsers, and line/paragraph separators.
            case 0x2044, 0x2215, 0x29F8, 0xFF0F, 0xFF3C, 0xFF1A, 0x2028, 0x2029: replacement = " "
            // Bidirectional overrides / isolates, BOM and non-characters: invisible, and usable to disguise an extension.
            case 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069, 0xFEFF, 0xFFFE, 0xFFFF: replacement = nil
            default: break
            }
            guard let scalar = replacement else { continue }
            if scalar == " " || scalar.properties.isWhitespace {
                if !lastWasSpace { scalars.append(" ") }
                lastWasSpace = true
            } else {
                scalars.append(scalar)
                lastWasSpace = false
            }
        }
        var stem = String(scalars)
        // No hidden files, no "..", no names a shell would read as an option.
        while let first = stem.first, first == "." || first == " " || first == "-" || first == "~" { stem.removeFirst() }
        while let last = stem.last, last == "." || last == " " { stem.removeLast() }

        // Cap by characters and by UTF-8 bytes (most file systems allow 255 bytes per name).
        if stem.count > 100 { stem = String(stem.prefix(100)) }
        while stem.utf8.count > 180 { stem.removeLast() }
        while let last = stem.last, last == "." || last == " " { stem.removeLast() }

        if stem.isEmpty { return fallbackFileStem }
        let firstComponent = stem.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? stem
        if reservedFileStems.contains(firstComponent.trimmingCharacters(in: .whitespaces).uppercased()) {
            stem = "\(fallbackFileStem) \(stem)"
        }
        return stem
    }

    private static func lostFields(for document: OpenShareDocument, codec: any OpenShareFormatCodec) -> [OpenShareField] {
        fieldsUsed(by: document).subtracting(codec.supportedFields).sorted(by: fieldOrder)
    }

    private static let fieldRank: [OpenShareField: Int] = Dictionary(
        uniqueKeysWithValues: OpenShareField.allCases.enumerated().map { ($0.element, $0.offset) }
    )

    private static func fieldOrder(_ a: OpenShareField, _ b: OpenShareField) -> Bool {
        (fieldRank[a] ?? 0) < (fieldRank[b] ?? 0)
    }
}
