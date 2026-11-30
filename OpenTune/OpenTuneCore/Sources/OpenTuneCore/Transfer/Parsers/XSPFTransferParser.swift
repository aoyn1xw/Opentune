import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/**
 * XSPF ("spiff") playlists, read with Foundation's `XMLParser` with external
 * entities disabled. Documents that declare entities are refused outright, so
 * neither external (XXE) nor expanding ("billion laughs") entities are read.
 */
public struct XSPFTransferParser: TransferFileParser {
    public init() {}

    public var format: TransferFileFormat { .xspf }

    public func detectionScore(data: Data, filename: String?) -> Int {
        let sample = TransferParseSupport.sniffText(data, maxBytes: 8192)
        if sample.contains("<playlist"), sample.contains("xspf.org/ns/0") { return 90 }
        return TransferParseSupport.fileExtension(filename) == "xspf" ? 80 : 0
    }

    public func parse(_ data: Data, filename: String?, csvMapping: CSVColumnMapping?) throws -> ParsedImport {
        if Int64(data.count) > TransferLimits.maxFileBytes { throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxFileBytes) }
        if XMLSafety.declaresEntities(data) {
            throw TransferError.malformedFile("it declares XML entities, which OpenTune doesn't read.")
        }
        let collector = XSPFCollector()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = collector
        guard parser.parse(), collector.sawPlaylist else {
            throw TransferError.malformedFile(collector.sawPlaylist ? "the XML is malformed." : "it isn't an XSPF playlist.")
        }
        var drafts: [DraftTrack] = []
        for t in collector.tracks {
            var ids = TrackIdentifiers()
            var remote: String?
            var local: String?
            for location in t.locations {
                let lower = location.lowercased()
                if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                    if remote == nil {
                        remote = location
                        let parsed = TransferParseSupport.identifiers(fromSourceValue: location)
                        ids.providerIds.merge(parsed.providerIds) { a, _ in a }
                        if ids.sourceURL == nil { ids.sourceURL = parsed.sourceURL }
                    }
                } else if local == nil {
                    local = lower.hasPrefix("file:") ? (URL(string: location)?.path ?? location) : location
                }
            }
            for identifier in t.identifiers {
                let lower = identifier.lowercased()
                if lower.hasPrefix("isrc:"), ids.isrc == nil {
                    ids.isrc = TrackIdentifiers.normalizeISRC(String(identifier.dropFirst(5)))
                } else if let spotify = TransferParseSupport.spotifyTrackID(identifier) {
                    ids.providerIds[FileImportIdentifierKey.spotify] = spotify
                } else if let url = URL(string: identifier), url.scheme?.hasPrefix("http") == true {
                    let parsed = TransferParseSupport.identifiers(fromSourceValue: identifier)
                    ids.providerIds.merge(parsed.providerIds) { a, _ in a }
                    if ids.sourceURL == nil { ids.sourceURL = parsed.sourceURL }
                } else if ids.isrc == nil, let isrc = TrackIdentifiers.normalizeISRC(identifier) {
                    ids.isrc = isrc
                }
            }
            var title = TransferParseSupport.trimmed(t.title)
            if title == nil, let path = local ?? remote, ids.providerIds.isEmpty {
                title = TransferParseSupport.trimmed(TransferParseSupport.fileStem(remote.flatMap { URL(string: $0)?.path } ?? path))
            }
            guard title != nil || !ids.providerIds.isEmpty else { continue }
            let duration = TransferParseSupport.trimmed(t.duration).flatMap(Double.init)
                .flatMap { TransferParseSupport.durationMs(number: $0, unit: .milliseconds) }
            let sourceID = ids.providerIds[FileImportIdentifierKey.youtubeMusic].map { "yt:\($0)" }
                ?? ids.providerIds[FileImportIdentifierKey.spotify].map { "spotify:track:\($0)" }
            drafts.append(DraftTrack(
                title: title ?? "", artists: TransferParseSupport.trimmed(t.creator).map { [$0] } ?? [],
                album: TransferParseSupport.trimmed(t.album), durationMs: duration, identifiers: ids,
                localFilePath: local, remoteURL: remote, sourceID: sourceID
            ))
        }
        let name = TransferParseSupport.trimmed(collector.playlistTitle) ?? TransferParseSupport.playlistName(fromFilename: filename)
        return TransferImportAssembler.assemble(
            [DraftPlaylist(name: name, description: TransferParseSupport.trimmed(collector.playlistAnnotation), tracks: drafts)],
            format: .xspf, providerID: .file
        )
    }
}

