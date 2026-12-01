import Foundation
import OpenTuneCore

struct OfflineMixCachePayload: Codable, Sendable {
    var key: String
    var generatedAt: Date
    var mixes: [OfflineMix]
}

actor OfflineMixCache: FeatureCacheParticipant {
    static let maxBytes: Int64 = 2 << 20
    static let maxAge: TimeInterval = 14 * 24 * 3600

    nonisolated let cacheID = "offline-mix"
    nonisolated let cacheDisplayName = "Offline Mix"

    private var memory: OfflineMixCachePayload?

    private var directory: URL { FeatureCacheDirectory.url("OfflineMix") }
    private var file: URL { directory.appendingPathComponent("mixes.json") }

    func load() -> OfflineMixCachePayload? {
        if let memory { return memory }
        guard let data = try? Data(contentsOf: file),
              let payload = try? JSONDecoder().decode(OfflineMixCachePayload.self, from: data) else { return nil }
        memory = payload
        return payload
    }

    func save(_ payload: OfflineMixCachePayload) {
        memory = payload
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: file, options: [.atomic])
    }

    func cacheMetrics() async -> FeatureCacheMetrics {
        let usage = FeatureCacheDirectory.usage(of: directory)
        return FeatureCacheMetrics(
            id: cacheID,
            displayName: cacheDisplayName,
            diskBytes: usage.bytes,
            diskEntries: usage.entries,
            memoryEntries: memory == nil ? 0 : 1
        )
    }

    func purgeCacheMemory() async {
        memory = nil
    }

    func clearCache() async {
        memory = nil
        try? FileManager.default.removeItem(at: file)
    }

    func pruneCache() async {
        FeatureCacheDirectory.prune(directory, maxBytes: Self.maxBytes, maxAge: Self.maxAge)
    }
}

enum OfflineMixRegeneration: Sendable {
    case mix(OfflineMix)
    case notEnoughSongs
    case superseded
}

@MainActor
final class OfflineMixStore: ObservableObject {
    static let shared = OfflineMixStore()
    nonisolated static let cacheLifetime: TimeInterval = 24 * 3600

    @Published private(set) var mixes: [OfflineMix] = []
    @Published private(set) var verifiedCount = 0
    @Published private(set) var isRefreshing = false
    @Published private(set) var generatedAt: Date?

    private struct Verified: Sendable {
        var revision: Int
        var tracks: [VerifiedLocalTrack]
        var fingerprint: String
    }

    private struct Request: Sendable {
        var revision: Int
        var sources: Library.OfflineSources
        var incompleteIds: Set<String>
        var playCounts: [String: Int]
        var lastPlayed: [String: Date]
        var likedIds: Set<String>
        var force: Bool
        var kind: OfflineMixKind?
    }

    private struct Outcome: Sendable {
        var verified: Verified
        var mixes: [OfflineMix]
        var generatedAt: Date
        var single: OfflineMix?
    }

    private weak var library: Library?
    private let cache = OfflineMixCache()
    private var verified: Verified?
    private var activated = false
    private var refreshTask: Task<Void, Never>?
    private var refreshRevision: Int?
    private var debounceTask: Task<Void, Never>?
    private var generation = 0

    private init() {}

    func attach(library: Library) {
        guard self.library == nil else { return }
        self.library = library
        GlobalCacheManager.shared.register(cache)
    }

    func activate() {
        guard let library else { return }
        let stale = generatedAt.map { Date().timeIntervalSince($0) >= Self.cacheLifetime } ?? true
        guard !activated || stale || verified?.revision != library.offlineRevision else { return }
        activated = true
        refresh()
    }

