import Foundation

/**
 * Spotify "Account data" exports (Privacy settings → Download your data):
 * `my_spotify_data.zip`, or the JSON files from it.
 *
 * - `Playlist1.json`, `Playlist2.json`, … — `{"playlists": [{"name",
 *   "lastModifiedDate", "description", "numberOfFollowers", "collaborators",
 *   "items": [{"track": {"trackName", "artistName", "albumName", "trackUri"},
 *   "episode", "audiobook", "localTrack", "addedDate"}]}]}`. Episodes,
 *   audiobooks and local tracks can't be matched and are skipped with a warning.
 * - `YourLibrary.json` — `{"tracks": [{"artist", "album", "track", "uri"}],
 *   "albums": [{"artist", "album", "uri"}], "shows", "episodes", "artists", …}`.
 *   Saved tracks become a "Liked Songs" collection; saved albums only list the
 *   album, not its tracks, so they're reported and skipped.
 * - Streaming history (`StreamingHistory*.json`, `Streaming_History_*.json`,
 *   `endsong_*.json`) is listening history, not playlists, and is ignored.
 */
public struct SpotifyExportTransferParser: TransferFileParser {
    public init() {}

    public var format: TransferFileFormat { .spotifyExport }

    public func detectionScore(data: Data, filename: String?) -> Int {
        if TransferZipArchive.isZip(data) {
            guard let archive = try? TransferZipArchive(data: data) else { return 60 }
            return archive.entries.contains { Self.relevantKind(ofFileNamed: $0.basename) != nil } ? 100 : 5
        }
        let name = filename.map { ($0 as NSString).lastPathComponent } ?? ""
        let sample = TransferParseSupport.sniffText(data, maxBytes: 64 * 1024)
        let first = sample.first { !$0.isWhitespace }
        guard first == "{" || first == "[" else { return 0 }
        if Self.relevantKind(ofFileNamed: name) != nil { return 88 }
        if Self.isStreamingHistoryName(name) { return 85 }
        if sample.contains("\"playlists\""), sample.contains("\"trackName\""), sample.contains("\"items\"") { return 90 }
        if sample.contains("\"tracks\""), sample.contains("spotify:track:"), sample.contains("\"track\""),
           sample.contains("\"artist\""), !sample.contains("\"trackName\"") { return 85 }
        if first == "[", sample.contains("\"msPlayed\"") || sample.contains("\"ms_played\"") { return 85 }
        return 0
    }

