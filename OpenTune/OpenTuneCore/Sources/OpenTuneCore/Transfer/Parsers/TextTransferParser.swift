import Foundation

/**
 * Plain-text track lists, one track per line: "Artist - Title" (also with en
 * and em dashes), "Title by Artist", tab-separated columns, numbered lines
 * ("1. ", "02) "), blank lines and "#" / "//" comments skipped. When the order
 * of artist and title is a guess, the track id is listed in
 * `ParsedImport.ambiguousTrackIDs` so the user can swap them.
 */
public struct TextTransferParser: TransferFileParser {
    public init() {}

    public var format: TransferFileFormat { .text }

    public func detectionScore(data: Data, filename: String?) -> Int {
        let ext = TransferParseSupport.fileExtension(filename)
        let sample = TransferParseSupport.sniffText(data, maxBytes: 16 * 1024)
        guard !sample.isEmpty || data.isEmpty else { return 0 }
        return ext == "txt" || ext == "text" ? 30 : 10
    }

    public func parse(_ data: Data, filename: String?, csvMapping: CSVColumnMapping?) throws -> ParsedImport {
        if Int64(data.count) > TransferLimits.maxFileBytes { throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxFileBytes) }
        let text = try TransferParseSupport.decodeText(data)
        return parse(text: text, playlistName: TransferParseSupport.playlistName(fromFilename: filename), providerID: .file)
    }

    /** Parses pasted or decoded text into a single playlist. */
    public func parse(text: String, playlistName: String, providerID: TransferProviderID = .text) -> ParsedImport {
        let normalized = TransferTextDecoding.normalizeLineEndings(text)
        var tracks: [DraftTrack] = []
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: true) {
            if let track = Self.parseLine(rawLine) { tracks.append(track) }
        }
        let name = TransferParseSupport.trimmed(playlistName) ?? "Imported Playlist"
        var warnings: [String] = []
        if tracks.isEmpty { warnings.append("No tracks were found in the text.") }
        return TransferImportAssembler.assemble(
            [DraftPlaylist(name: name, tracks: tracks)], format: .text, providerID: providerID, warnings: warnings
        )
    }

    static let dashSeparators = [" - ", " – ", " — ", " -- ", " ― "]

    static func parseLine(_ raw: Substring) -> DraftTrack? {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") { return nil }
        line = stripNumbering(line)
        line = stripBullet(line)
        guard !line.isEmpty else { return nil }

        if line.contains("\t") {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            var durationMs: Int64?
            var text: [String] = []
            for c in cols where !c.isEmpty {
                if durationMs == nil, CSVTransferParser.isClockTime(c) { durationMs = TransferParseSupport.durationMs(c) } else { text.append(c) }
            }
            if text.count >= 2 {
                return DraftTrack(
                    title: text[0], artists: [text[1]], album: text.count > 2 ? text[2] : nil,
                    durationMs: durationMs, ambiguous: true
                )
            }
            if let only = text.first { line = only }
        }

        // A trailing clock time, e.g. "Artist - Title (3:45)" or "Artist - Title 3:45".
        var durationMs: Int64?
        (line, durationMs) = stripTrailingDuration(line)

        if let split = splitOnDash(line) {
            let (left, right) = split
            switch orientation(left: left, right: right) {
            case .artistFirst:
                return DraftTrack(title: right, artists: [left], durationMs: durationMs)
            case .titleFirst:
                return DraftTrack(title: left, artists: [right], durationMs: durationMs, ambiguous: true)
            case .unknown:
                return DraftTrack(title: right, artists: [left], durationMs: durationMs, ambiguous: true)
            }
        }
        if let range = line.range(of: " by ", options: [.caseInsensitive, .backwards]) {
            let title = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let artist = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !title.isEmpty, !artist.isEmpty {
                return DraftTrack(title: title, artists: [artist], durationMs: durationMs)
            }
        }
        return DraftTrack(title: line, artists: [], durationMs: durationMs)
    }

    /** "1. ", "01) ", "1: ", "3] " at the start of a line. A year like "1999 - Prince" is not numbering. */
    static func stripNumbering(_ line: String) -> String {
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 5 else { return line }
        var rest = line.dropFirst(digits.count)
        guard let marker = rest.first, marker == "." || marker == ")" || marker == ":" || marker == "]" else { return line }
        rest = rest.dropFirst()
        guard rest.first == " " || rest.first == "\t" else { return line }
        return rest.trimmingCharacters(in: .whitespaces)
    }

    static func stripBullet(_ line: String) -> String {
        for bullet in ["- ", "* ", "• ", "· "] where line.hasPrefix(bullet) {
            return String(line.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces)
        }
        return line
    }

    static func stripTrailingDuration(_ line: String) -> (String, Int64?) {
        var s = line
        var wrapped = false
        if s.hasSuffix(")"), let open = s.lastIndex(of: "(") {
            let inner = String(s[s.index(after: open)..<s.index(before: s.endIndex)])
            if CSVTransferParser.isClockTime(inner) {
                let ms = TransferParseSupport.durationMs(inner)
                s = String(s[..<open]).trimmingCharacters(in: .whitespaces)
                return (s, ms)
            }
            wrapped = true
        }
        if !wrapped, let space = s.lastIndex(of: " ") {
            let tail = String(s[s.index(after: space)...])
            if CSVTransferParser.isClockTime(tail) {
                let head = String(s[..<space]).trimmingCharacters(in: .whitespaces)
                if !head.isEmpty { return (head, TransferParseSupport.durationMs(tail)) }
            }
        }
        return (s, nil)
    }

    static func splitOnDash(_ line: String) -> (String, String)? {
        var best: Range<String.Index>?
        for sep in dashSeparators {
            if let r = line.range(of: sep), best == nil || r.lowerBound < best!.lowerBound { best = r }
        }
        guard let r = best else { return nil }
        let left = line[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        let right = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !left.isEmpty, !right.isEmpty else { return nil }
        return (left, right)
    }

    enum Orientation { case artistFirst, titleFirst, unknown }

    /**
     * Title-ish cues: featured-artist credits and version tags belong to titles
     * ("Song (feat. X)", "Song [Live]"). A side carrying them is the title.
     */
    static func orientation(left: String, right: String) -> Orientation {
        let leftTitle = hasTitleCue(left)
        let rightTitle = hasTitleCue(right)
        if rightTitle && !leftTitle { return .artistFirst }
        if leftTitle && !rightTitle { return .titleFirst }
        return .unknown
    }

    static func hasTitleCue(_ s: String) -> Bool {
        let lower = s.lowercased()
        if lower.contains("(") || lower.contains("[") { return true }
        for cue in [" feat. ", " feat ", " ft. ", " featuring ", " remix", " remaster", " live", " acoustic", " edit", " version"]
            where lower.contains(cue) {
            return true
        }
        return false
    }
}
