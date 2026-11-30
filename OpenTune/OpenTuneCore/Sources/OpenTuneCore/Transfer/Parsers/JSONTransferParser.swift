import Foundation

/**
 * Generic JSON playlists: an array of track objects, `{name, tracks: [...]}`,
 * `{playlists: [...]}` (including OpenTune's own export), or an array of
 * playlist objects. Track objects are read by common key names (title / name /
 * track / song, artist / artists[], album, duration / duration_ms, isrc,
 * id / uri / url) and Spotify Web API–style nesting (`{track: {name, artists:
 * [{name}], album: {name}, external_ids: {isrc}}}`).
 */
public struct JSONTransferParser: TransferFileParser {
    public init() {}

    public var format: TransferFileFormat { .json }

    public func detectionScore(data: Data, filename: String?) -> Int {
        let ext = TransferParseSupport.fileExtension(filename)
        let sample = TransferParseSupport.sniffText(data, maxBytes: 1024)
        let first = sample.first { !$0.isWhitespace }
        let looksJSON = first == "{" || first == "["
        if ext == "json" { return looksJSON ? 60 : 30 }
        return looksJSON ? 50 : 0
    }

    public func parse(_ data: Data, filename: String?, csvMapping: CSVColumnMapping?) throws -> ParsedImport {
        if Int64(data.count) > TransferLimits.maxFileBytes { throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxFileBytes) }
        let text = try TransferParseSupport.decodeText(data)
        guard let json = JSON.parse(Data(text.utf8)) else { throw TransferError.malformedFile("the JSON is malformed.") }
        let fallback = TransferParseSupport.playlistName(fromFilename: filename)
        var warnings: [String] = []
        var skipped = 0
        var drafts: [DraftPlaylist] = []

        func playlist(_ obj: JSON, defaultName: String) -> DraftPlaylist? {
            guard let items = Self.trackArray(obj) else { return nil }
            let name = TransferParseSupport.trimmed(obj.s("name") ?? obj.s("title") ?? obj.s("playlistName")) ?? defaultName
            let description = TransferParseSupport.trimmed(obj.s("description") ?? obj.s("annotation"))
            var tracks: [DraftTrack] = []
            for item in items {
                if let t = Self.track(item) { tracks.append(t) } else { skipped += 1 }
            }
            return DraftPlaylist(name: name, description: description, tracks: tracks)
        }

