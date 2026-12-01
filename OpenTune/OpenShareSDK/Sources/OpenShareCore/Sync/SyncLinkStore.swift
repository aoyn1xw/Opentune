import Foundation

package actor SyncLinkStore {
    private struct State: Codable {
        var schemaVersion: Int
        var settings: OpenShareSyncSettings
        var links: [OpenShareSyncLink]

        init(schemaVersion: Int = SyncLinkStore.schemaVersion, settings: OpenShareSyncSettings = OpenShareSyncSettings(), links: [OpenShareSyncLink] = []) {
            self.schemaVersion = schemaVersion
            self.settings = settings
            self.links = links
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
            settings = try container.decodeIfPresent(OpenShareSyncSettings.self, forKey: .settings) ?? OpenShareSyncSettings()
            links = try container.decodeIfPresent([OpenShareSyncLink].self, forKey: .links) ?? []
        }
    }

    package static let schemaVersion = OpenShareSDKInfo.syncStoreSchemaVersion

    private let storage: OpenShareStorage
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var state: State?
    private var entries: [OpenShareSyncHistoryEntry]?

    package init(storage: OpenShareStorage) {
        self.storage = storage
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    private var linksURL: URL { storage.syncDirectory.appendingPathComponent("links.json", isDirectory: false) }
    private var historyURL: URL { storage.syncDirectory.appendingPathComponent("history.json", isDirectory: false) }

    private func loaded() -> State {
        if let state { return state }
        let value = (try? Data(contentsOf: linksURL)).flatMap { try? decoder.decode(State.self, from: $0) } ?? State()
        state = value
        return value
    }

    private func persist(_ value: State) throws {
        do {
            try FileManager.default.createDirectory(at: storage.syncDirectory, withIntermediateDirectories: true)
            try encoder.encode(value).write(to: linksURL, options: .atomic)
            state = value
        } catch {
            throw OpenShareError.storage("The sync links couldn't be saved.")
        }
    }

    package func links() -> [OpenShareSyncLink] { loaded().links }

    package func link(id: String) -> OpenShareSyncLink? { loaded().links.first { $0.id == id } }

    package func link(destination: OpenShareDestinationIdentity, playlistID: String) -> OpenShareSyncLink? {
        loaded().links.first { $0.destination == destination && $0.destinationPlaylistID == playlistID }
    }

    package func link(transferID: String) -> OpenShareSyncLink? {
        loaded().links.first { $0.transferID == transferID }
    }

    package func save(_ link: OpenShareSyncLink) throws {
        var value = loaded()
        if let index = value.links.firstIndex(where: { $0.id == link.id }) {
            value.links[index] = link
        } else {
            value.links.insert(link, at: 0)
            if value.links.count > OpenShareLimits.maxSyncLinks { value.links.removeLast(value.links.count - OpenShareLimits.maxSyncLinks) }
        }
        try persist(value)
    }

    package func remove(id: String) throws {
        var value = loaded()
        value.links.removeAll { $0.id == id }
        try persist(value)
        var history = loadedHistory()
        history.removeAll { $0.linkID == id }
        persistHistory(history)
    }

    package func settings() -> OpenShareSyncSettings { loaded().settings }

    package func setSettings(_ settings: OpenShareSyncSettings) throws {
        var value = loaded()
        value.settings = settings
        try persist(value)
    }

    private func loadedHistory() -> [OpenShareSyncHistoryEntry] {
        if let entries { return entries }
        let value = (try? Data(contentsOf: historyURL)).flatMap { try? decoder.decode([OpenShareSyncHistoryEntry].self, from: $0) } ?? []
        entries = value
        return value
    }

    private func persistHistory(_ value: [OpenShareSyncHistoryEntry]) {
        entries = value
        try? FileManager.default.createDirectory(at: storage.syncDirectory, withIntermediateDirectories: true)
        try? encoder.encode(value).write(to: historyURL, options: .atomic)
    }

    package func history(linkID: String? = nil) -> [OpenShareSyncHistoryEntry] {
        let all = loadedHistory()
        guard let linkID else { return all }
        return all.filter { $0.linkID == linkID }
    }

    package func appendHistory(_ entry: OpenShareSyncHistoryEntry) {
        var all = loadedHistory()
        all.insert(entry, at: 0)
        if all.count > OpenShareLimits.maxSyncHistoryEntries { all.removeLast(all.count - OpenShareLimits.maxSyncHistoryEntries) }
        persistHistory(all)
    }

    package func clearHistory() {
        persistHistory([])
    }

    package func recordTransfer(_ session: OpenShareTransferSession) {
        guard let reference = session.reference, reference.kind != .album, let playlist = session.destinationPlaylist,
              session.status == .completed || session.status == .completedWithErrors else { return }
        let entries = OpenSharePlaylistDiff.entries(for: session.items.map(\.track), provider: session.provider)
        var tracks: [OpenShareSyncTrack] = []
        tracks.reserveCapacity(entries.count)
        for (entry, item) in zip(entries, session.items) {
            var track = entry.snapshotTrack
            switch item.state {
            case .done: track.destinationTrackID = item.destinationTrack?.id
            case .error: track.failure = item.failure ?? OpenShareTrackFailure(reason: .notFound)
            case .queued, .inProgress: track.failure = OpenShareTrackFailure(reason: .cancelled)
            }
            if track.destinationTrackID == nil, track.failure == nil { track.failure = OpenShareTrackFailure(reason: .insertionFailed) }
            tracks.append(track)
        }
        guard tracks.contains(where: \.isApplied) else { return }
        let completedAt = session.completedAt ?? Date()
        if var existing = link(destination: session.destination, playlistID: playlist.id) {
            guard existing.reference == reference else { return }
            let known = Set(existing.snapshot.tracks.map(\.id))
            let fresh = tracks.filter { !known.contains($0.id) }
            if existing.transferID == session.id, existing.lastOutcome == nil {
                existing.snapshot.tracks = tracks
            } else {
                existing.snapshot.tracks.append(contentsOf: fresh)
            }
            existing.snapshot.isComplete = !session.retrievalIncomplete
            existing.snapshot.reportedTotalTracks = session.reportedTotalTracks
            existing.playlistName = playlist.name
            try? save(existing)
            return
        }
        let snapshot = OpenShareSyncSnapshot(
            name: OpenSharePlaylistDiff.clean(session.playlistTitle),
            description: session.options.preservesDescription ? OpenSharePlaylistDiff.clean(session.playlistDescription) : nil,
            artworkURL: session.playlistArtwork?.url, tracks: tracks, isComplete: !session.retrievalIncomplete,
            reportedTotalTracks: session.reportedTotalTracks, takenAt: completedAt
        )
        try? save(OpenShareSyncLink(
            createdAt: completedAt, reference: reference, sourceURL: session.sourceURL ?? reference.canonicalURL,
            destination: session.destination, destinationPlaylistID: playlist.id, playlistName: playlist.name,
            snapshot: snapshot, lastSyncedAt: completedAt, transferID: session.id
        ))
    }
}
