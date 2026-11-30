import Foundation

/**
 * PLS playlists: an INI file with a `[playlist]` section of `FileN=`, `TitleN=` and `LengthN=`
 * (seconds, -1 for unknown) keys, ordered by N. The playlist's name is written as `X-PlaylistName=`.
 *
 * Every entry needs a `FileN` location, which is the track's `sourceURL` and nothing else: tracks
 * without one are left out and counted in `omittedTrackCount`. Reading never opens a location;
 * only http(s) locations are kept, as `sourceURL`.
 */
package struct OpenSharePLSCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec {
    /** Creates the codec. */
    package init() {}

    package var format: OpenShareFileFormat { .pls }
    package var displayName: String { "PLS" }
    package var fileExtensions: [String] { ["pls"] }
    package var mimeType: String { "audio/x-scpls" }
    package var typeIdentifier: String { "public.pls-playlist" }
    package var canEncode: Bool { true }
    package var canDecode: Bool { true }
    package var supportedFields: Set<OpenShareField> {
        [.playlistTitle, .trackTitle, .trackArtists, .trackDuration, .trackSourceURL]
    }

    package func detectionScore(data: Data, filename: String?) -> Int {
        let sample = OpenShareCodecSupport.sniffText(data, maxBytes: 4096)
        if OpenShareTextDecoding.looksBinary(sample) { return 0 }
        let firstLine = sample.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if firstLine?.trimmingCharacters(in: .whitespaces).lowercased() == "[playlist]" { return 90 }
        return OpenShareCodecSupport.fileExtension(filename) == "pls" ? 70 : 0
    }

    package func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String]) {
        let playlist = document.playlist
        var lines: [String] = ["[playlist]"]
        lines.reserveCapacity(5 + playlist.tracks.count * 3)
        let title = OpenShareCodecSupport.singleLine(playlist.title)
        if !title.isEmpty { lines.append("X-PlaylistName=\(title)") }
        var n = 0
        for track in playlist.tracks {
            guard let url = track.sourceURL, OpenShareCodecSupport.isHTTP(url) else { continue }
            n += 1
            lines.append("File\(n)=\(OpenShareCodecSupport.singleLine(url.absoluteString))")
            lines.append("Title\(n)=\(OpenSharePlainTextCodec.displayLine(for: track))")
            lines.append("Length\(n)=\(OpenShareM3UCodec.seconds(track.durationMs))")
        }
        lines.append("NumberOfEntries=\(n)")
        lines.append("Version=2")
        let preview = lossPreview(for: document)
        return (Data((lines.joined(separator: "\n") + "\n").utf8), preview.omittedTrackCount, preview.notes)
    }

    package func lossPreview(for document: OpenShareDocument) -> (omittedTrackCount: Int, notes: [String]) {
        OpenShareMediaPlaylistSupport.lossPreview(for: document, formatName: displayName, entryNeedsLocation: true)
    }

    package func decode(_ data: Data, filename: String?, options: OpenShareDecodingOptions) throws -> OpenShareDecodedFile {
        let text = try OpenShareCodecSupport.decodeText(data)
        struct Entry {
            var file: String?
            var title: String?
            var length: Int64?
        }
        var entries: [Int: Entry] = [:]
        var inPlaylistSection = false
        var sawSection = false
        var playlistName: String?
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix(";") || line.hasPrefix("#") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                inPlaylistSection = line.lowercased() == "[playlist]"
                sawSection = sawSection || inPlaylistSection
                continue
            }
            guard inPlaylistSection, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if key == "x-playlistname" || key == "playlistname" || key == "name" {
                playlistName = OpenShareCodecSupport.trimmed(value)
                continue
            }
            for prefix in ["file", "title", "length"] where key.hasPrefix(prefix) {
                guard let n = Int(key.dropFirst(prefix.count)), n >= 0 else { continue }
                var entry = entries[n] ?? Entry()
                switch prefix {
                case "file": entry.file = value
                case "title": entry.title = OpenShareCodecSupport.trimmed(value)
                default:
                    if let seconds = Double(value), seconds > 0 { entry.length = OpenShareCodecSupport.durationMs(number: seconds, unit: .seconds) }
                }
                entries[n] = entry
            }
        }
        guard sawSection else { throw OpenShareError.malformedFile("it has no [playlist] section.") }

        var tracks: [OpenShareTrack] = []
        tracks.reserveCapacity(entries.count)
        var untitled = 0
        for n in entries.keys.sorted() {
            guard let entry = entries[n] else { continue }
            let location = entry.file.map { OpenShareMediaPlaylistSupport.Location($0) }
            var title = entry.title
            var artist: String?
            if let t = title, let (a, rest) = OpenSharePlainTextCodec.splitOnDash(t) {
                artist = a
                title = rest
            }
            if title == nil, let stem = location?.titleStem {
                if let (a, rest) = OpenSharePlainTextCodec.splitOnDash(stem) {
                    artist = a
                    title = rest
                } else {
                    title = stem
                }
            }
            guard let finalTitle = title else {
                untitled += 1
                continue
            }
            tracks.append(OpenShareTrack(
                title: finalTitle, artists: artist.map { [OpenShareArtist(name: $0)] } ?? [], durationMs: entry.length,
                sourceID: location?.sourceID, sourceURL: location?.url
            ))
        }
        var warnings: [String] = []
        if untitled > 0 { warnings.append("Skipped \(untitled) entr\(untitled == 1 ? "y" : "ies") without a title.") }
        let playlist = OpenSharePlaylist(
            title: playlistName ?? OpenShareCodecSupport.playlistTitle(fromFilename: filename),
            source: OpenShareSource(provider: .file), tracks: tracks
        )
        return OpenShareDecodedFile(format: .pls, documents: [OpenShareCodecSupport.document(playlist)], warnings: warnings)
    }
}
