import Foundation

public enum IntelligentDownloadSource: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case favorites
    case frequentlyPlayed
    case recentlyPlayed
    case selectedPlaylists
    case personalizedMixes
    case predicted

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .favorites: return "Favorite Songs"
        case .frequentlyPlayed: return "Frequently Played"
        case .recentlyPlayed: return "Recently Played"
        case .selectedPlaylists: return "Selected Playlists"
        case .personalizedMixes: return "Personalized Mixes"
        case .predicted: return "Predicted for You"
        }
    }

    public var detail: String {
        switch self {
        case .favorites: return "Songs you liked"
        case .frequentlyPlayed: return "Songs you played at least \(IntelligentDownloadPlanner.frequentPlayCount) times"
        case .recentlyPlayed: return "Songs you played in the last \(IntelligentDownloadPlanner.recentDays) days"
        case .selectedPlaylists: return "Every song in the playlists you choose"
        case .personalizedMixes: return "Songs in your current mixes, including ones not in your library"
        case .predicted: return "Library songs Music Memory expects you to play"
        }
    }

    public var systemImage: String {
        switch self {
        case .favorites: return "heart"
        case .frequentlyPlayed: return "repeat"
        case .recentlyPlayed: return "clock"
        case .selectedPlaylists: return "music.note.list"
        case .personalizedMixes: return "square.stack"
        case .predicted: return "sparkles"
        }
    }
}

public struct IntelligentDownloadPreferences: Codable, Equatable, Sendable {
    public static let storageOptions: [Int64] = [500 << 20, 1 << 30, 2 << 30, 5 << 30, 10 << 30, 20 << 30]
    public static let unusedDayOptions = [7, 14, 30, 60, 90]

    public var isEnabled = false
    public var isPaused = false
    public var sourceOrder: [IntelligentDownloadSource] = IntelligentDownloadSource.allCases
    public var enabledSources: Set<IntelligentDownloadSource> = [.favorites, .frequentlyPlayed, .recentlyPlayed]
    public var selectedPlaylistIds: [String] = []
    public var storageLimitBytes: Int64 = 1 << 30
    public var wifiOnly = true
    public var chargingOnly = false
    public var autoRemoveUnused = true
    public var unusedDays = 30
    public var removeWhenOverLimit = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        isPaused = try c.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        let order = try c.decodeIfPresent([IntelligentDownloadSource].self, forKey: .sourceOrder) ?? []
        sourceOrder = Self.normalized(order)
        enabledSources = try c.decodeIfPresent(Set<IntelligentDownloadSource>.self, forKey: .enabledSources) ?? [.favorites, .frequentlyPlayed, .recentlyPlayed]
        selectedPlaylistIds = try c.decodeIfPresent([String].self, forKey: .selectedPlaylistIds) ?? []
        storageLimitBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .storageLimitBytes) ?? 1 << 30)
        wifiOnly = try c.decodeIfPresent(Bool.self, forKey: .wifiOnly) ?? true
        chargingOnly = try c.decodeIfPresent(Bool.self, forKey: .chargingOnly) ?? false
        autoRemoveUnused = try c.decodeIfPresent(Bool.self, forKey: .autoRemoveUnused) ?? true
        unusedDays = max(1, try c.decodeIfPresent(Int.self, forKey: .unusedDays) ?? 30)
        removeWhenOverLimit = try c.decodeIfPresent(Bool.self, forKey: .removeWhenOverLimit) ?? true
    }

    public static func normalized(_ order: [IntelligentDownloadSource]) -> [IntelligentDownloadSource] {
        var seen = Set<IntelligentDownloadSource>()
        var result = order.filter { seen.insert($0).inserted }
        result.append(contentsOf: IntelligentDownloadSource.allCases.filter { !seen.contains($0) })
        return result
    }

    public var activeSources: [IntelligentDownloadSource] {
        Self.normalized(sourceOrder).filter(enabledSources.contains)
    }
}

public enum IntelligentDownloadRemovalReason: String, Codable, Hashable, Sendable {
    case unused
    case overLimit
    case user
}

