import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif
#if canImport(Translation)
import Translation
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum LyricsTranslationMode: String, Codable, Sendable, CaseIterable {
    case original
    case originalAndTranslated
    case translatedOnly
}

public enum LyricsTranslationEngine: String, Codable, Sendable, CaseIterable {
    case appleTranslation
    case onDeviceModels
    case fastest
}

public struct TranslatedLyrics: Sendable {
    public let lines: [TranslatedLine]

    public struct TranslatedLine: Sendable {
        public let original: String
        public let translated: String
        public let startTime: TimeInterval?
        public let endTime: TimeInterval?

        public init(original: String, translated: String, startTime: TimeInterval? = nil, endTime: TimeInterval? = nil) {
            self.original = original
            self.translated = translated
            self.startTime = startTime
            self.endTime = endTime
        }
    }

    public init(lines: [TranslatedLine]) {
        self.lines = lines
    }
}

public enum LyricsTranslationAvailability: String, Sendable {
    case supported
    case unsupported
    case unavailable
}

public enum LyricsTranslationPriority: Int, Sendable, CaseIterable {
    case nowPlaying = 0
    case upcoming = 1
    case downloaded = 2
    case recent = 3
    case frequent = 4
}

public final class LyricsTranslationManager: @unchecked Sendable {
    public static let shared = LyricsTranslationManager()

    public static let automaticTranslationDefaultsKey = "lyrics.translation.automatic"
    public static let translationModeDefaultsKey = "lyrics.translation.mode"
    public static let preferredTargetLanguageDefaultsKey = "lyrics.translation.targetLanguage"
    public static let translationEngineDefaultsKey = "lyrics.translation.engine"

    public static let didUpdateTranslationNotification = Notification.Name("com.opentune.lyrics-translation.didUpdate")
    public static let notificationRecordingIdKey = "recordingId"
    public static let notificationSourceLanguageKey = "sourceLanguageIdentifier"
    public static let notificationTargetLanguageKey = "targetLanguageIdentifier"

    public static let backgroundTaskIdentifier = "com.opentune.lyrics.refresh"

    public static let providerIdentifier = "apple-translation"
    public static let providerRevision = 1
    static let cacheFormatVersion = 1

    public var translationMode: LyricsTranslationMode {
        get {
            guard let raw = userDefaults.string(forKey: Self.translationModeDefaultsKey),
                  let mode = LyricsTranslationMode(rawValue: raw) else {
                return .originalAndTranslated
            }
            return mode
        }
        set { userDefaults.set(newValue.rawValue, forKey: Self.translationModeDefaultsKey) }
    }

    public var translationEngine: LyricsTranslationEngine {
        get { Self.engine(in: userDefaults) }
        set {
            userDefaults.set(newValue.rawValue, forKey: Self.translationEngineDefaultsKey)
            lock.withLock { availabilityCache.removeAll() }
        }
    }

    static func engine(in defaults: UserDefaults) -> LyricsTranslationEngine {
        defaults.string(forKey: translationEngineDefaultsKey).flatMap(LyricsTranslationEngine.init(rawValue:)) ?? .appleTranslation
    }

    public static var isOnDeviceModelAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    public var isAutomaticTranslationEnabled: Bool {
        get {
            if userDefaults.object(forKey: Self.automaticTranslationDefaultsKey) == nil { return true }
            return userDefaults.bool(forKey: Self.automaticTranslationDefaultsKey)
        }
        set { userDefaults.set(newValue, forKey: Self.automaticTranslationDefaultsKey) }
    }

    public var preferredTargetLanguage: Locale.Language? {
        get {
            guard let identifier = userDefaults.string(forKey: Self.preferredTargetLanguageDefaultsKey),
                  !identifier.isEmpty else { return nil }
            return Locale.Language(identifier: identifier)
        }
        set {
            if let language = newValue {
                userDefaults.set(language.minimalIdentifier, forKey: Self.preferredTargetLanguageDefaultsKey)
            } else {
                userDefaults.removeObject(forKey: Self.preferredTargetLanguageDefaultsKey)
            }
        }
    }

