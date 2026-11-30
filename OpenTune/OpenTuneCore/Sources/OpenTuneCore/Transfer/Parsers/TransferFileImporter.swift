import Foundation

/**
 * Entry point for file imports: picks a parser by extension and content
 * (ZIP → Spotify export, iTunes plist → Apple Music XML, XSPF, PLS, M3U,
 * Spotify JSON, other JSON, CSV by delimiter consistency, else plain text)
 * and parses. Security-scoped file access is the caller's job.
 */
public enum TransferFileImporter {
    /** Every parser, most specific first (ties go to the earlier one). */
    public static let parsers: [any TransferFileParser] = [
        SpotifyExportTransferParser(),
        AppleMusicXMLTransferParser(),
        XSPFTransferParser(),
        PLSTransferParser(),
        M3UTransferParser(),
        JSONTransferParser(),
        CSVTransferParser(),
        TextTransferParser(),
    ]

    public static func parser(for format: TransferFileFormat) -> (any TransferFileParser)? {
        parsers.first { $0.format == format }
    }

    /** The best-scoring format, `.zipArchive` for an archive without Spotify files, or nil. */
    public static func detectFormat(data: Data, filename: String?) -> TransferFileFormat? {
        if TransferZipArchive.isZip(data) {
            return SpotifyExportTransferParser().detectionScore(data: data, filename: filename) >= 60 ? .spotifyExport : .zipArchive
        }
        return bestParser(data: data, filename: filename)?.format
    }

    static func bestParser(data: Data, filename: String?) -> (any TransferFileParser)? {
        var best: (parser: any TransferFileParser, score: Int)?
        for parser in parsers {
            let score = parser.detectionScore(data: data, filename: filename)
            if score > 0, score > (best?.score ?? 0) { best = (parser, score) }
        }
        return best?.parser
    }

    public static func parse(data: Data, filename: String?, csvMapping: CSVColumnMapping? = nil) throws -> ParsedImport {
        if TransferZipArchive.isZip(data) {
            if Int64(data.count) > TransferLimits.maxArchiveBytes { throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxArchiveBytes) }
            return try SpotifyExportTransferParser().parseArchive(data)
        }
        if Int64(data.count) > TransferLimits.maxFileBytes { throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxFileBytes) }
        if data.isEmpty { throw TransferError.malformedFile("the file is empty.") }
        // A mapping only makes sense for CSV; honor it even if sniffing would say otherwise.
        let parser: any TransferFileParser
        if csvMapping != nil, TransferParseSupport.fileExtension(filename) != "json" {
            parser = CSVTransferParser()
        } else if let best = bestParser(data: data, filename: filename) {
            parser = best
        } else {
            throw TransferError.unsupportedFormat("OpenTune can't read this kind of file. Try CSV, JSON, TXT, M3U, PLS, XSPF, an Apple Music library export or a Spotify data export.")
        }
        return try parser.parse(data, filename: filename, csvMapping: csvMapping)
    }

    /** Reads and parses a file, checking its size before reading it into memory. */
    public static func parse(fileAt url: URL, csvMapping: CSVColumnMapping? = nil) throws -> ParsedImport {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        if values?.isDirectory == true { throw TransferError.unsupportedFormat("Choose a file, not a folder.") }
        let ext = url.pathExtension.lowercased()
        let limit = ext == "zip" ? TransferLimits.maxArchiveBytes : max(TransferLimits.maxFileBytes, ext.isEmpty ? TransferLimits.maxArchiveBytes : 0)
        if let size = values?.fileSize, Int64(size) > limit { throw TransferError.fileTooLarge(limitBytes: limit) }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw TransferError.malformedFile("it couldn't be opened.")
        }
        if !TransferZipArchive.isZip(data), Int64(data.count) > TransferLimits.maxFileBytes {
            throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxFileBytes)
        }
        return try parse(data: data, filename: url.lastPathComponent, csvMapping: csvMapping)
    }

    /** Pasted text, one track per line, as a single playlist. */
    public static func parseText(_ text: String, playlistName: String) -> ParsedImport {
        TextTransferParser().parse(text: text, playlistName: playlistName, providerID: .text)
    }
}
