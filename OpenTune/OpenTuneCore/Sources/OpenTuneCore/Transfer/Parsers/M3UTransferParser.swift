import Foundation

/**
 * M3U / M3U8 playlists. Reads `#EXTM3U`, `#PLAYLIST:` (a second one starts a
 * new playlist), `#EXTINF:<seconds>[ attrs],Artist - Title`, `#EXTART:` and
 * `#EXTALB:`. Each location line is kept as metadata only: http(s) URLs become
 * `remoteURL`, everything else (paths, file: URLs) `localFilePath`. Nothing is
 * ever fetched or opened.
 */
public struct M3UTransferParser: TransferFileParser {
    public init() {}

    public var format: TransferFileFormat { .m3u }

    public func detectionScore(data: Data, filename: String?) -> Int {
        let ext = TransferParseSupport.fileExtension(filename)
        let sample = TransferParseSupport.sniffText(data, maxBytes: 4096)
        if sample.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("#EXTM3U") { return 90 }
        if ext == "m3u" || ext == "m3u8" { return 70 }
        return 0
    }

    public func parse(_ data: Data, filename: String?, csvMapping: CSVColumnMapping?) throws -> ParsedImport {
        if Int64(data.count) > TransferLimits.maxFileBytes { throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxFileBytes) }
        let text = try TransferParseSupport.decodeText(data)
        return parse(text: text, filename: filename)
    }

    func parse(text: String, filename: String?) -> ParsedImport {
        var drafts: [DraftPlaylist] = [DraftPlaylist(name: TransferParseSupport.playlistName(fromFilename: filename))]
        var namedCurrent = false
        var pendingInfo: (durationMs: Int64?, artist: String?, title: String?)?
        var pendingArtist: String?
        var pendingAlbum: String?
        var skippedSchemes = 0

        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                let upper = line.uppercased()
                if upper.hasPrefix("#PLAYLIST:") {
                    let name = TransferParseSupport.trimmed(String(line.dropFirst("#PLAYLIST:".count))) ?? drafts[drafts.count - 1].name
                    if namedCurrent || !drafts[drafts.count - 1].tracks.isEmpty {
                        drafts.append(DraftPlaylist(name: name))
                    } else {
                        drafts[drafts.count - 1].name = name
                    }
                    namedCurrent = true
                } else if upper.hasPrefix("#EXTINF:") {
                    pendingInfo = Self.parseExtInf(String(line.dropFirst("#EXTINF:".count)))
                } else if upper.hasPrefix("#EXTART:") {
                    pendingArtist = TransferParseSupport.trimmed(String(line.dropFirst("#EXTART:".count)))
                } else if upper.hasPrefix("#EXTALB:") {
                    pendingAlbum = TransferParseSupport.trimmed(String(line.dropFirst("#EXTALB:".count)))
                }
                continue
            }
            // A location line.
            var remoteURL: String?
            var localPath: String?
            var ids = TrackIdentifiers()
            let lower = line.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                remoteURL = line
                ids = TransferParseSupport.identifiers(fromSourceValue: line)
            } else if lower.hasPrefix("file:") {
                localPath = URL(string: line)?.path ?? line.removingPercentEncoding ?? line
            } else if let colon = line.firstIndex(of: ":"), line.distance(from: line.startIndex, to: colon) > 1,
                      line[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }) {
                // Another URL scheme (rtsp:, spotify:, …): no local path and no fetchable link.
                if let spotify = TransferParseSupport.spotifyTrackID(line) {
                    ids.providerIds[FileImportIdentifierKey.spotify] = spotify
                    ids.sourceURL = "https://open.spotify.com/track/\(spotify)"
                } else {
                    skippedSchemes += 1
                }
            } else {
                localPath = line
            }

            var title = pendingInfo?.title
            var artists: [String] = []
            if let a = pendingInfo?.artist ?? pendingArtist { artists = [a] }
            if title == nil {
                // Fall back to the file name: "Artist - Title.mp3".
                let base = TransferParseSupport.fileStem(localPath ?? remoteURL.flatMap { URL(string: $0)?.path } ?? "")
                if let split = TextTransferParser.splitOnDash(base) {
                    title = split.1
                    if artists.isEmpty { artists = [split.0] }
                } else if let t = TransferParseSupport.trimmed(base), remoteURL == nil || ids.providerIds.isEmpty {
                    title = t
                }
            }
            let track = DraftTrack(
                title: title ?? "", artists: artists, album: pendingAlbum, durationMs: pendingInfo?.durationMs,
                identifiers: ids, localFilePath: localPath, remoteURL: remoteURL,
                sourceID: ids.providerIds[FileImportIdentifierKey.youtubeMusic].map { "yt:\($0)" }
                    ?? ids.providerIds[FileImportIdentifierKey.spotify].map { "spotify:track:\($0)" }
            )
            if !track.title.isEmpty || !ids.providerIds.isEmpty {
                drafts[drafts.count - 1].tracks.append(track)
            }
            pendingInfo = nil
            pendingArtist = nil
            pendingAlbum = nil
        }
        var warnings: [String] = []
        if skippedSchemes > 0 {
            warnings.append("\(skippedSchemes) entr\(skippedSchemes == 1 ? "y uses" : "ies use") an unsupported link type and \(skippedSchemes == 1 ? "has" : "have") no title.")
        }
        if drafts.count > 1 {
            let nonEmpty = drafts.filter { !$0.tracks.isEmpty }
            drafts = nonEmpty.isEmpty ? [drafts[0]] : nonEmpty
        }
        return TransferImportAssembler.assemble(drafts, format: .m3u, providerID: .file, warnings: warnings)
    }

    /** "215 tvg-id=\"x\",Artist - Title" → (215 000 ms, Artist, Title). */
    static func parseExtInf(_ body: String) -> (durationMs: Int64?, artist: String?, title: String?) {
        guard let comma = firstUnquotedComma(body) else {
            return (durationMs(body), nil, nil)
        }
        let head = String(body[..<comma])
        let display = String(body[body.index(after: comma)...]).trimmingCharacters(in: .whitespaces)
        let duration = durationMs(head)
        guard !display.isEmpty else { return (duration, nil, nil) }
        if let (artist, title) = TextTransferParser.splitOnDash(display) {
            return (duration, artist, title)
        }
        return (duration, nil, display)
    }

    private static func durationMs(_ head: String) -> Int64? {
        let number = head.trimmingCharacters(in: .whitespaces).prefix { $0 == "-" || $0 == "." || $0.isNumber }
        guard let seconds = Double(number), seconds > 0 else { return nil }
        return TransferParseSupport.durationMs(number: seconds, unit: .seconds)
    }

    private static func firstUnquotedComma(_ s: String) -> String.Index? {
        var inQuotes = false
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            if ch == "\"" { inQuotes.toggle() } else if ch == ",", !inQuotes { return i }
            i = s.index(after: i)
        }
        return nil
    }
}
