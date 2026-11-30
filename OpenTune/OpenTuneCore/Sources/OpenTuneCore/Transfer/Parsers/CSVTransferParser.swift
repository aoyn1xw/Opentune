import Foundation

/**
 * CSV / TSV playlists (RFC 4180 quoting). Detects the delimiter among
 * `,` `;` tab and `|`, recognizes a header row and maps columns by common
 * header names (including Exportify's and TuneMyMusic's), groups rows into
 * playlists by a playlist column, and skips malformed rows with a warning.
 */
public struct CSVTransferParser: TransferFileParser {
    public init() {}

    public var format: TransferFileFormat { .csv }

    static let candidateDelimiters: [UInt8] = [UInt8(ascii: ","), UInt8(ascii: ";"), UInt8(ascii: "\t"), UInt8(ascii: "|")]

    public func detectionScore(data: Data, filename: String?) -> Int {
        let ext = TransferParseSupport.fileExtension(filename)
        let sample = Self.sample(TransferParseSupport.sniffText(data))
        let first = sample.drop { $0.isWhitespace }.first
        if first == "{" || first == "[" || first == "<" { return ext == "csv" || ext == "tsv" ? 20 : 0 }
        let delimiter = Self.detectDelimiter(sample)
        let records = Self.tokenize(sample, delimiter: delimiter.byte, maxRecords: 2).records
        let hasHeader = records.first.map { Self.looksLikeHeader($0.fields) } ?? false
        if ext == "csv" || ext == "tsv" { return hasHeader ? 80 : 70 }
        guard delimiter.columns >= 2, delimiter.consistency >= 0.9, delimiter.recordCount >= 2 else { return 0 }
        return hasHeader ? 65 : 40
    }