public struct IntelligentDownloadLedgerEntry: Codable, Hashable, Sendable, Identifiable {
    public var videoId: String
    public var song: Song
    public var source: IntelligentDownloadSource
    public var queuedAt: Date
    public var completedAt: Date?
    public var lastPlayedAt: Date?
    public var bytes: Int64
    public var evictedAt: Date?
    public var removalReason: IntelligentDownloadRemovalReason?

    public var id: String { videoId }
    public var isOwned: Bool { evictedAt == nil }
    public var isCompleted: Bool { evictedAt == nil && completedAt != nil }

    public init(song: Song, source: IntelligentDownloadSource, queuedAt: Date) {
        self.videoId = song.videoId
        self.song = song
        self.source = source
        self.queuedAt = queuedAt
        self.bytes = 0
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        videoId = try c.decode(String.self, forKey: .videoId)
        song = try c.decode(Song.self, forKey: .song)
        source = try c.decodeIfPresent(IntelligentDownloadSource.self, forKey: .source) ?? .favorites
        queuedAt = try c.decodeIfPresent(Date.self, forKey: .queuedAt) ?? Date()
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        lastPlayedAt = try c.decodeIfPresent(Date.self, forKey: .lastPlayedAt)
        bytes = try c.decodeIfPresent(Int64.self, forKey: .bytes) ?? 0
        evictedAt = try c.decodeIfPresent(Date.self, forKey: .evictedAt)
        removalReason = try c.decodeIfPresent(IntelligentDownloadRemovalReason.self, forKey: .removalReason)
    }

    public var lastActivityAt: Date {
        [completedAt, lastPlayedAt].compactMap { $0 }.max() ?? queuedAt
    }

    public func wasPlayedAfterRemoval() -> Bool {
        guard let evictedAt, let lastPlayedAt else { return false }
        return lastPlayedAt > evictedAt
    }
}

public struct IntelligentDownloadLedger: Codable, Equatable, Sendable {
    public var entries: [String: IntelligentDownloadLedgerEntry] = [:]
    public var lastRunAt: Date?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decodeIfPresent([String: IntelligentDownloadLedgerEntry].self, forKey: .entries) ?? [:]
        lastRunAt = try c.decodeIfPresent(Date.self, forKey: .lastRunAt)
    }

    public var ownedIds: Set<String> {
        Set(entries.values.lazy.filter(\.isOwned).map(\.videoId))
    }

    public var completedEntries: [IntelligentDownloadLedgerEntry] {
        entries.values.filter(\.isCompleted)
    }

    public var ownedBytes: Int64 {
        entries.values.reduce(0) { $0 + ($1.isCompleted ? $1.bytes : 0) }
    }

    public func owns(_ videoId: String) -> Bool {
        entries[videoId]?.isOwned ?? false
    }

    public mutating func recordQueued(_ song: Song, source: IntelligentDownloadSource, at date: Date) {
        var entry = IntelligentDownloadLedgerEntry(song: song, source: source, queuedAt: date)
        entry.lastPlayedAt = entries[song.videoId]?.lastPlayedAt
        entries[song.videoId] = entry
    }

    @discardableResult
    public mutating func markCompleted(_ videoId: String, bytes: Int64, at date: Date) -> Bool {
        guard var entry = entries[videoId], entry.isOwned else { return false }
        guard entry.completedAt == nil || entry.bytes != bytes else { return false }
        if entry.completedAt == nil { entry.completedAt = date }
        entry.bytes = bytes
        entries[videoId] = entry
        return true
    }

    @discardableResult
    public mutating func markPlayed(_ videoId: String, at date: Date) -> Bool {
        guard var entry = entries[videoId] else { return false }
        if let last = entry.lastPlayedAt, last >= date { return false }
        entry.lastPlayedAt = date
        entries[videoId] = entry
        return true
    }

    @discardableResult
    public mutating func promoteToManual(_ videoIds: some Sequence<String>) -> Int {
        var promoted = 0
        for id in videoIds where entries.removeValue(forKey: id) != nil { promoted += 1 }
        return promoted
    }

    @discardableResult
    public mutating func markRemoved(
        _ videoIds: some Sequence<String>,
        reason: IntelligentDownloadRemovalReason = .user,
        at date: Date
    ) -> Int {
        var removed = 0
        for id in videoIds {
            guard var entry = entries[id], entry.isOwned else { continue }
            entry.evictedAt = date
            entry.removalReason = reason
            entry.completedAt = nil
            entry.bytes = 0
            entries[id] = entry
            removed += 1
        }
        return removed
    }

    @discardableResult
    public mutating func reconcile(
        downloads: [String: Int64],
        pendingIds: Set<String>,
        failedIds: Set<String> = [],
        now: Date
    ) -> Bool {
        var changed = false
        for (id, entry) in entries where entry.isOwned {
            if let bytes = downloads[id] {
                if markCompleted(id, bytes: bytes, at: now) { changed = true }
            } else if entry.completedAt != nil {
                if markRemoved([id], at: now) > 0 { changed = true }
            } else if !pendingIds.contains(id), !failedIds.contains(id) {
                entries.removeValue(forKey: id)
                changed = true
            }
        }
        return changed
    }

    @discardableResult
    public mutating func forgetRemovals(reason: IntelligentDownloadRemovalReason) -> Int {
        let before = entries.count
        entries = entries.filter { $0.value.isOwned || $0.value.removalReason != reason }
        return before - entries.count
    }

    public mutating func pruneTombstones(olderThan interval: TimeInterval = 180 * 24 * 3600, now: Date) {
        entries = entries.filter { _, entry in
            guard let evictedAt = entry.evictedAt else { return true }
            return now.timeIntervalSince(evictedAt) < interval
        }
    }
}