    public func parse(_ data: Data, filename: String?, csvMapping: CSVColumnMapping?) throws -> ParsedImport {
        if TransferZipArchive.isZip(data) {
            return try parseArchive(data)
        }
        if Int64(data.count) > TransferLimits.maxFileBytes { throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxFileBytes) }
        let name = filename.map { ($0 as NSString).lastPathComponent } ?? "Playlist1.json"
        guard let json = JSON.parse(data) else { throw TransferError.malformedFile("the JSON is malformed.") }
        if Self.isStreamingHistoryName(name) || Self.isStreamingHistory(json) {
            throw TransferError.unsupportedFormat(
                "This is Spotify listening history, not a playlist. Import Playlist1.json or YourLibrary.json, or the whole my_spotify_data.zip."
            )
        }
        return try parse(files: [(name: name, json: json)], notes: [])
    }

    /** Reads every Playlist*.json and YourLibrary.json in an export archive, wherever they sit in it. */
    public func parseArchive(_ data: Data) throws -> ParsedImport {
        let archive = try TransferZipArchive(data: data)
        let historyCount = archive.entries.filter { !$0.isDirectory && Self.isStreamingHistoryName($0.basename) }.count
        let extracted = try archive.extractEntries { Self.relevantKind(ofFileNamed: $0.basename) != nil }
        guard !extracted.isEmpty else {
            throw TransferError.unsupportedFormat(
                "This archive doesn't contain Spotify playlist files (Playlist1.json or YourLibrary.json). Spotify sends them in the “Account data” download."
            )
        }
        var notes: [String] = []
        if historyCount > 0 {
            notes.append("Ignored \(historyCount) streaming-history file\(historyCount == 1 ? "" : "s"): it's listening history, not playlists.")
        }
        var files: [(name: String, json: JSON)] = []
        for (entry, bytes) in extracted {
            guard let json = JSON.parse(bytes) else {
                notes.append("Skipped “\(entry.basename)”: its JSON is malformed.")
                continue
            }
            files.append((entry.basename, json))
        }
        return try parse(files: files, notes: notes)
    }

    enum FileKind { case playlists(Int), library }

    /** Playlist.json / PlaylistN.json / YourLibrary.json, case-insensitively. */
    static func relevantKind(ofFileNamed name: String) -> FileKind? {
        let lower = name.lowercased()
        if lower == "yourlibrary.json" { return .library }
        guard lower.hasPrefix("playlist"), lower.hasSuffix(".json") else { return nil }
        let middle = lower.dropFirst("playlist".count).dropLast(".json".count)
        if middle.isEmpty { return .playlists(0) }
        guard middle.allSatisfy(\.isNumber), let n = Int(middle) else { return nil }
        return .playlists(n)
    }

    static func isStreamingHistoryName(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower.hasSuffix(".json") else { return false }
        return lower.hasPrefix("streaminghistory") || lower.hasPrefix("streaming_history") || lower.hasPrefix("endsong")
    }

    static func isStreamingHistory(_ json: JSON) -> Bool {
        guard let first = json.arrayValue?.first else { return false }
        return first["msPlayed"] != nil || first["ms_played"] != nil || first["endTime"] != nil || first["ts"] != nil
    }

    func parse(files: [(name: String, json: JSON)], notes: [String]) throws -> ParsedImport {
        var warnings = notes
        var library: [DraftPlaylist] = []
        var playlistFiles: [(order: Int, name: String, json: JSON)] = []
        for file in files {
            switch Self.relevantKind(ofFileNamed: file.name) {
            case .library:
                library.append(contentsOf: libraryPlaylists(file.json, warnings: &warnings))
            case let .playlists(n):
                playlistFiles.append((n, file.name, file.json))
            case nil:
                // A renamed file: decide by shape.
                if file.json["playlists"] != nil {
                    playlistFiles.append((Int.max, file.name, file.json))
                } else if file.json["tracks"] != nil {
                    library.append(contentsOf: libraryPlaylists(file.json, warnings: &warnings))
                } else {
                    throw TransferError.unsupportedFormat("This JSON file isn't a Spotify playlist or library export.")
                }
            }
        }
        playlistFiles.sort { ($0.order, $0.name) < ($1.order, $1.name) }

        var drafts = library
        var episodes = 0
        var localTracks = 0
        var audiobooks = 0
        var unreadable = 0
        for file in playlistFiles {
            for p in file.json.a("playlists") ?? [] {
                let name = TransferParseSupport.trimmed(p.s("name")) ?? "Untitled Playlist"
                var tracks: [DraftTrack] = []
                for item in p.a("items") ?? [] {
                    if let t = item.o("track") {
                        guard let draft = Self.track(title: t.s("trackName"), artist: t.s("artistName"), album: t.s("albumName"), uri: t.s("trackUri")) else {
                            unreadable += 1
                            continue
                        }
                        tracks.append(draft)
                    } else if item.o("episode") != nil {
                        episodes += 1
                    } else if item.o("audiobook") != nil {
                        audiobooks += 1
                    } else if item.o("localTrack") != nil {
                        localTracks += 1
                    } else {
                        unreadable += 1
                    }
                }
                drafts.append(DraftPlaylist(name: name, description: TransferParseSupport.trimmed(p.s("description")), tracks: tracks))
            }
        }
        if episodes > 0 { warnings.append("Skipped \(episodes) podcast episode\(episodes == 1 ? "" : "s"): only music can be transferred.") }
        if audiobooks > 0 { warnings.append("Skipped \(audiobooks) audiobook entr\(audiobooks == 1 ? "y" : "ies").") }
        if localTracks > 0 {
            warnings.append("Skipped \(localTracks) local file\(localTracks == 1 ? "" : "s") that only existed on your devices in Spotify.")
        }
        if unreadable > 0 { warnings.append("Skipped \(unreadable) playlist entr\(unreadable == 1 ? "y" : "ies") without a track name.") }
        if drafts.isEmpty { warnings.append("The export has no playlists or saved songs.") }
        return TransferImportAssembler.assemble(drafts, format: .spotifyExport, providerID: .spotifyExport, warnings: warnings)
    }

    private func libraryPlaylists(_ json: JSON, warnings: inout [String]) -> [DraftPlaylist] {
        var out: [DraftPlaylist] = []
        var liked: [DraftTrack] = []
        var unreadable = 0
        for t in json.a("tracks") ?? [] {
            if let draft = Self.track(title: t.s("track"), artist: t.s("artist"), album: t.s("album"), uri: t.s("uri")) {
                liked.append(draft)
            } else {
                unreadable += 1
            }
        }
        if !liked.isEmpty { out.append(DraftPlaylist(name: "Liked Songs", kind: .likedSongs, tracks: liked)) }
        if unreadable > 0 { warnings.append("Skipped \(unreadable) saved song\(unreadable == 1 ? "" : "s") without a name.") }

        var albumsWithoutTracks = 0
        for album in json.a("albums") ?? [] {
            let name = TransferParseSupport.trimmed(album.s("album")) ?? TransferParseSupport.trimmed(album.s("name"))
            let albumArtist = TransferParseSupport.trimmed(album.s("artist"))
            let listed = (album.a("tracks") ?? []).compactMap { t -> DraftTrack? in
                if case let .string(title) = t { return Self.track(title: title, artist: albumArtist, album: name, uri: nil) }
                return Self.track(
                    title: t.s("track") ?? t.s("trackName") ?? t.s("name"), artist: t.s("artist") ?? t.s("artistName") ?? albumArtist,
                    album: name, uri: t.s("uri") ?? t.s("trackUri")
                )
            }
            guard let name, !listed.isEmpty else {
                albumsWithoutTracks += 1
                continue
            }
            let title = albumArtist.map { "\(name) – \($0)" } ?? name
            out.append(DraftPlaylist(name: title, kind: .album, tracks: listed))
        }
        if albumsWithoutTracks > 0 {
            warnings.append(
                "Skipped \(albumsWithoutTracks) saved album\(albumsWithoutTracks == 1 ? "" : "s"): Spotify's export lists albums without their songs."
            )
        }
        return out
    }

    static func track(title: String?, artist: String?, album: String?, uri: String?) -> DraftTrack? {
        guard let title = TransferParseSupport.trimmed(title) else { return nil }
        var ids = TrackIdentifiers()
        let uri = TransferParseSupport.trimmed(uri)
        if let uri, let id = TransferParseSupport.spotifyTrackID(uri) {
            ids.providerIds[FileImportIdentifierKey.spotify] = id
            ids.sourceURL = "https://open.spotify.com/track/\(id)"
        }
        return DraftTrack(
            title: title, artists: TransferParseSupport.trimmed(artist).map { [$0] } ?? [],
            album: TransferParseSupport.trimmed(album), identifiers: ids, sourceID: uri
        )
    }
}