    public func effectiveTargetLanguage() -> Locale.Language {
        if let preferred = preferredTargetLanguage { return preferred }
        return Locale.Language(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
    }

    private let userDefaults: UserDefaults
    private let translator: any LyricsTranslator
    private let languageDetector: any LyricsLanguageDetector
    private let lyricsCache: LyricsCache
    private let cacheDirectory: URL
    private let maxConcurrentTranslations: Int

    private let lock = NSLock()
    private var pending: [QueuedJob] = []
    private var inFlight: [JobKey: Task<TranslatedLyrics?, Never>] = [:]
    private var memoryCache: [JobKey: CachedLyricsTranslation] = [:]
    private var memoryOrder: [JobKey] = []
    private var availabilityCache: [String: LyricsTranslationAvailability] = [:]
    private var hits: Int64 = 0
    private var misses: Int64 = 0
    private var evictions: Int64 = 0
    private var activeCount = 0
    private var sequence = 0

    private static let maxMemoryEntries = CachePolicy.translation.maxMemoryEntries
    private static let maxCacheEntries = CachePolicy.translation.maxDiskEntries
    private static let maxCacheBytes: Int64 = CachePolicy.translation.maxDiskBytes

    public init(
        baseDirectory: URL? = nil,
        translator: (any LyricsTranslator)? = nil,
        languageDetector: (any LyricsLanguageDetector)? = nil,
        lyricsCache: LyricsCache? = nil,
        userDefaults: UserDefaults = .standard,
        maxConcurrentTranslations: Int = 2
    ) {
        if let baseDirectory {
            self.cacheDirectory = baseDirectory.appendingPathComponent("TranslationCache", isDirectory: true)
            try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            self.lyricsCache = lyricsCache ?? LyricsCache(directory: baseDirectory)
        } else {
            let disposable = OpenTuneCacheLocations.directory(for: .translation)
            Self.migrateLegacyTranslationsIfNeeded(to: disposable)
            self.cacheDirectory = disposable
            self.lyricsCache = lyricsCache ?? LyricsCache.shared
        }
        self.translator = translator ?? Self.makeDefaultTranslator(userDefaults: userDefaults)
        self.languageDetector = languageDetector ?? Self.makeDefaultDetector()
        self.userDefaults = userDefaults
        self.maxConcurrentTranslations = max(1, maxConcurrentTranslations)
    }

    private static func migrateLegacyTranslationsIfNeeded(to destination: URL) {
        let legacy = OpenTuneCacheLocations.authoritativeRoot.appendingPathComponent("TranslationCache", isDirectory: true)
        guard FileManager.default.fileExists(atPath: legacy.path),
              let files = try? FileManager.default.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else {
            return
        }
        for file in files {
            let target = destination.appendingPathComponent(file.lastPathComponent)
            if !FileManager.default.fileExists(atPath: target.path) {
                try? FileManager.default.moveItem(at: file, to: target)
            } else {
                try? FileManager.default.removeItem(at: file)
            }
        }
        try? FileManager.default.removeItem(at: legacy)
    }

    public func translatedLyrics(for song: Song, target: Locale.Language) async -> TranslatedLyrics? {
        guard isAutomaticTranslationEnabled else { return nil }
        if let cached = await cachedTranslation(for: song, target: target) {
            return cached
        }
        let key = JobKey(recordingId: song.videoId, target: target.minimalIdentifier)

        let task = lock.withLock { () -> Task<TranslatedLyrics?, Never> in
            if let existing = inFlight[key] {
                return existing
            }
            let newTask = Task<TranslatedLyrics?, Never> { [weak self] in
                guard let self else { return nil }
                return await BackgroundWorkCoordinator.shared.run(lane: .lyrics, priority: .userRequested) {
                    guard let lyrics = await self.lyrics(for: song) else { return nil }
                    let result = await self.performTranslation(song: song, lyrics: lyrics, target: target)
                    self.lock.withLock {
                        self.inFlight[key] = nil
                    }
                    return result
                }
            }
            inFlight[key] = newTask
            return newTask
        }
        return await task.value
    }

    public func requestTranslation(
        for song: Song,
        lyrics: Lyrics,
        target: Locale.Language? = nil,
        priority: LyricsTranslationPriority = .recent
    ) async {
        guard isAutomaticTranslationEnabled else { return }
        if priority != .nowPlaying {
            guard await BackgroundWorkCoordinator.shared.shouldAllowHeavyBackgroundAI() else { return }
        }
        let resolvedTarget = target ?? effectiveTargetLanguage()
        await lyricsCache.set(lyrics, for: song.videoId)
        let hash = Self.lyricsHash(for: lyrics.fullText)
        if let existing = readEntry(recordingId: song.videoId, target: resolvedTarget.minimalIdentifier),
           existing.lyricsHash == hash {
            return
        }
        let key = JobKey(recordingId: song.videoId, target: resolvedTarget.minimalIdentifier)

        let shouldDrain = lock.withLock { () -> Bool in
            let alreadyQueued = pending.contains { $0.key == key }
            let alreadyRunning = inFlight[key] != nil
            if alreadyQueued || alreadyRunning {
                return false
            }
            guard pending.count < 50 else {
                return false
            }
            sequence += 1
            pending.append(QueuedJob(key: key, song: song, lyrics: lyrics, target: resolvedTarget, priority: priority, sequence: sequence))
            pending.sort { ($0.priority.rawValue, $0.sequence) < ($1.priority.rawValue, $1.sequence) }
            return true
        }
        if shouldDrain {
            drain()
        }
    }

    public func requestTranslation(
        for song: Song,
        target: Locale.Language? = nil,
        priority: LyricsTranslationPriority = .recent
    ) async {
        guard isAutomaticTranslationEnabled else { return }
        if priority != .nowPlaying {
            guard await BackgroundWorkCoordinator.shared.shouldAllowHeavyBackgroundAI() else { return }
        }
        let resolvedTarget = target ?? effectiveTargetLanguage()
        if await cachedTranslation(for: song, target: resolvedTarget) != nil {
            return
        }
        guard let lyrics = await lyrics(for: song) else { return }
        await requestTranslation(for: song, lyrics: lyrics, target: resolvedTarget, priority: priority)
    }

    public func cancelTranslation(for song: Song, target: Locale.Language? = nil) {
        let resolvedTarget = target ?? effectiveTargetLanguage()
        let key = JobKey(recordingId: song.videoId, target: resolvedTarget.minimalIdentifier)
        lock.lock()
        pending.removeAll { $0.key == key }
        let task = inFlight[key]
        lock.unlock()
        task?.cancel()
    }

    public func cancelAllTranslations() {
        lock.lock()
        pending.removeAll()
        let tasks = Array(inFlight.values)
        lock.unlock()
        for task in tasks { task.cancel() }
    }

    public func hasPendingTranslation(for song: Song, target: Locale.Language) -> Bool {
        let key = JobKey(recordingId: song.videoId, target: target.minimalIdentifier)
        lock.lock()
        defer { lock.unlock() }
        return pending.contains { $0.key == key } || inFlight[key] != nil
    }

    public func availability(
        for source: Locale.Language?,
        target: Locale.Language,
        sample: String? = nil
    ) async -> LyricsTranslationAvailability {
        let pairKey = "\(translationEngine.rawValue)|\(source?.minimalIdentifier ?? "auto")->\(target.minimalIdentifier)"
        if let cached = lock.withLock({ availabilityCache[pairKey] }) {
            return cached
        }
        let status = await translator.availability(sample: sample ?? "", from: source, to: target)
        if status != .unavailable {
            lock.withLock {
                if availabilityCache.count >= 128 { availabilityCache.removeAll(keepingCapacity: true) }
                availabilityCache[pairKey] = status
            }
        }
        return status
    }

    public func cachedTranslation(for song: Song, target: Locale.Language) async -> TranslatedLyrics? {
        guard let entry = readEntry(recordingId: song.videoId, target: target.minimalIdentifier) else { return nil }
        if let lyrics = await lyricsCache.get(videoId: song.videoId) {
            guard entry.lyricsHash == Self.lyricsHash(for: lyrics.fullText) else { return nil }
        }
        return entry.translatedLyrics
    }

    public func isTranslated(for song: Song, target: Locale.Language) async -> Bool {
        await cachedTranslation(for: song, target: target) != nil
    }

    public func cacheSizeBytes() async -> Int64 {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles
        )) ?? []
        return urls.reduce(0) { total, url in
            total + (Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
        }
    }