public actor IntelligentDownloadLedgerStore {
    public static let shared = IntelligentDownloadLedgerStore()

    public let directory: URL
    private var ledgerValue: IntelligentDownloadLedger?
    private var preferencesValue: IntelligentDownloadPreferences?
    private var ledgerDirty = false
    private var persistTask: Task<Void, Never>?

    public init(directory: URL? = nil) {
        self.directory = directory
            ?? OpenTuneCacheLocations.authoritativeRoot.appendingPathComponent("IntelligentDownloads", isDirectory: true)
    }

    private var ledgerFile: URL { directory.appendingPathComponent("ledger.json") }
    private var preferencesFile: URL { directory.appendingPathComponent("preferences.json") }

    public func ledger() -> IntelligentDownloadLedger {
        if let ledgerValue { return ledgerValue }
        let loaded = (try? Data(contentsOf: ledgerFile)).flatMap { try? JSONDecoder().decode(IntelligentDownloadLedger.self, from: $0) }
            ?? IntelligentDownloadLedger()
        ledgerValue = loaded
        return loaded
    }

    public func preferences() -> IntelligentDownloadPreferences {
        if let preferencesValue { return preferencesValue }
        let loaded = (try? Data(contentsOf: preferencesFile)).flatMap { try? JSONDecoder().decode(IntelligentDownloadPreferences.self, from: $0) }
            ?? IntelligentDownloadPreferences()
        preferencesValue = loaded
        return loaded
    }

    public func setPreferences(_ preferences: IntelligentDownloadPreferences) {
        guard preferences != preferencesValue else { return }
        preferencesValue = preferences
        write(preferences, to: preferencesFile)
    }

    @discardableResult
    public func update(_ mutate: @Sendable (inout IntelligentDownloadLedger) -> Void) -> IntelligentDownloadLedger {
        var value = ledger()
        mutate(&value)
        guard value != ledgerValue else { return value }
        ledgerValue = value
        ledgerDirty = true
        schedulePersist()
        return value
    }

    public func flush() {
        persistTask?.cancel()
        persistTask = nil
        guard ledgerDirty, let ledgerValue else { return }
        ledgerDirty = false
        write(ledgerValue, to: ledgerFile)
    }

    private func schedulePersist() {
        guard persistTask == nil else { return }
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await self?.commitScheduledPersist()
        }
    }

    private func commitScheduledPersist() {
        persistTask = nil
        flush()
    }

    private func write<Value: Encodable>(_ value: Value, to file: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: file, options: [.atomic])
    }
}

