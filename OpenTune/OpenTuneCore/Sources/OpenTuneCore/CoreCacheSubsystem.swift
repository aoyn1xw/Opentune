import Foundation

public enum CacheCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case artwork
    case catalog
    case discovery
    case intelligence
    case lyrics
    case translation
    case search
    case playlist

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .artwork: return "Artwork Cache"
        case .catalog: return "Catalog & Browse Cache"
        case .discovery: return "Discovery Cache"
        case .intelligence: return "Library Intelligence Cache"
        case .lyrics: return "Lyrics Cache"
        case .translation: return "Translation Cache"
        case .search: return "Search Cache"
        case .playlist: return "Playlist Suggestions Cache"
        }
    }
}

public enum CacheRetrievalMode: String, Codable, Sendable {
    case cacheFirst
    case staleWhileRevalidate
    case networkFirst
    case offlineOnly
}

public struct CachePolicy: Equatable, Sendable {
    public var category: CacheCategory
    public var ttl: TimeInterval
    public var staleTTL: TimeInterval
    public var maxMemoryEntries: Int
    public var maxMemoryBytes: Int64
    public var maxDiskEntries: Int
    public var maxDiskBytes: Int64
    public var defaultMode: CacheRetrievalMode

    public init(
        category: CacheCategory,
        ttl: TimeInterval,
        staleTTL: TimeInterval? = nil,
        maxMemoryEntries: Int,
        maxMemoryBytes: Int64,
        maxDiskEntries: Int,
        maxDiskBytes: Int64,
        defaultMode: CacheRetrievalMode = .staleWhileRevalidate
    ) {
        self.category = category
        self.ttl = max(1, ttl)
        self.staleTTL = max(self.ttl, staleTTL ?? (self.ttl * 4))
        self.maxMemoryEntries = max(1, maxMemoryEntries)
        self.maxMemoryBytes = max(1024, maxMemoryBytes)
        self.maxDiskEntries = max(1, maxDiskEntries)
        self.maxDiskBytes = max(4096, maxDiskBytes)
        self.defaultMode = defaultMode
    }

    public static let artwork = CachePolicy(
        category: .artwork,
        ttl: 14 * 86_400,
        staleTTL: 30 * 86_400,
        maxMemoryEntries: 240,
        maxMemoryBytes: 48 * 1024 * 1024,
        maxDiskEntries: 1_200,
        maxDiskBytes: 120 * 1024 * 1024,
        defaultMode: .cacheFirst
    )

    public static let catalog = CachePolicy(
        category: .catalog,
        ttl: 900,
        staleTTL: 7 * 86_400,
        maxMemoryEntries: 96,
        maxMemoryBytes: 12 * 1024 * 1024,
        maxDiskEntries: 300,
        maxDiskBytes: 24 * 1024 * 1024,
        defaultMode: .staleWhileRevalidate
    )

    public static let discovery = CachePolicy(
        category: .discovery,
        ttl: 900,
        staleTTL: 3 * 86_400,
        maxMemoryEntries: 24,
        maxMemoryBytes: 6 * 1024 * 1024,
        maxDiskEntries: 48,
        maxDiskBytes: 12 * 1024 * 1024,
        defaultMode: .staleWhileRevalidate
    )

    public static let intelligence = CachePolicy(
        category: .intelligence,
        ttl: 3_600,
        staleTTL: 7 * 86_400,
        maxMemoryEntries: 48,
        maxMemoryBytes: 8 * 1024 * 1024,
        maxDiskEntries: 160,
        maxDiskBytes: 16 * 1024 * 1024,
        defaultMode: .cacheFirst
    )

    public static let lyrics = CachePolicy(
        category: .lyrics,
        ttl: 30 * 86_400,
        staleTTL: 90 * 86_400,
        maxMemoryEntries: 100,
        maxMemoryBytes: 6 * 1024 * 1024,
        maxDiskEntries: 400,
        maxDiskBytes: 20 * 1024 * 1024,
        defaultMode: .cacheFirst
    )

