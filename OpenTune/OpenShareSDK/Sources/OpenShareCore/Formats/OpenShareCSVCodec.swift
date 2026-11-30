import Foundation

/**
 * CSV / TSV playlists (RFC 4180): quoted fields, doubled quotes, line breaks inside quoted cells,
 * CRLF or LF records, an optional UTF-8 byte-order mark.
 *
 * Reading detects the delimiter (`,` `;` tab `|`) unless one is given, recognizes a header row by
 * many common column names (including Exportify's and TuneMyMusic's), and splits rows into several
 * playlists when there is a `Playlist` column. Rows without a title are skipped with a warning.
 *
 * Writing produces `Position,Title,Artists,Album,Duration (ms),ISRC,Explicit,Release Date,Disc,Track,Source ID,Source URL`
 * with several artists joined by "; ". Cells that a spreadsheet would run as a formula (starting
 * with `=`, `+`, `-`, `@`, tab or CR, optionally after apostrophes) are prefixed with one apostrophe;
 * reading removes exactly that apostrophe again, so OpenShare's own files round-trip. (A foreign
 * file whose cell really starts with `'=` loses that apostrophe.)
 *
 * Line breaks inside a cell are read back as "\n" whatever they were written as, and surrounding
 * whitespace of a cell isn't kept.
 */
