import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/**
 * XSPF ("spiff") playlists: `<playlist version="1" xmlns="http://xspf.org/ns/0/">` with `<title>`,
 * `<annotation>`, `<image>` and a `<trackList>` of `<track>`s holding `<location>`, `<identifier>`
 * (`isrc:…`), `<title>`, `<creator>`, `<image>`, `<album>`, `<trackNum>` and `<duration>` (milliseconds).
 *
 * `<location>` is optional in XSPF, so every track is written; it is present only for tracks with
 * a `sourceURL`, and no location is ever made up. Reading uses `XMLParser` with external entities
 * off and refuses documents that declare entities; locations are never opened, and only http(s)
 * ones are kept.
 */
package struct OpenShareXSPFCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec {
    /** Creates the codec. */
    package init() {}

    package var format: OpenShareFileFormat { .xspf }
    package var displayName: String { "XSPF" }
    package var fileExtensions: [String] { ["xspf"] }
    package var mimeType: String { "application/xspf+xml" }
    package var typeIdentifier: String { "org.xspf.playlist" }
    package var canEncode: Bool { true }
    package var canDecode: Bool { true }
    package var supportedFields: Set<OpenShareField> {
        [
            .playlistTitle, .playlistDescription, .playlistArtwork, .trackTitle, .trackArtists, .trackAlbum, .trackDuration,
            .trackISRC, .trackSourceURL, .trackNumber, .trackArtwork,
        ]
    }

    package func detectionScore(data: Data, filename: String?) -> Int {
        let sample = OpenShareCodecSupport.sniffText(data, maxBytes: 8192)
        if sample.contains("<playlist"), sample.contains("xspf.org/ns/0") { return 90 }
        return OpenShareCodecSupport.fileExtension(filename) == "xspf" ? 80 : 0
    }

    package func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String]) {
        let playlist = document.playlist
        let pretty = options.prettyPrinted
        let i1 = pretty ? "  " : "", i2 = pretty ? "    " : "", i3 = pretty ? "      " : ""
        var lines: [String] = []
        lines.reserveCapacity(8 + playlist.tracks.count * 9)
        lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        lines.append("<playlist version=\"1\" xmlns=\"http://xspf.org/ns/0/\">")
        if !playlist.title.isEmpty { lines.append(i1 + OpenShareXMLSupport.element("title", playlist.title)) }
        if let description = playlist.description { lines.append(i1 + OpenShareXMLSupport.element("annotation", description)) }
        if let art = playlist.artwork, OpenShareCodecSupport.isHTTP(art.url) {
            lines.append(i1 + OpenShareXMLSupport.element("image", art.url.absoluteString))
        }
        lines.append("\(i1)<trackList>")
        for track in playlist.tracks {
            lines.append("\(i2)<track>")
            if let url = track.sourceURL, OpenShareCodecSupport.isHTTP(url) {
                lines.append(i3 + OpenShareXMLSupport.element("location", url.absoluteString))
            }
            if let isrc = track.isrc { lines.append(i3 + OpenShareXMLSupport.element("identifier", "isrc:\(isrc)")) }
            lines.append(i3 + OpenShareXMLSupport.element("title", track.title))
            if !track.artists.isEmpty {
                lines.append(i3 + OpenShareXMLSupport.element("creator", track.artists.map(\.name).joined(separator: ", ")))
            }
            if let art = track.artwork, OpenShareCodecSupport.isHTTP(art.url) {
                lines.append(i3 + OpenShareXMLSupport.element("image", art.url.absoluteString))
            }
            if let album = track.album { lines.append(i3 + OpenShareXMLSupport.element("album", album.title)) }
            if let number = track.trackNumber, number >= 0 { lines.append("\(i3)<trackNum>\(number)</trackNum>") }
            if let duration = track.durationMs, duration >= 0 { lines.append("\(i3)<duration>\(duration)</duration>") }
            lines.append("\(i2)</track>")
        }
        lines.append("\(i1)</trackList>")
        lines.append("</playlist>")
        let text = lines.joined(separator: pretty ? "\n" : "") + (pretty ? "\n" : "")
        return (Data(text.utf8), 0, lossPreview(for: document).notes)
    }

    package func lossPreview(for document: OpenShareDocument) -> (omittedTrackCount: Int, notes: [String]) {
        var preview = OpenShareMediaPlaylistSupport.lossPreview(for: document, formatName: displayName, entryNeedsLocation: false)
        let playlist = document.playlist
        if playlist.artwork?.width != nil || playlist.artwork?.height != nil
            || playlist.tracks.contains(where: { $0.artwork?.width != nil || $0.artwork?.height != nil }) {
            preview.notes.append("XSPF keeps artwork links without their pixel sizes.")
        }
        return preview
    }

    package func decode(_ data: Data, filename: String?, options: OpenShareDecodingOptions) throws -> OpenShareDecodedFile {
        if OpenShareXMLSupport.declaresEntities(data) {
            throw OpenShareError.malformedFile("it declares XML entities, which Open Share doesn't read.")
        }
        let collector = Collector()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = collector
        let parsed = parser.parse()
        if collector.sawEntityDeclaration {
            throw OpenShareError.malformedFile("it declares XML entities, which Open Share doesn't read.")
        }
        guard parsed, collector.sawPlaylist else {
            throw OpenShareError.malformedFile(collector.sawPlaylist || collector.rootName == nil ? "the XML is malformed." : "it isn't an XSPF playlist.")
        }
        var tracks: [OpenShareTrack] = []
        tracks.reserveCapacity(collector.tracks.count)
        var untitled = 0
        for entry in collector.tracks {
            var sourceURL: URL?
            var sourceID: String?
            var stem: String?
            for raw in entry.locations {
                let location = OpenShareMediaPlaylistSupport.Location(raw)
                if sourceURL == nil { sourceURL = location.url }
                if sourceID == nil { sourceID = location.sourceID }
                if stem == nil { stem = location.titleStem }
            }
            var isrc: String?
            for identifier in entry.identifiers {
                let lower = identifier.lowercased()
                if lower.hasPrefix("isrc:") {
                    if isrc == nil { isrc = OpenShareCodecSupport.normalizedISRC(String(identifier.dropFirst(5))) }
                } else if let spotify = OpenShareCodecSupport.spotifyTrackID(identifier) {
                    if sourceID == nil, identifier.hasPrefix("spotify:") { sourceID = identifier }
                    if sourceURL == nil { sourceURL = OpenShareCodecSupport.spotifyTrackURL(id: spotify) }
                } else if isrc == nil, let candidate = OpenShareCodecSupport.normalizedISRC(identifier), OpenShareCodecSupport.isISRCShaped(candidate),
                          candidate.contains(where: \.isLetter), candidate.contains(where: \.isNumber) {
                    isrc = candidate
                }
            }
            guard let title = OpenShareCodecSupport.trimmed(entry.title) ?? stem else {
                untitled += 1
                continue
            }
            let duration = OpenShareCodecSupport.trimmed(entry.duration).flatMap { Double($0) }
                .flatMap { OpenShareCodecSupport.durationMs(number: $0, unit: .milliseconds) }
            tracks.append(OpenShareTrack(
                title: title,
                artists: OpenShareCodecSupport.trimmed(entry.creator).map { [OpenShareArtist(name: $0)] } ?? [],
                album: OpenShareCodecSupport.trimmed(entry.album).map { OpenShareAlbum(title: $0) },
                durationMs: duration, isrc: isrc, sourceID: sourceID, sourceURL: sourceURL,
                trackNumber: OpenShareCodecSupport.trimmed(entry.trackNum).flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil },
                artwork: OpenShareCodecSupport.httpURL(entry.image).map { OpenShareArtwork(url: $0) }
            ))
        }
        var warnings: [String] = []
        if untitled > 0 { warnings.append("Skipped \(untitled) entr\(untitled == 1 ? "y" : "ies") without a title.") }
        let playlist = OpenSharePlaylist(
            title: OpenShareCodecSupport.trimmed(collector.playlistTitle) ?? OpenShareCodecSupport.playlistTitle(fromFilename: filename),
            description: OpenShareCodecSupport.trimmed(collector.playlistAnnotation),
            source: OpenShareSource(provider: .file),
            artwork: OpenShareCodecSupport.httpURL(collector.playlistImage).map { OpenShareArtwork(url: $0) },
            tracks: tracks
        )
        return OpenShareDecodedFile(format: .xspf, documents: [OpenShareCodecSupport.document(playlist)], warnings: warnings)
    }

    private final class Collector: NSObject, XMLParserDelegate {
        struct Track {
            var title: String?
            var creator: String?
            var album: String?
            var duration: String?
            var trackNum: String?
            var image: String?
            var locations: [String] = []
            var identifiers: [String] = []
        }

        var sawPlaylist = false
        var rootName: String?
        var sawEntityDeclaration = false
        var playlistTitle: String?
        var playlistAnnotation: String?
        var playlistImage: String?
        var tracks: [Track] = []

        private var stack: [String] = []
        private var current: Track?
        private var text = ""
        /** Inside <extension> or <attribution>: application-specific content to ignore. */
        private var ignoreDepth = 0

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let name = OpenShareXMLSupport.localName(elementName)
            stack.append(name)
            text = ""
            if stack.count == 1 { rootName = name }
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

        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
            sawEntityDeclaration = true
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
            sawEntityDeclaration = true
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = OpenShareXMLSupport.localName(elementName)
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
                case "trackNum": current?.trackNum = value
                case "image": current?.image = value
                case "location": if !value.isEmpty { current?.locations.append(value) }
                case "identifier": if !value.isEmpty { current?.identifiers.append(value) }
                default: break
                }
            } else if name == "track", let track = current {
                tracks.append(track)
                current = nil
            } else if parent == "playlist", stack.count == 2 {
                switch name {
                case "title": playlistTitle = value
                case "annotation": playlistAnnotation = value
                case "image": playlistImage = value
                default: break
                }
            }
        }
    }
}
