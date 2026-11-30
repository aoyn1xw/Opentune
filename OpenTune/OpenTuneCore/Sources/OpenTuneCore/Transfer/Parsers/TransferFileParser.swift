import Foundation

// OpenTune Transfer: playlist file parsers. Each format has a dedicated parser
// that turns bytes into `ParsedImport`; `TransferFileImporter` picks one by
// file extension and content sniffing. Parsers never touch the network or the
// file system: remote URLs and local paths in a playlist are kept as metadata.

/** Reads one playlist file format into provider-neutral `SourcePlaylist`s. */
public protocol TransferFileParser: Sendable {
    var format: TransferFileFormat { get }
    /** How confident this parser is that it can read the data: 0 = not at all, 100 = certain. */
    func detectionScore(data: Data, filename: String?) -> Int
    /** Parses the data; throws `TransferError` for unreadable or oversized input. */
    func parse(_ data: Data, filename: String?, csvMapping: CSVColumnMapping?) throws -> ParsedImport
}

/** Keys used in `TrackIdentifiers.providerIds` by the file parsers. */
public enum FileImportIdentifierKey {
    public static let spotify = "spotify"
    public static let appleMusic = "appleMusic"
    /** An Apple Music / iTunes library "Persistent ID" (library-local, not a catalog id). */
    public static let appleMusicLibrary = "appleMusicLibrary"
    public static let youtubeMusic = "youtubeMusic"
}

// MARK: - Shared helpers