package struct OpenShareCSVCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec {
    /** Creates the codec. */
    package init() {}

    package var format: OpenShareFileFormat { .csv }
    package var displayName: String { "CSV" }
    package var fileExtensions: [String] { ["csv", "tsv"] }
    package var mimeType: String { "text/csv" }
    package var typeIdentifier: String { "public.comma-separated-values-text" }
    package var canEncode: Bool { true }
    package var canDecode: Bool { true }
    package var supportedFields: Set<OpenShareField> {
        [
            .trackTitle, .trackArtists, .trackAlbum, .trackDuration, .trackISRC, .trackExplicit, .trackReleaseDate,
            .trackDiscNumber, .trackNumber, .trackSourceID, .trackSourceURL,
        ]
    }

    /** The header row this codec writes. */
    package static let header = [
        "Position", "Title", "Artists", "Album", "Duration (ms)", "ISRC", "Explicit", "Release Date", "Disc", "Track",
        "Source ID", "Source URL",
    ]

    /** The separator between artists inside the Artists cell. */
    package static let artistSeparator = "; "

    static let candidateDelimiters: [UInt8] = [UInt8(ascii: ","), UInt8(ascii: ";"), UInt8(ascii: "\t"), UInt8(ascii: "|")]

    package func detectionScore(data: Data, filename: String?) -> Int {
        let ext = OpenShareCodecSupport.fileExtension(filename)
        let isCSVName = ext == "csv" || ext == "tsv"
        let decoded = OpenShareCodecSupport.sniffText(data)
        if OpenShareTextDecoding.looksBinary(decoded) { return 0 }
        let sample = Self.sample(decoded)
        let first = sample.first { !$0.isWhitespace }
        if first == nil { return 0 }
        if first == "{" || first == "[" || first == "<" { return isCSVName ? 20 : 0 }
        let delimiter = Self.detectDelimiter(sample)
        let records = Self.tokenize(sample, delimiter: delimiter.byte, maxRecords: 2).records
        let hasHeader = records.first.map { Self.looksLikeHeader($0.fields) } ?? false
        if isCSVName { return hasHeader ? 80 : 70 }
        guard delimiter.columns >= 2, delimiter.consistency >= 0.9, delimiter.recordCount >= 2 else { return 0 }
        return hasHeader ? 65 : 40
    }

    // MARK: - Writing

    package func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String]) {
        guard let delimiter = Self.delimiterByte(options.csvDelimiter) else {
            throw OpenShareError.unsupportedFormat("The CSV delimiter must be one ASCII character other than a quote, a space or a line break.")
        }
        let tracks = document.playlist.tracks
        var out = [UInt8]()
        out.reserveCapacity(128 + tracks.count * 128)

        func appendCell(_ text: String, guarded: Bool = true) {
            let cell = guarded ? Self.guardFormula(text) : text
            var needsQuotes = false
            let utf8 = cell.utf8
            for b in utf8 where b == delimiter || b == 0x22 || b == 0x0A || b == 0x0D {
                needsQuotes = true
                break
            }
            if !needsQuotes, let first = utf8.first, let last = utf8.last, first == 0x20 || last == 0x20 || first == 0x09 || last == 0x09 {
                needsQuotes = true
            }
            guard needsQuotes else {
                out.append(contentsOf: utf8)
                return
            }
            out.append(0x22)
            for b in utf8 {
                if b == 0x22 { out.append(0x22) }
                out.append(b)
            }
            out.append(0x22)
        }
        func appendRow(_ cells: [String], guarded: Bool) {
            for (index, cell) in cells.enumerated() {
                if index > 0 { out.append(delimiter) }
                appendCell(cell, guarded: guarded)
            }
            out.append(0x0D)
            out.append(0x0A)
        }

        appendRow(Self.header, guarded: false)
        for (index, track) in tracks.enumerated() {
            appendRow([
                String(index + 1),
                track.title,
                track.artists.map(\.name).joined(separator: Self.artistSeparator),
                track.album?.title ?? "",
                track.durationMs.map { String($0) } ?? "",
                track.isrc ?? "",
                track.isExplicit.map { $0 ? "true" : "false" } ?? "",
                track.releaseDate ?? "",
                track.discNumber.map { String($0) } ?? "",
                track.trackNumber.map { String($0) } ?? "",
                track.sourceID ?? "",
                track.sourceURL?.absoluteString ?? "",
            ], guarded: true)
        }
        return (Data(out), 0, lossPreview(for: document).notes)
    }

    package func lossPreview(for document: OpenShareDocument) -> (omittedTrackCount: Int, notes: [String]) {
        var notes: [String] = []
        if !document.playlist.title.isEmpty {
            notes.append("CSV has no place for the playlist's title; it is kept in the file name only.")
        }
        if document.playlist.tracks.contains(where: { $0.artists.contains { $0.name.contains(";") } }) {
            notes.append("Artist names containing “;” are split into separate artists when the file is read back.")
        }
        return (0, notes)
    }

    static func delimiterByte(_ character: Character) -> UInt8? {
        guard let ascii = character.asciiValue, ascii != 0x22, ascii != 0x0A, ascii != 0x0D, ascii != 0x20, ascii != 0x27,
              ascii == 0x09 || ascii > 0x20, ascii < 0x7F else { return nil }
        return ascii
    }

    private static func isFormulaTrigger(_ c: Character) -> Bool {
        c == "=" || c == "+" || c == "-" || c == "@" || c == "\t" || c == "\r" || c == "\r\n"
    }

    /** Prefixes an apostrophe when a spreadsheet would treat the cell as a formula. */
    static func guardFormula(_ text: String) -> String {
        guard let first = text.first, first == "'" || isFormulaTrigger(first) else { return text }
        guard let trigger = text.drop(while: { $0 == "'" }).first, isFormulaTrigger(trigger) else { return text }
        return "'" + text
    }

    /** Removes the apostrophe `guardFormula` added. */
    static func unguardFormula(_ text: String) -> String {
        guard text.first == "'" else { return text }
        guard let trigger = text.drop(while: { $0 == "'" }).first, isFormulaTrigger(trigger) else { return text }
        return String(text.dropFirst())
    }

    // MARK: - Reading

    package func decode(_ data: Data, filename: String?, options: OpenShareDecodingOptions) throws -> OpenShareDecodedFile {
        let text = try OpenShareCodecSupport.decodeText(data)
        let delimiter: UInt8
        if let chosen = options.csvDelimiter {
            guard let byte = Self.delimiterByte(chosen) else {
                throw OpenShareError.unsupportedFormat("The CSV delimiter must be one ASCII character other than a quote, a space or a line break.")
            }
            delimiter = byte
        } else {
            delimiter = Self.detectDelimiter(Self.sample(text)).byte
        }
        let tokenized = Self.tokenize(text, delimiter: delimiter)
        var records = tokenized.records
        var warnings: [String] = []
        if let warning = OpenShareCodecSupport.skippedLinesWarning(
            tokenized.malformedLines, singular: "row with an unclosed quote", plural: "rows with an unclosed quote"
        ) {
            warnings.append(warning)
        }

        guard let firstRecord = records.first(where: { !Self.isBlank($0.fields) }) else {
            throw OpenShareError.malformedFile("it has no rows.")
        }
        let hasHeader = Self.looksLikeHeader(firstRecord.fields)
        let mapping: Mapping
        var headerNames: [String] = []
        if hasHeader {
            headerNames = firstRecord.fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            mapping = Self.mapping(header: headerNames)
            if let index = records.firstIndex(where: { !Self.isBlank($0.fields) }) { records.removeSubrange(...index) }
        } else {
            let width = records.prefix(50).map(\.fields.count).max() ?? firstRecord.fields.count
            mapping = Self.headerlessMapping(records: records, width: width)
            warnings.append("The file has no header row, so its columns were read as Title, Artist, Album.")
        }
        guard let titleColumn = mapping.title else {
            throw OpenShareError.malformedFile("no column holds track titles (expected a header such as “Title” or “Track Name”).")
        }

        func normalizedHeader(_ index: Int?) -> String {
            guard let index, index < headerNames.count else { return "" }
            return Self.normalizeHeader(headerNames[index])
        }
        let artistHeader = normalizedHeader(mapping.artist)
        // Exportify's "Artist Name(s)" lists names as "A, B" with "\," inside a name; "Artists" (this codec's column) uses ";".
        let splitsEscapedCommas = artistHeader.hasSuffix("artistnames")
        let splitsSemicolons = splitsEscapedCommas || artistHeader == "artists"
        let durationHeader = mapping.duration.flatMap { $0 < headerNames.count ? headerNames[$0].lowercased() : nil } ?? ""
        let durationUnit: OpenShareCodecSupport.DurationUnit =
            durationHeader.contains("ms") || durationHeader.contains("milli") ? .milliseconds
            : durationHeader.contains("sec") || durationHeader.contains("(s)") ? .seconds : .automatic

        let fallbackTitle = OpenShareCodecSupport.playlistTitle(fromFilename: filename)
        var playlistIndex: [String: Int] = [:]
        var playlists: [(title: String, tracks: [OpenShareTrack])] = []
        var untitledLines: [Int] = []
        let headerWidth = headerNames.count

        for record in records {
            let fields = record.fields
            if Self.isBlank(fields) { continue }
            func value(_ index: Int?) -> String? {
                guard let index, index >= 0, index < fields.count else { return nil }
                guard let v = OpenShareCodecSupport.trimmed(fields[index]) else { return nil }
                return OpenShareCodecSupport.trimmed(Self.unguardFormula(v))
            }
            let extraNonEmpty = hasHeader && fields.count > headerWidth
                && fields[headerWidth...].contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard !extraNonEmpty, let title = value(titleColumn) else {
                untitledLines.append(record.line)
                continue
            }
            let rawArtist = value(mapping.artist)
            let artistNames: [String]
            if splitsEscapedCommas {
                artistNames = OpenShareCodecSupport.splitEscapedCommaList(rawArtist)
                    .flatMap { OpenShareCodecSupport.splitArtists($0, separators: [";"]) }
            } else if splitsSemicolons {
                artistNames = OpenShareCodecSupport.splitArtists(rawArtist, separators: [";"])
            } else {
                artistNames = rawArtist.map { [$0] } ?? []
            }

            var sourceID = value(mapping.sourceID)
            var sourceURL = OpenShareCodecSupport.httpURL(value(mapping.sourceURL))
            if let id = sourceID {
                if let spotify = OpenShareCodecSupport.spotifyTrackID(id) {
                    if sourceURL == nil { sourceURL = OpenShareCodecSupport.spotifyTrackURL(id: spotify) }
                } else if let url = OpenShareCodecSupport.httpURL(id) {
                    // A link in an id column is a link.
                    if sourceURL == nil { sourceURL = url }
                    sourceID = nil
                }
            }

            let track = OpenShareTrack(
                title: title,
                artists: artistNames.map { OpenShareArtist(name: $0) },
                album: value(mapping.album).map { OpenShareAlbum(title: $0) },
                durationMs: OpenShareCodecSupport.durationMs(value(mapping.duration), unit: durationUnit),
                isrc: OpenShareCodecSupport.normalizedISRC(value(mapping.isrc)),
                sourceID: sourceID,
                sourceURL: sourceURL,
                releaseDate: value(mapping.releaseDate),
                isExplicit: OpenShareCodecSupport.bool(value(mapping.explicit)),
                discNumber: OpenShareCodecSupport.positiveInt(value(mapping.disc)),
                trackNumber: OpenShareCodecSupport.positiveInt(value(mapping.trackNumber))
            )
            let playlistTitle = value(mapping.playlist) ?? fallbackTitle
            if let i = playlistIndex[playlistTitle] {
                playlists[i].tracks.append(track)
            } else {
                playlistIndex[playlistTitle] = playlists.count
                playlists.append((playlistTitle, [track]))
            }
        }
        if let warning = OpenShareCodecSupport.skippedLinesWarning(
            untitledLines, singular: "row without a title", plural: "rows without a title"
        ) {
            warnings.append(warning)
        }
        if playlists.isEmpty {
            // A header and nothing else: an empty playlist, not an error.
            playlists.append((fallbackTitle, []))
        }
        let documents = playlists.map { entry in
            OpenShareCodecSupport.document(OpenSharePlaylist(title: entry.title, source: OpenShareSource(provider: .file), tracks: entry.tracks))
        }
        return OpenShareDecodedFile(format: .csv, documents: documents, warnings: warnings)
    }

    // MARK: - Header and mapping

    struct Mapping: Equatable {
        var title: Int?
        var artist: Int?
        var album: Int?
        var duration: Int?
        var isrc: Int?
        var playlist: Int?
        var releaseDate: Int?
        var sourceID: Int?
        var sourceURL: Int?
        var explicit: Int?
        var disc: Int?
        var trackNumber: Int?
    }

    enum Synonyms {
        static let title = ["title", "track name", "trackname", "track title", "song", "song name", "song title", "name", "track"]
        static let artist = [
            "artist", "artist name", "artist name(s)", "artist names", "artists", "artist(s)", "creator", "performer",
            "band", "album artist", "album artist name(s)",
        ]
        static let album = ["album", "album name", "album title", "release", "albumname"]
        static let duration = [
            "duration", "duration (ms)", "track duration (ms)", "duration ms", "durationms", "duration (s)",
            "duration (seconds)", "length", "time", "total time", "track duration",
        ]
        static let isrc = ["isrc", "track isrc"]
        static let playlist = ["playlist", "playlist name", "playlistname", "playlist title", "list"]
        static let releaseDate = ["release date", "album release date", "released", "year", "release year", "date released"]
        static let sourceURL = [
            "source url", "url", "link", "track url", "spotify url", "spotify link", "apple music url", "href",
        ]
        static let sourceID = [
            "source id", "track uri", "spotify uri", "spotify track uri", "uri", "spotify id", "spotify track id",
            "apple music id", "apple id", "youtube id", "youtube video id", "video id", "track id", "id",
        ]
        static let explicit = ["explicit", "is explicit", "explicit content"]
        static let disc = ["disc", "disc number", "disc no", "disk", "disk number", "cd"]
        static let trackNumber = ["track number", "track no", "tracknumber", "track num", "track"]
    }

    /** Header names compared by letters and digits only: "Artist Name(s)" == "artist_names". */
    static func normalizeHeader(_ raw: String) -> String {
        String(raw.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /** Column mapping from header names; unknown columns are ignored. */
    static func mapping(header: [String]) -> Mapping {
        let normalized = header.map(normalizeHeader)
        var used = Set<Int>()
        func pick(_ synonyms: [String]) -> Int? {
            for synonym in synonyms.map(normalizeHeader) {
                if let i = normalized.indices.first(where: { !used.contains($0) && normalized[$0] == synonym }) {
                    used.insert(i)
                    return i
                }
            }
            return nil
        }
        // Order matters: the most specific fields claim their columns first. "Track" is a title
        // unless another column already is, in which case it is the track number.
        var m = Mapping()
        m.isrc = pick(Synonyms.isrc)
        m.playlist = pick(Synonyms.playlist)
        m.sourceURL = pick(Synonyms.sourceURL)
        m.sourceID = pick(Synonyms.sourceID)
        m.duration = pick(Synonyms.duration)
        m.releaseDate = pick(Synonyms.releaseDate)
        m.explicit = pick(Synonyms.explicit)
        m.disc = pick(Synonyms.disc)
        m.title = pick(Synonyms.title)
        m.trackNumber = pick(Synonyms.trackNumber)
        m.artist = pick(Synonyms.artist)
        m.album = pick(Synonyms.album)
        return m
    }

    static func looksLikeHeader(_ fields: [String]) -> Bool {
        let m = mapping(header: fields)
        if m.title != nil || m.artist != nil || m.isrc != nil || m.playlist != nil { return true }
        // No title-like column, but several other known names: still a header (the file then lacks titles).
        let others = [m.album, m.duration, m.releaseDate, m.sourceID, m.sourceURL, m.explicit, m.disc, m.trackNumber]
        return others.compactMap { $0 }.count >= 2
    }

    static func headerlessMapping(records: [Record], width: Int) -> Mapping {
        var mapping = Mapping(title: 0, artist: width > 1 ? 1 : nil, album: width > 2 ? 2 : nil)
        // A column of clock times is a duration, wherever it sits.
        if width > 1 {
            let sample = records.prefix(20)
            for column in 1..<width {
                let values = sample.compactMap { $0.fields.indices.contains(column) ? $0.fields[column] : nil }
                if !values.isEmpty, values.allSatisfy({ OpenShareCodecSupport.isClockTime($0) }) {
                    mapping.duration = column
                    if mapping.artist == column { mapping.artist = width > 2 ? (column == 1 ? 2 : 1) : nil }
                    if mapping.album == column || mapping.album == mapping.artist { mapping.album = nil }
                    break
                }
            }
        }
        return mapping
    }

    private static func isBlank(_ fields: [String]) -> Bool {
        fields.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    // MARK: - Tokenizer

    struct Record {
        var fields: [String]
        /** 1-based physical line where the record starts. */
        var line: Int
    }

    /** The first 64 KB, cut after the last complete line. */
    static func sample(_ text: String) -> String {
        let utf8 = text.utf8
        guard utf8.count > 64 * 1024 else { return text }
        let end = utf8.index(utf8.startIndex, offsetBy: 64 * 1024)
        var prefix = utf8[..<end]
        if let lastLF = prefix.lastIndex(of: 0x0A) { prefix = utf8[..<lastLF] }
        return String(decoding: prefix, as: UTF8.self)
    }

    struct DelimiterGuess {
        var byte: UInt8
        var columns: Int
        var consistency: Double
        var recordCount: Int
    }

    /** The delimiter that splits the first records into the same (largest) number of fields. */
    static func detectDelimiter(_ sample: String) -> DelimiterGuess {
        var best = DelimiterGuess(byte: UInt8(ascii: ","), columns: 1, consistency: 0, recordCount: 0)
        for candidate in candidateDelimiters {
            let records = tokenize(sample, delimiter: candidate, maxRecords: 20).records
                .filter { !($0.fields.count == 1 && $0.fields[0].isEmpty) }
            guard !records.isEmpty else { continue }
            var counts: [Int: Int] = [:]
            for r in records { counts[r.fields.count, default: 0] += 1 }
            guard let (mode, freq) = counts.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key }),
                  mode >= 2 else { continue }
            let consistency = Double(freq) / Double(records.count)
            if consistency > best.consistency + 0.001 || (abs(consistency - best.consistency) <= 0.001 && mode > best.columns) {
                best = DelimiterGuess(byte: candidate, columns: mode, consistency: consistency, recordCount: records.count)
            }
        }
        return best
    }

    /**
     * RFC 4180 tokenizer over UTF-8 bytes (line endings already normalized to LF): quoted fields may
     * contain the delimiter, doubled quotes and line breaks. A quote left open at the end of the file
     * marks its record malformed; parsing resumes on the next line with quotes taken literally.
     */
    static func tokenize(_ text: String, delimiter: UInt8, maxRecords: Int? = nil) -> (records: [Record], malformedLines: [Int]) {
        let bytes = Array(text.utf8)
        let n = bytes.count
        let quote = UInt8(ascii: "\"")
        let lf: UInt8 = 0x0A
        var records: [Record] = []
        var malformed: [Int] = []
        var fields: [String] = []
        var field: [UInt8] = []
        var inQuotes = false
        var quotedField = false
        var fieldIsOnlySpaces = true
        var line = 1
        var recordLine = 1
        var recordStart = 0
        var i = 0

        func endField() {
            fields.append(String(decoding: field, as: UTF8.self))
            field.removeAll(keepingCapacity: true)
            quotedField = false
            fieldIsOnlySpaces = true
        }

        while i < n {
            if let maxRecords, records.count >= maxRecords { return (records, malformed) }
            let b = bytes[i]
            if inQuotes {
                if b == quote {
                    if i + 1 < n, bytes[i + 1] == quote {
                        field.append(quote)
                        i += 2
                        continue
                    }
                    inQuotes = false
                } else {
                    if b == lf { line += 1 }
                    field.append(b)
                }
                i += 1
                continue
            }
            if b == quote, fieldIsOnlySpaces, !quotedField {
                field.removeAll(keepingCapacity: true)
                inQuotes = true
                quotedField = true
            } else if b == delimiter {
                endField()
            } else if b == lf {
                endField()
                records.append(Record(fields: fields, line: recordLine))
                fields.removeAll(keepingCapacity: true)
                line += 1
                recordLine = line
                recordStart = i + 1
            } else {
                if b != 0x20 { fieldIsOnlySpaces = false }
                field.append(b)
            }
            i += 1
        }

        if inQuotes {
            // Unterminated quote: drop this record and re-read from its next line with literal quotes.
            malformed.append(recordLine)
            var j = recordStart
            while j < n, bytes[j] != lf { j += 1 }
            let restStart = min(n, j + 1)
            let rest = String(decoding: bytes[restStart...], as: UTF8.self)
            var tail = tokenizeLiteral(rest, delimiter: delimiter, firstLine: recordLine + 1)
            if let maxRecords { tail = Array(tail.prefix(max(0, maxRecords - records.count))) }
            records.append(contentsOf: tail)
            return (records, malformed)
        }
        if !field.isEmpty || !fields.isEmpty || quotedField {
            endField()
            records.append(Record(fields: fields, line: recordLine))
        }
        return (records, malformed)
    }

    /** Splits without quote handling (recovery after an unterminated quote). */
    private static func tokenizeLiteral(_ text: String, delimiter: UInt8, firstLine: Int) -> [Record] {
        var out: [Record] = []
        var line = firstLine
        for rawLine in text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false) {
            defer { line += 1 }
            if rawLine.isEmpty { continue }
            let fields = rawLine.split(separator: delimiter, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            out.append(Record(fields: fields, line: line))
        }
        return out
    }
}