    public func cacheEntryCount() async -> Int {
        (try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles))?.count ?? 0
    }

    public func purgeMemory() {
        lock.withLock {
            evictions += Int64(memoryCache.count)
            memoryCache.removeAll()
            memoryOrder.removeAll()
            availabilityCache.removeAll()
        }
    }

    public func clearCache() async {
        purgeMemory()
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )) ?? []
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func metrics() async -> CacheCategoryMetrics {
        let diskBytes = await cacheSizeBytes()
        let diskCount = await cacheEntryCount()
        let (memCount, memBytes, h, m, ev) = lock.withLock {
            let approx = memoryCache.values.reduce(Int64(0)) { sum, item in
                sum + Int64(item.lines.count * 96)
            }
            return (memoryCache.count, approx, hits, misses, evictions)
        }
        return CacheCategoryMetrics(
            category: .translation,
            memoryEntries: memCount,
            memoryBytes: memBytes,
            diskEntries: diskCount,
            diskBytes: diskBytes,
            hits: h,
            misses: m,
            evictions: ev
        )
    }

    private struct JobKey: Hashable {
        var recordingId: String
        var target: String
    }

    private struct QueuedJob {
        var key: JobKey
        var song: Song
        var lyrics: Lyrics
        var target: Locale.Language
        var priority: LyricsTranslationPriority
        var sequence: Int
    }

    private func drain() {
        lock.lock()
        guard activeCount < maxConcurrentTranslations, let next = pending.first else {
            lock.unlock()
            return
        }
        pending.removeFirst()
        activeCount += 1
        let key = next.key
        let song = next.song
        let lyrics = next.lyrics
        let target = next.target
        let jobPriority: BackgroundWorkPriority = next.priority == .nowPlaying ? .userRequested : .aiAndTranslation
        let task = Task<TranslatedLyrics?, Never> { [weak self] in
            guard let self else { return nil }
            let result = await BackgroundWorkCoordinator.shared.run(lane: .lyrics, priority: jobPriority) {
                await self.performTranslation(song: song, lyrics: lyrics, target: target)
            }
            self.lock.withLock {
                self.activeCount -= 1
                self.inFlight[key] = nil
            }
            self.drain()
            return result
        }
        inFlight[key] = task
        lock.unlock()
    }

    private func lyrics(for song: Song) async -> Lyrics? {
        if let cached = await lyricsCache.get(videoId: song.videoId) {
            return cached
        }
        return try? await lyricsCache.fetch(
            videoId: song.videoId, title: song.title, artist: song.artist, durationMs: song.durationMs
        )
    }

    private func performTranslation(
        song: Song,
        lyrics: Lyrics,
        target: Locale.Language
    ) async -> TranslatedLyrics? {
        let fullText = lyrics.fullText
        guard !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard !Task.isCancelled else { return nil }

        let source = languageDetector.dominantLanguage(for: Self.detectionSample(from: lyrics))
        if let source, source.minimalIdentifier == target.minimalIdentifier {
            return nil
        }

        let hash = Self.lyricsHash(for: fullText)
        if let entry = readEntry(recordingId: song.videoId, target: target.minimalIdentifier),
           entry.lyricsHash == hash {
            return entry.translatedLyrics
        }

        let sample = lyrics.lineTexts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.prefix(8).joined(separator: "\n")
        guard await availability(for: source, target: target, sample: sample) == .supported else {
            return nil
        }

        let originals = lyrics.lineTexts
        let nonEmpty = originals.enumerated().filter { !$0.element.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !nonEmpty.isEmpty else { return nil }
        let translatedTexts: [String]
        let provider: String
        do {
            (translatedTexts, provider) = try await translator.translateReportingProvider(lines: nonEmpty.map(\.element), from: source, to: target)
        } catch is CancellationError {
            return nil
        } catch {
            return nil
        }
        guard translatedTexts.count == nonEmpty.count,
              translatedTexts.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return nil
        }
        guard !Task.isCancelled else { return nil }

        var byIndex: [Int: String] = [:]
        for (indexed, translated) in zip(nonEmpty, translatedTexts) {
            byIndex[indexed.offset] = translated
        }
        let lines: [TranslatedLyrics.TranslatedLine] = originals.enumerated().map { index, original in
            let (start, end) = Self.timing(of: lyrics, lineIndex: index)
            return TranslatedLyrics.TranslatedLine(
                original: original,
                translated: byIndex[index] ?? original,
                startTime: start,
                endTime: end
            )
        }
        let result = TranslatedLyrics(lines: lines)

        let entry = CachedLyricsTranslation(
            formatVersion: Self.cacheFormatVersion,
            recordingId: song.videoId,
            lyricsHash: hash,
            sourceLanguage: source?.minimalIdentifier ?? "",
            targetLanguage: target.minimalIdentifier,
            provider: provider,
            providerRevision: Self.providerRevision,
            lines: lines.map { CachedLyricsTranslation.CachedLine(original: $0.original, translated: $0.translated, startTime: $0.startTime, endTime: $0.endTime) },
            cachedAt: Date()
        )
        writeEntry(entry)
        pruneIfNeeded()
        postUpdate(recordingId: song.videoId, source: source, target: target)
        return result
    }

    private static func timing(of lyrics: Lyrics, lineIndex: Int) -> (TimeInterval?, TimeInterval?) {
        guard case let .synced(lines, _) = lyrics, lineIndex < lines.count else { return (nil, nil) }
        let line = lines[lineIndex]
        return (TimeInterval(line.startMs) / 1000, TimeInterval(line.endMs) / 1000)
    }

    private static func detectionSample(from lyrics: Lyrics) -> String {
        String(lyrics.fullText.prefix(4000))
    }

    static func lyricsHash(for text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x1000_0000_01b3
        }
        return String(format: "%016llx", hash)
    }

    private func postUpdate(recordingId: String, source: Locale.Language?, target: Locale.Language) {
        Task { @MainActor in
            NotificationCenter.default.post(
                name: Self.didUpdateTranslationNotification,
                object: self,
                userInfo: [
                    Self.notificationRecordingIdKey: recordingId,
                    Self.notificationSourceLanguageKey: source?.minimalIdentifier ?? "",
                    Self.notificationTargetLanguageKey: target.minimalIdentifier,
                ]
            )
        }
    }

    private struct CachedLyricsTranslation: Codable {
        struct CachedLine: Codable {
            var original: String
            var translated: String
            var startTime: TimeInterval?
            var endTime: TimeInterval?
        }

        var formatVersion: Int
        var recordingId: String
        var lyricsHash: String
        var sourceLanguage: String
        var targetLanguage: String
        var provider: String
        var providerRevision: Int
        var lines: [CachedLine]
        var cachedAt: Date

        var translatedLyrics: TranslatedLyrics {
            TranslatedLyrics(lines: lines.map {
                TranslatedLyrics.TranslatedLine(original: $0.original, translated: $0.translated, startTime: $0.startTime, endTime: $0.endTime)
            })
        }

        init(
            formatVersion: Int, recordingId: String, lyricsHash: String,
            sourceLanguage: String, targetLanguage: String, provider: String,
            providerRevision: Int, lines: [CachedLine], cachedAt: Date
        ) {
            self.formatVersion = formatVersion
            self.recordingId = recordingId
            self.lyricsHash = lyricsHash
            self.sourceLanguage = sourceLanguage
            self.targetLanguage = targetLanguage
            self.provider = provider
            self.providerRevision = providerRevision
            self.lines = lines
            self.cachedAt = cachedAt
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            formatVersion = try c.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 0
            recordingId = try c.decodeIfPresent(String.self, forKey: .recordingId) ?? ""
            lyricsHash = try c.decodeIfPresent(String.self, forKey: .lyricsHash) ?? ""
            sourceLanguage = try c.decodeIfPresent(String.self, forKey: .sourceLanguage) ?? ""
            targetLanguage = try c.decodeIfPresent(String.self, forKey: .targetLanguage) ?? ""
            provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? ""
            providerRevision = try c.decodeIfPresent(Int.self, forKey: .providerRevision) ?? 0
            lines = try c.decodeIfPresent([CachedLine].self, forKey: .lines) ?? []
            cachedAt = try c.decodeIfPresent(Date.self, forKey: .cachedAt) ?? .distantPast
        }
    }

    private func fileURL(recordingId: String, target: String) -> URL {
        let safe = recordingId
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .prefix(64)
        let keyHash = Self.lyricsHash(for: "\(recordingId)|\(target)")
        return cacheDirectory.appendingPathComponent("\(safe)__\(target)__\(keyHash.prefix(8)).json")
    }

    private func insertMemory(_ entry: CachedLyricsTranslation, for key: JobKey) {
        lock.withLock {
            memoryCache[key] = entry
            memoryOrder.removeAll { $0 == key }
            memoryOrder.append(key)
            while memoryOrder.count > Self.maxMemoryEntries {
                let evicted = memoryOrder.removeFirst()
                memoryCache.removeValue(forKey: evicted)
                evictions += 1
            }
        }
    }

    private func readEntry(recordingId: String, target: String) -> CachedLyricsTranslation? {
        let key = JobKey(recordingId: recordingId, target: target)
        if let hit = lock.withLock({ memoryCache[key] }) {
            lock.withLock { hits += 1 }
            return hit
        }
        let url = fileURL(recordingId: recordingId, target: target)
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(CachedLyricsTranslation.self, from: data),
              entry.formatVersion == Self.cacheFormatVersion,
              entry.recordingId == recordingId,
              entry.targetLanguage == target,
              entry.provider == Self.providerIdentifier,
              !entry.lines.isEmpty else {
            lock.withLock { misses += 1 }
            return nil
        }
        insertMemory(entry, for: key)
        lock.withLock { hits += 1 }
        return entry
    }

    private func writeEntry(_ entry: CachedLyricsTranslation) {
        let key = JobKey(recordingId: entry.recordingId, target: entry.targetLanguage)
        insertMemory(entry, for: key)
        let url = fileURL(recordingId: entry.recordingId, target: entry.targetLanguage)
        guard let data = try? JSONEncoder().encode(entry) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func pruneIfNeeded() {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: .skipsHiddenFiles
        ) else { return }
        var totalBytes: Int64 = 0
        var dated: [(url: URL, date: Date)] = []
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            totalBytes += Int64(values?.fileSize ?? 0)
            dated.append((url, values?.contentModificationDate ?? .distantPast))
        }
        guard urls.count > Self.maxCacheEntries || totalBytes > Self.maxCacheBytes else { return }
        dated.sort { $0.date < $1.date }
        var count = urls.count
        var bytes = totalBytes
        for item in dated {
            guard count > Self.maxCacheEntries || bytes > Self.maxCacheBytes else { break }
            let size = Int64((try? item.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            if (try? FileManager.default.removeItem(at: item.url)) != nil {
                count -= 1
                bytes -= size
            }
        }
    }

    private static func makeDefaultTranslator(userDefaults: UserDefaults) -> any LyricsTranslator {
        var apple: any LyricsTranslator = UnavailableLyricsTranslator()
        var model: any LyricsTranslator = UnavailableLyricsTranslator()
        #if canImport(Translation)
        if #available(iOS 26.0, macOS 26.0, *) {
            apple = AppleLyricsTranslator()
        }
        #endif
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            model = FoundationModelsLyricsTranslator()
        }
        #endif
        return RoutedLyricsTranslator(apple: apple, model: model, userDefaults: userDefaults)
    }

    private static func makeDefaultDetector() -> any LyricsLanguageDetector {
        #if canImport(NaturalLanguage)
        return NaturalLanguageDetector()
        #else
        return UnknownLanguageDetector()
        #endif
    }
}