    public static let translation = CachePolicy(
        category: .translation,
        ttl: 60 * 86_400,
        staleTTL: 180 * 86_400,
        maxMemoryEntries: 80,
        maxMemoryBytes: 6 * 1024 * 1024,
        maxDiskEntries: 500,
        maxDiskBytes: 16 * 1024 * 1024,
        defaultMode: .cacheFirst
    )

    public static let search = CachePolicy(
        category: .search,
        ttl: 300,
        staleTTL: 86_400,
        maxMemoryEntries: 80,
        maxMemoryBytes: 6 * 1024 * 1024,
        maxDiskEntries: 200,
        maxDiskBytes: 10 * 1024 * 1024,
        defaultMode: .staleWhileRevalidate
    )

    public static let playlist = CachePolicy(
        category: .playlist,
        ttl: 86_400,
        staleTTL: 7 * 86_400,
        maxMemoryEntries: 64,
        maxMemoryBytes: 6 * 1024 * 1024,
        maxDiskEntries: 120,
        maxDiskBytes: 12 * 1024 * 1024,
        defaultMode: .staleWhileRevalidate
    )

    public static func policy(for category: CacheCategory) -> CachePolicy {
        switch category {
        case .artwork: return .artwork
        case .catalog: return .catalog
        case .discovery: return .discovery
        case .intelligence: return .intelligence
        case .lyrics: return .lyrics
        case .translation: return .translation
        case .search: return .search
        case .playlist: return .playlist
        }
    }
}

public struct CacheCategoryMetrics: Equatable, Sendable, Identifiable {
    public var id: CacheCategory { category }
    public var category: CacheCategory
    public var memoryEntries: Int
    public var memoryBytes: Int64
    public var diskEntries: Int
    public var diskBytes: Int64
    public var hits: Int64
    public var misses: Int64
    public var evictions: Int64

    public init(
        category: CacheCategory,
        memoryEntries: Int = 0,
        memoryBytes: Int64 = 0,
        diskEntries: Int = 0,
        diskBytes: Int64 = 0,
        hits: Int64 = 0,
        misses: Int64 = 0,
        evictions: Int64 = 0
    ) {
        self.category = category
        self.memoryEntries = memoryEntries
        self.memoryBytes = memoryBytes
        self.diskEntries = diskEntries
        self.diskBytes = diskBytes
        self.hits = hits
        self.misses = misses
        self.evictions = evictions
    }

    public var hitRate: Double {
        let total = hits + misses
        guard total > 0 else { return 0 }
        return Double(hits) / Double(total)
    }
}

public struct CacheMetrics: Equatable, Sendable {
    public var categories: [CacheCategoryMetrics]
    public var generatedAt: Date

    public init(categories: [CacheCategoryMetrics] = [], generatedAt: Date = Date()) {
        self.categories = categories
        self.generatedAt = generatedAt
    }

    public var totalDiskBytes: Int64 {
        categories.reduce(0) { $0 + $1.diskBytes }
    }

    public var totalMemoryBytes: Int64 {
        categories.reduce(0) { $0 + $1.memoryBytes }
    }

    public var overallHitRate: Double {
        let hits = categories.reduce(Int64(0)) { $0 + $1.hits }
        let misses = categories.reduce(Int64(0)) { $0 + $1.misses }
        let total = hits + misses
        guard total > 0 else { return 0 }
        return Double(hits) / Double(total)
    }

    public func metrics(for category: CacheCategory) -> CacheCategoryMetrics {
        categories.first { $0.category == category } ?? CacheCategoryMetrics(category: category)
    }
}