public struct IntelligentDownloadLibrary: Sendable {
    public var liked: [Song]
    public var playlists: [LocalPlaylist]
    public var history: [PlayRecord]
    public var librarySongs: [Song]
    public var mixSongs: [Song]

    public init(
        liked: [Song] = [],
        playlists: [LocalPlaylist] = [],
        history: [PlayRecord] = [],
        librarySongs: [Song] = [],
        mixSongs: [Song] = []
    ) {
        self.liked = liked
        self.playlists = playlists
        self.history = history
        self.librarySongs = librarySongs
        self.mixSongs = mixSongs
    }
}

public struct IntelligentDownloadConditions: Equatable, Sendable {
    public var isOnline: Bool
    public var isWiFi: Bool
    public var isCharging: Bool
    public var isLowPowerMode: Bool
    public var isThermallyConstrained: Bool
    public var freeDiskBytes: Int64?

    public init(
        isOnline: Bool,
        isWiFi: Bool,
        isCharging: Bool,
        isLowPowerMode: Bool,
        isThermallyConstrained: Bool,
        freeDiskBytes: Int64?
    ) {
        self.isOnline = isOnline
        self.isWiFi = isWiFi
        self.isCharging = isCharging
        self.isLowPowerMode = isLowPowerMode
        self.isThermallyConstrained = isThermallyConstrained
        self.freeDiskBytes = freeDiskBytes
    }
}

public enum IntelligentDownloadWaitReason: String, Codable, Hashable, Sendable {
    case disabled
    case paused
    case offline
    case waitingForWiFi
    case waitingForPower
    case lowPowerMode
    case thermal
    case lowDiskSpace
    case storageLimitReached

    public var title: String {
        switch self {
        case .disabled: return "Off"
        case .paused: return "Paused"
        case .offline: return "Waiting for a connection"
        case .waitingForWiFi: return "Waiting for Wi-Fi"
        case .waitingForPower: return "Waiting for power"
        case .lowPowerMode: return "Low Power Mode"
        case .thermal: return "Waiting for the device to cool down"
        case .lowDiskSpace: return "Not enough free space on this device"
        case .storageLimitReached: return "Storage limit reached"
        }
    }
}

public struct IntelligentDownloadPlan: Equatable, Sendable {
    public struct Enqueue: Equatable, Sendable {
        public var song: Song
        public var source: IntelligentDownloadSource
    }

    public struct Eviction: Equatable, Sendable {
        public var videoId: String
        public var bytes: Int64
        public var reason: IntelligentDownloadRemovalReason
    }

    public var enqueue: [Enqueue] = []
    public var evictions: [Eviction] = []
    public var projectedBytes: Int64 = 0
    public var isStorageLimited = false

    public init() {}
}

public enum IntelligentDownloadPlanner {
    public static let frequentPlayCount = 3
    public static let recentDays = 14
    public static let defaultBatchLimit = 6
    public static let sourceLimit = 100
    public static let predictedPreference = 0.6

    public static func shouldRunNow(
        preferences: IntelligentDownloadPreferences,
        conditions: IntelligentDownloadConditions,
        diskReserveBytes: Int64 = DownloadManager.minimumFreeSpaceBytes
    ) -> IntelligentDownloadWaitReason? {
        guard preferences.isEnabled else { return .disabled }
        if preferences.isPaused { return .paused }
        guard conditions.isOnline else { return .offline }
        if preferences.wifiOnly, !conditions.isWiFi { return .waitingForWiFi }
        if preferences.chargingOnly, !conditions.isCharging { return .waitingForPower }
        if conditions.isLowPowerMode { return .lowPowerMode }
        if conditions.isThermallyConstrained { return .thermal }
        if let free = conditions.freeDiskBytes, free < diskReserveBytes { return .lowDiskSpace }
        return nil
    }