public protocol LyricsTranslator: Sendable {
    func translate(lines: [String], from source: Locale.Language?, to target: Locale.Language) async throws -> [String]
    func availability(sample: String, from source: Locale.Language?, to target: Locale.Language) async -> LyricsTranslationAvailability
}

public extension LyricsTranslator {
    func translateReportingProvider(
        lines: [String], from source: Locale.Language?, to target: Locale.Language
    ) async throws -> (lines: [String], provider: String) {
        (try await translate(lines: lines, from: source, to: target), LyricsTranslationManager.providerIdentifier)
    }
}

final class RoutedLyricsTranslator: LyricsTranslator, @unchecked Sendable {
    static let modelProviderIdentifier = "apple-foundation-models"

    private let apple: any LyricsTranslator
    private let model: any LyricsTranslator
    private let userDefaults: UserDefaults

    init(apple: any LyricsTranslator, model: any LyricsTranslator, userDefaults: UserDefaults) {
        self.apple = apple
        self.model = model
        self.userDefaults = userDefaults
    }

    private var engine: LyricsTranslationEngine { LyricsTranslationManager.engine(in: userDefaults) }

    func translate(lines: [String], from source: Locale.Language?, to target: Locale.Language) async throws -> [String] {
        try await translateReportingProvider(lines: lines, from: source, to: target).lines
    }

