import Foundation

/**
 * Apple Music / iTunes "Export Library…" / "Export Playlist…" files: an XML
 * property list with a "Tracks" dictionary keyed by Track ID and a
 * "Playlists" array whose "Playlist Items" reference tracks by Track ID, in
 * playlist order. The library's built-in playlists (the master "Library",
 * and "Distinguished Kind" ones such as Music, Movies, Podcasts) and folders
 * are skipped. Read with `PropertyListSerialization`; no entities, no network.
 */
public struct AppleMusicXMLTransferParser: TransferFileParser {
    public init() {}

    public var format: TransferFileFormat { .appleMusicXML }

    public func detectionScore(data: Data, filename: String?) -> Int {
        let sample = TransferParseSupport.sniffText(data, maxBytes: 64 * 1024)
        guard sample.contains("<plist") else { return 0 }
        if sample.contains("<key>Tracks</key>") || sample.contains("<key>Major Version</key>") { return 95 }
        return TransferParseSupport.fileExtension(filename) == "xml" ? 30 : 0
    }

    /** Names of built-in library playlists, used when an export lacks the flags that mark them. */
    static let systemPlaylistNames: Set<String> = [
        "Library", "Music", "Movies", "TV Shows", "Podcasts", "Audiobooks", "Books", "Downloaded", "Purchased",
        "Music Videos", "Home Videos", "Genius", "iTunes U", "Tones", "Voice Memos",
    ]

    public func parse(_ data: Data, filename: String?, csvMapping: CSVColumnMapping?) throws -> ParsedImport {
        if Int64(data.count) > TransferLimits.maxFileBytes { throw TransferError.fileTooLarge(limitBytes: TransferLimits.maxFileBytes) }
        if XMLSafety.declaresEntities(data) {
            throw TransferError.malformedFile("it declares XML entities, which OpenTune doesn't read.")
        }
        let root: Any
        do {
            root = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw TransferError.malformedFile("it isn't a valid Apple Music library export.")
        }
        guard let plist = root as? [String: Any], let trackDict = plist["Tracks"] as? [String: Any] else {
            throw TransferError.malformedFile("it has no Tracks list, so it isn't an Apple Music library export.")
        }

        var tracksByID: [String: DraftTrack] = [:]
        tracksByID.reserveCapacity(trackDict.count)
        var nonMusic = Set<String>()
        for (key, value) in trackDict {
            guard let t = value as? [String: Any] else { continue }
            let trackID = Self.string(t["Track ID"]) ?? key
            if Self.bool(t["Podcast"]) || Self.bool(t["Movie"]) || Self.bool(t["TV Show"]) || Self.bool(t["Audiobook"]) {
                nonMusic.insert(trackID)
                continue
            }
            guard let draft = Self.track(t) else { continue }
            tracksByID[trackID] = draft
        }

        var warnings: [String] = []
        var drafts: [DraftPlaylist] = []
        var skippedSystem = 0
        var skippedNonMusic = 0
        var missingRefs = 0
        let playlists = plist["Playlists"] as? [Any] ?? []
        for case let p as [String: Any] in playlists {
            let name = TransferParseSupport.trimmed(Self.string(p["Name"])) ?? "Untitled Playlist"
            if Self.bool(p["Master"]) || p["Distinguished Kind"] != nil || Self.bool(p["Folder"])
                || (Self.bool(p["Visible"]) == false && p["Visible"] != nil)
                || (Self.systemPlaylistNames.contains(name) && p["Smart Info"] == nil && Self.isUnflaggedSystem(p, name: name)) {
                if !Self.bool(p["Folder"]) { skippedSystem += 1 }
                continue
            }
            var tracks: [DraftTrack] = []
            for case let item as [String: Any] in p["Playlist Items"] as? [Any] ?? [] {
                guard let ref = Self.string(item["Track ID"]) else { continue }
                if let t = tracksByID[ref] {
                    tracks.append(t)
                } else if nonMusic.contains(ref) {
                    skippedNonMusic += 1
                } else {
                    missingRefs += 1
                }
            }
            let persistent = Self.string(p["Playlist Persistent ID"])
            drafts.append(DraftPlaylist(
                name: name, description: TransferParseSupport.trimmed(Self.string(p["Description"])),
                sourceID: persistent.map { "am-pl-\($0)" }, tracks: tracks
            ))
        }
        if drafts.isEmpty, !tracksByID.isEmpty {
            // A library export with no user playlists: offer the library itself, in Track ID order.
            let ordered = tracksByID.keys.sorted { (Int($0) ?? .max, $0) < (Int($1) ?? .max, $1) }.compactMap { tracksByID[$0] }
            drafts.append(DraftPlaylist(name: "Library Songs", kind: .librarySongs, tracks: ordered))
        }
        if skippedSystem > 0 {
            warnings.append("Skipped \(skippedSystem) built-in librar\(skippedSystem == 1 ? "y list" : "y lists") (such as Library or Music).")
        }
        if skippedNonMusic > 0 {
            warnings.append("Skipped \(skippedNonMusic) podcast, video or audiobook entr\(skippedNonMusic == 1 ? "y" : "ies").")
        }
        if missingRefs > 0 {
            warnings.append("\(missingRefs) playlist entr\(missingRefs == 1 ? "y refers" : "ies refer") to tracks missing from the file.")
        }
        return TransferImportAssembler.assemble(drafts, format: .appleMusicXML, providerID: .file, warnings: warnings)
    }

