import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/**
 * OpenShare's own XML vocabulary:
 *
 *     <openshare schemaVersion="1" generator="…" exportedAt="…">
 *       <playlist id="…" title="…">
 *         <description>…</description>
 *         <source provider="…" playlistID="…" url="…" storefront="…" ownerName="…"/>
 *         <artwork url="…" width="…" height="…"/>
 *         <createdAt>…</createdAt> <modifiedAt>…</modifiedAt>
 *         <tracks>
 *           <track id="…" position="0">
 *             <title>…</title>
 *             <artists><artist>…</artist></artists>
 *             <album releaseDate="…" upc="…">…</album>
 *             <durationMs/> <isrc/> <sourceID/> <sourceURL/> <releaseDate/> <explicit/>
 *             <recordingVersion>live remaster</recordingVersion>
 *             <discNumber/> <trackNumber/> <artwork url="…"/>
 *             <identifiers><identifier provider="…">…</identifier></identifiers>
 *           </track>
 *         </tracks>
 *       </playlist>
 *     </openshare>
 *
 * It carries everything except free-form metadata, the transfer record, and identifiers of artists
 * and albums. Text is written escaped (`& < > " '`, CR as a character reference); characters XML 1.0
 * cannot represent at all (C0 controls other than tab / LF / CR) are dropped.
 *
 * Reading uses `XMLParser` with external entity resolution off, and refuses any document that
 * declares entities, so neither external entities (XXE) nor expanding ones ("billion laughs") are
 * processed. A file may hold several `<playlist>` elements.
 */