    public func parse(_ data: Data, filename: String?, csvMapping: CSVColumnMapping?) throws -> ParsedImport {
        if Int64(data.count) > TransferLimits.maxFileBytes { throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxFileBytes) }
        let text = try TransferParseSupport.decodeText(data)
        return parse(text: text, filename: filename, csvMapping: csvMapping)
    }

    func parse(text: String, filename: String?, csvMapping: CSVColumnMapping?) -> ParsedImport {
        let delimiter = Self.detectDelimiter(Self.sample(text))
        let tokenized = Self.tokenize(text, delimiter: delimiter.byte)
        var records = tokenized.records
        var malformedLines = tokenized.malformedLines
        var warnings: [String] = []

        guard let firstRecord = records.first else {
            return ParsedImport(format: .csv, playlists: [], warnings: ["The file has no rows."])
        }
        let hasHeader = Self.looksLikeHeader(firstRecord.fields)
        let header: [String]
        if hasHeader {
            header = firstRecord.fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            records.removeFirst()
        } else {
            let width = records.prefix(50).map(\.fields.count).max() ?? firstRecord.fields.count
            header = (1...max(1, width)).map { "Column \($0)" }
        }

        let mapping: CSVColumnMapping
        if let csvMapping {
            mapping = csvMapping
        } else if hasHeader {
            mapping = Self.suggestedMapping(header: header)
        } else {
            mapping = Self.headerlessMapping(records: records, width: header.count)
            warnings.append("The file has no header row, so its columns were assumed to be Title, Artist, Album. You can change the columns.")
        }

        guard let titleColumn = mapping.title else {
            warnings.append("Couldn't tell which column holds the track titles. Choose the columns to import.")
            return ParsedImport(format: .csv, playlists: [], warnings: warnings, csvHeader: header, csvMapping: mapping)
        }

        func column(_ index: Int?) -> String? { index.flatMap { $0 < header.count ? Self.normalizeHeader(header[$0]) : nil } }
        let artistHeader = column(mapping.artist) ?? ""
        // Exportify's "Artist Name(s)" lists names as "A, B" with "\\," inside a name.
        let splitsEscapedCommas = artistHeader.hasSuffix("artistnames") || artistHeader == "artists"
        let durationHeader = column(mapping.duration) ?? ""
        let durationUnit: TransferParseSupport.DurationUnit =
            durationHeader.contains("ms") || durationHeader.contains("milli") ? .milliseconds
            : durationHeader.contains("sec") ? .seconds : .automatic
        let sourceHeader = column(mapping.sourceIdentifier)

        let fallbackName = TransferParseSupport.playlistName(fromFilename: filename)
        var playlistOrder: [String] = []
        var playlistIndex: [String: Int] = [:]
        var drafts: [DraftPlaylist] = []
        let headerWidth = header.count

        for record in records {
            let fields = record.fields
            if fields.count == 1, fields[0].trimmingCharacters(in: .whitespaces).isEmpty { continue }
            func value(_ index: Int?) -> String? {
                guard let index, index >= 0, index < fields.count else { return nil }
                guard var v = TransferParseSupport.trimmed(fields[index]) else { return nil }
                // Undo spreadsheet-formula neutralizing ("'=…") that exporters, including OpenTune's, apply.
                if v.hasPrefix("'"), let second = v.dropFirst().first, second == "=" || second == "+" || second == "@" { v.removeFirst() }
                return v
            }
            let extraNonEmpty = hasHeader && fields.count > headerWidth
                && fields[headerWidth...].contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard !extraNonEmpty, let title = value(titleColumn) else {
                malformedLines.append(record.line)
                continue
            }
            let rawArtist = value(mapping.artist)
            let artists: [String]
            if splitsEscapedCommas {
                artists = TransferParseSupport.splitEscapedCommaList(rawArtist)
                    .flatMap { TransferParseSupport.splitArtists($0, separators: [";"]) }
            } else {
                artists = rawArtist.map { [$0] } ?? []
            }
            let sourceValue = value(mapping.sourceIdentifier)
            let ids = TransferParseSupport.identifiers(fromSourceValue: sourceValue, headerHint: sourceHeader, isrc: value(mapping.isrc))
            let track = DraftTrack(
                title: title, artists: artists, album: value(mapping.album),
                durationMs: TransferParseSupport.durationMs(value(mapping.duration), unit: durationUnit),
                releaseDate: value(mapping.releaseDate), identifiers: ids, sourceID: sourceValue
            )
            let playlistName = value(mapping.playlist) ?? fallbackName
            if let i = playlistIndex[playlistName] {
                drafts[i].tracks.append(track)
            } else {
                playlistIndex[playlistName] = drafts.count
                playlistOrder.append(playlistName)
                drafts.append(DraftPlaylist(name: playlistName, tracks: [track]))
            }
        }
        malformedLines.sort()
        if let w = TransferImportAssembler.skippedLinesWarning(malformedLines) { warnings.append(w) }
        return TransferImportAssembler.assemble(
            drafts, format: .csv, providerID: .file, warnings: warnings, csvHeader: header, csvMapping: mapping
        )
    }

    // MARK: - Header and mapping

    /** The header row (or "Column 1"… when the file has none), for a column-mapping editor. */
    public static func header(of data: Data) -> [String]? {
        guard let text = TransferTextDecoding.decode(data)?.text else { return nil }
        let sample = sample(text)
        let delimiter = detectDelimiter(sample)
        let records = tokenize(sample, delimiter: delimiter.byte, maxRecords: 50).records
        guard let first = records.first else { return nil }
        if looksLikeHeader(first.fields) { return first.fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
        let width = records.map(\.fields.count).max() ?? first.fields.count
        return (1...max(1, width)).map { "Column \($0)" }
    }

    /** Column mapping from header names; unknown columns are left unmapped. */
    public static func suggestedMapping(header: [String]) -> CSVColumnMapping {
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
        // Order matters: the most specific fields claim their columns first.
        let isrc = pick(Synonyms.isrc)
        let playlist = pick(Synonyms.playlist)
        let source = pick(Synonyms.sourceIdentifier)
        let duration = pick(Synonyms.duration)
        let release = pick(Synonyms.releaseDate)
        let title = pick(Synonyms.title)
        let artist = pick(Synonyms.artist)
        let album = pick(Synonyms.album)
        return CSVColumnMapping(
            title: title, artist: artist, album: album, duration: duration, isrc: isrc, playlist: playlist,
            releaseDate: release, sourceIdentifier: source
        )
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
        static let sourceIdentifier = [
            "track uri", "spotify uri", "spotify track uri", "uri", "spotify id", "spotify track id", "spotify url",
            "spotify link", "apple music id", "apple id", "apple music url", "youtube id", "youtube video id",
            "video id", "source id", "track id", "id", "url", "link",
        ]
    }

    /** Header names compared by letters and digits only: "Artist Name(s)" == "artist_names". */
    static func normalizeHeader(_ raw: String) -> String {
        String(raw.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    static func looksLikeHeader(_ fields: [String]) -> Bool {
        let m = suggestedMapping(header: fields)
        return m.title != nil || m.artist != nil || m.isrc != nil || m.playlist != nil
    }

    static func headerlessMapping(records: [CSVRecord], width: Int) -> CSVColumnMapping {
        var mapping = CSVColumnMapping(title: 0, artist: width > 1 ? 1 : nil, album: width > 2 ? 2 : nil)
        // A column of clock times is a duration, wherever it sits.
        if width > 1 {
            let sample = records.prefix(20)
            for column in 0..<width where column != 0 {
                let values = sample.compactMap { $0.fields.indices.contains(column) ? $0.fields[column] : nil }
                if !values.isEmpty, values.allSatisfy({ isClockTime($0) }) {
                    mapping.duration = column
                    if mapping.artist == column { mapping.artist = width > 2 ? (column == 1 ? 2 : 1) : nil }
                    if mapping.album == column || mapping.album == mapping.artist { mapping.album = nil }
                    break
                }
            }
        }
        return mapping
    }

    static func isClockTime(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        let parts = t.split(separator: ":", omittingEmptySubsequences: false)
        return (parts.count == 2 || parts.count == 3) && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    // MARK: - Tokenizer

    struct CSVRecord {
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
     * RFC 4180 tokenizer over UTF-8 bytes: quoted fields may contain the
     * delimiter, doubled quotes and newlines. A quote left open at the end of the
     * file marks its record malformed; parsing resumes on the next line with
     * quotes taken literally.
     */
    static func tokenize(_ text: String, delimiter: UInt8, maxRecords: Int? = nil) -> (records: [CSVRecord], malformedLines: [Int]) {
        let bytes = Array(text.utf8)
        let n = bytes.count
        let quote = UInt8(ascii: "\"")
        let lf: UInt8 = 0x0A
        var records: [CSVRecord] = []
        var malformed: [Int] = []
        var fields: [String] = []
        var field: [UInt8] = []
        var inQuotes = false
        var quotedField = false
        var line = 1
        var recordLine = 1
        var recordStart = 0
        var i = 0

        func endField() {
            fields.append(String(decoding: field, as: UTF8.self))
            field.removeAll(keepingCapacity: true)
            quotedField = false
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
            if b == quote, field.allSatisfy({ $0 == 0x20 }), !quotedField {
                field.removeAll(keepingCapacity: true)
                inQuotes = true
                quotedField = true
            } else if b == delimiter {
                endField()
            } else if b == lf {
                endField()
                records.append(CSVRecord(fields: fields, line: recordLine))
                fields.removeAll(keepingCapacity: true)
                line += 1
                recordLine = line
                recordStart = i + 1
            } else {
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
            records.append(CSVRecord(fields: fields, line: recordLine))
        }
        return (records, malformed)
    }

    /** Splits without quote handling (recovery after an unterminated quote). */
    private static func tokenizeLiteral(_ text: String, delimiter: UInt8, firstLine: Int) -> [CSVRecord] {
        var out: [CSVRecord] = []
        var line = firstLine
        for rawLine in text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false) {
            defer { line += 1 }
            if rawLine.isEmpty { continue }
            let fields = rawLine.split(separator: delimiter, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            out.append(CSVRecord(fields: fields, line: line))
        }
        return out
    }
}
