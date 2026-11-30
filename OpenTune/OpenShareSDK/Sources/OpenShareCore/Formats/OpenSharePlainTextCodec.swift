import Foundation

/**
 * Plain-text track lists, one track per line.
 *
 * Reading understands "Artist - Title" (also with en and em dashes), "Title by Artist",
 * tab-separated columns, numbered lines ("1. ", "02) "), bullets, a trailing clock time, and skips
 * blank lines and "#" / "//" comments. When a line reads "Title (feat. X) - Artist" the side with
 * the title cue is the title; when the order can't be told, "Artist - Title" is assumed and the
 * number of such lines is reported as a warning.
 *
 * Writing produces "Artist, Artist - Title" (or just "Title" when no artist is known).
 */
package struct OpenSharePlainTextCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec {
    /** Creates the codec. */
    package init() {}

    package var format: OpenShareFileFormat { .plainText }
    package var displayName: String { "Plain Text" }
    package var fileExtensions: [String] { ["txt", "text"] }
    package var mimeType: String { "text/plain" }
    package var typeIdentifier: String { "public.plain-text" }
    package var canEncode: Bool { true }
    package var canDecode: Bool { true }
    package var supportedFields: Set<OpenShareField> { [.trackTitle, .trackArtists] }

    package func detectionScore(data: Data, filename: String?) -> Int {
        let ext = OpenShareCodecSupport.fileExtension(filename)
        let sample = OpenShareCodecSupport.sniffText(data, maxBytes: 16 * 1024)
        guard !sample.isEmpty, !OpenShareTextDecoding.looksBinary(sample) else { return 0 }
        guard sample.contains(where: { !$0.isWhitespace }) else { return 0 }
        return ext == "txt" || ext == "text" ? 30 : 10
    }

    package func decode(_ data: Data, filename: String?, options: OpenShareDecodingOptions) throws -> OpenShareDecodedFile {
        let text = try OpenShareCodecSupport.decodeText(data)
        var tracks: [OpenShareTrack] = []
        var ambiguous = 0
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let parsed = Self.parseLine(rawLine) else { continue }
            if parsed.ambiguous { ambiguous += 1 }
            tracks.append(parsed.track)
        }
        var warnings: [String] = []
        if tracks.isEmpty { warnings.append("No tracks were found in the text.") }
        if ambiguous > 0 {
            warnings.append(
                "\(ambiguous) line\(ambiguous == 1 ? "" : "s") could be “Artist - Title” or “Title - Artist”; \(ambiguous == 1 ? "it was" : "they were") read as “Artist - Title”."
            )
        }
        let playlist = OpenSharePlaylist(
            title: OpenShareCodecSupport.playlistTitle(fromFilename: filename), source: OpenShareSource(provider: .file), tracks: tracks
        )
        return OpenShareDecodedFile(format: .plainText, documents: [OpenShareCodecSupport.document(playlist)], warnings: warnings)
    }

    package func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String]) {
        var lines: [String] = []
        lines.reserveCapacity(document.playlist.tracks.count)
        for track in document.playlist.tracks {
            lines.append(Self.displayLine(for: track))
        }
        let text = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        return (Data(text.utf8), 0, lossPreview(for: document).notes)
    }

    package func lossPreview(for document: OpenShareDocument) -> (omittedTrackCount: Int, notes: [String]) {
        var notes: [String] = []
        let tracks = document.playlist.tracks
        if !document.playlist.title.isEmpty {
            notes.append("Plain text has no place for the playlist's title; it is kept in the file name only.")
        }
        if tracks.contains(where: { $0.artists.count > 1 }) {
            notes.append("Several artists are written as one “A, B” credit.")
        }
        if tracks.contains(where: Self.hasAmbiguousDash) {
            notes.append(Self.ambiguousDashNote)
        }
        return (0, notes)
    }

    static let ambiguousDashNote = "“Artist - Title” lines are split at the first dash, so an artist name containing “ - ”, or a title containing it when no artist is known, is read back differently."

    /** True when the track's "Artist - Title" line would be split somewhere else on reading. */
    static func hasAmbiguousDash(_ track: OpenShareTrack) -> Bool {
        if track.artists.isEmpty { return splitOnDash(track.title) != nil }
        return track.artists.contains(where: { artist in dashSeparators.contains(where: { artist.name.contains($0) }) })
    }

    /** "Artist, Artist - Title", or the title alone; always a single line. */
    static func displayLine(for track: OpenShareTrack) -> String {
        let title = OpenShareCodecSupport.singleLine(track.title)
        let artists = track.artists.map { OpenShareCodecSupport.singleLine($0.name) }.filter { !$0.isEmpty }.joined(separator: ", ")
        return artists.isEmpty ? title : "\(artists) - \(title)"
    }

    static let dashSeparators = [" - ", " – ", " — ", " -- ", " ― "]

    /** One line → a track, or nil for blank lines and comments. `ambiguous` is true when the artist/title order was a guess. */
    static func parseLine(_ raw: Substring) -> (track: OpenShareTrack, ambiguous: Bool)? {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") { return nil }
        line = stripNumbering(line)
        line = stripBullet(line)
        guard !line.isEmpty else { return nil }

        func make(_ title: String, _ artist: String?, album: String? = nil, durationMs: Int64?, ambiguous: Bool) -> (track: OpenShareTrack, ambiguous: Bool) {
            (OpenShareTrack(
                title: title, artists: artist.map { [OpenShareArtist(name: $0)] } ?? [],
                album: album.map { OpenShareAlbum(title: $0) }, durationMs: durationMs
            ), ambiguous)
        }

        if line.contains("\t") {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            var durationMs: Int64?
            var text: [String] = []
            for c in cols where !c.isEmpty {
                if durationMs == nil, OpenShareCodecSupport.isClockTime(c) { durationMs = OpenShareCodecSupport.durationMs(c) } else { text.append(c) }
            }
            if text.count >= 2 {
                return make(text[0], text[1], album: text.count > 2 ? text[2] : nil, durationMs: durationMs, ambiguous: true)
            }
            if let only = text.first { line = only }
        }

        // A trailing clock time, e.g. "Artist - Title (3:45)" or "Artist - Title 3:45".
        var durationMs: Int64?
        (line, durationMs) = stripTrailingDuration(line)

        if let (left, right) = splitOnDash(line) {
            switch orientation(left: left, right: right) {
            case .artistFirst: return make(right, left, durationMs: durationMs, ambiguous: false)
            case .titleFirst: return make(left, right, durationMs: durationMs, ambiguous: false)
            case .unknown: return make(right, left, durationMs: durationMs, ambiguous: true)
            }
        }
        if let range = line.range(of: " by ", options: [.caseInsensitive, .backwards]) {
            let title = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let artist = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !title.isEmpty, !artist.isEmpty {
                return make(title, artist, durationMs: durationMs, ambiguous: false)
            }
        }
        return make(line, nil, durationMs: durationMs, ambiguous: false)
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
        let s = line
        var wrapped = false
        if s.hasSuffix(")"), let open = s.lastIndex(of: "(") {
            let inner = String(s[s.index(after: open)..<s.index(before: s.endIndex)])
            if OpenShareCodecSupport.isClockTime(inner) {
                let head = String(s[..<open]).trimmingCharacters(in: .whitespaces)
                if !head.isEmpty { return (head, OpenShareCodecSupport.durationMs(inner)) }
            }
            wrapped = true
        }
        if !wrapped, let space = s.lastIndex(of: " ") {
            let tail = String(s[s.index(after: space)...])
            if OpenShareCodecSupport.isClockTime(tail) {
                let head = String(s[..<space]).trimmingCharacters(in: .whitespaces)
                if !head.isEmpty { return (head, OpenShareCodecSupport.durationMs(tail)) }
            }
        }
        return (s, nil)
    }

    /** Splits at the first " - " (or en/em dash) with text on both sides. */
    static func splitOnDash(_ line: String) -> (String, String)? {
        var best: Range<String.Index>?
        for sep in dashSeparators {
            guard let r = line.range(of: sep) else { continue }
            if let current = best, current.lowerBound <= r.lowerBound { continue }
            best = r
        }
        guard let r = best else { return nil }
        let left = line[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        let right = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !left.isEmpty, !right.isEmpty else { return nil }
        return (left, right)
    }

    enum Orientation { case artistFirst, titleFirst, unknown }

    /** Featured-artist credits and version tags belong to titles ("Song (feat. X)", "Song [Live]"): a side carrying them is the title. */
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