package struct OpenShareXMLCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec {
    /** Creates the codec. */
    package init() {}

    package var format: OpenShareFileFormat { .xml }
    package var displayName: String { "Open Share XML" }
    package var fileExtensions: [String] { ["xml"] }
    package var mimeType: String { "application/xml" }
    package var typeIdentifier: String { "public.xml" }
    package var canEncode: Bool { true }
    package var canDecode: Bool { true }
    package var supportedFields: Set<OpenShareField> {
        Set(OpenShareField.allCases).subtracting([.playlistMetadata, .trackMetadata, .transferRecord])
    }

    package func detectionScore(data: Data, filename: String?) -> Int {
        let sample = OpenShareCodecSupport.sniffText(data, maxBytes: 8192)
        if sample.contains("<openshare") { return 95 }
        guard OpenShareCodecSupport.fileExtension(filename) == "xml", sample.first(where: { !$0.isWhitespace }) == "<" else { return 0 }
        return 25
    }

    // MARK: - Writing

    package func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String]) {
        let playlist = document.playlist
        let pretty = options.prettyPrinted
        let i1 = pretty ? "  " : "", i2 = pretty ? "    " : "", i3 = pretty ? "      " : "", i4 = pretty ? "        " : ""
        let i5 = pretty ? "          " : ""
        var lines: [String] = []
        lines.reserveCapacity(16 + playlist.tracks.count * 12)
        func attribute(_ name: String, _ value: String?) -> String {
            value.map { " \(name)=\"\(OpenShareXMLSupport.escape($0, attribute: true))\"" } ?? ""
        }
        func artwork(_ artwork: OpenShareArtwork, indent: String) -> String {
            "\(indent)<artwork\(attribute("url", artwork.url.absoluteString))\(attribute("width", artwork.width.map(String.init)))\(attribute("height", artwork.height.map(String.init)))/>"
        }

        lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        lines.append(
            "<openshare schemaVersion=\"\(OpenShareDocument.currentSchemaVersion)\"\(attribute("generator", document.generator))\(attribute("exportedAt", OpenShareCodecSupport.iso8601String(document.exportedAt)))>"
        )
        lines.append("\(i1)<playlist\(attribute("id", playlist.id))\(attribute("title", playlist.title))>")
        if let description = playlist.description { lines.append(i2 + OpenShareXMLSupport.element("description", description)) }
        let source = playlist.source
        lines.append(
            "\(i2)<source\(attribute("provider", source.provider.rawValue))\(attribute("playlistID", source.playlistID))\(attribute("url", source.url?.absoluteString))\(attribute("storefront", source.storefront))\(attribute("ownerName", source.ownerName))/>"
        )
        if let art = playlist.artwork { lines.append(artwork(art, indent: i2)) }
        if let created = playlist.createdAt { lines.append(i2 + OpenShareXMLSupport.element("createdAt", OpenShareCodecSupport.iso8601String(created))) }
        if let modified = playlist.modifiedAt { lines.append(i2 + OpenShareXMLSupport.element("modifiedAt", OpenShareCodecSupport.iso8601String(modified))) }
        lines.append("\(i2)<tracks>")
        for (index, track) in playlist.tracks.enumerated() {
            lines.append("\(i3)<track\(attribute("id", track.id)) position=\"\(index)\">")
            lines.append(i4 + OpenShareXMLSupport.element("title", track.title))
            if !track.artists.isEmpty {
                lines.append("\(i4)<artists>")
                for artist in track.artists { lines.append(i5 + OpenShareXMLSupport.element("artist", artist.name)) }
                lines.append("\(i4)</artists>")
            }
            if let album = track.album {
                lines.append("\(i4)<album\(attribute("releaseDate", album.releaseDate))\(attribute("upc", album.upc))>\(OpenShareXMLSupport.escape(album.title))</album>")
            }
            if let v = track.durationMs { lines.append("\(i4)<durationMs>\(v)</durationMs>") }
            if let v = track.isrc { lines.append(i4 + OpenShareXMLSupport.element("isrc", v)) }
            if let v = track.sourceID { lines.append(i4 + OpenShareXMLSupport.element("sourceID", v)) }
            if let v = track.sourceURL { lines.append(i4 + OpenShareXMLSupport.element("sourceURL", v.absoluteString)) }
            if let v = track.releaseDate { lines.append(i4 + OpenShareXMLSupport.element("releaseDate", v)) }
            if let v = track.isExplicit { lines.append("\(i4)<explicit>\(v ? "true" : "false")</explicit>") }
            if let v = track.recordingVersion {
                lines.append(i4 + OpenShareXMLSupport.element("recordingVersion", v.names.joined(separator: " ")))
            }
            if let v = track.discNumber { lines.append("\(i4)<discNumber>\(v)</discNumber>") }
            if let v = track.trackNumber { lines.append("\(i4)<trackNumber>\(v)</trackNumber>") }
            if let art = track.artwork { lines.append(artwork(art, indent: i4)) }
            if let identifiers = track.identifiers, !identifiers.isEmpty {
                lines.append("\(i4)<identifiers>")
                for identifier in identifiers {
                    lines.append("\(i5)<identifier\(attribute("provider", identifier.provider.rawValue))>\(OpenShareXMLSupport.escape(identifier.value))</identifier>")
                }
                lines.append("\(i4)</identifiers>")
            }
            lines.append("\(i3)</track>")
        }
        lines.append("\(i2)</tracks>")
        lines.append("\(i1)</playlist>")
        lines.append("</openshare>")
        let text = lines.joined(separator: pretty ? "\n" : "") + (pretty ? "\n" : "")
        return (Data(text.utf8), 0, lossPreview(for: document).notes)
    }

    package func lossPreview(for document: OpenShareDocument) -> (omittedTrackCount: Int, notes: [String]) {
        var notes: [String] = []
        let tracks = document.playlist.tracks
        if tracks.contains(where: { track in
            track.artists.contains { $0.identifiers?.isEmpty == false }
                || track.album?.identifiers?.isEmpty == false || track.album?.artists?.isEmpty == false
        }) {
            notes.append("Open Share XML keeps artist names and the album's title, date and UPC, but not artist or album identifiers or album artists.")
        }
        return (0, notes)
    }

    // MARK: - Reading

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
        guard collector.sawRoot else {
            throw OpenShareError.malformedFile(
                collector.rootName != nil ? "it isn't an Open Share XML playlist (its root element isn't <openshare>)." : "the XML is malformed."
            )
        }
        guard parsed else {
            let line = parser.lineNumber
            throw OpenShareError.malformedFile(line > 0 ? "the XML is malformed near line \(line)." : "the XML is malformed.")
        }
        guard !collector.playlists.isEmpty else {
            throw OpenShareError.malformedFile("it has no <playlist> element.")
        }
        var warnings: [String] = []
        if let version = collector.schemaVersion, version > OpenShareDocument.currentSchemaVersion {
            warnings.append(
                "This document uses schema version \(version); this version of Open Share understands up to \(OpenShareDocument.currentSchemaVersion). Newer fields were ignored."
            )
        }
        if collector.untitledTracks > 0 {
            warnings.append("Skipped \(collector.untitledTracks) track\(collector.untitledTracks == 1 ? "" : "s") without a title.")
        }
        if collector.droppedURLs > 0 {
            warnings.append("Ignored \(collector.droppedURLs) link\(collector.droppedURLs == 1 ? "" : "s") that aren't http or https.")
        }
        let documents = collector.playlists.map { playlist -> OpenShareDocument in
            var document = OpenShareDocument(playlist: playlist.renumbered(), generator: collector.generator)
            if let exported = collector.exportedAt { document.exportedAt = exported }
            return document
        }
        return OpenShareDecodedFile(format: .xml, documents: documents, warnings: warnings)
    }

    private static let versionFlags: [String: OpenShareRecordingVersion] = {
        var map: [String: OpenShareRecordingVersion] = [:]
        for bit in 0..<14 {
            let flag = OpenShareRecordingVersion(rawValue: 1 << bit)
            if let name = flag.names.first { map[name.lowercased()] = flag }
        }
        return map
    }()

    private final class Collector: NSObject, XMLParserDelegate {
        var sawRoot = false
        var rootName: String?
        var sawEntityDeclaration = false
        var schemaVersion: Int?
        var generator: String?
        var exportedAt: Date?
        var playlists: [OpenSharePlaylist] = []
        var untitledTracks = 0
        var droppedURLs = 0

        private var stack: [String] = []
        private var text = ""
        private var playlist: OpenSharePlaylist?
        private var track: OpenShareTrack?
        private var trackHasTitle = false
        private var albumAttributes: [String: String] = [:]
        private var identifierProvider: String?
        private var usedTrackIDs = Set<String>()

        private func url(_ raw: String?) -> URL? {
            guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            guard let url = OpenShareCodecSupport.httpURL(raw) else {
                droppedURLs += 1
                return nil
            }
            return url
        }

        private func artwork(_ attributes: [String: String]) -> OpenShareArtwork? {
            guard let url = url(attributes["url"]) else { return nil }
            return OpenShareArtwork(url: url, width: attributes["width"].flatMap { Int($0) }, height: attributes["height"].flatMap { Int($0) })
        }

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let name = OpenShareXMLSupport.localName(elementName)
            stack.append(name)
            text = ""
            let depth = stack.count
            if depth == 1 {
                rootName = name
                guard name == "openshare" else {
                    parser.abortParsing()
                    return
                }
                sawRoot = true
                schemaVersion = attributeDict["schemaVersion"].flatMap { Int($0) }
                generator = attributeDict["generator"]
                exportedAt = attributeDict["exportedAt"].flatMap(OpenShareCodecSupport.parseISO8601)
                return
            }
            let parent = stack[depth - 2]
            switch (parent, name) {
            case ("openshare", "playlist") where depth == 2:
                let provider = OpenShareSource(provider: .file)
                var created = OpenSharePlaylist(title: attributeDict["title"] ?? "", source: provider)
                if let id = attributeDict["id"], !id.isEmpty { created.id = id }
                playlist = created
                usedTrackIDs.removeAll(keepingCapacity: true)
            case ("playlist", "source") where depth == 3:
                var source = OpenShareSource(provider: .file)
                if let provider = attributeDict["provider"], !provider.isEmpty { source.provider = OpenShareProviderID(provider) }
                source.playlistID = attributeDict["playlistID"]
                source.url = url(attributeDict["url"])
                source.storefront = attributeDict["storefront"]
                source.ownerName = attributeDict["ownerName"]
                playlist?.source = source
            case ("playlist", "artwork") where depth == 3:
                playlist?.artwork = artwork(attributeDict)
            case ("tracks", "track") where depth == 4 && playlist != nil:
                var created = OpenShareTrack(title: "")
                if let id = attributeDict["id"], !id.isEmpty, usedTrackIDs.insert(id).inserted { created.id = id }
                track = created
                trackHasTitle = false
            case ("track", "album") where track != nil:
                albumAttributes = attributeDict
            case ("track", "artwork") where track != nil:
                track?.artwork = artwork(attributeDict)
            case ("identifiers", "identifier") where track != nil:
                identifierProvider = attributeDict["provider"]
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            text += String(decoding: CDATABlock, as: UTF8.self)
        }

        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
            sawEntityDeclaration = true
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
            sawEntityDeclaration = true
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, foundUnparsedEntityDeclarationWithName name: String, publicID: String?, systemID: String?, notationName: String?) {
            sawEntityDeclaration = true
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
            sawEntityDeclaration = true
            parser.abortParsing()
            return nil
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = OpenShareXMLSupport.localName(elementName)
            let value = text
            let depth = stack.count
            let parent = depth >= 2 ? stack[depth - 2] : ""
            defer {
                if !stack.isEmpty { stack.removeLast() }
                text = ""
            }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)

            if track != nil {
                switch (parent, name) {
                case ("track", "title"):
                    track?.title = value
                    trackHasTitle = !trimmed.isEmpty
                case ("artists", "artist"):
                    if !trimmed.isEmpty { track?.artists.append(OpenShareArtist(name: value)) }
                case ("track", "album"):
                    if !trimmed.isEmpty {
                        track?.album = OpenShareAlbum(title: value, releaseDate: albumAttributes["releaseDate"], upc: albumAttributes["upc"])
                    }
                    albumAttributes = [:]
                case ("track", "durationMs"):
                    if let ms = Int64(trimmed), ms >= 0 { track?.durationMs = ms }
                case ("track", "isrc"):
                    track?.isrc = OpenShareCodecSupport.normalizedISRC(trimmed)
                case ("track", "sourceID"):
                    if !trimmed.isEmpty { track?.sourceID = value }
                case ("track", "sourceURL"):
                    track?.sourceURL = url(trimmed)
                case ("track", "releaseDate"):
                    if !trimmed.isEmpty { track?.releaseDate = trimmed }
                case ("track", "explicit"):
                    track?.isExplicit = OpenShareCodecSupport.bool(trimmed)
                case ("track", "recordingVersion"):
                    var flags = OpenShareRecordingVersion()
                    for word in trimmed.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" || $0 == "\t" }) {
                        if let flag = OpenShareXMLCodec.versionFlags[word.lowercased()] { flags.insert(flag) }
                    }
                    track?.recordingVersion = flags
                case ("track", "discNumber"):
                    track?.discNumber = Int(trimmed)
                case ("track", "trackNumber"):
                    track?.trackNumber = Int(trimmed)
                case ("identifiers", "identifier"):
                    if !trimmed.isEmpty, let provider = identifierProvider, !provider.isEmpty {
                        var identifiers = track?.identifiers ?? []
                        identifiers.append(OpenShareIdentifier(provider: OpenShareProviderID(provider), value: value))
                        track?.identifiers = identifiers
                    }
                    identifierProvider = nil
                case ("tracks", "track"):
                    if let finished = track, trackHasTitle {
                        playlist?.tracks.append(finished)
                    } else {
                        untitledTracks += 1
                    }
                    track = nil
                default:
                    break
                }
                return
            }
            guard playlist != nil else { return }
            switch (parent, name) {
            case ("playlist", "title") where depth == 3:
                // An element form of the title attribute, for hand-written files.
                if playlist?.title.isEmpty == true { playlist?.title = trimmed }
            case ("playlist", "description") where depth == 3:
                if !trimmed.isEmpty { playlist?.description = value }
            case ("playlist", "createdAt") where depth == 3:
                playlist?.createdAt = OpenShareCodecSupport.parseISO8601(trimmed)
            case ("playlist", "modifiedAt") where depth == 3:
                playlist?.modifiedAt = OpenShareCodecSupport.parseISO8601(trimmed)
            case ("openshare", "playlist") where depth == 2:
                if let finished = playlist { playlists.append(finished) }
                playlist = nil
            default:
                break
            }
        }
    }
}
