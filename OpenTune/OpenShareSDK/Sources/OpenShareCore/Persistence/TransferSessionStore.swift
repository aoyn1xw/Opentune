import Foundation

/** One line of a session's journal: what happened to queue items since the last full checkpoint. */
package enum TransferJournalEntry: Codable, Sendable {
    /** About to insert these destination tracks (for these items) at this playlist index. */
    case intent(itemIDs: [String], tracks: [OpenShareCatalogTrack], classifications: [OpenShareMatchClassification?], index: Int)
    /** The insertion announced by the preceding intent for these items succeeded. */
    case committed(itemIDs: [String])
    case failed(itemID: String, failure: OpenShareTrackFailure)
}

/**
 * Sessions on disk. A full checkpoint is `<id>.json`; between checkpoints, item outcomes are appended
 * to `<id>.journal` (cheap, one line each), so a large queue isn't rewritten for every song.
 * Loading replays the journal over the checkpoint.
 */
package actor TransferSessionStore {
    private let storage: OpenShareStorage
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    package init(storage: OpenShareStorage) {
        self.storage = storage
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    private func checkpointURL(_ id: String) -> URL? { storage.file(named: "\(id).json", in: storage.sessionsDirectory) }
    private func journalURL(_ id: String) -> URL? { storage.file(named: "\(id).journal", in: storage.sessionsDirectory) }
    private func historyURL(_ id: String) -> URL? { storage.file(named: "\(id).json", in: storage.historyDirectory) }

    // MARK: Checkpoints

    /** Writes the full session and clears its journal. */
    package func save(_ session: OpenShareTransferSession) throws {
        guard let url = checkpointURL(session.id) else { throw OpenShareError.storage("Invalid transfer identifier.") }
        do {
            try storage.prepare()
            try encoder.encode(session).write(to: url, options: .atomic)
            if let journal = journalURL(session.id) { try? FileManager.default.removeItem(at: journal) }
        } catch let error as OpenShareError {
            throw error
        } catch {
            throw OpenShareError.storage("The transfer checkpoint couldn't be written.")
        }
    }

    /** Appends journal entries for [id]. */
    package func append(_ entries: [TransferJournalEntry], to id: String) throws {
        guard !entries.isEmpty, let url = journalURL(id) else { return }
        var blob = Data()
        for entry in entries {
            guard let line = try? encoder.encode(entry) else { continue }
            blob.append(line)
            blob.append(0x0A)
        }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: blob)
            } else {
                try storage.prepare()
                try blob.write(to: url, options: .atomic)
            }
        } catch {
            throw OpenShareError.storage("The transfer journal couldn't be written.")
        }
    }

    /** The session with its journal replayed, and the last insertion intent that was never confirmed (if any). */
    package func load(_ id: String) -> (session: OpenShareTransferSession, unconfirmed: TransferJournalEntry?)? {
        guard let url = checkpointURL(id), let data = try? Data(contentsOf: url),
              var session = try? decoder.decode(OpenShareTransferSession.self, from: data) else { return nil }
        var unconfirmed: TransferJournalEntry?
        if let journal = journalURL(id), let blob = try? Data(contentsOf: journal) {
            var indexByID: [String: Int] = [:]
            for (index, item) in session.items.enumerated() { indexByID[item.id] = index }
            var pending: (ids: [String], tracks: [OpenShareCatalogTrack], classes: [OpenShareMatchClassification?])?
            for line in blob.split(separator: 0x0A) {
                guard let entry = try? decoder.decode(TransferJournalEntry.self, from: Data(line)) else { continue }
                switch entry {
                case let .intent(ids, tracks, classes, _):
                    pending = (ids, tracks, classes)
                    unconfirmed = entry
                case let .committed(ids):
                    if let pending, pending.ids == ids {
                        for (offset, itemID) in ids.enumerated() {
                            guard let index = indexByID[itemID], offset < pending.tracks.count else { continue }
                            session.items[index].state = .done
                            session.items[index].operation = nil
                            session.items[index].failure = nil
                            session.items[index].destinationTrack = pending.tracks[offset]
                            session.items[index].classification = offset < pending.classes.count ? pending.classes[offset] : nil
                        }
                    }
                    pending = nil
                    unconfirmed = nil
                case let .failed(itemID, failure):
                    guard let index = indexByID[itemID] else { continue }
                    session.items[index].state = .error
                    session.items[index].operation = nil
                    session.items[index].failure = failure
                    session.items[index].destinationTrack = nil
                }
            }
        }
        return (session, unconfirmed)
    }

    package func allSessions() -> [OpenShareTransferSession] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: storage.sessionsDirectory, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension == "json" }
            .compactMap { load($0.deletingPathExtension().lastPathComponent)?.session }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /** Removes the checkpoint, journal, history record, picked artwork and generated document of [id]. */
    package func delete(_ id: String) {
        let manager = FileManager.default
        if let loaded = load(id)?.session {
            if let name = loaded.documentFileName, let url = storage.documentURL(fileName: name) { try? manager.removeItem(at: url) }
            if case let .custom(fileName) = loaded.artworkSelection, let url = storage.artworkURL(fileName: fileName) { try? manager.removeItem(at: url) }
        }
        for url in [checkpointURL(id), journalURL(id), historyURL(id), storage.documentURL(fileName: "\(id).openshare")] {
            if let url { try? manager.removeItem(at: url) }
        }
    }

    // MARK: History

    package func saveHistory(_ entry: OpenShareHistoryEntry) {
        guard let url = historyURL(entry.id), let data = try? encoder.encode(entry) else { return }
        try? storage.prepare()
        try? data.write(to: url, options: .atomic)
        pruneStorage()
    }

    /**
     * Keeps storage bounded: history to `OpenShareLimits.maxHistoryEntries`, finished sessions
     * to `OpenShareLimits.maxStoredTerminalSessions`, and deletes generated documents and picked
     * artwork with no session or history entry left. Sessions that can still resume are never
     * pruned. Runs after every finished transfer and when a client starts.
     */
    package func pruneStorage() {
        pruneHistory()
        pruneTerminalSessions()
        pruneOrphanedFiles()
    }

    private func pruneHistory() {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: storage.historyDirectory, includingPropertiesForKeys: nil) else { return }
        let json = files.filter { $0.pathExtension == "json" }
        guard json.count > OpenShareLimits.maxHistoryEntries else { return }
        // Undecodable entries sort as oldest, so corruption doesn't protect a file from pruning.
        let dated: [(url: URL, date: Date)] = json.map { url in
            let date = (try? decoder.decode(OpenShareHistoryEntry.self, from: Data(contentsOf: url)))?.completedAt ?? .distantPast
            return (url, date)
        }.sorted { $0.date > $1.date }
        for extra in dated.dropFirst(OpenShareLimits.maxHistoryEntries) {
            try? manager.removeItem(at: extra.url)
        }
    }

    private func pruneTerminalSessions() {
        let terminal = allSessions().filter(\.status.isTerminal)
        guard terminal.count > OpenShareLimits.maxStoredTerminalSessions else { return }
        for old in terminal.dropFirst(OpenShareLimits.maxStoredTerminalSessions) {
            delete(old.id)
        }
    }

    private func pruneOrphanedFiles() {
        let manager = FileManager.default
        guard let checkpoints = try? manager.contentsOfDirectory(at: storage.sessionsDirectory, includingPropertiesForKeys: nil),
              let history = try? manager.contentsOfDirectory(at: storage.historyDirectory, includingPropertiesForKeys: nil),
              let documents = try? manager.contentsOfDirectory(at: storage.documentsDirectory, includingPropertiesForKeys: nil) else { return }
        let live = Set(
            checkpoints.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }
        ).union(
            history.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }
        )
        for document in documents where document.pathExtension == "openshare" {
            if !live.contains(document.deletingPathExtension().lastPathComponent) {
                try? manager.removeItem(at: document)
            }
        }
        // Picked covers are "<id>-artwork"; one with no session left is abandoned. Only files
        // older than an hour are removed: a cover is stored just before its session is created,
        // so a fresh file may legitimately have no checkpoint yet.
        let hourAgo = Date().addingTimeInterval(-3600)
        for file in checkpoints where file.lastPathComponent.hasSuffix("-artwork") {
            let name = file.lastPathComponent
            let id = String(name.dropLast("-artwork".count))
            guard !live.contains(id) else { continue }
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < hourAgo { try? manager.removeItem(at: file) }
        }
    }

    package func history() -> [OpenShareHistoryEntry] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: storage.historyDirectory, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(OpenShareHistoryEntry.self, from: Data(contentsOf: $0)) }
            .sorted { $0.completedAt > $1.completedAt }
    }
}