public enum OpenTuneCacheLocations {
    public static var disposableRoot: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var authoritativeRoot: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func directory(for category: CacheCategory) -> URL {
        let dir = disposableRoot.appendingPathComponent(category.rawValue.capitalized, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

public struct CachedEnvelope<Value: Codable & Sendable>: Codable, Sendable {
    public var value: Value
    public var storedAt: Date
    public var expiresAt: Date
    public var staleUntil: Date

    public init(value: Value, storedAt: Date = Date(), policy: CachePolicy) {
        self.value = value
        self.storedAt = storedAt
        self.expiresAt = storedAt.addingTimeInterval(policy.ttl)
        self.staleUntil = storedAt.addingTimeInterval(policy.staleTTL)
    }

    public func isFresh(at date: Date = Date()) -> Bool {
        date < expiresAt
    }

    public func isUsableStale(at date: Date = Date()) -> Bool {
        date < staleUntil
    }
}

public actor CacheStorage {
    private struct MemoryRecord {
        var data: Data
        var storedAt: Date
        var expiresAt: Date
        var staleUntil: Date
        var lastAccessed: Date
    }

    public let policy: CachePolicy
    public let directory: URL

    private var memory: [String: MemoryRecord] = [:]
    private var memoryBytes: Int64 = 0
    private var hits: Int64 = 0
    private var misses: Int64 = 0
    private var evictions: Int64 = 0
    private var writesSincePrune = 0

    public init(policy: CachePolicy, directory: URL? = nil) {
        self.policy = policy
        let resolved = directory ?? OpenTuneCacheLocations.directory(for: policy.category)
        try? FileManager.default.createDirectory(at: resolved, withIntermediateDirectories: true)
        self.directory = resolved
    }

    public func load<Value: Codable & Sendable>(
        _ type: Value.Type = Value.self,
        forKey key: String,
        allowStale: Bool = true,
        now: Date = Date()
    ) -> (value: Value, isFresh: Bool)? {
        if var mem = memory[key] {
            if mem.expiresAt > now || (allowStale && mem.staleUntil > now) {
                if let env = try? JSONDecoder().decode(CachedEnvelope<Value>.self, from: mem.data) {
                    mem.lastAccessed = now
                    memory[key] = mem
                    hits += 1
                    return (env.value, env.isFresh(at: now))
                }
            } else {
                removeMemory(forKey: key)
            }
        }

        let url = fileURL(forKey: key)
        guard let data = try? Data(contentsOf: url),
              let env = try? JSONDecoder().decode(CachedEnvelope<Value>.self, from: data) else {
            misses += 1
            return nil
        }

        if env.isFresh(at: now) || (allowStale && env.isUsableStale(at: now)) {
            insertMemory(
                data: data,
                storedAt: env.storedAt,
                expiresAt: env.expiresAt,
                staleUntil: env.staleUntil,
                lastAccessed: now,
                forKey: key
            )
            hits += 1
            return (env.value, env.isFresh(at: now))
        }

        try? FileManager.default.removeItem(at: url)
        misses += 1
        return nil
    }

    public func store<Value: Codable & Sendable>(_ value: Value, forKey key: String, now: Date = Date()) {
        let env = CachedEnvelope(value: value, storedAt: now, policy: policy)
        guard let data = try? JSONEncoder().encode(env) else { return }
        insertMemory(
            data: data,
            storedAt: env.storedAt,
            expiresAt: env.expiresAt,
            staleUntil: env.staleUntil,
            lastAccessed: now,
            forKey: key
        )
        let url = fileURL(forKey: key)
        try? data.write(to: url, options: .atomic)
        writesSincePrune += 1
        if writesSincePrune >= 16 {
            writesSincePrune = 0
            pruneDiskIfNeeded(now: now)
        }
    }

    public func remove(forKey key: String) {
        removeMemory(forKey: key)
        try? FileManager.default.removeItem(at: fileURL(forKey: key))
    }

    public func removeMatchingPrefix(_ prefix: String) {
        let keys = memory.keys.filter { $0.hasPrefix(prefix) }
        for k in keys { removeMemory(forKey: k) }
        let safePrefix = Self.safePrefix(for: prefix)
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return }
        for url in urls where url.lastPathComponent.hasPrefix(safePrefix) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func purgeMemory() {
        evictions += Int64(memory.count)
        memory.removeAll()
        memoryBytes = 0
    }

    public func clearAll() {
        purgeMemory()
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return }
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func pruneDiskIfNeeded(now: Date = Date()) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: .skipsHiddenFiles
        ) else { return }

        var records: [(url: URL, date: Date, size: Int64)] = []
        var totalBytes: Int64 = 0
        let staleCutoff = now.addingTimeInterval(-policy.staleTTL)

        for url in urls {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtime = values?.contentModificationDate ?? .distantPast
            let size = Int64(values?.fileSize ?? 0)
            if mtime < staleCutoff {
                try? FileManager.default.removeItem(at: url)
                evictions += 1
                continue
            }
            totalBytes += size
            records.append((url, mtime, size))
        }

        guard records.count > policy.maxDiskEntries || totalBytes > policy.maxDiskBytes else { return }
        records.sort { $0.date < $1.date }
        var remainingCount = records.count
        var remainingBytes = totalBytes
        for record in records {
            guard remainingCount > policy.maxDiskEntries || remainingBytes > policy.maxDiskBytes else { break }
            if (try? FileManager.default.removeItem(at: record.url)) != nil {
                remainingCount -= 1
                remainingBytes = max(0, remainingBytes - record.size)
                evictions += 1
            }
        }
    }

    public func metrics() -> CacheCategoryMetrics {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: .skipsHiddenFiles
        )) ?? []
        let diskBytes = urls.reduce(Int64(0)) { sum, url in
            sum + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return CacheCategoryMetrics(
            category: policy.category,
            memoryEntries: memory.count,
            memoryBytes: memoryBytes,
            diskEntries: urls.count,
            diskBytes: diskBytes,
            hits: hits,
            misses: misses,
            evictions: evictions
        )
    }

