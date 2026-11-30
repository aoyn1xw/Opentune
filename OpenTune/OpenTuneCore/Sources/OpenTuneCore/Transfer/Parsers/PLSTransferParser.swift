import Foundation

/**
 * PLS playlists: an INI file with a `[playlist]` section of `FileN=`,
 * `TitleN=` and `LengthN=` (seconds, -1 for unknown) keys, ordered by N.
 * Locations are kept as metadata only (http(s) → remoteURL, else localFilePath).
 */
public struct PLSTransferParser: TransferFileParser {
    public init() {}

    public var format: TransferFileFormat { .pls }

    public func detectionScore(data: Data, filename: String?) -> Int {
        let sample = TransferParseSupport.sniffText(data, maxBytes: 4096)
        let firstLine = sample.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if firstLine?.trimmingCharacters(in: .whitespaces).lowercased() == "[playlist]" { return 90 }
        return TransferParseSupport.fileExtension(filename) == "pls" ? 70 : 0
    }

    public func parse(_ data: Data, filename: String?, csvMapping: CSVColumnMapping?) throws -> ParsedImport {
        if Int64(data.count) > TransferLimits.maxFileBytes { throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxFileBytes) }
        let text = try TransferParseSupport.decodeText(data)
        struct Entry { var file: String?; var title: String?; var length: Int64? }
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
                playlistName = TransferParseSupport.trimmed(value)
                continue
            }
            for prefix in ["file", "title", "length"] where key.hasPrefix(prefix) {
                guard let n = Int(key.dropFirst(prefix.count)) else { continue }
                var e = entries[n] ?? Entry()
                switch prefix {
                case "file": e.file = value
                case "title": e.title = TransferParseSupport.trimmed(value)
                default:
                    if let secs = Double(value), secs > 0 { e.length = TransferParseSupport.durationMs(number: secs, unit: .seconds) }
                }
                entries[n] = e
            }
        }
        guard sawSection else { throw TransferError.malformedFile("it has no [playlist] section.") }

        var tracks: [DraftTrack] = []
        for n in entries.keys.sorted() {
            guard let e = entries[n] else { continue }
            var ids = TrackIdentifiers()
            var remote: String?
            var local: String?
            if let file = TransferParseSupport.trimmed(e.file) {
                let lower = file.lowercased()
                if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                    remote = file
                    ids = TransferParseSupport.identifiers(fromSourceValue: file)
                } else if lower.hasPrefix("file:") {
                    local = URL(string: file)?.path ?? file
                } else {
                    local = file
                }
            }
            var title = e.title
            var artists: [String] = []
            if let t = title, let (a, rest) = TextTransferParser.splitOnDash(t) {
                artists = [a]
                title = rest
            }
            if title == nil, let path = local ?? remote {
                let base = TransferParseSupport.fileStem(remote.flatMap { URL(string: $0)?.path } ?? path)
                if let (a, rest) = TextTransferParser.splitOnDash(base) {
                    artists = [a]
                    title = rest
                } else {
                    title = TransferParseSupport.trimmed(base)
                }
            }
            guard let finalTitle = title else { continue }
            tracks.append(DraftTrack(
                title: finalTitle, artists: artists, durationMs: e.length, identifiers: ids,
                localFilePath: local, remoteURL: remote
            ))
        }
        let name = playlistName ?? TransferParseSupport.playlistName(fromFilename: filename)
        return TransferImportAssembler.assemble([DraftPlaylist(name: name, tracks: tracks)], format: .pls, providerID: .file)
    }
}
