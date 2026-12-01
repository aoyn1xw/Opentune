import Foundation
import OpenTuneCore

struct MotionArtworkAsset: Hashable, Sendable {
    let id: String
    let source: MotionArtworkSource
    let videoURL: URL
    let previewURL: URL?

    var artworkID: String { MotionArtworkPolicy.artworkID(assetID: id) }
}

struct MotionArtworkRequest: Hashable, Sendable {
    let keys: [String]
    let localFileName: String?

    init(song: Song) {
        keys = MotionArtworkPolicy.lookupKeys(for: song)
        localFileName = song.localFileName
    }

    init(albumKeys: [String]) {
        keys = albumKeys
        localFileName = nil
    }

    var id: String { (keys + [localFileName ?? ""]).joined(separator: "\u{1F}") }
}

protocol MotionArtworkProvider: Sendable {
    var source: MotionArtworkSource { get }
    var requiresNetwork: Bool { get }
    func asset(for request: MotionArtworkRequest) async -> MotionArtworkAsset?
}

extension Notification.Name {
    static let motionArtworkCacheCleared = Notification.Name("com.opentune.motionArtwork.cacheCleared")
}

actor MotionArtworkUserStore: MotionArtworkProvider {
    static let shared = MotionArtworkUserStore()

    nonisolated let source = MotionArtworkSource.userSupplied
    nonisolated let requiresNetwork = false

    private var directory: URL?
    private var index: MotionArtworkIndex?

    func asset(for request: MotionArtworkRequest) -> MotionArtworkAsset? {
        guard let record = loaded().record(matching: request.keys) else { return nil }
        let root = root()
        let video = root.appendingPathComponent(record.videoFileName)
        guard FileManager.default.fileExists(atPath: video.path) else { return nil }
        let preview = record.previewFileName.map { root.appendingPathComponent($0) }
        return MotionArtworkAsset(
            id: record.id,
            source: .userSupplied,
            videoURL: video,
            previewURL: preview.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        )
    }

    func hasArtwork(keys: [String]) -> Bool {
        asset(for: MotionArtworkRequest(albumKeys: keys)) != nil
    }

    func install(_ rendition: MotionArtworkRendition, keys: [String], title: String) throws {
        let root = root()
        let id = "user-\(UUID().uuidString.lowercased())"
        let videoName = "\(id).mp4"
        let previewName = "\(id).jpg"
        do {
            try FileManager.default.moveItem(at: rendition.videoURL, to: root.appendingPathComponent(videoName))
            try FileManager.default.moveItem(at: rendition.previewURL, to: root.appendingPathComponent(previewName))
        } catch {
            rendition.discard()
            try? FileManager.default.removeItem(at: root.appendingPathComponent(videoName))
            throw error
        }
        var next = loaded()
        let replaced = next.insert(MotionArtworkRecord(
            id: id, keys: keys, title: title, videoFileName: videoName, previewFileName: previewName,
            durationSeconds: rendition.durationSeconds, pixelSide: rendition.pixelSide,
            byteCount: rendition.byteCount, addedAt: Date()
        ))
        do {
            try persist(next)
        } catch {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(videoName))
            try? FileManager.default.removeItem(at: root.appendingPathComponent(previewName))
            throw error
        }
        index = next
        deleteFiles(of: replaced)
    }

    @discardableResult
    func remove(keys: [String]) throws -> Bool {
        var next = loaded()
        let removed = next.remove(keys: keys)
        guard !removed.isEmpty else { return false }
        try persist(next)
        index = next
        deleteFiles(of: removed)
        return true
    }

    private func root() -> URL {
        if let directory { return directory }
        let url = OpenTuneCacheLocations.authoritativeRoot.appendingPathComponent("MotionArtwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directory = url
        return url
    }

    private func loaded() -> MotionArtworkIndex {
        if let index { return index }
        let url = root().appendingPathComponent("index.json")
        let value = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(MotionArtworkIndex.self, from: $0) } ?? MotionArtworkIndex()
        index = value
        return value
    }

    private func persist(_ value: MotionArtworkIndex) throws {
        let data = try JSONEncoder().encode(value)
        try data.write(to: root().appendingPathComponent("index.json"), options: .atomic)
    }

    private func deleteFiles(of records: [MotionArtworkRecord]) {
        let root = root()
        for record in records {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(record.videoFileName))
            if let preview = record.previewFileName {
                try? FileManager.default.removeItem(at: root.appendingPathComponent(preview))
            }
        }
    }
}

