import Foundation

public enum IntelligenceText {
    public static func normalized(_ text: String) -> String {
        let folded = MusicMemorySnapshot.key(text)
        var scalars = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "&" {
                scalars.append(scalar)
            } else {
                scalars.append(" ")
            }
        }
        return String(scalars).split(separator: " ").joined(separator: " ")
    }

    public static func padded(_ text: String) -> String { " " + normalized(text) + " " }

    public static func contains(_ phrase: String, inPadded padded: String) -> Bool {
        padded.contains(" " + phrase + " ")
    }

    public static func songText(_ song: Song) -> String {
        padded([song.genre ?? "", song.title, song.albumName ?? "", song.artist].joined(separator: " "))
    }

    public static func ranked(_ songs: [Song], memory: MusicMemorySnapshot, now: Date) -> [Song] {
        var scored: [(song: Song, score: Double)] = songs.map { ($0, memory.preference(for: $0, now: now)) }
        sortByScore(&scored)
        return scored.map(\.song)
    }

    public static func sortByScore(_ scored: inout [(song: Song, score: Double)]) {
        scored.sort { (lhs: (song: Song, score: Double), rhs: (song: Song, score: Double)) -> Bool in
            lhs.score == rhs.score ? lhs.song.videoId < rhs.song.videoId : lhs.score > rhs.score
        }
    }

    public static func hits(_ phrases: [String], inPadded padded: String) -> Int {
        phrases.reduce(0) { $0 + (contains($1, inPadded: padded) ? 1 : 0) }
    }
}

public struct SessionSignals: Codable, Sendable, Equatable {
    public var playedIds: Set<String>
    public var skippedIds: Set<String>
    public var artistSkips: [String: Int]
    public var artistLikes: [String: Int]
    public var likedSongs: [Song]
    public var completedSongs: [Song]
    public var consecutiveSkips: Int

    public init() {
        playedIds = []
        skippedIds = []
        artistSkips = [:]
        artistLikes = [:]
        likedSongs = []
        completedSongs = []
        consecutiveSkips = 0
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        playedIds = try c.decodeIfPresent(Set<String>.self, forKey: .playedIds) ?? []
        skippedIds = try c.decodeIfPresent(Set<String>.self, forKey: .skippedIds) ?? []
        artistSkips = try c.decodeIfPresent([String: Int].self, forKey: .artistSkips) ?? [:]
        artistLikes = try c.decodeIfPresent([String: Int].self, forKey: .artistLikes) ?? [:]
        likedSongs = try c.decodeIfPresent([Song].self, forKey: .likedSongs) ?? []
        completedSongs = try c.decodeIfPresent([Song].self, forKey: .completedSongs) ?? []
        consecutiveSkips = try c.decodeIfPresent(Int.self, forKey: .consecutiveSkips) ?? 0
    }

    @discardableResult
    public mutating func record(_ event: ListeningEvent) -> Bool {
        switch event {
        case let .session(session):
            let key = MusicMemorySnapshot.artistKey(for: session.song)
            if session.isSkip {
                skippedIds.insert(session.song.videoId)
                if !key.isEmpty { artistSkips[key, default: 0] += 1 }
                consecutiveSkips += 1
                return true
            }
            guard session.countsAsPlay else { return false }
            playedIds.insert(session.song.videoId)
            consecutiveSkips = 0
            if session.isCompleted {
                Self.remember(session.song, in: &completedSongs)
                if !key.isEmpty, let skips = artistSkips[key], skips > 0 { artistSkips[key] = skips - 1 }
            }
            return true
        case let .likeChanged(song, liked, _):
            let key = MusicMemorySnapshot.artistKey(for: song)
            if liked {
                Self.remember(song, in: &likedSongs)
                if !key.isEmpty { artistLikes[key, default: 0] += 1 }
                skippedIds.remove(song.videoId)
            } else {
                likedSongs.removeAll { $0.videoId == song.videoId }
                if !key.isEmpty, let likes = artistLikes[key] { artistLikes[key] = likes > 1 ? likes - 1 : nil }
            }
            return true
        case .historyCleared:
            return false
        }
    }

    public mutating func more(like song: Song) {
        let key = MusicMemorySnapshot.artistKey(for: song)
        Self.remember(song, in: &likedSongs)
        if !key.isEmpty {
            artistLikes[key, default: 0] += 1
            artistSkips[key] = nil
        }
    }

    public mutating func less(like song: Song) {
        let key = MusicMemorySnapshot.artistKey(for: song)
        skippedIds.insert(song.videoId)
        likedSongs.removeAll { $0.videoId == song.videoId }
        if !key.isEmpty {
            artistSkips[key, default: 0] += 2
            artistLikes[key] = nil
        }
    }

    public func isBlocked(_ song: Song) -> Bool {
        if skippedIds.contains(song.videoId) { return true }
        let key = MusicMemorySnapshot.artistKey(for: song)
        return (artistSkips[key] ?? 0) >= 2 && artistLikes[key] == nil
    }

    public func adjustment(for song: Song) -> Double {
        let key = MusicMemorySnapshot.artistKey(for: song)
        let likes = min(2, artistLikes[key] ?? 0)
        let skips = min(2, artistSkips[key] ?? 0)
        return 0.15 * Double(likes) - 0.2 * Double(skips)
    }