    /** Old exports mark built-ins only by name and an "All Items" flag. */
    private static func isUnflaggedSystem(_ p: [String: Any], name: String) -> Bool {
        bool(p["All Items"]) || name == "Library"
    }

    static func track(_ t: [String: Any]) -> DraftTrack? {
        guard let title = TransferParseSupport.trimmed(string(t["Name"])) else { return nil }
        var ids = TrackIdentifiers()
        if let pid = string(t["Persistent ID"]) { ids.providerIds[FileImportIdentifierKey.appleMusicLibrary] = pid }
        // Catalog ids appear in some exports for Apple Music tracks.
        for key in ["Apple Music ID", "Store ID", "Song ID"] {
            if let v = string(t[key]), !v.isEmpty, v.allSatisfy(\.isNumber), v != "0" {
                ids.providerIds[FileImportIdentifierKey.appleMusic] = v
                break
            }
        }
        var local: String?
        var remote: String?
        if let location = string(t["Location"]) {
            if location.lowercased().hasPrefix("file:") {
                local = URL(string: location)?.path ?? location.removingPercentEncoding ?? location
            } else if location.lowercased().hasPrefix("http") {
                remote = location
            }
        }
        var release: String?
        if let year = string(t["Year"]), year != "0" { release = year }
        if let date = t["Release Date"] as? Date {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withFullDate]
            release = f.string(from: date)
        }
        let artist = TransferParseSupport.trimmed(string(t["Artist"])) ?? TransferParseSupport.trimmed(string(t["Album Artist"]))
        let duration = number(t["Total Time"]).flatMap { TransferParseSupport.durationMs(number: $0, unit: .milliseconds) }
        var explicit: Bool?
        if t["Explicit"] != nil { explicit = bool(t["Explicit"]) } else if t["Clean"] != nil, bool(t["Clean"]) { explicit = false }
        return DraftTrack(
            title: title, artists: artist.map { [$0] } ?? [], album: TransferParseSupport.trimmed(string(t["Album"])),
            durationMs: duration, releaseDate: release, isExplicit: explicit, identifiers: ids,
            localFilePath: local, remoteURL: remote,
            sourceID: string(t["Persistent ID"]).map { "am-\($0)" }
        )
    }

    static func string(_ v: Any?) -> String? {
        switch v {
        case let s as String: return s
        case let i as Int: return String(i)
        case let i as Int64: return String(i)
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    static func number(_ v: Any?) -> Double? {
        switch v {
        case let i as Int: return Double(i)
        case let i as Int64: return Double(i)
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