    func translateReportingProvider(
        lines: [String], from source: Locale.Language?, to target: Locale.Language
    ) async throws -> (lines: [String], provider: String) {
        switch engine {
        case .appleTranslation:
            return (try await apple.translate(lines: lines, from: source, to: target), LyricsTranslationManager.providerIdentifier)
        case .onDeviceModels:
            return (try await model.translate(lines: lines, from: source, to: target), Self.modelProviderIdentifier)
        case .fastest:
            return try await race(lines: lines, from: source, to: target)
        }
    }

    private func race(
        lines: [String], from source: Locale.Language?, to target: Locale.Language
    ) async throws -> (lines: [String], provider: String) {
        let contenders: [(translator: any LyricsTranslator, provider: String)] = [
            (apple, LyricsTranslationManager.providerIdentifier),
            (model, Self.modelProviderIdentifier),
        ]
        return try await withThrowingTaskGroup(of: (lines: [String], provider: String)?.self) { group in
            for contender in contenders {
                group.addTask {
                    guard let translated = try? await contender.translator.translate(lines: lines, from: source, to: target),
                          translated.count == lines.count,
                          translated.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
                    return (translated, contender.provider)
                }
            }
            for try await finished in group {
                if let finished {
                    group.cancelAll()
                    return finished
                }
            }
            try Task.checkCancellation()
            throw LyricsTranslationError.unavailable
        }
    }

