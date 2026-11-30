import Foundation

/**
 * M3U and M3U8 playlists (extended M3U): `#EXTM3U`, `#PLAYLIST:`, `#EXTINF:<seconds>,<Artist> - <Title>`,
 * `#EXTART:` and `#EXTALB:`. Both variants are written as UTF-8 (M3U8 is UTF-8 by definition; writing
 * `.m3u` as UTF-8 too keeps non-Latin titles intact, and readers that assume Latin-1 show them garbled).
 *
 * A media playlist must only reference real media, so an entry's location is the track's `sourceURL`
 * and nothing else: tracks without one are left out and counted in `omittedTrackCount`. No playable
 * URL is ever made up.
 *
 * Reading never opens a location. http(s) locations become `sourceURL`; local paths and other
 * schemes aren't kept as URLs (a file name supplies the title only when there is no `#EXTINF`).
 * A second `#PLAYLIST:` starts another playlist.
 */
package struct OpenShareM3UCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec {
    /** True for `.m3u8`. */
    package var utf8Variant: Bool

    /** Creates the `.m3u` or the `.m3u8` codec. */
    package init(utf8Variant: Bool) {
        self.utf8Variant = utf8Variant
    }

    package var format: OpenShareFileFormat { utf8Variant ? .m3u8 : .m3u }
    package var displayName: String { utf8Variant ? "M3U8" : "M3U" }
    package var fileExtensions: [String] { utf8Variant ? ["m3u8"] : ["m3u"] }
    package var mimeType: String { utf8Variant ? "application/vnd.apple.mpegurl" : "audio/x-mpegurl" }
    package var typeIdentifier: String { "public.m3u-playlist" }
    package var canEncode: Bool { true }
    package var canDecode: Bool { true }
    package var supportedFields: Set<OpenShareField> {
        [.playlistTitle, .trackTitle, .trackArtists, .trackAlbum, .trackDuration, .trackSourceURL]
    }

    package func detectionScore(data: Data, filename: String?) -> Int {
        let ext = OpenShareCodecSupport.fileExtension(filename)
        let mine = fileExtensions.contains(ext)
        let other = ext == (utf8Variant ? "m3u" : "m3u8")
        let sample = OpenShareCodecSupport.sniffText(data, maxBytes: 4096)
        if OpenShareTextDecoding.looksBinary(sample) { return 0 }
        if sample.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("#EXTM3U") {
            if mine { return 92 }
            if other { return 88 }
            return utf8Variant ? 89 : 90
        }
        return mine ? 70 : 0
    }

    // MARK: - Writing

    package func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String]) {
        let playlist = document.playlist
        var lines: [String] = ["#EXTM3U"]
        lines.reserveCapacity(4 + playlist.tracks.count * 3)
        let title = OpenShareCodecSupport.singleLine(playlist.title)
        if !title.isEmpty { lines.append("#PLAYLIST:\(title)") }
        for track in playlist.tracks {
            guard let url = track.sourceURL, OpenShareCodecSupport.isHTTP(url) else { continue }
            lines.append("#EXTINF:\(Self.seconds(track.durationMs)),\(OpenSharePlainTextCodec.displayLine(for: track))")
            if let album = track.album.map({ OpenShareCodecSupport.singleLine($0.title) }), !album.isEmpty {
                lines.append("#EXTALB:\(album)")
            }
            lines.append(OpenShareCodecSupport.singleLine(url.absoluteString))
        }
        let preview = lossPreview(for: document)
        return (Data((lines.joined(separator: "\n") + "\n").utf8), preview.omittedTrackCount, preview.notes)
    }

    package func lossPreview(for document: OpenShareDocument) -> (omittedTrackCount: Int, notes: [String]) {
        OpenShareMediaPlaylistSupport.lossPreview(for: document, formatName: displayName, entryNeedsLocation: true)
    }

    /** Whole seconds for `#EXTINF` / `LengthN`; -1 when the duration is unknown. */
    static func seconds(_ durationMs: Int64?) -> Int64 {
        guard let ms = durationMs, ms > 0 else { return -1 }
        return max(1, Int64((Double(ms) / 1000).rounded()))
    }

    // MARK: - Reading

    package func decode(_ data: Data, filename: String?, options: OpenShareDecodingOptions) throws -> OpenShareDecodedFile {
        let text = try OpenShareCodecSupport.decodeText(data)
        var playlists: [(title: String?, tracks: [OpenShareTrack])] = [(nil, [])]
        var pendingInfo: (durationMs: Int64?, artist: String?, title: String?)?
        var pendingArtist: String?
        var pendingAlbum: String?
        var untitled = 0

        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                let upper = line.prefix(12).uppercased()
                if upper.hasPrefix("#PLAYLIST:") {
                    let name = OpenShareCodecSupport.trimmed(String(line.dropFirst("#PLAYLIST:".count)))
                    if playlists[playlists.count - 1].title != nil || !playlists[playlists.count - 1].tracks.isEmpty {
                        playlists.append((name ?? "", []))
                    } else {
                        playlists[playlists.count - 1].title = name ?? ""
                    }
                } else if upper.hasPrefix("#EXTINF:") {
                    pendingInfo = Self.parseExtInf(String(line.dropFirst("#EXTINF:".count)))
                } else if upper.hasPrefix("#EXTART:") {
                    pendingArtist = OpenShareCodecSupport.trimmed(String(line.dropFirst("#EXTART:".count)))
                } else if upper.hasPrefix("#EXTALB:") {
                    pendingAlbum = OpenShareCodecSupport.trimmed(String(line.dropFirst("#EXTALB:".count)))
                }
                continue
            }
            // A location line. It is only ever kept as text: nothing is fetched or opened.
            let location = OpenShareMediaPlaylistSupport.Location(line)
            var title = pendingInfo?.title
            var artist = pendingInfo?.artist ?? pendingArtist
            if title == nil, let stem = location.titleStem {
                // No #EXTINF: fall back to the file name, "Artist - Title.mp3".
                if let (a, t) = OpenSharePlainTextCodec.splitOnDash(stem) {
                    title = t
                    if artist == nil { artist = a }
                } else {
                    title = stem
                }
            }
            if let title, !title.isEmpty {
                playlists[playlists.count - 1].tracks.append(OpenShareTrack(
                    title: title, artists: artist.map { [OpenShareArtist(name: $0)] } ?? [],
                    album: pendingAlbum.map { OpenShareAlbum(title: $0) }, durationMs: pendingInfo?.durationMs,
                    sourceID: location.sourceID, sourceURL: location.url
                ))
            } else {
                untitled += 1
            }
            pendingInfo = nil
            pendingArtist = nil
            pendingAlbum = nil
        }

        var warnings: [String] = []
        if untitled > 0 {
            warnings.append("Skipped \(untitled) entr\(untitled == 1 ? "y" : "ies") without a title.")
        }
        if playlists.count > 1 {
            let nonEmpty = playlists.filter { !$0.tracks.isEmpty }
            if !nonEmpty.isEmpty { playlists = nonEmpty }
        }
        let fallback = OpenShareCodecSupport.playlistTitle(fromFilename: filename)
        let documents = playlists.map { entry -> OpenShareDocument in
            let title = entry.title.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
            return OpenShareCodecSupport.document(OpenSharePlaylist(title: title, source: OpenShareSource(provider: .file), tracks: entry.tracks))
        }
        return OpenShareDecodedFile(format: format, documents: documents, warnings: warnings)
    }

    /** "123 tvg-id=\"x\",Artist - Title" → duration, artist, title. */
    static func parseExtInf(_ body: String) -> (durationMs: Int64?, artist: String?, title: String?) {
        guard let comma = firstUnquotedComma(body) else {
            return (durationMs(body), nil, nil)
        }
        let head = String(body[..<comma])
        let display = String(body[body.index(after: comma)...]).trimmingCharacters(in: .whitespaces)
        let duration = durationMs(head)
        guard !display.isEmpty else { return (duration, nil, nil) }
        if let (artist, title) = OpenSharePlainTextCodec.splitOnDash(display) {
            return (duration, artist, title)
        }
        return (duration, nil, display)
    }

    private static func durationMs(_ head: String) -> Int64? {
        let number = head.trimmingCharacters(in: .whitespaces).prefix { $0 == "-" || $0 == "." || ($0.isASCII && $0.isNumber) }
        guard let seconds = Double(number), seconds > 0 else { return nil }
        return OpenShareCodecSupport.durationMs(number: seconds, unit: .seconds)
    }

    private static func firstUnquotedComma(_ s: String) -> String.Index? {
        var inQuotes = false
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            if ch == "\"" { inQuotes.toggle() } else if ch == ",", !inQuotes { return i }
            i = s.index(after: i)
        }
        // A stray quote in the title: fall back to the first comma.
        return inQuotes ? s.firstIndex(of: ",") : nil
    }
}

