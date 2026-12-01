import Foundation

public struct FeatureCacheMetrics: Equatable, Sendable, Identifiable {
    public var id: String
    public var displayName: String
    public var diskBytes: Int64
    public var diskEntries: Int
    public var memoryEntries: Int

    public init(id: String, displayName: String, diskBytes: Int64 = 0, diskEntries: Int = 0, memoryEntries: Int = 0) {
        self.id = id
        self.displayName = displayName
        self.diskBytes = diskBytes
        self.diskEntries = diskEntries
        self.memoryEntries = memoryEntries
    }
}

public protocol FeatureCacheParticipant: Sendable {
    var cacheID: String { get }
    var cacheDisplayName: String { get }
    func cacheMetrics() async -> FeatureCacheMetrics
    func purgeCacheMemory() async
    func clearCache() async
    func pruneCache() async
}

public extension FeatureCacheParticipant {
    func pruneCache() async {}
}

public enum FeatureCacheDirectory {
    public static func url(_ name: String) -> URL {
        let dir = OpenTuneCacheLocations.disposableRoot.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func usage(of directory: URL) -> (bytes: Int64, entries: Int) {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return (0, 0) }
        var bytes: Int64 = 0
        var entries = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            bytes += Int64(values.fileSize ?? 0)
            entries += 1
        }
        return (bytes, entries)
    }

    public static func prune(_ directory: URL, maxBytes: Int64, maxAge: TimeInterval? = nil, now: Date = Date()) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let resourceKeys = Set(keys)
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        var files: [(url: URL, bytes: Int64, modified: Date)] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: resourceKeys), values.isRegularFile == true else { continue }
            files.append((url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast))
        }
        var total = files.reduce(Int64(0)) { $0 + $1.bytes }
        let expiration = maxAge.map { now.addingTimeInterval(-$0) }
        guard total > maxBytes || expiration.map({ cutoff in files.contains { $0.modified < cutoff } }) == true else { return }
        for file in files.sorted(by: { $0.modified < $1.modified }) {
            let expired = expiration.map { file.modified < $0 } ?? false
            guard expired || total > maxBytes else { break }
            do {
                try FileManager.default.removeItem(at: file.url)
                total -= file.bytes
            } catch {
                continue
            }
        }
    }
}