enum TransferParseSupport {
    /** FNV-1a 64-bit, as 16 hex digits: stable across runs and platforms (unlike `Hasher`). */
    static func stableHash(_ string: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    /** A playlist id derived only from the file's content, so re-parsing the same file gives the same id. */
    static func playlistID(format: TransferFileFormat, index: Int, name: String) -> String {
        "file-" + stableHash("\(format.rawValue)|\(index)|\(name)")
    }

    /** The filename without directories and extension, for naming a playlist. */
    static func playlistName(fromFilename filename: String?, fallback: String = "Imported Playlist") -> String {
        guard let filename, !filename.isEmpty else { return fallback }
        let base = (filename as NSString).lastPathComponent
        let stem = (base as NSString).deletingPathExtension
        let trimmed = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    /** "C:\\Music\\Artist - Song.mp3" or "/a/b/Artist - Song.mp3" → "Artist - Song". */
    static func fileStem(_ path: String) -> String {
        let last = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
        return (last as NSString).deletingPathExtension
    }

    static func fileExtension(_ filename: String?) -> String {
        guard let filename else { return "" }
        return ((filename as NSString).pathExtension).lowercased()
    }

    static func trimmed(_ s: String?) -> String? {
        guard let s else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /**
     * Parses a duration to milliseconds. "3:25", "1:02:03", "3:25.5" are clock
     * times; bare numbers use [unit] when known, otherwise numbers of 10 000 or
     * more are taken as milliseconds and smaller ones as seconds.
     */
    static func durationMs(_ raw: String?, unit: DurationUnit = .automatic) -> Int64? {
        guard let raw = trimmed(raw) else { return nil }
        if raw.contains(":") {
            let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count <= 3, parts.count >= 2 else { return nil }
            var seconds = 0.0
            for part in parts {
                guard let v = Double(part.trimmingCharacters(in: .whitespaces)), v >= 0 else { return nil }
                seconds = seconds * 60 + v
            }
            return seconds > 0 ? Int64((seconds * 1000).rounded()) : nil
        }
        guard let value = Double(raw), value.isFinite, value > 0 else { return nil }
        return durationMs(number: value, unit: unit)
    }

    static func durationMs(number value: Double, unit: DurationUnit = .automatic) -> Int64? {
        guard value.isFinite, value > 0 else { return nil }
        switch unit {
        case .milliseconds: return Int64(value.rounded())
        case .seconds: return Int64((value * 1000).rounded())
        case .automatic: return value >= 10_000 ? Int64(value.rounded()) : Int64((value * 1000).rounded())
        }
    }

    enum DurationUnit: Sendable {
        case automatic, milliseconds, seconds
    }

    /**
     * Splits an artist credit the source lists as several names. Only splits on
     * explicit list separators the caller names; "Earth, Wind & Fire" stays whole
     * unless commas are a known separator for that source.
     */
    static func splitArtists(_ raw: String?, separators: [String]) -> [String] {
        guard let raw = trimmed(raw) else { return [] }
        var parts = [raw]
        for sep in separators {
            parts = parts.flatMap { $0.components(separatedBy: sep) }
        }
        return parts.compactMap { trimmed($0) }
    }

    /**
     * Exportify writes artist lists as "A, B" and escapes commas inside a name as
     * "\,". Splits on unescaped ", " and unescapes the rest.
     */
    static func splitEscapedCommaList(_ raw: String?) -> [String] {
        guard let raw = trimmed(raw) else { return [] }
        var out: [String] = []
        var current = ""
        var escaped = false
        for ch in raw {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "," {
                if let t = trimmed(current) { out.append(t) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        if escaped { current.append("\\") }
        if let t = trimmed(current) { out.append(t) }
        return out
    }

    /**
     * Interprets a "source identifier" value: Spotify URIs/links, Apple Music
     * links, YouTube / YouTube Music links, or a bare id whose provider the
     * column header suggests.
     */
    static func identifiers(fromSourceValue raw: String?, headerHint: String? = nil, isrc: String? = nil) -> TrackIdentifiers {
        var ids = TrackIdentifiers(isrc: isrc)
        guard let value = trimmed(raw) else { return ids }
        let hint = (headerHint ?? "").lowercased()
        if let spotify = spotifyTrackID(value) {
            ids.providerIds[FileImportIdentifierKey.spotify] = spotify
            ids.sourceURL = "https://open.spotify.com/track/\(spotify)"
            return ids
        }
        if let url = URL(string: value), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            ids.sourceURL = value
            if let yt = youtubeVideoID(fromURL: url) {
                ids.providerIds[FileImportIdentifierKey.youtubeMusic] = yt
            } else if let apple = appleMusicSongID(fromURL: url) {
                ids.providerIds[FileImportIdentifierKey.appleMusic] = apple
            }
            return ids
        }
        if hint.contains("spotify"), isBase62(value), value.count == 22 {
            ids.providerIds[FileImportIdentifierKey.spotify] = value
            ids.sourceURL = "https://open.spotify.com/track/\(value)"
        } else if hint.contains("apple"), value.allSatisfy(\.isNumber) {
            ids.providerIds[FileImportIdentifierKey.appleMusic] = value
        } else if hint.contains("youtube") || hint.contains("video") || hint == "source id" || hint == "sourceid",
                  isYouTubeVideoID(value) {
            ids.providerIds[FileImportIdentifierKey.youtubeMusic] = value
            ids.sourceURL = "https://music.youtube.com/watch?v=\(value)"
        }
        return ids
    }

    /** "spotify:track:ID" or "https://open.spotify.com/(intl-xx/)track/ID?..." → ID. */
    static func spotifyTrackID(_ value: String) -> String? {
        if value.hasPrefix("spotify:track:") {
            let id = String(value.dropFirst("spotify:track:".count))
            return isBase62(id) && !id.isEmpty ? id : nil
        }
        guard let url = URL(string: value), let host = url.host?.lowercased(), host == "open.spotify.com" else { return nil }
        let comps = url.pathComponents.filter { $0 != "/" }
        guard let i = comps.firstIndex(of: "track"), i + 1 < comps.count else { return nil }
        let id = comps[i + 1]
        return isBase62(id) && !id.isEmpty ? id : nil
    }

    static func youtubeVideoID(fromURL url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        if host == "youtu.be" {
            let id = url.pathComponents.filter { $0 != "/" }.first ?? ""
            return isYouTubeVideoID(id) ? id : nil
        }
        guard host == "youtube.com" || host.hasSuffix(".youtube.com") else { return nil }
        let v = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value ?? ""
        return isYouTubeVideoID(v) ? v : nil
    }

    /** music.apple.com album links carry the song as "?i=ID"; song links end in "/song/name/ID". */
    static func appleMusicSongID(fromURL url: URL) -> String? {
        guard let host = url.host?.lowercased(), host == "music.apple.com" || host == "itunes.apple.com" else { return nil }
        if let i = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "i" })?.value,
           !i.isEmpty, i.allSatisfy(\.isNumber) {
            return i
        }
        let comps = url.pathComponents.filter { $0 != "/" }
        if comps.contains("song"), let last = comps.last, last.allSatisfy(\.isNumber), !last.isEmpty { return last }
        return nil
    }

    static func isBase62(_ s: String) -> Bool {
        s.unicodeScalars.allSatisfy { ($0 >= "a" && $0 <= "z") || ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9") }
    }

    static func isYouTubeVideoID(_ s: String) -> Bool {
        s.utf8.count == 11 && s.unicodeScalars.allSatisfy {
            ($0 >= "a" && $0 <= "z") || ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9") || $0 == "-" || $0 == "_"
        }
    }

    /** Decodes data as text or throws a user-facing error. */
    static func decodeText(_ data: Data) throws -> String {
        guard let decoded = TransferTextDecoding.decode(data) else {
            throw TransferError.malformedFile("its text encoding isn't recognized.")
        }
        return decoded.text
    }

    /** A UTF-8 prefix of the data for sniffing (BOM and UTF-16 aware). */
    static func sniffText(_ data: Data, maxBytes: Int = 64 * 1024) -> String {
        let prefix = data.prefix(maxBytes)
        // Cut at a UTF-8 boundary is handled by the decoder's fallbacks.
        return TransferTextDecoding.decode(Data(prefix))?.text ?? ""
    }
}

/** A pending track before ids and positions are assigned. */
struct DraftTrack {
    var title: String
    var artists: [String]
    var album: String?
    var durationMs: Int64?
    var releaseDate: String?
    var isExplicit: Bool?
    var identifiers: TrackIdentifiers
    var localFilePath: String?
    var remoteURL: String?
    /** The source's own id for this entry, when it has one. */
    var sourceID: String?
    /** True when the title/artist split was a guess. */
    var ambiguous: Bool

    init(
        title: String, artists: [String] = [], album: String? = nil, durationMs: Int64? = nil, releaseDate: String? = nil,
        isExplicit: Bool? = nil, identifiers: TrackIdentifiers = TrackIdentifiers(), localFilePath: String? = nil,
        remoteURL: String? = nil, sourceID: String? = nil, ambiguous: Bool = false
    ) {
        self.title = title
        self.artists = artists
        self.album = album
        self.durationMs = durationMs
        self.releaseDate = releaseDate
        self.isExplicit = isExplicit
        self.identifiers = identifiers
        self.localFilePath = localFilePath
        self.remoteURL = remoteURL
        self.sourceID = sourceID
        self.ambiguous = ambiguous
    }
}

/** A pending playlist. */
struct DraftPlaylist {
    var name: String
    var description: String?
    var kind: SourcePlaylist.Kind = .playlist
    /** The source's own playlist id, when it has one. */
    var sourceID: String?
    var tracks: [DraftTrack] = []

    init(name: String, description: String? = nil, kind: SourcePlaylist.Kind = .playlist, sourceID: String? = nil, tracks: [DraftTrack] = []) {
        self.name = name
        self.description = description
        self.kind = kind
        self.sourceID = sourceID
        self.tracks = tracks
    }
}

/**
 * Turns drafts into `SourcePlaylist`s: deterministic ids, 0-based positions,
 * duplicates kept as separate entries, and `TransferLimits` enforced.
 */
enum TransferImportAssembler {
    static func assemble(
        _ drafts: [DraftPlaylist], format: TransferFileFormat, providerID: TransferProviderID,
        warnings: [String] = [], csvHeader: [String]? = nil, csvMapping: CSVColumnMapping? = nil
    ) -> ParsedImport {
        var warnings = warnings
        var ambiguous = Set<String>()
        var drafts = drafts
        if drafts.count > TransferLimits.maxPlaylists {
            warnings.append("The file has \(drafts.count) playlists; only the first \(TransferLimits.maxPlaylists) were read.")
            drafts = Array(drafts.prefix(TransferLimits.maxPlaylists))
        }
        var playlists: [SourcePlaylist] = []
        playlists.reserveCapacity(drafts.count)
        var usedPlaylistIDs = Set<String>()
        for (index, draft) in drafts.enumerated() {
            var playlistID = draft.sourceID ?? TransferParseSupport.playlistID(format: format, index: index, name: draft.name)
            if !usedPlaylistIDs.insert(playlistID).inserted {
                playlistID += "-\(index)"
                usedPlaylistIDs.insert(playlistID)
            }
            var draftTracks = draft.tracks
            if draftTracks.count > TransferLimits.maxTracksPerPlaylist {
                warnings.append(
                    "“\(draft.name)” has \(draftTracks.count) tracks; only the first \(TransferLimits.maxTracksPerPlaylist) were read."
                )
                draftTracks.removeSubrange(TransferLimits.maxTracksPerPlaylist...)
            }
            var usedTrackIDs = Set<String>()
            usedTrackIDs.reserveCapacity(draftTracks.count)
            var tracks: [SourceTrack] = []
            tracks.reserveCapacity(draftTracks.count)
            for (position, t) in draftTracks.enumerated() {
                var trackID: String
                if let sid = t.sourceID, !sid.isEmpty {
                    trackID = sid
                    if usedTrackIDs.contains(trackID) { trackID = "\(sid)#\(position)" }
                } else {
                    trackID = "f-\(index)-\(position)"
                }
                usedTrackIDs.insert(trackID)
                if t.ambiguous { ambiguous.insert(trackID) }
                tracks.append(SourceTrack(
                    id: trackID, position: position, title: t.title, artists: t.artists, album: t.album,
                    durationMs: t.durationMs, releaseDate: t.releaseDate, isExplicit: t.isExplicit,
                    identifiers: t.identifiers, localFilePath: t.localFilePath, remoteURL: t.remoteURL
                ))
            }
            playlists.append(SourcePlaylist(
                id: playlistID, providerID: providerID, kind: draft.kind, name: draft.name,
                description: draft.description, reportedTrackCount: tracks.count, tracks: tracks
            ))
        }
        return ParsedImport(
            format: format, playlists: playlists, warnings: warnings, csvHeader: csvHeader, csvMapping: csvMapping,
            ambiguousTrackIDs: ambiguous
        )
    }

    /** "Skipped 3 malformed rows (lines 14, 20, 31)", listing at most [cap] line numbers. */
    static func skippedLinesWarning(_ lines: [Int], what: String = "malformed rows", cap: Int = 10) -> String? {
        guard !lines.isEmpty else { return nil }
        let listed = lines.prefix(cap).map(String.init).joined(separator: ", ")
        let more = lines.count > cap ? ", …" : ""
        let noun = lines.count == 1 ? String(what.dropLast()) : what
        return "Skipped \(lines.count) \(noun) (line\(lines.count == 1 ? "" : "s") \(listed)\(more))."
    }
}