    private func insertMemory(
        data: Data,
        storedAt: Date,
        expiresAt: Date,
        staleUntil: Date,
        lastAccessed: Date,
        forKey key: String
    ) {
        removeMemory(forKey: key)
        let size = Int64(data.count)
        guard size <= policy.maxMemoryBytes else { return }
        memory[key] = MemoryRecord(
            data: data,
            storedAt: storedAt,
            expiresAt: expiresAt,
            staleUntil: staleUntil,
            lastAccessed: lastAccessed
        )
        memoryBytes += size
        while memory.count > policy.maxMemoryEntries || memoryBytes > policy.maxMemoryBytes {
            guard let oldestKey = memory.min(by: { $0.value.lastAccessed < $1.value.lastAccessed })?.key else { break }
            removeMemory(forKey: oldestKey)
            evictions += 1
        }
    }

    private func removeMemory(forKey key: String) {
        if let removed = memory.removeValue(forKey: key) {
            memoryBytes = max(0, memoryBytes - Int64(removed.data.count))
        }
    }

    private func fileURL(forKey key: String) -> URL {
        let prefix = Self.safePrefix(for: key)
        let hash = Self.fnv1a(key)
        return directory.appendingPathComponent("\(prefix)__\(hash).json")
    }

    private static func safePrefix(for key: String) -> String {
        let scalars = key.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" {
                return Character(scalar)
            }
            return "_"
        }
        return String(scalars.prefix(32))
    }

    public static func fnv1a(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x1000_0000_01b3
        }
        return String(format: "%016llx", hash)
    }
}

public struct HomeFeedPayload: Codable, Hashable, Sendable {
    public var shelves: [HomeShelf]
    public var continuation: String?

    public init(shelves: [HomeShelf], continuation: String?) {
        self.shelves = shelves
        self.continuation = continuation
    }
}

public struct DiscoverySnapshotPayload: Codable, Hashable, Sendable {
    public var mixes: [IntelligentMix]
    public var freshCandidates: [Song]
    public var recommendedSongs: [Song]
    public var mergedMixes: [IntelligentMix]
    public var libraryRevision: Int
    public var historyCount: Int

    public init(
        mixes: [IntelligentMix],
        freshCandidates: [Song],
        recommendedSongs: [Song],
        mergedMixes: [IntelligentMix],
        libraryRevision: Int,
        historyCount: Int
    ) {
        self.mixes = mixes
        self.freshCandidates = freshCandidates
        self.recommendedSongs = recommendedSongs
        self.mergedMixes = mergedMixes
        self.libraryRevision = libraryRevision
        self.historyCount = historyCount
    }
}