    public static func averageTrackBytes(_ sizes: some Sequence<Int64>) -> Int64? {
        var total: Int64 = 0
        var count: Int64 = 0
        for size in sizes where size > 0 {
            total += size
            count += 1
        }
        return count > 0 ? total / count : nil
    }

    public static func fitsBudget(expectedBytes: Int64, usedBytes: Int64, limitBytes: Int64) -> Bool {
        guard limitBytes > 0, usedBytes >= 0, usedBytes <= limitBytes else { return false }
        return expectedBytes > 0 ? expectedBytes <= limitBytes - usedBytes : usedBytes < limitBytes
    }

    public static func value(
        plays: Int,
        isLiked: Bool,
        preference: Double,
        lastActivity: Date?,
        now: Date
    ) -> Double {
        let affinity: Double = min(1, log2(1 + Double(max(0, plays))) / 5)
        var recency: Double = 0
        if let lastActivity {
            let weeks: Double = max(0, now.timeIntervalSince(lastActivity)) / (7 * 24 * 3600)
            recency = 1 / (1 + weeks)
        }
        let clamped: Double = min(1, max(0, preference))
        let liked: Double = isLiked ? 0.5 : 0
        return clamped + affinity + liked + 0.5 * recency
    }

    public static func candidates(
        preferences: IntelligentDownloadPreferences,
        library: IntelligentDownloadLibrary,
        memory: MusicMemorySnapshot,
        now: Date
    ) -> [IntelligentDownloadSource: [Song]] {
        var result: [IntelligentDownloadSource: [Song]] = [:]
        for source in preferences.activeSources {
            let songs: [Song]
            switch source {
            case .favorites:
                songs = library.liked
            case .frequentlyPlayed:
                songs = frequentlyPlayed(history: library.history, memory: memory)
            case .recentlyPlayed:
                let cutoff = now.addingTimeInterval(-Double(recentDays) * 24 * 3600)
                songs = library.history
                    .filter { $0.playedAt >= cutoff && $0.playedAt <= now }
                    .sorted { $0.playedAt > $1.playedAt }
                    .map(\.song)
            case .selectedPlaylists:
                let byId = Dictionary(library.playlists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                songs = preferences.selectedPlaylistIds.flatMap { byId[$0]?.songs ?? [] }
            case .personalizedMixes:
                songs = library.mixSongs
            case .predicted:
                songs = predicted(librarySongs: library.librarySongs, memory: memory, now: now)
            }
            var seen = Set<String>()
            let unique = songs.filter { !$0.isLocalTrack && !$0.videoId.isEmpty && seen.insert($0.videoId).inserted }
            result[source] = source == .selectedPlaylists ? unique : Array(unique.prefix(sourceLimit))
        }
        return result
    }

    private static func frequentlyPlayed(history: [PlayRecord], memory: MusicMemorySnapshot) -> [Song] {
        var counts: [String: Int] = [:]
        var songs: [String: Song] = [:]
        for record in history {
            counts[record.song.videoId, default: 0] += 1
            if songs[record.song.videoId] == nil { songs[record.song.videoId] = record.song }
        }
        if memory.isEnabled {
            for (id, track) in memory.tracks where track.plays > counts[id] ?? 0 {
                counts[id] = track.plays
                if songs[id] == nil { songs[id] = track.song }
            }
        }
        return counts
            .filter { $0.value >= frequentPlayCount }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .compactMap { songs[$0.key] }
    }

    private static func predicted(librarySongs: [Song], memory: MusicMemorySnapshot, now: Date) -> [Song] {
        guard memory.isEnabled else { return [] }
        let topArtists = Set(memory.topArtists(limit: 10).map(MusicMemorySnapshot.key))
        return librarySongs
            .compactMap { song -> (song: Song, score: Double)? in
                guard memory.tracks[song.videoId]?.feedback ?? 0 >= 0 else { return nil }
                let preference = memory.preference(for: song, now: now)
                let byArtist = preference >= 0.5 && topArtists.contains(MusicMemorySnapshot.key(song.artist))
                guard preference >= predictedPreference || byArtist else { return nil }
                return (song, preference + (byArtist ? 0.1 : 0))
            }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.song.videoId < $1.song.videoId }
            .map(\.song)
    }