    private static func remember(_ song: Song, in list: inout [Song]) {
        list.removeAll { $0.videoId == song.videoId }
        list.insert(song, at: 0)
        if list.count > 5 { list.removeLast(list.count - 5) }
    }
}

public struct CatalogCandidate: Hashable, Sendable {
    public enum Source: Hashable, Sendable {
        case library
        case radio(seed: Song)
        case search(query: String)
    }

    public var song: Song
    public var source: Source
    public var rank: Int
    public var poolSize: Int

    public init(song: Song, source: Source, rank: Int = 0, poolSize: Int = 1) {
        self.song = song
        self.source = source
        self.rank = rank
        self.poolSize = max(1, poolSize)
    }

    public var rankScore: Double { 1 - Double(rank) / Double(poolSize) }
}

public enum IntelligenceCatalog {
    public static let maxConcurrentRequests = 3

    private enum Job: Sendable {
        case query(String)
        case radio(Song)
    }

    public static func candidates(
        queries: [String], radioSeeds: [Song], source: RecommendationCatalogSource = InnertubeRecommendationSource(),
        maxConcurrent: Int = maxConcurrentRequests
    ) async -> [CatalogCandidate] {
        var seenQueries = Set<String>()
        var seenSeeds = Set<String>()
        var jobs: [Job] = []
        for seed in radioSeeds where !seed.videoId.isEmpty && !seed.isLocalTrack && seenSeeds.insert(seed.videoId).inserted {
            jobs.append(.radio(seed))
        }
        for query in queries {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenQueries.insert(trimmed.lowercased()).inserted else { continue }
            jobs.append(.query(trimmed))
        }
        guard !jobs.isEmpty else { return [] }

        var lists = Array(repeating: [CatalogCandidate](), count: jobs.count)
        await withTaskGroup(of: (Int, [CatalogCandidate]).self) { group in
            var next = 0
            func enqueue() {
                guard next < jobs.count else { return }
                let index = next
                let job = jobs[index]
                next += 1
                group.addTask {
                    guard !Task.isCancelled else { return (index, []) }
                    switch job {
                    case let .query(query):
                        let songs = (try? await source.searchSongCatalog(query)) ?? []
                        return (index, songs.enumerated().map {
                            CatalogCandidate(song: $1, source: .search(query: query), rank: $0, poolSize: songs.count)
                        })
                    case let .radio(seed):
                        let songs = ((try? await source.radio(after: seed)) ?? []).filter { $0.videoId != seed.videoId }
                        return (index, songs.enumerated().map {
                            CatalogCandidate(song: $1, source: .radio(seed: seed), rank: $0, poolSize: songs.count)
                        })
                    }
                }
            }
            for _ in 0..<max(1, maxConcurrent) { enqueue() }
            for await (index, list) in group {
                lists[index] = list
                if !Task.isCancelled { enqueue() }
            }
        }

        var merged: [CatalogCandidate] = []
        var seen = Set<String>()
        for position in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where position < list.count {
                let candidate = list[position]
                guard !candidate.song.videoId.isEmpty, seen.insert(candidate.song.videoId).inserted else { continue }
                merged.append(candidate)
            }
        }
        return merged
    }
}

public actor IntelligenceFeatureCache: FeatureCacheParticipant {
    public static let shared = IntelligenceFeatureCache()
    public static let maxDiskBytes: Int64 = 12 * 1024 * 1024

    public nonisolated let cacheID = "intelligence.features"
    public nonisolated let cacheDisplayName = "DJ, Stations & Rediscover"
    private let customDirectory: URL?
    private var resolved: CacheStorage?

    public init(directory: URL? = nil) {
        customDirectory = directory
    }

    private var storage: CacheStorage {
        if let resolved { return resolved }
        let created = CacheStorage(
            policy: CachePolicy(
                category: .intelligence, ttl: 12 * 3_600, staleTTL: 14 * 86_400, maxMemoryEntries: 24,
                maxMemoryBytes: 4 * 1024 * 1024, maxDiskEntries: 120, maxDiskBytes: Self.maxDiskBytes
            ),
            directory: customDirectory ?? FeatureCacheDirectory.url("Intelligence")
        )
        resolved = created
        return created
    }

    public func load<Value: Codable & Sendable>(_ type: Value.Type, key: String, allowStale: Bool = true) async -> (value: Value, isFresh: Bool)? {
        await storage.load(type, forKey: key, allowStale: allowStale)
    }

    public func store<Value: Codable & Sendable>(_ value: Value, key: String) async {
        await storage.store(value, forKey: key)
    }

    public func remove(key: String) async {
        await storage.remove(forKey: key)
    }

    public func cacheMetrics() async -> FeatureCacheMetrics {
        let metrics = await storage.metrics()
        return FeatureCacheMetrics(
            id: cacheID, displayName: cacheDisplayName, diskBytes: metrics.diskBytes,
            diskEntries: metrics.diskEntries, memoryEntries: metrics.memoryEntries
        )
    }

    public func purgeCacheMemory() async {
        await storage.purgeMemory()
    }

    public func clearCache() async {
        await storage.clearAll()
    }

    public func pruneCache() async {
        await storage.pruneDiskIfNeeded()
    }
}