/** What M3U, PLS and XSPF share: locations are metadata, and writers never make one up. */
enum OpenShareMediaPlaylistSupport {
    /** A location line classified without touching it. */
    struct Location {
        /** Set only for http(s) locations. */
        var url: URL?
        /** A provider URI such as "spotify:track:…". */
        var sourceID: String?
        /** The file name without extension, to name an entry that has no title of its own. */
        var titleStem: String?

        init(_ raw: String) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = line.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                url = OpenShareCodecSupport.httpURL(line)
                let path = url?.path ?? ""
                titleStem = OpenShareCodecSupport.trimmed(OpenShareCodecSupport.fileStem(path.removingPercentEncoding ?? path))
                if OpenShareCodecSupport.spotifyTrackID(line) != nil { titleStem = nil }
            } else if lower.hasPrefix("file:") {
                let path = URL(string: line)?.path ?? line.removingPercentEncoding ?? line
                titleStem = OpenShareCodecSupport.trimmed(OpenShareCodecSupport.fileStem(path))
            } else if let colon = line.firstIndex(of: ":"), line.distance(from: line.startIndex, to: colon) > 1,
                      line[..<colon].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") }) {
                // Another URL scheme (rtsp:, spotify:, javascript:, …): neither a path nor a link to keep.
                if let spotify = OpenShareCodecSupport.spotifyTrackID(line) {
                    sourceID = line
                    url = OpenShareCodecSupport.spotifyTrackURL(id: spotify)
                }
            } else if !line.isEmpty {
                titleStem = OpenShareCodecSupport.trimmed(OpenShareCodecSupport.fileStem(line))
            }
        }
    }

    static func lossPreview(for document: OpenShareDocument, formatName: String, entryNeedsLocation: Bool) -> (omittedTrackCount: Int, notes: [String]) {
        let tracks = document.playlist.tracks
        var notes: [String] = []
        var omitted = 0
        if entryNeedsLocation {
            omitted = tracks.reduce(0) { $0 + (($1.sourceURL.map(OpenShareCodecSupport.isHTTP) ?? false) ? 0 : 1) }
            if omitted > 0 {
                notes.append(
                    "\(formatName) entries need a media location. \(omitted) track\(omitted == 1 ? " has" : "s have") no source URL and \(omitted == 1 ? "was" : "were") left out; no URL is made up."
                )
            }
        }
        if tracks.contains(where: { $0.artists.count > 1 }) {
            notes.append("Several artists are written as one “A, B” credit.")
        }
        if entryNeedsLocation, tracks.contains(where: OpenSharePlainTextCodec.hasAmbiguousDash) {
            notes.append(OpenSharePlainTextCodec.ambiguousDashNote)
        }
        if tracks.contains(where: { $0.durationMs != nil }), entryNeedsLocation {
            notes.append("\(formatName) stores durations in whole seconds.")
        }
        return (omitted, notes)
    }
}
