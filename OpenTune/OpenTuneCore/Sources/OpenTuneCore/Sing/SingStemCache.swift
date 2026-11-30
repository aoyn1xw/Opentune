import Foundation

public actor SingStemCache {
    public static let shared = SingStemCache()

    private struct Manifest: Codable {
        var videoId: String
        var sourceSHA256Hex: String
        var sourceSizeBytes: Int64
        var modelID: SingModelID
        var pipelineRevision: Int
        var sampleRate: Double
        var durationSeconds: Double
        var createdAt: Date
        var lastUsedAt: Date
    }

    public static let pipelineRevision = 1

    private static let maxTotalBytes: Int64 = 2 * 1024 * 1024 * 1024
    private static let maxEntries = 200
    private static let vocalsFileName = "vocals.wav"
    private static let instrumentalFileName = "instrumental.wav"
    private static let manifestFileName = "manifest.json"

    private let directory: URL

    public init(baseDirectory: URL? = nil) {
        let base = baseDirectory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune", isDirectory: true)
        self.directory = base.appendingPathComponent("SingStems", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func stems(for videoId: String, sourceURL: URL) async -> SingSeparatedStems? {
        let folder = directory.appendingPathComponent(videoId, isDirectory: true)
        let manifestURL = folder.appendingPathComponent(Self.manifestFileName)
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.pipelineRevision == Self.pipelineRevision,
              manifest.videoId == videoId else {
            return nil
        }
        let vocalsURL = folder.appendingPathComponent(Self.vocalsFileName)
        let instrumentalURL = folder.appendingPathComponent(Self.instrumentalFileName)
        guard FileManager.default.fileExists(atPath: vocalsURL.path),
              FileManager.default.fileExists(atPath: instrumentalURL.path) else {
            return nil
        }
        let sourceSize = (try? FileManager.default.attributesOfItem(atPath: sourceURL.path)[.size] as? Int64) ?? -1
        guard sourceSize == manifest.sourceSizeBytes else { return nil }
        let sourceHash = await Task.detached { SingSHA256.hashFile(at: sourceURL) }.value
        guard sourceHash?.lowercased() == manifest.sourceSHA256Hex.lowercased() else { return nil }
        var updated = manifest
        updated.lastUsedAt = Date()
        if let encoded = try? JSONEncoder().encode(updated) {
            try? encoded.write(to: manifestURL, options: .atomic)
        }
        return SingSeparatedStems(
            videoId: videoId, vocalsURL: vocalsURL, instrumentalURL: instrumentalURL,
            modelID: manifest.modelID, sourceSHA256Hex: manifest.sourceSHA256Hex,
            durationSeconds: manifest.durationSeconds, sampleRate: manifest.sampleRate
        )
    }

    public func store(
        videoId: String,
        sourceURL: URL,
        modelID: SingModelID,
        sampleRate: Double,
        durationSeconds: Double,
        vocalsTempURL: URL,
        instrumentalTempURL: URL
    ) async throws -> SingSeparatedStems {
        guard let sourceHash = await Task.detached(operation: { SingSHA256.hashFile(at: sourceURL) }).value else {
            throw SingError.noLocalFile
        }
        let sourceSize = (try? FileManager.default.attributesOfItem(atPath: sourceURL.path)[.size] as? Int64) ?? -1
        let folder = directory.appendingPathComponent(videoId, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let vocalsURL = folder.appendingPathComponent(Self.vocalsFileName)
        let instrumentalURL = folder.appendingPathComponent(Self.instrumentalFileName)
        try? FileManager.default.removeItem(at: vocalsURL)
        try? FileManager.default.removeItem(at: instrumentalURL)
        try FileManager.default.moveItem(at: vocalsTempURL, to: vocalsURL)
        try FileManager.default.moveItem(at: instrumentalTempURL, to: instrumentalURL)
        let manifest = Manifest(
            videoId: videoId, sourceSHA256Hex: sourceHash, sourceSizeBytes: sourceSize,
            modelID: modelID, pipelineRevision: Self.pipelineRevision,
            sampleRate: sampleRate, durationSeconds: durationSeconds,
            createdAt: Date(), lastUsedAt: Date()
        )
        if let encoded = try? JSONEncoder().encode(manifest) {
            try? encoded.write(to: folder.appendingPathComponent(Self.manifestFileName), options: .atomic)
        }
        await pruneIfNeeded()
        return SingSeparatedStems(
            videoId: videoId, vocalsURL: vocalsURL, instrumentalURL: instrumentalURL,
            modelID: modelID, sourceSHA256Hex: sourceHash,
            durationSeconds: durationSeconds, sampleRate: sampleRate
        )
    }

    public func remove(videoId: String) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(videoId, isDirectory: true))
    }

    public func removeAll() {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for entry in entries { try? FileManager.default.removeItem(at: entry) }
    }

    public func totalSizeBytes() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    public func entryCount() -> Int {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))?.count ?? 0
    }

    private func pruneIfNeeded() async {
        guard let folders = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        var manifests: [(folder: URL, manifest: Manifest)] = []
        for folder in folders {
            let url = folder.appendingPathComponent(Self.manifestFileName)
            guard let data = try? Data(contentsOf: url),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { continue }
            manifests.append((folder, manifest))
        }
        manifests.sort { $0.manifest.lastUsedAt < $1.manifest.lastUsedAt }
        var total = totalSizeBytes()
        var index = 0
        while (total > Self.maxTotalBytes || manifests.count - index > Self.maxEntries),
              index < manifests.count {
            let victim = manifests[index]
            index += 1
            let size = folderSize(victim.folder)
            try? FileManager.default.removeItem(at: victim.folder)
            total -= size
        }
    }

    private func folderSize(_ folder: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