    func availability(sample: String, from source: Locale.Language?, to target: Locale.Language) async -> LyricsTranslationAvailability {
        switch engine {
        case .appleTranslation:
            return await apple.availability(sample: sample, from: source, to: target)
        case .onDeviceModels:
            return await model.availability(sample: sample, from: source, to: target)
        case .fastest:
            async let appleStatus = apple.availability(sample: sample, from: source, to: target)
            async let modelStatus = model.availability(sample: sample, from: source, to: target)
            let statuses = await [appleStatus, modelStatus]
            if statuses.contains(.supported) { return .supported }
            return statuses.contains(.unsupported) ? .unsupported : .unavailable
        }
    }
}

public protocol LyricsLanguageDetector: Sendable {
    func dominantLanguage(for text: String) -> Locale.Language?
}

#if canImport(NaturalLanguage)
private final class NaturalLanguageDetector: LyricsLanguageDetector, @unchecked Sendable {
    func dominantLanguage(for text: String) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage else { return nil }
        return Locale.Language(identifier: language.rawValue)
    }
}
#endif

private final class UnknownLanguageDetector: LyricsLanguageDetector, @unchecked Sendable {
    func dominantLanguage(for text: String) -> Locale.Language? { nil }
}

private struct UnavailableLyricsTranslator: LyricsTranslator, Sendable {
    func translate(lines: [String], from source: Locale.Language?, to target: Locale.Language) async throws -> [String] {
        throw LyricsTranslationError.unavailable
    }

