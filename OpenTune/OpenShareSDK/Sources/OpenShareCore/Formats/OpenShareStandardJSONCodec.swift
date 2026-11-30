import Foundation

/**
 * "Standard JSON": a simple, tool-friendly playlist shape.
 *
 *     { "name": …, "description": …, "source": "spotify",
 *       "tracks": [ { "title", "artists": […], "album", "durationMs", "isrc", "explicit", "releaseDate",
 *                     "trackNumber", "discNumber", "url", "id" } ] }
 *
 * `id` is the source provider's track identifier and `url` the track's source URL; absent values
 * are omitted, never written as placeholders.
 *
 * Reading is tolerant: that shape, a bare array of track objects (or of "Artist - Title" strings),
 * `{"playlists": […]}` or an array of playlist objects, common key variants (`name` / `title` /
 * `trackName` / `track_name`; `artist` / `artists` / `artistName` / `artist_name` as a string, an
 * array of strings or of `{name}`; `album` / `albumName`; `duration` / `duration_ms` / `durationMs`
 * / seconds; `isrc`), and Spotify Web API–style nesting (`{"track": {…}}`, `album: {name}`,
 * `external_ids: {isrc}`). A `.json` file that is really an OpenShare document is handed to the
 * OpenShare codec.
 */
package struct OpenShareStandardJSONCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec {
    /** Creates the codec. */
    package init() {}

    package var format: OpenShareFileFormat { .json }
    package var displayName: String { "JSON" }
    package var fileExtensions: [String] { ["json"] }
    package var mimeType: String { "application/json" }
    package var typeIdentifier: String { "public.json" }
    package var canEncode: Bool { true }
    package var canDecode: Bool { true }
    package var supportedFields: Set<OpenShareField> {
        [
            .playlistTitle, .playlistDescription, .playlistSource, .trackTitle, .trackArtists, .trackAlbum, .trackDuration,
            .trackISRC, .trackSourceID, .trackSourceURL, .trackReleaseDate, .trackExplicit, .trackDiscNumber, .trackNumber,
        ]
    }

    package func detectionScore(data: Data, filename: String?) -> Int {
        let ext = OpenShareCodecSupport.fileExtension(filename)
        let sample = OpenShareCodecSupport.sniffText(data, maxBytes: 1024)
        let first = sample.first { !$0.isWhitespace }
        let looksJSON = first == "{" || first == "["
        if ext == "json" { return looksJSON ? 60 : 20 }
        return looksJSON ? 50 : 0
    }

    // MARK: - Writing

    private struct PlaylistOut: Encodable {
        var name: String
        var description: String?
        var source: String?
        var tracks: [TrackOut]
    }

    private struct TrackOut: Encodable {
        var title: String
        var artists: [String]
        var album: String?
        var durationMs: Int64?
        var isrc: String?
        var explicit: Bool?
        var releaseDate: String?
        var trackNumber: Int?
        var discNumber: Int?
        var url: String?
        var id: String?
    }

    package func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String]) {
        let playlist = document.playlist
        let out = PlaylistOut(
            name: playlist.title, description: playlist.description,
            source: playlist.source.provider == .file ? nil : playlist.source.provider.rawValue,
            tracks: playlist.tracks.map { track in
                TrackOut(
                    title: track.title, artists: track.artists.map(\.name), album: track.album?.title, durationMs: track.durationMs,
                    isrc: track.isrc, explicit: track.isExplicit, releaseDate: track.releaseDate, trackNumber: track.trackNumber,
                    discNumber: track.discNumber, url: track.sourceURL?.absoluteString, id: track.sourceID
                )
            }
        )
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if options.prettyPrinted { formatting.insert(.prettyPrinted) }
        encoder.outputFormatting = formatting
        do {
            return (try encoder.encode(out), 0, lossPreview(for: document).notes)
        } catch {
            throw OpenShareError.unsupportedFormat("The playlist couldn't be written as JSON.")
        }
    }

    package func lossPreview(for document: OpenShareDocument) -> (omittedTrackCount: Int, notes: [String]) {
        let source = document.playlist.source
        var notes: [String] = []
        if source.playlistID != nil || source.url != nil || source.storefront != nil || source.ownerName != nil {
            notes.append("Only the source's provider name is written; its playlist id, link, storefront and owner are not.")
        }
        return (0, notes)
    }

    // MARK: - Reading

    /** Parses JSON text in any encoding the text decoder knows; throws `malformedFile` when it isn't JSON. */
    static func parseJSON(_ data: Data) throws -> Any {
        var json = data
        if let first = data.first, first == 0xEF || first == 0xFF || first == 0xFE || first == 0x00,
           let text = OpenShareTextDecoding.decode(data)?.text {
            json = Data(text.utf8)
        }
        do {
            return try JSONSerialization.jsonObject(with: json, options: [.fragmentsAllowed])
        } catch {
            throw OpenShareError.malformedFile("it isn't valid JSON (it may be truncated or damaged).")
        }
    }

    package func decode(_ data: Data, filename: String?, options: OpenShareDecodingOptions) throws -> OpenShareDecodedFile {
        let json = try Self.parseJSON(data)
        if let object = json as? [String: Any], object["format"] as? String == OpenShareDocument.formatName, object["playlist"] != nil {
            // An OpenShare document saved with a .json name.
            return try OpenShareJSONDocumentCodec().decode(data, filename: filename, options: options)
        }
        let fallback = OpenShareCodecSupport.playlistTitle(fromFilename: filename)
        var skipped = 0
        var ambiguous = 0
        var playlists: [OpenSharePlaylist] = []
        let unrecognized = OpenShareError.malformedFile("it doesn't contain a recognizable playlist or track list.")

        func tracks(_ items: [Any]) -> [OpenShareTrack] {
            var out: [OpenShareTrack] = []
            out.reserveCapacity(items.count)
            for item in items {
                if let parsed = Self.track(item) {
                    out.append(parsed.track)
                    if parsed.ambiguous { ambiguous += 1 }
                } else {
                    skipped += 1
                }
            }
            return out
        }
        func playlist(_ raw: Any, defaultTitle: String) -> OpenSharePlaylist? {
            guard let object = raw as? [String: Any], let items = Self.trackArray(object) else { return nil }
            var source = OpenShareSource(provider: .file)
            if let provider = OpenShareCodecSupport.trimmed(object["source"] as? String ?? object["provider"] as? String) {
                source.provider = OpenShareProviderID(provider)
            }
            return OpenSharePlaylist(
                title: Self.firstString(object, ["name", "title", "playlistName", "playlist_name"]) ?? defaultTitle,
                description: Self.firstString(object, ["description", "annotation"]),
                source: source, tracks: tracks(items)
            )
        }

        if let items = json as? [Any] {
            if items.contains(where: { ($0 as? [String: Any]).flatMap(Self.trackArray) != nil }) {
                for item in items {
                    if let p = playlist(item, defaultTitle: items.count == 1 ? fallback : "") { playlists.append(p) } else { skipped += 1 }
                }
            } else {
                playlists.append(OpenSharePlaylist(title: fallback, source: OpenShareSource(provider: .file), tracks: tracks(items)))
            }
        } else if let object = json as? [String: Any] {
            if let lists = object["playlists"] as? [Any] {
                for item in lists {
                    if let p = playlist(item, defaultTitle: lists.count == 1 ? fallback : "") { playlists.append(p) } else { skipped += 1 }
                }
            } else if let p = playlist(object, defaultTitle: fallback) {
                playlists.append(p)
            } else if let single = Self.track(object) {
                playlists.append(OpenSharePlaylist(title: fallback, source: OpenShareSource(provider: .file), tracks: [single.track]))
            } else {
                throw unrecognized
            }
        } else {
            throw unrecognized
        }

        var warnings: [String] = []
        if skipped > 0 { warnings.append("Skipped \(skipped) entr\(skipped == 1 ? "y" : "ies") without a track title.") }
        if ambiguous > 0 {
            warnings.append("\(ambiguous) text entr\(ambiguous == 1 ? "y" : "ies") could be “Artist - Title” or “Title - Artist” and \(ambiguous == 1 ? "was" : "were") read as “Artist - Title”.")
        }
        return OpenShareDecodedFile(format: .json, documents: playlists.map(OpenShareCodecSupport.document), warnings: warnings)
    }

    /** The track list of a playlist-shaped object. */
    static func trackArray(_ object: [String: Any]) -> [Any]? {
        for key in ["tracks", "items", "songs", "trackList", "entries"] {
            if let array = object[key] as? [Any] { return array }
            // Spotify Web API pages: {"tracks": {"items": [...]}}.
            if let page = object[key] as? [String: Any], let array = page["items"] as? [Any] { return array }
        }
        return nil
    }

    /** The first of [keys] holding a non-empty string or a number (as text). */
    static func firstString(_ object: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            guard let value = object[key] else { continue }
            if let s = value as? String {
                if let t = OpenShareCodecSupport.trimmed(s) { return t }
            } else if let n = value as? NSNumber, !OpenShareCodecSupport.isJSONBoolean(value) {
                return n.stringValue
            }
        }
        return nil
    }

    private static func number(_ object: [String: Any], _ keys: [String]) -> Double? {
        for key in keys {
            guard let value = object[key] else { continue }
            if let n = value as? NSNumber, !OpenShareCodecSupport.isJSONBoolean(value) { return n.doubleValue }
            if let s = value as? String, let d = Double(s.trimmingCharacters(in: .whitespaces)) { return d }
        }
        return nil
    }

    private static func boolean(_ object: [String: Any], _ keys: [String]) -> Bool? {
        for key in keys {
            guard let value = object[key] else { continue }
            if OpenShareCodecSupport.isJSONBoolean(value), let n = value as? NSNumber { return n.boolValue }
            if let s = value as? String, let b = OpenShareCodecSupport.bool(s) { return b }
        }
        return nil
    }

    private static func positiveInt(_ object: [String: Any], _ keys: [String]) -> Int? {
        guard let value = number(object, keys), value >= 1, value < 1_000_000, value == value.rounded() else { return nil }
        return Int(value)
    }

    /** One array element → a track; nil when it has no title. Strings are read as plain-text lines. */
    static func track(_ raw: Any) -> (track: OpenShareTrack, ambiguous: Bool)? {
        if let line = raw as? String {
            return OpenSharePlainTextCodec.parseLine(Substring(line))
        }
        guard let object = raw as? [String: Any] else { return nil }
        // {"track": {...}} wrappers (Spotify Web API playlist items, saved tracks).
        if let inner = object["track"] as? [String: Any] { return track(inner) }

        guard let title = firstString(object, ["title", "name", "trackName", "track_name", "track", "song", "songName", "song_name", "trackTitle"])
        else { return nil }

        var artists: [String] = []
        if let list = (object["artists"] as? [Any]) ?? (object["artist"] as? [Any]) {
            for element in list {
                if let s = element as? String {
                    if let t = OpenShareCodecSupport.trimmed(s) { artists.append(t) }
                } else if let o = element as? [String: Any], let n = firstString(o, ["name", "artistName"]) {
                    artists.append(n)
                }
            }
        } else if let o = object["artist"] as? [String: Any], let n = firstString(o, ["name"]) {
            artists = [n]
        } else if let s = firstString(object, ["artist", "artistName", "artist_name", "artists", "creator", "performer", "albumArtist"]) {
            artists = [s]
        }

        var album: OpenShareAlbum?
        if let o = object["album"] as? [String: Any] {
            album = firstString(o, ["name", "title"]).map { OpenShareAlbum(title: $0) }
        } else {
            album = firstString(object, ["album", "albumName", "album_name", "albumTitle"]).map { OpenShareAlbum(title: $0) }
        }

        var duration: Int64?
        if let ms = number(object, ["durationMs", "duration_ms", "durationMS", "lengthMs"]) {
            duration = OpenShareCodecSupport.durationMs(number: ms, unit: .milliseconds)
        } else if let seconds = number(object, ["durationSeconds", "duration_seconds", "seconds"]) {
            duration = OpenShareCodecSupport.durationMs(number: seconds, unit: .seconds)
        } else if let value = object["duration"] ?? object["length"] ?? object["time"] {
            if let n = value as? NSNumber, !OpenShareCodecSupport.isJSONBoolean(value) {
                duration = OpenShareCodecSupport.durationMs(number: n.doubleValue)
            } else {
                duration = OpenShareCodecSupport.durationMs(value as? String)
            }
        }

        let isrc = firstString(object, ["isrc", "ISRC"])
            ?? (object["external_ids"] as? [String: Any]).flatMap { firstString($0, ["isrc"]) }
            ?? (object["externalIds"] as? [String: Any]).flatMap { firstString($0, ["isrc"]) }

        var sourceID = firstString(object, ["id", "sourceID", "sourceId", "source_id", "uri", "trackUri", "spotifyUri", "spotify_uri"])
        var sourceURL = OpenShareCodecSupport.httpURL(firstString(object, ["url", "sourceURL", "sourceUrl", "source_url", "link", "href"]))
        if sourceURL == nil, let external = object["external_urls"] as? [String: Any] {
            sourceURL = OpenShareCodecSupport.httpURL(external["spotify"] as? String)
        }
        if let id = sourceID {
            if let spotify = OpenShareCodecSupport.spotifyTrackID(id) {
                if sourceURL == nil { sourceURL = OpenShareCodecSupport.spotifyTrackURL(id: spotify) }
            } else if let url = OpenShareCodecSupport.httpURL(id) {
                if sourceURL == nil { sourceURL = url }
                sourceID = nil
            }
        }

        let release = firstString(object, ["releaseDate", "release_date", "year", "releaseYear"])
            ?? (object["album"] as? [String: Any]).flatMap { firstString($0, ["release_date", "releaseDate"]) }

        let result = OpenShareTrack(
            title: title, artists: artists.map { OpenShareArtist(name: $0) }, album: album, durationMs: duration,
            isrc: OpenShareCodecSupport.normalizedISRC(isrc), sourceID: sourceID, sourceURL: sourceURL, releaseDate: release,
            isExplicit: boolean(object, ["explicit", "isExplicit", "is_explicit"]),
            discNumber: positiveInt(object, ["discNumber", "disc_number", "disc"]),
            trackNumber: positiveInt(object, ["trackNumber", "track_number"])
        )
        return (result, false)
    }
}
