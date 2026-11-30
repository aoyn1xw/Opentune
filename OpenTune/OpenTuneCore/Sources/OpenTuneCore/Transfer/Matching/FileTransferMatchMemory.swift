import Foundation

/**
 * Validated matches (user-accepted, or exact/high automatic ones) kept in a JSON
 * file so later transfers resolve the same recordings instantly. Keyed by ISRC
 * ("isrc:USRC17607839") and by provider id ("provider:spotify:4uLU6hMC…").
 * Bounded to `capacity` keys, least recently used dropped first. Writes are
 * atomic and coalesced; call `flush()` to write now. A file that can't be read
 * is moved aside to "<name>.corrupt" and the memory starts empty.
 */
public actor FileTransferMatchMemory: TransferMatchMemory {
    public static let defaultFileName = "transfer-match-memory.json"

    public nonisolated let fileURL: URL
    public nonisolated let capacity: Int
    private let saveDelay: TimeInterval

    private struct Entry: Codable {
        var song: Song
        var lastUsed: Int64
    }

    private struct FileContents: Codable {
        var version: Int
        var tick: Int64
        var entries: [String: Entry]
    }

    private var entries: [String: Entry] = [:]
    private var tick: Int64 = 0
    private var loaded = false
    private var dirty = false
    private var saveTask: Task<Void, Never>?

    public init(directory: URL, fileName: String = FileTransferMatchMemory.defaultFileName, capacity: Int = 20_000, saveDelay: TimeInterval = 1) {
        self.fileURL = directory.appendingPathComponent(fileName)
        self.capacity = max(1, capacity)
        self.saveDelay = max(0, saveDelay)
    }

    public var count: Int {
        loadIfNeeded()
        return entries.count
    }

    public func song(forISRC isrc: String) async -> Song? {
        guard let normalized = TrackIdentifiers.normalizeISRC(isrc) else { return nil }
        return lookup(Self.isrcKey(normalized))
    }

    public func song(forProvider provider: String, id: String) async -> Song? {
        guard !provider.isEmpty, !id.isEmpty else { return nil }
        return lookup(Self.providerKey(provider, id))
    }

    public func remember(_ song: Song, for track: SourceTrack) async {
        loadIfNeeded()
        var keys: [String] = []
        if let isrc = track.identifiers.isrc { keys.append(Self.isrcKey(isrc)) }
        for (provider, id) in track.identifiers.providerIds.sorted(by: { $0.key < $1.key }) where !provider.isEmpty && !id.isEmpty {
            keys.append(Self.providerKey(provider, id))
        }
        guard !keys.isEmpty else { return }
        for key in keys {
            tick += 1
            entries[key] = Entry(song: song, lastUsed: tick)
        }
        evictIfNeeded()
        scheduleSave()
    }

    /** Drops one remembered match, e.g. after the user rejects it. */
    public func forget(track: SourceTrack) {
        loadIfNeeded()
        var removed = false
        if let isrc = track.identifiers.isrc { removed = entries.removeValue(forKey: Self.isrcKey(isrc)) != nil || removed }
        for (provider, id) in track.identifiers.providerIds {
            removed = entries.removeValue(forKey: Self.providerKey(provider, id)) != nil || removed
        }
        if removed { scheduleSave() }
    }

    public func removeAll() {
        loadIfNeeded()
        entries.removeAll()
        scheduleSave()
    }

    /** Writes pending changes now. */
    public func flush() {
        saveTask?.cancel()
        saveTask = nil
        save()
    }

    // MARK: - Private

    static func isrcKey(_ isrc: String) -> String { "isrc:\(isrc)" }
    static func providerKey(_ provider: String, _ id: String) -> String { "provider:\(provider):\(id)" }

    private func lookup(_ key: String) -> Song? {
        loadIfNeeded()
        guard var entry = entries[key] else { return nil }
        tick += 1
        entry.lastUsed = tick
        entries[key] = entry
        scheduleSave()
        return entry.song
    }

    private func evictIfNeeded() {
        guard entries.count > capacity else { return }
        let overflow = entries.count - capacity
        let oldest = entries.sorted { $0.value.lastUsed < $1.value.lastUsed }.prefix(overflow).map(\.key)
        for key in oldest { entries[key] = nil }
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        let manager = FileManager.default
        guard manager.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            let contents = try JSONDecoder().decode(FileContents.self, from: data)
            entries = contents.entries
            tick = max(contents.tick, entries.values.map(\.lastUsed).max() ?? 0)
            evictIfNeeded()
        } catch {
            let backup = fileURL.appendingPathExtension("corrupt")
            try? manager.removeItem(at: backup)
            if (try? manager.moveItem(at: fileURL, to: backup)) == nil {
                try? manager.removeItem(at: fileURL)
            }
            entries = [:]
            tick = 0
        }
    }

    private func scheduleSave() {
        dirty = true
        guard saveTask == nil else { return }
        let delay = saveDelay
        saveTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            await self?.saveFromTask()
        }
    }

    private func saveFromTask() {
        saveTask = nil
        save()
    }

    private func save() {
        guard dirty else { return }
        dirty = false
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(FileContents(version: 1, tick: tick, entries: entries))
            try data.write(to: fileURL, options: .atomic)
        } catch {
            dirty = true
        }
    }
}