    public static func plan(
        preferences: IntelligentDownloadPreferences,
        candidates: [IntelligentDownloadSource: [Song]],
        downloadedIds: Set<String>,
        pendingIds: Set<String> = [],
        pendingAutomaticCount: Int = 0,
        blockedIds: Set<String> = [],
        ledger: IntelligentDownloadLedger,
        averageTrackBytes: Int64?,
        values: [String: Double] = [:],
        protectedIds: Set<String> = [],
        now: Date,
        batchLimit: Int = defaultBatchLimit
    ) -> IntelligentDownloadPlan {
        var plan = IntelligentDownloadPlan()
        guard preferences.isEnabled else {
            plan.projectedBytes = ledger.ownedBytes
            return plan
        }

        var kept = ledger.completedEntries.filter { downloadedIds.contains($0.videoId) }
        var used = kept.reduce(Int64(0)) { $0 + $1.bytes }
        var evicting = Set<String>()

        if preferences.autoRemoveUnused {
            let threshold = Double(max(1, preferences.unusedDays)) * 24 * 3600
            let stale = kept
                .filter { !protectedIds.contains($0.videoId) && now.timeIntervalSince($0.lastActivityAt) >= threshold }
                .sorted { $0.lastActivityAt != $1.lastActivityAt ? $0.lastActivityAt < $1.lastActivityAt : $0.videoId < $1.videoId }
            for entry in stale {
                plan.evictions.append(.init(videoId: entry.videoId, bytes: entry.bytes, reason: .unused))
                evicting.insert(entry.videoId)
                used -= entry.bytes
            }
            kept.removeAll { evicting.contains($0.videoId) }
        }

        if preferences.removeWhenOverLimit, used > preferences.storageLimitBytes {
            let ranked = kept
                .filter { !protectedIds.contains($0.videoId) }
                .sorted { lhs, rhs in
                    let l = values[lhs.videoId] ?? 0
                    let r = values[rhs.videoId] ?? 0
                    if l != r { return l < r }
                    if lhs.lastActivityAt != rhs.lastActivityAt { return lhs.lastActivityAt < rhs.lastActivityAt }
                    return lhs.videoId < rhs.videoId
                }
            for entry in ranked {
                guard used > preferences.storageLimitBytes else { break }
                plan.evictions.append(.init(videoId: entry.videoId, bytes: entry.bytes, reason: .overLimit))
                evicting.insert(entry.videoId)
                used -= entry.bytes
            }
        }

        let reserved = Int64(max(0, pendingAutomaticCount)) * (averageTrackBytes ?? 0)
        var remaining = preferences.storageLimitBytes - used - reserved
        var slots = max(0, batchLimit - max(0, pendingAutomaticCount))
        var chosen = Set<String>()

        outer: for source in preferences.activeSources {
            for song in candidates[source] ?? [] {
                let id = song.videoId
                guard !song.isLocalTrack, !id.isEmpty,
                      !downloadedIds.contains(id), !pendingIds.contains(id), !blockedIds.contains(id),
                      !chosen.contains(id), !evicting.contains(id) else { continue }
                if let entry = ledger.entries[id], !entry.isOwned, !entry.wasPlayedAfterRemoval() { continue }
                if let averageTrackBytes {
                    guard remaining >= averageTrackBytes else {
                        plan.isStorageLimited = true
                        break outer
                    }
                } else {
                    guard remaining > 0 else {
                        plan.isStorageLimited = true
                        break outer
                    }
                }
                guard slots > 0 else { break outer }
                plan.enqueue.append(.init(song: song, source: source))
                chosen.insert(id)
                slots -= 1
                remaining -= averageTrackBytes ?? 0
            }
        }

        plan.projectedBytes = used
        return plan
    }
}
