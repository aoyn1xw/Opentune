import Foundation

package enum TransferJournalEntry: Codable, Sendable {
    case intent(itemIDs: [String], tracks: [OpenShareCatalogTrack], classifications: [OpenShareMatchClassification?], index: Int)
    case committed(itemIDs: [String])
    case failed(itemID: String, failure: OpenShareTrackFailure)
}

package actor TransferSessionStore {
    private static let maxOpenJournals = 8

    private let storage: OpenShareStorage
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var journalHandles: [String: FileHandle] = [:]
    private var storagePrepared = false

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

    private func ensurePrepared() throws {
        guard !storagePrepared else { return }
        try storage.prepare()
        storagePrepared = true
    }

    private func closeJournal(for id: String) {
        guard let handle = journalHandles.removeValue(forKey: id) else { return }
        try? handle.close()
    }

    package func save(_ session: OpenShareTransferSession) throws {
        guard let url = checkpointURL(session.id) else { throw OpenShareError.storage("Invalid transfer identifier.") }
        closeJournal(for: session.id)
        do {
            try ensurePrepared()
            let encoded = try encoder.encode(session)
            do {
                try encoded.write(to: url, options: .atomic)
            } catch {
                storagePrepared = false
                try storage.prepare()
                storagePrepared = true
                try encoded.write(to: url, options: .atomic)
            }
            if let journal = journalURL(session.id) { try? FileManager.default.removeItem(at: journal) }
        } catch let error as OpenShareError {
            throw error
        } catch {
            throw OpenShareError.storage("The transfer checkpoint couldn't be written.")
        }
    }

    package func append(_ entries: [TransferJournalEntry], to id: String) throws {
        guard !entries.isEmpty, let url = journalURL(id) else { return }
        var blob = Data()
        for entry in entries {
            guard let line = try? encoder.encode(entry) else { continue }
            blob.append(line)
            blob.append(0x0A)
        }
        guard !blob.isEmpty else { return }
        do {
            try writeJournal(blob, id: id, url: url)
        } catch {
            throw OpenShareError.storage("The transfer journal couldn't be written.")
        }
    }

    private func writeJournal(_ blob: Data, id: String, url: URL) throws {
        if let handle = journalHandles[id] {
            do {
                try handle.write(contentsOf: blob)
                return
            } catch {
                closeJournal(for: id)
            }
        }
        if journalHandles.count >= Self.maxOpenJournals, let evicted = journalHandles.keys.first {
            closeJournal(for: evicted)
        }
        try ensurePrepared()
        if !FileManager.default.fileExists(atPath: url.path) {
            do {
                try blob.write(to: url, options: .atomic)
            } catch {
                storagePrepared = false
                try storage.prepare()
                storagePrepared = true
                try blob.write(to: url, options: .atomic)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                do {
                    try handle.seekToEnd()
                    journalHandles[id] = handle
                } catch {
                    try? handle.close()
                }
            }
            return
        }
        let handle = try FileHandle(forWritingTo: url)
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: blob)
            journalHandles[id] = handle
        } catch {
            try? handle.close()
            throw error
        }
    }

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

    package func delete(_ id: String) {
        deleteSessionFiles(id, includeHistoryAndDocument: true)
    }

    private func deleteSessionFiles(_ id: String, includeHistoryAndDocument: Bool) {
        closeJournal(for: id)
        let manager = FileManager.default
        if let loaded = load(id)?.session {
            if includeHistoryAndDocument, let name = loaded.documentFileName, let url = storage.documentURL(fileName: name) {
                try? manager.removeItem(at: url)
            }
            if case let .custom(fileName) = loaded.artworkSelection, let url = storage.artworkURL(fileName: fileName) {
                try? manager.removeItem(at: url)
            }
        }
        var urls = [checkpointURL(id), journalURL(id)]
        if includeHistoryAndDocument {
            urls.append(historyURL(id))
            urls.append(storage.documentURL(fileName: "\(id).openshare"))
        }
        for url in urls {
            if let url { try? manager.removeItem(at: url) }
        }
    }

    package func saveHistory(_ entry: OpenShareHistoryEntry) {
        guard let url = historyURL(entry.id), let data = try? encoder.encode(entry) else { return }
        try? ensurePrepared()
        if (try? data.write(to: url, options: .atomic)) == nil {
            storagePrepared = false
            try? storage.prepare()
            storagePrepared = true
            try? data.write(to: url, options: .atomic)
        }
        pruneStorage()
    }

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
            deleteSessionFiles(old.id, includeHistoryAndDocument: false)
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