        switch json {
        case let .array(items):
            if items.contains(where: { Self.trackArray($0) != nil }) {
                for (i, item) in items.enumerated() {
                    if let p = playlist(item, defaultName: items.count == 1 ? fallback : "\(fallback) \(i + 1)") { drafts.append(p) }
                }
            } else {
                var tracks: [DraftTrack] = []
                for item in items {
                    if let t = Self.track(item) { tracks.append(t) } else { skipped += 1 }
                }
                drafts.append(DraftPlaylist(name: fallback, tracks: tracks))
            }
        case .object:
            if let lists = json.a("playlists") {
                for (i, item) in lists.enumerated() {
                    if let p = playlist(item, defaultName: lists.count == 1 ? fallback : "\(fallback) \(i + 1)") { drafts.append(p) }
                }
            } else if let p = playlist(json, defaultName: fallback) {
                drafts.append(p)
            } else if let t = Self.track(json) {
                drafts.append(DraftPlaylist(name: fallback, tracks: [t]))
            } else {
                throw TransferError.unsupportedFormat("This JSON file doesn't contain a recognizable playlist or track list.")
            }
        default:
            throw TransferError.unsupportedFormat("This JSON file doesn't contain a recognizable playlist or track list.")
        }
        if skipped > 0 { warnings.append("Skipped \(skipped) entr\(skipped == 1 ? "y" : "ies") without a track title.") }
        return TransferImportAssembler.assemble(drafts, format: .json, providerID: .file, warnings: warnings)
    }

    /** The track list of a playlist-shaped object. */
    static func trackArray(_ obj: JSON) -> [JSON]? {
        for key in ["tracks", "items", "songs", "trackList", "entries"] {
            if let a = obj.a(key) { return a }
            // Spotify Web API pages: {"tracks": {"items": [...]}}.
            if let page = obj.o(key), let a = page.a("items") { return a }
        }
        return nil
    }

    static func firstString(_ obj: JSON, _ keys: [String]) -> String? {
        for key in keys {
            guard let v = obj[key] else { continue }
            switch v {
            case let .string(s): if let t = TransferParseSupport.trimmed(s) { return t }
            case .number: if let s = v.stringValue { return s }
            default: continue
            }
        }
        return nil
    }

    static func track(_ raw: JSON) -> DraftTrack? {
        if case let .string(line) = raw {
            return TextTransferParser.parseLine(Substring(line))
        }
        guard case .object = raw else { return nil }
        // {"track": {...}} wrappers (Spotify API playlist items, saved tracks).
        if let inner = raw.o("track") { return track(inner) }

        guard let title = firstString(raw, ["title", "name", "trackName", "track_name", "track", "song", "songName", "song_name", "trackTitle"])
        else { return nil }

        var artists: [String] = []
        if let list = raw.a("artists") ?? raw.a("artist") {
            for a in list {
                if case let .string(s) = a, let t = TransferParseSupport.trimmed(s) { artists.append(t) }
                else if let n = firstString(a, ["name", "artistName"]) { artists.append(n) }
            }
        } else if let a = raw.o("artist"), let n = firstString(a, ["name"]) {
            artists = [n]
        } else if let s = firstString(raw, ["artist", "artistName", "artist_name", "artists", "creator", "performer", "albumArtist"]) {
            artists = [s]
        }

        var album: String?
        if let a = raw.o("album") { album = firstString(a, ["name", "title"]) } else {
            album = firstString(raw, ["album", "albumName", "album_name", "albumTitle"])
        }

        var duration: Int64?
        if let ms = raw["durationMs"]?.doubleValue ?? raw["duration_ms"]?.doubleValue ?? raw["durationMS"]?.doubleValue ?? raw["lengthMs"]?.doubleValue {
            duration = TransferParseSupport.durationMs(number: ms, unit: .milliseconds)
        } else if let secs = raw["durationSeconds"]?.doubleValue ?? raw["duration_seconds"]?.doubleValue {
            duration = TransferParseSupport.durationMs(number: secs, unit: .seconds)
        } else if let v = raw["duration"] ?? raw["length"] ?? raw["time"] {
            if case let .number(n) = v { duration = TransferParseSupport.durationMs(number: n) } else { duration = TransferParseSupport.durationMs(v.stringValue) }
        }

        let isrc = firstString(raw, ["isrc", "ISRC"]) ?? raw.o("external_ids").flatMap { firstString($0, ["isrc"]) }
            ?? raw.o("externalIds").flatMap { firstString($0, ["isrc"]) }

        var ids = TrackIdentifiers(isrc: isrc)
        var sourceID: String?
        if let yt = firstString(raw, ["youtubeMusicVideoId", "videoId", "youtubeId", "youtubeVideoId"]), TransferParseSupport.isYouTubeVideoID(yt) {
            ids.providerIds[FileImportIdentifierKey.youtubeMusic] = yt
            ids.sourceURL = "https://music.youtube.com/watch?v=\(yt)"
            sourceID = "yt:\(yt)"
        }
        for key in ["uri", "trackUri", "spotifyUri", "spotify_uri", "url", "link", "href", "spotifyId", "appleMusicId", "id"] {
            guard let value = firstString(raw, [key]) else { continue }
            let parsed = TransferParseSupport.identifiers(fromSourceValue: value, headerHint: key)
            ids.providerIds.merge(parsed.providerIds) { a, _ in a }
            if ids.sourceURL == nil { ids.sourceURL = parsed.sourceURL }
            if sourceID == nil { sourceID = value }
        }
        if let external = raw.o("external_urls"), let spotify = external.s("spotify"),
           let id = TransferParseSupport.spotifyTrackID(spotify) {
            ids.providerIds[FileImportIdentifierKey.spotify] = id
            if ids.sourceURL == nil { ids.sourceURL = spotify }
        }

        let release = firstString(raw, ["releaseDate", "release_date", "year", "releaseYear"])
            ?? raw.o("album").flatMap { firstString($0, ["release_date", "releaseDate"]) }
        let explicit = raw["explicit"]?.boolValue ?? raw["isExplicit"]?.boolValue

        var local: String?
        var remote: String?
        if let location = firstString(raw, ["location", "path", "file", "localPath"]) {
            let lower = location.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") { remote = location } else if lower.hasPrefix("file:") {
                local = URL(string: location)?.path ?? location
            } else { local = location }
        }
        return DraftTrack(
            title: title, artists: artists, album: album, durationMs: duration, releaseDate: release, isExplicit: explicit,
            identifiers: ids, localFilePath: local, remoteURL: remote, sourceID: sourceID
        )
    }
}
