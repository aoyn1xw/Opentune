import Foundation

/**
 * "Unmatched Music": source tracks a transfer couldn't import, kept in one JSON
 * file (`unmatched-tracks.json`) in [directory] so they can be resolved later.
 * Writes are atomic; an unreadable file is renamed to `….corrupt` and the list starts empty.
 */
public actor UnmatchedTrackStore {
    public static let currentSchemaVersion = 1
    static let fileName = "unmatched-tracks.json"

    private struct Document: Codable {
        var schemaVersion: Int
        var items: [UnmatchedTrack]
    }

    private struct Key: Hashable {
        var sessionID: String
        var sourcePlaylistID: String
        var sourceTrackID: String

        init(_ item: UnmatchedTrack) {
            sessionID = item.sessionID
            sourcePlaylistID = item.sourcePlaylistID
            sourceTrackID = item.sourceTrack.id
        }
    }

    public nonisolated let directory: URL
    private let file: URL
    private var items: [UnmatchedTrack]
    /** True when the file on disk came from a newer schema; it is never overwritten then. */
    private let readOnly: Bool

    public init(directory: URL) {
        self.directory = directory
        file = directory.appendingPathComponent(Self.fileName)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var loaded: [UnmatchedTrack] = []
        var readOnly = false
        if let data = try? Data(contentsOf: file) {
            if let doc = try? JSONDecoder().decode(Document.self, from: data) {
                loaded = doc.items
            } else if let version = TransferFileIO.schemaVersion(of: data), version > Self.currentSchemaVersion {
                readOnly = true
            } else {
                TransferFileIO.moveAside(file)
            }
        }
        items = loaded
        self.readOnly = readOnly
    }

    /** Every unmatched track, oldest first, in source order within a playlist. */
    public func all() -> [UnmatchedTrack] { items }

    /** Adds [tracks], ignoring any already stored for the same session, source playlist and source track. */
    public func add(_ tracks: [UnmatchedTrack]) throws {
        var keys = Set(items.map(Key.init))
        var added = false
        for track in tracks where keys.insert(Key(track)).inserted {
            items.append(track)
            added = true
        }
        if added { try save() }
    }

    public func remove(ids: Set<String>) throws {
        let before = items.count
        items.removeAll { ids.contains($0.id) }
        if items.count != before { try save() }
    }

    public func removeAll(sessionID: String) throws {
        let before = items.count
        items.removeAll { $0.sessionID == sessionID }
        if items.count != before { try save() }
    }

    /**
     * Inserts [song] into the destination playlist at the track's intended position (clamped), or the
     * given playlist if the original was deleted/none; removes the item. Returns the playlist id used.
     *
     * With a fallback the song is appended at its end. When neither playlist exists, nothing is written,
     * the item is kept, and nil is returned. Other unmatched items bound for the same playlist after the
     * inserted position move down by one so they still land in source order.
     */
    public func resolve(
        id: String, with song: Song, fallbackPlaylistID: String?, writer: any TransferLibraryWriting
    ) async throws -> String? {
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        let destination = item.destinationPlaylistID
        let intended = item.intendedIndex
        let placement: (playlistID: String, index: Int, usedDestination: Bool)? = await MainActor.run {
            if let destination, let playlist = writer.playlist(withID: destination) {
                var songs = playlist.songs
                let index = min(max(intended ?? songs.count, 0), songs.count)
                songs.insert(song, at: index)
                writer.setSongs(songs, forPlaylist: destination)
                return (destination, index, true)
            }
            if let fallbackPlaylistID, let playlist = writer.playlist(withID: fallbackPlaylistID) {
                var songs = playlist.songs
                songs.append(song)
                writer.setSongs(songs, forPlaylist: fallbackPlaylistID)
                return (fallbackPlaylistID, songs.count - 1, false)
            }
            return nil
        }
        guard let placement else { return nil }
        items.removeAll { $0.id == id }
        for i in items.indices where items[i].destinationPlaylistID == placement.playlistID {
            guard let other = items[i].intendedIndex else { continue }
            let after = other > placement.index
                || (other == placement.index && placement.usedDestination
                    && items[i].sourcePlaylistID == item.sourcePlaylistID
                    && items[i].sessionID == item.sessionID
                    && items[i].sourceTrack.position > item.sourceTrack.position)
            if after { items[i].intendedIndex = other + 1 }
        }
        try save()
        return placement.playlistID
    }

    /** CSV (RFC 4180) of the original source metadata of [ids], or of every item when nil. */
    public func exportCSV(ids: Set<String>?) -> Data {
        var lines = ["playlist,title,artists,album,durationMs,isrc,source url"]
        for item in items where ids?.contains(item.id) ?? true {
            let t = item.sourceTrack
            let fields = [
                item.sourcePlaylistName, t.title, t.artistLine, t.album ?? "",
                t.durationMs.map(String.init) ?? "", t.identifiers.isrc ?? "",
                t.identifiers.sourceURL ?? t.remoteURL ?? "",
            ]
            lines.append(fields.map(Self.csvField).joined(separator: ","))
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    static func csvField(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private func save() throws {
        guard !readOnly else { throw TransferError.storage("Unmatched Music was saved by a newer version of OpenTune.") }
        let data: Data
        do {
            data = try TransferFileIO.makeEncoder().encode(Document(schemaVersion: Self.currentSchemaVersion, items: items))
        } catch {
            throw TransferError.storage(error.localizedDescription)
        }
        try TransferFileIO.writeAtomically(data, to: file)
    }
}