    func downloadedLibraryChanged() {
        guard activated else { return }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    func mix(for kind: OfflineMixKind) -> OfflineMix? {
        mixes.first { $0.kind == kind }
    }

    func refresh(force: Bool = false) {
        guard let library else { return }
        let revision = library.offlineRevision
        if !force, refreshTask != nil, refreshRevision == revision { return }
        start(request(library: library, force: force, kind: nil), completion: nil)
    }

    func regenerate(_ kind: OfflineMixKind) async -> OfflineMixRegeneration {
        guard let library else { return .superseded }
        return await withCheckedContinuation { continuation in
            start(request(library: library, force: true, kind: kind)) { continuation.resume(returning: $0) }
        }
    }

    func intelligentOrder(_ songs: [Song]) async -> [Song] {
        await Task.detached(priority: .userInitiated) {
            let memory = await MusicMemoryStore.shared.snapshot()
            return OfflineMixGenerator.order(songs, intelligent: true, memory: memory)
        }.value
    }

    func playable(_ songs: [Song]) -> [Song] {
        guard let library else { return [] }
        let ids = Set(songs.map(\.videoId))
        let sources = library.offlineSources
        let tracks = OfflineAvailability.verify(
            downloads: sources.downloads.filter { ids.contains($0.song.videoId) },
            downloadsFolder: sources.downloadsFolder,
            imported: sources.imported.filter { ids.contains($0.videoId) },
            importedFolder: sources.importedFolder,
            incompleteIds: DownloadProgressObserver.shared.incompleteIds
        )
        let available = Set(tracks.map(\.id))
        return songs.filter { available.contains($0.videoId) }
    }

    private func request(library: Library, force: Bool, kind: OfflineMixKind?) -> Request {
        Request(
            revision: library.offlineRevision,
            sources: library.offlineSources,
            incompleteIds: DownloadProgressObserver.shared.incompleteIds,
            playCounts: library.playCounts,
            lastPlayed: library.lastPlayedDates,
            likedIds: library.likedIds,
            force: force,
            kind: kind
        )
    }

    private func start(_ request: Request, completion: (@Sendable (OfflineMixRegeneration) -> Void)?) {
        refreshTask?.cancel()
        generation &+= 1
        let token = generation
        refreshRevision = request.revision
        isRefreshing = true
        let cache = self.cache
        let current = mixes
        refreshTask = Task.detached(priority: request.force ? .userInitiated : .utility) { [weak self] in
            let outcome = await Self.compute(request, cache: cache, current: current)
            await MainActor.run {
                guard let self else {
                    completion?(.superseded)
                    return
                }
                if let outcome, token == self.generation {
                    self.verified = outcome.verified
                    if self.verifiedCount != outcome.verified.tracks.count { self.verifiedCount = outcome.verified.tracks.count }
                    if self.mixes != outcome.mixes { self.mixes = outcome.mixes }
                    self.generatedAt = outcome.generatedAt
                }
                if token == self.generation {
                    self.refreshTask = nil
                    self.refreshRevision = nil
                    self.isRefreshing = false
                }
                guard token == self.generation, let outcome else {
                    completion?(.superseded)
                    return
                }
                completion?(outcome.single.map(OfflineMixRegeneration.mix) ?? .notEnoughSongs)
            }
        }
    }

    private nonisolated static func compute(_ request: Request, cache: OfflineMixCache, current: [OfflineMix]) async -> Outcome? {
        let tracks = OfflineAvailability.verify(
            downloads: request.sources.downloads,
            downloadsFolder: request.sources.downloadsFolder,
            imported: request.sources.imported,
            importedFolder: request.sources.importedFolder,
            incompleteIds: request.incompleteIds
        )
        let verified = Verified(revision: request.revision, tracks: tracks, fingerprint: OfflineAvailability.fingerprint(of: tracks))
        guard !Task.isCancelled else { return nil }

        let now = Date()
        let memory = await MusicMemoryStore.shared.snapshot()
        let usesMemory = OfflineMixGenerator.usesMemory(memory)
        let memoryDay = usesMemory ? String(Int(memory.updatedAt.timeIntervalSince1970 / 86_400)) : "local"
        let key = "\(verified.fingerprint)|\(memoryDay)"

        if !request.force, let cached = await cache.load(), cached.key == key,
           now.timeIntervalSince(cached.generatedAt) < cacheLifetime, now >= cached.generatedAt {
            return Outcome(verified: verified, mixes: cached.mixes, generatedAt: cached.generatedAt, single: nil)
        }
        guard verified.tracks.count >= OfflineMixGenerator.minimumSongs else {
            await cache.save(OfflineMixCachePayload(key: key, generatedAt: now, mixes: []))
            return Outcome(verified: verified, mixes: [], generatedAt: now, single: nil)
        }

        var analysis: [String: TrackAudioAnalysis] = [:]
        for track in verified.tracks {
            guard !Task.isCancelled else { return nil }
            if let cachedAnalysis = await AudioAnalysisStore.shared.cached(track.song.videoId) {
                analysis[track.song.videoId] = cachedAnalysis
            }
        }

        let input = OfflineMixInput(
            tracks: verified.tracks,
            memory: memory,
            playCounts: request.playCounts,
            lastPlayed: request.lastPlayed,
            likedIds: request.likedIds,
            analysis: analysis,
            now: now
        )
        let seed = request.force
            ? UInt64.random(in: .min ... .max)
            : SeededRandomNumberGenerator.seed(from: "\(key)|\(Int(now.timeIntervalSince1970 / 86_400))")

        var mixes: [OfflineMix]
        var single: OfflineMix?
        if let kind = request.kind {
            let allowed = Set(verified.tracks.map(\.song.videoId))
            mixes = current.compactMap { mix in
                var kept = mix
                kept.songs = mix.songs.filter { allowed.contains($0.videoId) }
                return kept.songs.count >= OfflineMixGenerator.minimumSongs ? kept : nil
            }
            single = OfflineMixGenerator.mix(kind, input: input, seed: seed)
            if single == nil { mixes.removeAll { $0.kind == kind } }
            if let single {
                if let index = mixes.firstIndex(where: { $0.kind == kind }) {
                    mixes[index] = single
                } else {
                    mixes.append(single)
                }
            }
        } else {
            mixes = OfflineMixGenerator.generate(input: input, seed: seed)
        }
        guard !Task.isCancelled else { return nil }
        await cache.save(OfflineMixCachePayload(key: key, generatedAt: now, mixes: mixes))
        return Outcome(verified: verified, mixes: mixes, generatedAt: now, single: single)
    }
}