public actor CatalogCache {
    public static let shared = CatalogCache()
    public let storage: CacheStorage

    public init(storage: CacheStorage = CacheStorage(policy: .catalog)) {
        self.storage = storage
    }

    public func cachedHome(localeKey: String, allowStale: Bool = true) async -> (payload: HomeFeedPayload, isFresh: Bool)? {
        guard let loaded = await storage.load(HomeFeedPayload.self, forKey: "home|\(localeKey)", allowStale: allowStale) else {
            return nil
        }
        return (loaded.value, loaded.isFresh)
    }

    public func storeHome(_ payload: HomeFeedPayload, localeKey: String) async {
        await storage.store(payload, forKey: "home|\(localeKey)")
    }

    public func cachedCollection(_ browseId: String, allowStale: Bool = true) async -> (page: CollectionPage, isFresh: Bool)? {
        guard let loaded = await storage.load(CollectionPage.self, forKey: "col|\(browseId)", allowStale: allowStale) else {
            return nil
        }
        return (loaded.value, loaded.isFresh)
    }

    public func storeCollection(_ page: CollectionPage, browseId: String) async {
        await storage.store(page, forKey: "col|\(browseId)")
    }

    public func cachedArtist(_ browseId: String, allowStale: Bool = true) async -> (page: ArtistPage, isFresh: Bool)? {
        guard let loaded = await storage.load(ArtistPage.self, forKey: "art|\(browseId)", allowStale: allowStale) else {
            return nil
        }
        return (loaded.value, loaded.isFresh)
    }

    public func storeArtist(_ page: ArtistPage, browseId: String) async {
        await storage.store(page, forKey: "art|\(browseId)")
    }

    public func cachedRadio(videoId: String, allowStale: Bool = true) async -> (songs: [Song], isFresh: Bool)? {
        guard let loaded = await storage.load([Song].self, forKey: "radio|\(videoId)", allowStale: allowStale) else {
            return nil
        }
        return (loaded.value, loaded.isFresh)
    }

    public func storeRadio(_ songs: [Song], videoId: String) async {
        await storage.store(songs, forKey: "radio|\(videoId)")
    }

    public func purgeMemory() async { await storage.purgeMemory() }
    public func clearAll() async { await storage.clearAll() }
    public func pruneDisk() async { await storage.pruneDiskIfNeeded() }
    public func metrics() async -> CacheCategoryMetrics { await storage.metrics() }
}

public actor SearchCache {
    public static let shared = SearchCache()
    public let storage: CacheStorage

    public init(storage: CacheStorage = CacheStorage(policy: .search)) {
        self.storage = storage
    }

    public func cachedResults(for query: String, allowStale: Bool = true) async -> (results: [SearchResult], isFresh: Bool)? {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty,
              let loaded = await storage.load([SearchResult].self, forKey: "q|\(normalized)", allowStale: allowStale) else {
            return nil
        }
        return (loaded.value, loaded.isFresh)
    }

    public func storeResults(_ results: [SearchResult], for query: String) async {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        await storage.store(results, forKey: "q|\(normalized)")
    }

    public func cachedSuggestions(for input: String, allowStale: Bool = true) async -> (suggestions: [String], isFresh: Bool)? {
        let normalized = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty,
              let loaded = await storage.load([String].self, forKey: "sug|\(normalized)", allowStale: allowStale) else {
            return nil
        }
        return (loaded.value, loaded.isFresh)
    }

    public func storeSuggestions(_ suggestions: [String], for input: String) async {
        let normalized = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        await storage.store(suggestions, forKey: "sug|\(normalized)")
    }

    public func purgeMemory() async { await storage.purgeMemory() }
    public func clearAll() async { await storage.clearAll() }
    public func pruneDisk() async { await storage.pruneDiskIfNeeded() }
    public func metrics() async -> CacheCategoryMetrics { await storage.metrics() }
}

public actor DiscoveryCache {
    public static let shared = DiscoveryCache()
    public let storage: CacheStorage

    public init(storage: CacheStorage = CacheStorage(policy: .discovery)) {
        self.storage = storage
    }

    public func loadSnapshot(allowStale: Bool = true) async -> (snapshot: DiscoverySnapshotPayload, isFresh: Bool)? {
        guard let loaded = await storage.load(DiscoverySnapshotPayload.self, forKey: "personalized-discovery", allowStale: allowStale) else {
            return nil
        }
        return (loaded.value, loaded.isFresh)
    }

    public func saveSnapshot(_ snapshot: DiscoverySnapshotPayload) async {
        await storage.store(snapshot, forKey: "personalized-discovery")
    }

    public func invalidate() async {
        await storage.remove(forKey: "personalized-discovery")
    }

    public func purgeMemory() async { await storage.purgeMemory() }
    public func clearAll() async { await storage.clearAll() }
    public func pruneDisk() async { await storage.pruneDiskIfNeeded() }
    public func metrics() async -> CacheCategoryMetrics { await storage.metrics() }
}

