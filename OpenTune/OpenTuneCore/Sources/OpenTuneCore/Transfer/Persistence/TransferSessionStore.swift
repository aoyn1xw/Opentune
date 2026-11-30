import Foundation

/**
 * Persists transfer sessions, one JSON file per session (`session-<id>.json`)
 * in [directory]. Writes are atomic; a file that can't be decoded is renamed to
 * `….corrupt` and skipped, so one damaged session never hides the others. A file
 * written by a newer schema is left untouched and skipped.
 */
public actor TransferSessionStore {
    public static let currentSchemaVersion = 1

    public nonisolated let directory: URL
    /** Thread-safe storage shared with `TransferCoordinator`, whose synchronous methods persist directly. */
    nonisolated let files: TransferSessionFiles

    public init(directory: URL) {
        self.directory = directory
        files = TransferSessionFiles(directory: directory)
    }

    /** All sessions, newest first. */
    public func all() -> [TransferSession] { files.all() }

    public func session(_ id: String) -> TransferSession? { files.session(id) }

    /** Saves [session], setting its `updatedAt` to now. */
    public func save(_ session: TransferSession) throws {
        try files.persist(session)
    }

    public func delete(_ id: String) throws {
        try files.delete(id)
    }
}

/** The session files and their in-memory cache, guarded by a lock. */
final class TransferSessionFiles: @unchecked Sendable {
    static let filePrefix = "session-"

    private struct Document: Codable {
        var schemaVersion: Int
        var session: TransferSession
    }

    let directory: URL
    private let lock = NSLock()
    private var cache: [String: TransferSession]

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        cache = Self.loadAll(from: directory)
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    func all() -> [TransferSession] {
        locked { Array(cache.values) }.sorted { a, b in
            a.createdAt != b.createdAt ? a.createdAt > b.createdAt : a.id < b.id
        }
    }

    func session(_ id: String) -> TransferSession? { locked { cache[id] } }

    func contains(_ id: String) -> Bool { locked { cache[id] != nil } }

    /** Saves and returns the session as stored (with the new `updatedAt`). */
    @discardableResult
    func persist(_ session: TransferSession) throws -> TransferSession {
        var stored = session
        stored.updatedAt = Date()
        let data: Data
        do {
            data = try TransferFileIO.makeEncoder().encode(
                Document(schemaVersion: TransferSessionStore.currentSchemaVersion, session: stored))
        } catch {
            throw TransferError.storage(error.localizedDescription)
        }
        try locked {
            try TransferFileIO.writeAtomically(data, to: fileURL(for: stored.id))
            cache[stored.id] = stored
        }
        return stored
    }

    func delete(_ id: String) throws {
        let url = fileURL(for: id)
        try locked {
            if FileManager.default.fileExists(atPath: url.path) {
                do {
                    try FileManager.default.removeItem(at: url)
                } catch {
                    throw TransferError.storage(error.localizedDescription)
                }
            }
            cache[id] = nil
        }
    }

    private func fileURL(for id: String) -> URL {
        directory.appendingPathComponent(Self.filePrefix + Self.safeFileComponent(id) + ".json")
    }

    /** Ids made of ASCII letters, digits, `-` and `_` are used as-is; anything else is hex-encoded. */
    static func safeFileComponent(_ id: String) -> String {
        let plain = id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
        }
        if plain, !id.isEmpty, id.utf8.count <= 128 { return id }
        return "x" + String(id.utf8.map { String(format: "%02x", $0) }.joined().prefix(200))
    }

    private static func loadAll(from directory: URL) -> [String: TransferSession] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [:] }
        var result: [String: TransferSession] = [:]
        for name in names.sorted() where name.hasPrefix(filePrefix) && name.hasSuffix(".json") {
            let url = directory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url) else { continue }
            do {
                let doc = try JSONDecoder().decode(Document.self, from: data)
                if let existing = result[doc.session.id], existing.updatedAt > doc.session.updatedAt { continue }
                result[doc.session.id] = doc.session
            } catch {
                if let version = TransferFileIO.schemaVersion(of: data), version > TransferSessionStore.currentSchemaVersion {
                    continue // Written by a newer OpenTune; leave it for that version.
                }
                TransferFileIO.moveAside(url)
            }
        }
        return result
    }
}
