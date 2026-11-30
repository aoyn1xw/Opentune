import Foundation

/**
 * Spotify's official "Download your data" account export, as the JSON files inside it. Read-only.
 *
 * - `Playlist1.json`, `Playlist2.json`, … — `{"playlists": [{"name", "lastModifiedDate", "description",
 *   "items": [{"track": {"trackName", "artistName", "albumName", "trackUri"}, "episode", "localTrack"}]}]}`.
 *   Podcast episodes, audiobooks and local files aren't music Spotify can identify; they are skipped
 *   and counted in a warning.
 * - `YourLibrary.json` — `{"tracks": [{"artist", "album", "track", "uri"}], "albums": […], …}`. Saved
 *   tracks become a "Liked Songs" playlist (Spotify's name for that list); saved albums list no songs
 *   and are skipped with a warning.
 * - Streaming history files are listening history, not playlists, and are refused.
 *
 * The export arrives as a zip; extract it first — this codec reads the JSON files only.
 */
package struct OpenShareSpotifyExportCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec {
    /** Creates the codec. */
    package init() {}

    package var format: OpenShareFileFormat { .spotifyExport }
    package var displayName: String { "Spotify Account Data" }
    package var fileExtensions: [String] { ["json"] }
    package var mimeType: String { "application/json" }
    package var typeIdentifier: String { "public.json" }
    package var canEncode: Bool { false }
    package var canDecode: Bool { true }
    package var supportedFields: Set<OpenShareField> {
        [
            .playlistTitle, .playlistDescription, .playlistSource, .playlistDates, .trackTitle, .trackArtists, .trackAlbum,
            .trackSourceID, .trackSourceURL,
        ]
    }

    /** The title given to the saved-tracks list of `YourLibrary.json`. */
    package static let likedSongsTitle = "Liked Songs"

    package func detectionScore(data: Data, filename: String?) -> Int {
        let name = filename.map { ($0 as NSString).lastPathComponent } ?? ""
        let sample = OpenShareCodecSupport.sniffText(data)
        let first = sample.first { !$0.isWhitespace }
        guard first == "{" || first == "[" else { return 0 }
        if OpenShareJSONDocumentCodec.declaresOpenShareFormat(sample) { return 0 }
        if sample.contains("\"playlists\""), sample.contains("\"trackName\""), sample.contains("\"items\"") { return 90 }
        if sample.contains("\"tracks\""), sample.contains("spotify:track:"), sample.contains("\"track\""),
           sample.contains("\"artist\""), !sample.contains("\"trackName\"") { return 85 }
        if first == "[", sample.contains("\"msPlayed\"") || sample.contains("\"ms_played\"") { return 85 }
        switch Self.kind(ofFileNamed: name) {
        case .playlists: return sample.contains("\"playlists\"") ? 88 : 0
        case .library: return sample.contains("\"tracks\"") || sample.contains("\"albums\"") ? 88 : 0
        case nil: return Self.isStreamingHistoryName(name) ? 85 : 0
        }
    }

    package func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String]) {
        throw OpenShareError.unsupportedFormat("Spotify account data files can be read but not written.")
    }

    package func lossPreview(for document: OpenShareDocument) -> (omittedTrackCount: Int, notes: [String]) {
        (document.playlist.tracks.count, ["Spotify account data files can be read but not written."])
    }

    enum FileKind: Equatable { case playlists, library }

    /** Playlist.json / PlaylistN.json / YourLibrary.json, case-insensitively. */
    static func kind(ofFileNamed name: String) -> FileKind? {
        let lower = name.lowercased()
        if lower == "yourlibrary.json" { return .library }
        guard lower.hasPrefix("playlist"), lower.hasSuffix(".json") else { return nil }
        let middle = lower.dropFirst("playlist".count).dropLast(".json".count)
        return middle.allSatisfy { $0.isASCII && $0.isNumber } ? .playlists : nil
    }

    static func isStreamingHistoryName(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower.hasSuffix(".json") else { return false }
        return lower.hasPrefix("streaminghistory") || lower.hasPrefix("streaming_history") || lower.hasPrefix("endsong")
    }

    package func decode(_ data: Data, filename: String?, options: OpenShareDecodingOptions) throws -> OpenShareDecodedFile {
        let json = try OpenShareStandardJSONCodec.parseJSON(data)
        let name = filename.map { ($0 as NSString).lastPathComponent } ?? ""
        let history = OpenShareError.unsupportedFormat(
            "This is Spotify listening history, not a playlist. Use Playlist1.json or YourLibrary.json from the same download."
        )
        if let array = json as? [Any] {
            if let first = array.first as? [String: Any],
               first["msPlayed"] != nil || first["ms_played"] != nil || first["endTime"] != nil || first["ts"] != nil {
                throw history
            }
            throw OpenShareError.malformedFile("it isn't a Spotify playlist or library file.")
        }
        guard let object = json as? [String: Any] else {
            throw OpenShareError.malformedFile("it isn't a Spotify playlist or library file.")
        }
        if Self.isStreamingHistoryName(name) { throw history }

        var warnings: [String] = []
        var playlists: [OpenSharePlaylist] = []
        var episodes = 0
        var audiobooks = 0
        var localTracks = 0
        var unreadable = 0
        let isPlaylistFile = object["playlists"] is [Any]
        let isLibraryFile = !isPlaylistFile && (object["tracks"] is [Any] || object["albums"] is [Any])
        guard isPlaylistFile || isLibraryFile else {
            throw OpenShareError.malformedFile("it has neither “playlists” nor “tracks”, so it isn't a Spotify playlist or library file.")
        }

        for case let p as [String: Any] in object["playlists"] as? [Any] ?? [] {
            var tracks: [OpenShareTrack] = []
            for case let item as [String: Any] in p["items"] as? [Any] ?? [] {
                if let t = item["track"] as? [String: Any] {
                    if let track = Self.track(title: t["trackName"], artist: t["artistName"], album: t["albumName"], uri: t["trackUri"]) {
                        tracks.append(track)
                    } else {
                        unreadable += 1
                    }
                } else if item["episode"] is [String: Any] {
                    episodes += 1
                } else if item["audiobook"] is [String: Any] {
                    audiobooks += 1
                } else if item["localTrack"] is [String: Any] {
                    localTracks += 1
                } else {
                    unreadable += 1
                }
            }
            var playlist = OpenSharePlaylist(
                title: OpenShareCodecSupport.trimmed(p["name"] as? String) ?? "",
                description: OpenShareCodecSupport.trimmed(p["description"] as? String),
                source: OpenShareSource(provider: .spotify), tracks: tracks
            )
            if let modified = p["lastModifiedDate"] as? String { playlist.modifiedAt = OpenShareCodecSupport.parseISO8601(modified) }
            playlists.append(playlist)
        }

        if isLibraryFile {
            var liked: [OpenShareTrack] = []
            var unnamed = 0
            for case let t as [String: Any] in object["tracks"] as? [Any] ?? [] {
                if let track = Self.track(title: t["track"], artist: t["artist"], album: t["album"], uri: t["uri"]) {
                    liked.append(track)
                } else {
                    unnamed += 1
                }
            }
            if !liked.isEmpty {
                playlists.append(OpenSharePlaylist(title: Self.likedSongsTitle, source: OpenShareSource(provider: .spotify), tracks: liked))
            }
            if unnamed > 0 { warnings.append("Skipped \(unnamed) saved song\(unnamed == 1 ? "" : "s") without a name.") }
            let albums = (object["albums"] as? [Any])?.count ?? 0
            if albums > 0 {
                warnings.append("Skipped \(albums) saved album\(albums == 1 ? "" : "s"): Spotify's export lists albums without their songs.")
            }
        }

        if episodes > 0 { warnings.append("Skipped \(episodes) podcast episode\(episodes == 1 ? "" : "s"): only music is read.") }
        if audiobooks > 0 { warnings.append("Skipped \(audiobooks) audiobook entr\(audiobooks == 1 ? "y" : "ies").") }
        if localTracks > 0 {
            warnings.append("Skipped \(localTracks) local file\(localTracks == 1 ? "" : "s") that only existed on a device in Spotify.")
        }
        if unreadable > 0 { warnings.append("Skipped \(unreadable) playlist entr\(unreadable == 1 ? "y" : "ies") without a track name.") }
        if playlists.isEmpty { warnings.append("The export has no playlists or saved songs.") }
        return OpenShareDecodedFile(format: .spotifyExport, documents: playlists.map(OpenShareCodecSupport.document), warnings: warnings)
    }

    static func track(title: Any?, artist: Any?, album: Any?, uri: Any?) -> OpenShareTrack? {
        guard let title = OpenShareCodecSupport.trimmed(title as? String) else { return nil }
        let uri = OpenShareCodecSupport.trimmed(uri as? String)
        let spotifyID = uri.flatMap(OpenShareCodecSupport.spotifyTrackID)
        return OpenShareTrack(
            title: title,
            artists: OpenShareCodecSupport.trimmed(artist as? String).map { [OpenShareArtist(name: $0)] } ?? [],
            album: OpenShareCodecSupport.trimmed(album as? String).map { OpenShareAlbum(title: $0) },
            sourceID: spotifyID,
            sourceURL: spotifyID.flatMap(OpenShareCodecSupport.spotifyTrackURL)
        )
    }
}
