import Foundation

/**
 * The Music app's "File › Library › Export Playlist… (XML)" / "Export Library…" and iTunes Library
 * XML files: a property list with a "Tracks" dictionary keyed by Track ID and a "Playlists" array
 * whose "Playlist Items" reference tracks by Track ID in playlist order. Read-only.
 *
 * Built-in library lists (the master "Library", and "Distinguished Kind" ones such as Music, Movies,
 * Podcasts) and folders are skipped, as are podcast, video and audiobook entries. Read with
 * `PropertyListSerialization`: no entities, no network, and a track's "Location" is never opened.
 */
package struct OpenShareAppleMusicXMLCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec {
    /** Creates the codec. */
    package init() {}

    package var format: OpenShareFileFormat { .appleMusicXML }
    package var displayName: String { "Apple Music Library XML" }
    package var fileExtensions: [String] { ["xml"] }
    package var mimeType: String { "application/xml" }
    package var typeIdentifier: String { "com.apple.itunes.library-xml" }
    package var canEncode: Bool { false }
    package var canDecode: Bool { true }
    package var supportedFields: Set<OpenShareField> {
        [
            .playlistTitle, .playlistDescription, .playlistSource, .trackTitle, .trackArtists, .trackAlbum, .trackDuration,
            .trackSourceID, .trackReleaseDate, .trackExplicit, .trackDiscNumber, .trackNumber, .trackIdentifiers,
        ]
    }

    package func detectionScore(data: Data, filename: String?) -> Int {
        if OpenSharePropertyListCodec.isBinaryPropertyList(data) { return 0 }
        let sample = OpenShareCodecSupport.sniffText(data)
        return OpenSharePropertyListCodec.looksLikeAppleMusicLibrary(sample) ? 95 : 0
    }

    package func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String]) {
        throw OpenShareError.unsupportedFormat("Apple Music Library XML files can be read but not written.")
    }

    package func lossPreview(for document: OpenShareDocument) -> (omittedTrackCount: Int, notes: [String]) {
        (document.playlist.tracks.count, ["Apple Music Library XML files can be read but not written."])
    }

    /** Names of built-in library playlists, used when an export lacks the flags that mark them. */
    static let systemPlaylistNames: Set<String> = [
        "Library", "Music", "Movies", "TV Shows", "Podcasts", "Audiobooks", "Books", "Downloaded", "Purchased",
        "Music Videos", "Home Videos", "Genius", "iTunes U", "Tones", "Voice Memos",
    ]

    package func decode(_ data: Data, filename: String?, options: OpenShareDecodingOptions) throws -> OpenShareDecodedFile {
        if OpenShareXMLSupport.declaresEntities(data) {
            throw OpenShareError.malformedFile("it declares XML entities, which Open Share doesn't read.")
        }
        let root: Any
        do {
            root = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw OpenShareError.malformedFile("it isn't a valid Apple Music library export.")
        }
        guard let plist = root as? [String: Any], let trackDict = plist["Tracks"] as? [String: Any] else {
            throw OpenShareError.malformedFile("it has no Tracks list, so it isn't an Apple Music library export.")
        }

        var tracksByID: [String: OpenShareTrack] = [:]
        tracksByID.reserveCapacity(trackDict.count)
        var nonMusic = Set<String>()
        for (key, value) in trackDict {
            guard let t = value as? [String: Any] else { continue }
            let trackID = Self.string(t["Track ID"]) ?? key
            if Self.bool(t["Podcast"]) || Self.bool(t["Movie"]) || Self.bool(t["TV Show"]) || Self.bool(t["Audiobook"]) {
                nonMusic.insert(trackID)
                continue
            }
            guard let track = Self.track(t) else { continue }
            tracksByID[trackID] = track
        }

        var warnings: [String] = []
        var playlists: [OpenSharePlaylist] = []
        var skippedSystem = 0
        var skippedNonMusic = 0
        var missingRefs = 0
        for case let p as [String: Any] in plist["Playlists"] as? [Any] ?? [] {
            let name = OpenShareCodecSupport.trimmed(Self.string(p["Name"])) ?? ""
            if Self.bool(p["Master"]) || p["Distinguished Kind"] != nil || Self.bool(p["Folder"])
                || (p["Visible"] != nil && !Self.bool(p["Visible"]))
                || (Self.systemPlaylistNames.contains(name) && p["Smart Info"] == nil && (Self.bool(p["All Items"]) || name == "Library")) {
                if !Self.bool(p["Folder"]) { skippedSystem += 1 }
                continue
            }
            var tracks: [OpenShareTrack] = []
            for case let item as [String: Any] in p["Playlist Items"] as? [Any] ?? [] {
                guard let ref = Self.string(item["Track ID"]) else { continue }
                if var track = tracksByID[ref] {
                    // The same library track may appear several times: each entry is its own track.
                    track.id = UUID().uuidString
                    tracks.append(track)
                } else if nonMusic.contains(ref) {
                    skippedNonMusic += 1
                } else {
                    missingRefs += 1
                }
            }
            playlists.append(OpenSharePlaylist(
                title: name, description: OpenShareCodecSupport.trimmed(Self.string(p["Description"])),
                source: OpenShareSource(provider: .appleMusic, playlistID: Self.string(p["Playlist Persistent ID"])),
                tracks: tracks
            ))
        }
        if playlists.isEmpty, !tracksByID.isEmpty {
            // A library export with no user playlists: offer the library's songs, in Track ID order, named after the file.
            let ordered = tracksByID.keys.sorted { (Int($0) ?? .max, $0) < (Int($1) ?? .max, $1) }.compactMap { tracksByID[$0] }
            playlists.append(OpenSharePlaylist(
                title: OpenShareCodecSupport.playlistTitle(fromFilename: filename), source: OpenShareSource(provider: .appleMusic),
                tracks: ordered
            ))
            warnings.append("The file has no playlists of its own, so all of its songs were read as one list.")
        }
        if skippedSystem > 0 {
            warnings.append("Skipped \(skippedSystem) built-in library list\(skippedSystem == 1 ? "" : "s") (such as Library or Music).")
        }
        if skippedNonMusic > 0 {
            warnings.append("Skipped \(skippedNonMusic) podcast, video or audiobook entr\(skippedNonMusic == 1 ? "y" : "ies").")
        }
        if missingRefs > 0 {
            warnings.append("\(missingRefs) playlist entr\(missingRefs == 1 ? "y refers" : "ies refer") to tracks missing from the file.")
        }
        return OpenShareDecodedFile(format: .appleMusicXML, documents: playlists.map(OpenShareCodecSupport.document), warnings: warnings)
    }

    static func track(_ t: [String: Any]) -> OpenShareTrack? {
        guard let title = OpenShareCodecSupport.trimmed(string(t["Name"])) else { return nil }
        var identifiers: [OpenShareIdentifier] = []
        // Catalog ids appear in some exports for Apple Music tracks.
        for key in ["Apple Music ID", "Store ID", "Song ID"] {
            if let v = string(t[key]), !v.isEmpty, v.allSatisfy(\.isNumber), v != "0" {
                identifiers.append(OpenShareIdentifier(provider: .appleMusic, value: v))
                break
            }
        }
        var release: String?
        if let year = string(t["Year"]), year != "0", !year.isEmpty { release = year }
        if let date = t["Release Date"] as? Date {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withFullDate]
            release = f.string(from: date)
        }
        let artist = OpenShareCodecSupport.trimmed(string(t["Artist"])) ?? OpenShareCodecSupport.trimmed(string(t["Album Artist"]))
        var explicit: Bool?
        if t["Explicit"] != nil { explicit = bool(t["Explicit"]) } else if t["Clean"] != nil, bool(t["Clean"]) { explicit = false }
        var album = OpenShareCodecSupport.trimmed(string(t["Album"])).map { OpenShareAlbum(title: $0) }
        if album != nil, let albumArtist = OpenShareCodecSupport.trimmed(string(t["Album Artist"])), albumArtist != artist {
            album?.artists = [OpenShareArtist(name: albumArtist)]
        }
        return OpenShareTrack(
            title: title, artists: artist.map { [OpenShareArtist(name: $0)] } ?? [],
            album: album,
            durationMs: number(t["Total Time"]).flatMap { OpenShareCodecSupport.durationMs(number: $0, unit: .milliseconds) },
            sourceID: string(t["Persistent ID"]),
            sourceURL: OpenShareCodecSupport.httpURL(string(t["Location"])),
            releaseDate: release, isExplicit: explicit,
            discNumber: number(t["Disc Number"]).flatMap { $0 > 0 && $0 < 10_000 ? Int($0) : nil },
            trackNumber: number(t["Track Number"]).flatMap { $0 > 0 && $0 < 100_000 ? Int($0) : nil },
            identifiers: identifiers.isEmpty ? nil : identifiers
        )
    }

    static func string(_ v: Any?) -> String? {
        switch v {
        case let s as String: return s
        case let i as Int: return String(i)
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    static func number(_ v: Any?) -> Double? {
        switch v {
        case let i as Int: return Double(i)
        case let d as Double: return d
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    static func bool(_ v: Any?) -> Bool {
        switch v {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        default: return false
        }
    }
}
