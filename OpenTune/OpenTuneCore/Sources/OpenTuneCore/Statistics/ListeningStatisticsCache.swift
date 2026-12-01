import Foundation

public actor ListeningStatisticsCache: FeatureCacheParticipant {
    public static let shared = ListeningStatisticsCache { FeatureCacheDirectory.url("ListeningStatistics") }

    public nonisolated let cacheID = "listening-statistics"
    public nonisolated let cacheDisplayName = "Listening Statistics"

    private struct Envelope<Value: Codable>: Codable {
        var key: String
        var signature: String
        var value: Value
    }

    private let directoryProvider: @Sendable () -> URL
    private var resolvedDirectory: URL?
    private var memory: [String: (signature: String, data: Data)] = [:]
    private var order: [String] = []
    private let memoryLimit: Int
    private let diskLimit: Int64

    public init(memoryLimit: Int = 24, diskLimit: Int64 = 8 * 1_024 * 1_024, directory: @escaping @Sendable () -> URL) {
        self.memoryLimit = memoryLimit
        self.diskLimit = diskLimit
        directoryProvider = directory
    }

    private var directory: URL {
        if let resolvedDirectory { return resolvedDirectory }
        let url = directoryProvider()
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        resolvedDirectory = url
        return url
    }

    private func fileURL(_ key: String) -> URL {
        directory.appendingPathComponent(String(StatisticsKeys.fnv(key), radix: 16) + ".json")
    }

    public func value<Value: Codable & Sendable>(_ type: Value.Type, key: String, signature: String) -> Value? {
        let decoder = JSONDecoder()
        if let hit = memory[key] {
            guard hit.signature == signature else { return nil }
            return (try? decoder.decode(Envelope<Value>.self, from: hit.data))?.value
        }
        guard let data = try? Data(contentsOf: fileURL(key)),
              let envelope = try? decoder.decode(Envelope<Value>.self, from: data),
              envelope.key == key, envelope.signature == signature else { return nil }
        remember(key, signature: signature, data: data)
        return envelope.value
    }

    public func store<Value: Codable & Sendable>(_ value: Value, key: String, signature: String) {
        guard let data = try? JSONEncoder().encode(Envelope(key: key, signature: signature, value: value)) else { return }
        remember(key, signature: signature, data: data)
        try? data.write(to: fileURL(key), options: .atomic)
    }

    private func remember(_ key: String, signature: String, data: Data) {
        memory[key] = (signature, data)
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > memoryLimit { memory.removeValue(forKey: order.removeFirst()) }
    }

    public func cacheMetrics() -> FeatureCacheMetrics {
        let usage = FeatureCacheDirectory.usage(of: directory)
        return FeatureCacheMetrics(
            id: cacheID, displayName: cacheDisplayName,
            diskBytes: usage.bytes, diskEntries: usage.entries, memoryEntries: memory.count
        )
    }

    public func purgeCacheMemory() {
        memory.removeAll()
        order.removeAll()
    }

    public func clearCache() {
        purgeCacheMemory()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
    }

    public func pruneCache() {
        FeatureCacheDirectory.prune(directory, maxBytes: diskLimit, maxAge: 90 * 86_400)
    }
}