public actor IntelligenceCache {
    public static let shared = IntelligenceCache()
    public let storage: CacheStorage
    public static let modelRevision = "fm-v1"

    public init(storage: CacheStorage = CacheStorage(policy: .intelligence)) {
        self.storage = storage
    }

    public static func makeKey(
        query: String,
        libraryFingerprint: String,
        historyRevision: Int,
        personalizationEnabled: Bool = true
    ) -> String {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "iq|\(modelRevision)|\(personalizationEnabled ? 1 : 0)|\(historyRevision)|\(libraryFingerprint)|\(q)"
    }

    public func cachedQueryResult(forKey key: String, allowStale: Bool = true) async -> (result: LibraryQueryResult, isFresh: Bool)? {
        guard let loaded = await storage.load(LibraryQueryResult.self, forKey: key, allowStale: allowStale) else {
            return nil
        }
        return (loaded.value, loaded.isFresh)
    }

    public func storeQueryResult(_ result: LibraryQueryResult, forKey key: String) async {
        await storage.store(result, forKey: key)
    }

    public func purgeMemory() async { await storage.purgeMemory() }
    public func clearAll() async { await storage.clearAll() }
    public func pruneDisk() async { await storage.pruneDiskIfNeeded() }
    public func metrics() async -> CacheCategoryMetrics { await storage.metrics() }
}

public actor PlaylistCache {
    public static let shared = PlaylistCache()
    public let storage: CacheStorage

    public init(storage: CacheStorage = CacheStorage(policy: .playlist)) {
        self.storage = storage
    }

    public func cachedPlaylistTracks(browseId: String, allowStale: Bool = true) async -> (page: CollectionPage, songs: [Song], isFresh: Bool)? {
        struct Payload: Codable, Sendable {
            var page: CollectionPage
            var songs: [Song]
        }
        guard let loaded = await storage.load(Payload.self, forKey: "pltracks|\(browseId)", allowStale: allowStale) else {
            return nil
        }
        return (loaded.value.page, loaded.value.songs, loaded.isFresh)
    }

    public func storePlaylistTracks(page: CollectionPage, songs: [Song], browseId: String) async {
        struct Payload: Codable, Sendable {
            var page: CollectionPage
            var songs: [Song]
        }
        await storage.store(Payload(page: page, songs: songs), forKey: "pltracks|\(browseId)")
    }

    public func purgeMemory() async { await storage.purgeMemory() }
    public func clearAll() async { await storage.clearAll() }
    public func pruneDisk() async { await storage.pruneDiskIfNeeded() }
    public func metrics() async -> CacheCategoryMetrics { await storage.metrics() }
}

public actor AuthoritativeLyricsStore {
    public static let shared = AuthoritativeLyricsStore()
    private let directory: URL
    private var memory: [String: Lyrics] = [:]

    public init(baseDirectory: URL? = nil) {
        let root = baseDirectory ?? OpenTuneCacheLocations.authoritativeRoot
        let folder = root.appendingPathComponent("CustomLyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.directory = folder
    }

    public func lyrics(for videoId: String) -> Lyrics? {
        if let hit = memory[videoId] { return hit }
        let url = fileURL(for: videoId)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(Lyrics.self, from: data) else {
            return nil
        }
        memory[videoId] = decoded
        return decoded
    }

    public func save(_ lyrics: Lyrics, for videoId: String) {
        memory[videoId] = lyrics
        guard let data = try? JSONEncoder().encode(lyrics) else { return }
        try? data.write(to: fileURL(for: videoId), options: .atomic)
    }

    public func remove(for videoId: String) {
        memory.removeValue(forKey: videoId)
        try? FileManager.default.removeItem(at: fileURL(for: videoId))
    }

    private func fileURL(for videoId: String) -> URL {
        let safe = videoId
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return directory.appendingPathComponent("\(safe).json")
    }
}