enum XMLSafety {
    /** True when the document's prolog declares entities (`<!ENTITY`). */
    static func declaresEntities(_ data: Data) -> Bool {
        let needle = Array("<!ENTITY".utf8)
        let utf16LE: [UInt8] = needle.flatMap { b -> [UInt8] in [b, 0] }
        let utf16BE: [UInt8] = needle.flatMap { b -> [UInt8] in [0, b] }
        // Entities can only be declared in the DOCTYPE, before the root element; look at the prolog.
        let prolog = data.prefix(256 * 1024)
        return contains(prolog, needle) || contains(prolog, utf16LE) || contains(prolog, utf16BE)
    }

    private static func contains(_ data: Data, _ needle: [UInt8]) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard bytes.count >= needle.count else { return false }
            var i = 0
            let last = bytes.count - needle.count
            while i <= last {
                if bytes[i] == needle[0] {
                    var match = true
                    for j in 1..<needle.count where bytes[i + j] != needle[j] {
                        match = false
                        break
                    }
                    if match { return true }
                }
                i += 1
            }
            return false
        }
    }
}

private final class XSPFCollector: NSObject, XMLParserDelegate {
    struct Track {
        var title: String?
        var creator: String?
        var album: String?
        var duration: String?
        var locations: [String] = []
        var identifiers: [String] = []
    }

    var sawPlaylist = false
    var playlistTitle: String?
    var playlistAnnotation: String?
    var tracks: [Track] = []

    private var stack: [String] = []
    private var current: Track?
    private var text = ""
    /** Inside <extension>, <link>, <meta>, <attribution>: application-specific content to ignore. */
    private var ignoreDepth = 0

    private static func local(_ name: String) -> String {
        if let colon = name.lastIndex(of: ":") { return String(name[name.index(after: colon)...]) }
        return name
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = Self.local(elementName)
        stack.append(name)
        text = ""
        if ignoreDepth > 0 || name == "extension" || name == "attribution" {
            ignoreDepth += 1
            return
        }
        if name == "playlist", stack.count == 1 { sawPlaylist = true }
        if name == "track", stack.count >= 2, stack[stack.count - 2] == "trackList" { current = Track() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if ignoreDepth == 0 { text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if ignoreDepth == 0 { text += String(decoding: CDATABlock, as: UTF8.self) }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = Self.local(elementName)
        defer {
            if !stack.isEmpty { stack.removeLast() }
            text = ""
        }
        if ignoreDepth > 0 {
            ignoreDepth -= 1
            return
        }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = stack.count >= 2 ? stack[stack.count - 2] : nil
        if current != nil, parent == "track" {
            switch name {
            case "title": current?.title = value
            case "creator": current?.creator = value
            case "album": current?.album = value
            case "duration": current?.duration = value
            case "location": if !value.isEmpty { current?.locations.append(value) }
            case "identifier": if !value.isEmpty { current?.identifiers.append(value) }
            default: break
            }
        } else if name == "track", let track = current {
            if tracks.count < TransferLimits.maxTracksPerPlaylist + 1 { tracks.append(track) }
            current = nil
        } else if parent == "playlist", stack.count == 2 {
            if name == "title" { playlistTitle = value }
            if name == "annotation" { playlistAnnotation = value }
        }
    }
}