    func availability(sample: String, from source: Locale.Language?, to target: Locale.Language) async -> LyricsTranslationAvailability {
        .unavailable
    }
}

public enum LyricsTranslationError: Error, Sendable {
    case unavailable
    case invalidResult
}

#if canImport(Translation)
@available(iOS 26.0, macOS 26.0, *)
private final class AppleLyricsTranslator: LyricsTranslator, @unchecked Sendable {
    func translate(lines: [String], from source: Locale.Language?, to target: Locale.Language) async throws -> [String] {
        guard let source else { throw LyricsTranslationError.unavailable }
        let session = TranslationSession(installedSource: source, target: target)
        let requests = lines.enumerated().map {
            TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset))
        }
        let responses = try await session.translations(from: requests)
        var byIndex: [Int: String] = [:]
        for response in responses {
            guard let id = response.clientIdentifier, let index = Int(id) else { continue }
            byIndex[index] = response.targetText
        }
        guard byIndex.count == lines.count else { throw LyricsTranslationError.invalidResult }
        return lines.indices.map { byIndex[$0] ?? "" }
    }

    func availability(sample: String, from source: Locale.Language?, to target: Locale.Language) async -> LyricsTranslationAvailability {
        do {
            let status = try await LanguageAvailability().status(for: sample, to: target)
            return status == .unsupported ? .unsupported : .supported
        } catch {
            return .unavailable
        }
    }
}
#endif

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, *)
private final class FoundationModelsLyricsTranslator: LyricsTranslator, @unchecked Sendable {
    private static let batchSize = 10