actor MotionArtworkCache: FeatureCacheParticipant {
    static let shared = MotionArtworkCache()

    nonisolated let cacheID = "motionArtwork"
    nonisolated let cacheDisplayName = "Motion Artwork"

    private var directory: URL?
    private var negative: MotionArtworkNegativeCache?
    private var pinned: Set<String> = []

    func asset(forKey key: String) -> MotionArtworkAsset? {
        let video = root().appendingPathComponent("\(key).mp4")
        guard FileManager.default.fileExists(atPath: video.path) else { return nil }
        let preview = root().appendingPathComponent("\(key).jpg")
        let now = Date()
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: video.path)
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: preview.path)
        return MotionArtworkAsset(
            id: key,
            source: .embedded,
            videoURL: video,
            previewURL: FileManager.default.fileExists(atPath: preview.path) ? preview : nil
        )
    }

    func store(_ rendition: MotionArtworkRendition, forKey key: String) -> MotionArtworkAsset? {
        let root = root()
        let video = root.appendingPathComponent("\(key).mp4")
        let preview = root.appendingPathComponent("\(key).jpg")
        try? FileManager.default.removeItem(at: video)
        try? FileManager.default.removeItem(at: preview)
        do {
            try FileManager.default.moveItem(at: rendition.videoURL, to: video)
            try FileManager.default.moveItem(at: rendition.previewURL, to: preview)
        } catch {
            rendition.discard()
            try? FileManager.default.removeItem(at: video)
            return nil
        }
        var entries = loadedNegative()
        if entries.entries[key] != nil {
            entries.forget(key)
            negative = entries
            persist(entries)
        }
        pruneFiles()
        return asset(forKey: key)
    }

    func isKnownMissing(_ key: String) -> Bool {
        loadedNegative().isKnownMissing(key)
    }

    func recordMissing(_ key: String) {
        var entries = loadedNegative()
        entries.record(key)
        negative = entries
        persist(entries)
    }

    func setPinned(_ keys: Set<String>) {
        pinned = keys
    }

    func cacheMetrics() -> FeatureCacheMetrics {
        let usage = FeatureCacheDirectory.usage(of: root())
        return FeatureCacheMetrics(
            id: cacheID, displayName: cacheDisplayName, diskBytes: usage.bytes,
            diskEntries: usage.entries, memoryEntries: negative?.entries.count ?? 0
        )
    }

    func purgeCacheMemory() {
        negative = nil
    }

    func clearCache() async {
        let root = root()
        for url in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: url)
        }
        negative = MotionArtworkNegativeCache()
        pinned = []
        await MainActor.run {
            NotificationCenter.default.post(name: .motionArtworkCacheCleared, object: nil)
        }
    }

    func pruneCache() {
        var entries = loadedNegative()
        let before = entries
        entries.prune()
        if entries != before {
            negative = entries
            persist(entries)
        }
        pruneFiles()
    }

    private func pruneFiles() {
        let root = root()
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys)) ?? []
        var groups: [String: (bytes: Int64, modified: Date, urls: [URL])] = [:]
        for url in files where url.lastPathComponent != "negative.json" {
            let values = try? url.resourceValues(forKeys: Set(keys))
            let key = url.deletingPathExtension().lastPathComponent
            var group = groups[key] ?? (0, .distantPast, [])
            group.bytes += Int64(values?.fileSize ?? 0)
            group.modified = max(group.modified, values?.contentModificationDate ?? .distantPast)
            group.urls.append(url)
            groups[key] = group
        }
        var total = groups.values.reduce(Int64(0)) { $0 + $1.bytes }
        for (key, group) in groups.sorted(by: { $0.value.modified < $1.value.modified }) {
            guard total > MotionArtworkPolicy.cacheByteLimit else { break }
            guard !pinned.contains(key) else { continue }
            group.urls.forEach { try? FileManager.default.removeItem(at: $0) }
            total -= group.bytes
        }
    }

    private func root() -> URL {
        if let directory { return directory }
        let url = FeatureCacheDirectory.url("MotionArtwork")
        directory = url
        return url
    }

    private func loadedNegative() -> MotionArtworkNegativeCache {
        if let negative { return negative }
        let url = root().appendingPathComponent("negative.json")
        let value = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(MotionArtworkNegativeCache.self, from: $0) } ?? MotionArtworkNegativeCache()
        negative = value
        return value
    }

    private func persist(_ value: MotionArtworkNegativeCache) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: root().appendingPathComponent("negative.json"), options: .atomic)
    }
}

struct MotionArtworkEmbeddedProvider: MotionArtworkProvider {
    let source = MotionArtworkSource.embedded
    let requiresNetwork = false

    func asset(for request: MotionArtworkRequest) async -> MotionArtworkAsset? {
        guard let name = request.localFileName else { return nil }
        let file = OpenTuneCacheLocations.authoritativeRoot
            .appendingPathComponent("Imported", isDirectory: true)
            .appendingPathComponent(name)
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let bytes = values.fileSize else { return nil }
        let key = MotionArtworkPolicy.cacheKey(
            source: .embedded,
            identifier: name,
            fingerprint: MotionArtworkPolicy.fingerprint(byteCount: Int64(bytes), modifiedAt: values.contentModificationDate)
        )
        let cache = MotionArtworkCache.shared
        if let cached = await cache.asset(forKey: key) { return cached }
        if await cache.isKnownMissing(key) { return nil }
        guard let hasVideo = await MotionArtworkProcessor.hasVideoTrack(file) else { return nil }
        guard hasVideo else {
            await cache.recordMissing(key)
            return nil
        }
        let conditions = await BackgroundWorkCoordinator.shared.currentConditions()
        guard MotionArtworkPolicy.canExtractEmbedded(
            lowPowerMode: conditions.isLowPowerModeEnabled,
            thermalStateRaw: conditions.thermalStateRaw,
            memoryPressured: conditions.isMemoryPressured
        ) else { return nil }
        do {
            let rendition = try await BackgroundWorkCoordinator.shared.run(lane: .artwork, priority: .visibleContent) {
                try await MotionArtworkProcessor.makeRendition(from: file)
            }
            return await cache.store(rendition, forKey: key)
        } catch is CancellationError {
            return nil
        } catch {
            if error is MotionArtworkError { await cache.recordMissing(key) }
            return nil
        }
    }
}