    func translate(lines: [String], from source: Locale.Language?, to target: Locale.Language) async throws -> [String] {
        guard case .available = SystemLanguageModel.default.availability else { throw LyricsTranslationError.unavailable }
        let english = Locale(identifier: "en")
        let targetName = english.localizedString(forIdentifier: target.maximalIdentifier)
            ?? english.localizedString(forLanguageCode: target.minimalIdentifier)
            ?? target.minimalIdentifier
        let sourceName = source.flatMap { english.localizedString(forLanguageCode: $0.minimalIdentifier) }
        let instructions = """
        You translate song lyrics\(sourceName.map { " from \($0)" } ?? "") into \(targetName). \
        You receive numbered lines. Reply with exactly the same numbers, one line each, written as "N: translation". \
        Keep the meaning and tone of every line. Never merge, split, skip, reorder or add lines, and never add notes.
        """
        var translated: [String] = []
        translated.reserveCapacity(lines.count)
        for start in stride(from: 0, to: lines.count, by: Self.batchSize) {
            try Task.checkCancellation()
            let batch = Array(lines[start..<min(start + Self.batchSize, lines.count)])
            let prompt = batch.enumerated().map { "\($0.offset + 1): \($0.element)" }.joined(separator: "\n")
            let session = LanguageModelSession(instructions: instructions)
            let response = try await session.respond(to: prompt)
            let parsed = Self.parse(response.content, expecting: batch.count)
            guard parsed.count == batch.count else { throw LyricsTranslationError.invalidResult }
            translated.append(contentsOf: parsed)
        }
        return translated
    }

    static func parse(_ text: String, expecting count: Int) -> [String] {
        var byNumber: [Int: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let digits = line.prefix { $0.isNumber }
            guard !digits.isEmpty, let number = Int(digits), (1...count).contains(number) else { continue }
            var rest = line.dropFirst(digits.count)
            guard let separator = rest.first, separator == ":" || separator == "." || separator == ")" else { continue }
            rest = rest.dropFirst()
            let value = rest.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty, byNumber[number] == nil else { continue }
            byNumber[number] = value
        }
        guard byNumber.count == count else { return [] }
        return (1...count).compactMap { byNumber[$0] }
    }

    func availability(sample: String, from source: Locale.Language?, to target: Locale.Language) async -> LyricsTranslationAvailability {
        guard case .available = SystemLanguageModel.default.availability else { return .unavailable }
        return .supported
    }
}
#endif
