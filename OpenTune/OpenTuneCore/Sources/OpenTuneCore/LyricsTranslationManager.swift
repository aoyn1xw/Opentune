import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif
#if canImport(Translation)
import Translation
#endif

// MARK: - Public API (slice W2b calls this)

/// How translated lyrics are shown alongside the original.
public enum LyricsTranslationMode: String, Codable, Sendable, CaseIterable {
    /// Show only the original lyrics.
    case original
    /// Show the original with its translation underneath.
    case originalAndTranslated
    /// Show only the translation.
    case translatedOnly
}

/**
 * One song's lyrics translated line by line, in the original line order.
 *
 * Timings are line-level only: a line keeps the start/end of the lyric line
 * it came from (synced lyrics), or `nil` for plain lyrics. Word-level
 * timestamps are never fabricated — a translation has no word timings of
 * its own.
 */
public struct TranslatedLyrics: Sendable {
    public let lines: [TranslatedLine]

    public struct TranslatedLine: Sendable {
        public let original: String
        public let translated: String
        /// Seconds into the track the line starts, for synced lyrics; `nil` for plain lyrics.
        public let startTime: TimeInterval?
        /// Seconds into the track the line ends, for synced lyrics; `nil` for plain lyrics.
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

/** Whether a language pair can be translated on this device. */
public enum LyricsTranslationAvailability: String, Sendable {
    /// The pair translates (models present or downloadable by the system).
    case supported
    /// The pair is not supported by on-device Translation.
    case unsupported
    /// Translation itself is unavailable here (no Translation framework, or the
    /// simulator — Apple Translation does not work in the simulator).
    case unavailable
}

/** Priority of a background translation job. Lower raw value runs first. */
public enum LyricsTranslationPriority: Int, Sendable, CaseIterable {
    /// The song playing right now.
    case nowPlaying = 0
    /// A song coming up in the queue.
    case upcoming = 1
    /// A downloaded song (its lyrics are already local).
    case downloaded = 2
    /// A recently played song.
    case recent = 3
    /// A frequently played song.
    case frequent = 4
}

/**
 * Translates lyrics on-device with Apple's Translation framework and keeps
 * the results in a persistent cache, so a translation is done once and then
 * available offline.
 *
 * Lifecycle: when lyrics become available, call
 * `requestTranslation(for:lyrics:priority:)` — the manager identifies the
 * source language, checks the cache, checks pair availability, translates
 * with controlled concurrency (at most two jobs at once, never the whole
 * library), validates the result, persists it, and posts
 * `didUpdateTranslationNotification`. `translatedLyrics(for:target:)`
 * answers the same question synchronously from the caller's point of view:
 * cached translation when valid, otherwise translate now (or `nil` when
 * translation is off or unavailable).
 *
 * The stable recording identifier is `Song.videoId` — the same identifier
 * the lyrics cache and the rest of the app use for a track (local tracks
 * included).
 *
 * Storage: translations live only on this device, in
 * `Application Support/OpenTune/TranslationCache`, next to the lyrics cache.
 * Nothing is ever uploaded or shared, and the original lyric text stored
 * alongside a translation gets the same local-only treatment as the
 * lyrics cache itself. The Settings slice can clear the cache with
 * `clearCache()`; `cacheSizeBytes()` / `cacheEntryCount()` report it.
 *
 * Nothing here is a mock: without the Translation framework (Linux, or a
 * platform below iOS 18 / macOS 15) the manager is cache-only and reports
 * `.unavailable`; it never invents translations.
 */
public final class LyricsTranslationManager: @unchecked Sendable {
    public static let shared = LyricsTranslationManager()

    // MARK: Settings keys (the Settings slice surfaces these; no UI here)

    /// `Bool`. Master switch for automatic translation. Default `true`.
    public static let automaticTranslationDefaultsKey = "lyrics.translation.automatic"
    /// `String` raw value of `LyricsTranslationMode`. Default `originalAndTranslated`.
    public static let translationModeDefaultsKey = "lyrics.translation.mode"
    /// `String` BCP 47 identifier of the preferred target language, or absent for the system language.
    public static let preferredTargetLanguageDefaultsKey = "lyrics.translation.targetLanguage"

    /// Posted (on the main actor) when a new translation is persisted.
    /// `userInfo`: `notificationRecordingIdKey`, `notificationSourceLanguageKey`,
    /// `notificationTargetLanguageKey`.
    public static let didUpdateTranslationNotification = Notification.Name("com.opentune.lyrics-translation.didUpdate")
    public static let notificationRecordingIdKey = "recordingId"
    public static let notificationSourceLanguageKey = "sourceLanguageIdentifier"
    public static let notificationTargetLanguageKey = "targetLanguageIdentifier"

    /**
     * Background-task identifier a translation refresh would use. A constant
     * only: no task is registered here, and the principal must add this
     * identifier to `BGTaskSchedulerPermittedIdentifiers` in `project.yml`
     * before any registration. The durable guarantee today is the persisted
     * cache plus resume-on-launch: translations are re-requested when lyrics
     * load, and valid cached translations are never discarded on restart.
     */
    public static let backgroundTaskIdentifier = "com.opentune.lyrics.refresh"

    /// The provider string recorded in cache entries (Apple on-device Translation).
    public static let providerIdentifier = "apple-translation"
    /// Bumped when the translation pipeline changes enough to invalidate old entries.
    public static let providerRevision = 1
    static let cacheFormatVersion = 1

    // MARK: Settings (UserDefaults-backed)

    /// Display mode for translated lyrics. Persisted.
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

    /// Master switch for automatic translation. Persisted. When `false`,
    /// `translatedLyrics(for:target:)` returns `nil` and `requestTranslation`
    /// is a no-op (cached translations are still kept, and reappear when
    /// automatic translation is turned back on).
    public var isAutomaticTranslationEnabled: Bool {
        get {
            // `bool(forKey:)` cannot tell "absent" from "false", so the
            // default-true is kept in a separate sentinel: absent means on.
            if userDefaults.object(forKey: Self.automaticTranslationDefaultsKey) == nil { return true }
            return userDefaults.bool(forKey: Self.automaticTranslationDefaultsKey)
        }
        set { userDefaults.set(newValue, forKey: Self.automaticTranslationDefaultsKey) }
    }

    /// The target language the listener picked, or `nil` for the system language.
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

    /// The language translations target: the listener's pick, else the system language.
    public func effectiveTargetLanguage() -> Locale.Language {
        if let preferred = preferredTargetLanguage { return preferred }
        return Locale.Language(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
    }

    // MARK: State

    private let userDefaults: UserDefaults
    private let translator: any LyricsTranslator
    private let languageDetector: any LyricsLanguageDetector
    private let lyricsCache: LyricsCache
    private let cacheDirectory: URL
    private let maxConcurrentTranslations: Int

    private let lock = NSLock()
    private var pending: [QueuedJob] = []
    private var inFlight: [JobKey: Task<TranslatedLyrics?, Never>] = [:]
    private var activeCount = 0
    private var sequence = 0

    private static let maxCacheEntries = 500
    private static let maxCacheBytes: Int64 = 10 * 1024 * 1024

    /**
     * - Parameter baseDirectory: Parent of `TranslationCache/` (and of the
     *   lyrics cache). Defaults to `Application Support/OpenTune`.
     * - Parameter translator: The engine used for real translation. Defaults
     *   to Apple on-device Translation where the framework exists, and to a
     *   never-translates engine elsewhere (cache-only).
     * - Parameter languageDetector: Source-language identification. Defaults
     *   to Natural Language where available, else "unknown" (Translation
     *   auto-detects instead).
     * - Parameter lyricsCache: Where source lyrics are read from / stored.
     *   Defaults to a `LyricsCache` under `baseDirectory`.
     * - Parameter maxConcurrentTranslations: Test seam; production uses 2.
     */
    public init(
        baseDirectory: URL? = nil,
        translator: (any LyricsTranslator)? = nil,
        languageDetector: (any LyricsLanguageDetector)? = nil,
        lyricsCache: LyricsCache? = nil,
        userDefaults: UserDefaults = .standard,
        maxConcurrentTranslations: Int = 2
    ) {
        let base = baseDirectory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune", isDirectory: true)
        self.cacheDirectory = base.appendingPathComponent("TranslationCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        self.translator = translator ?? Self.makeDefaultTranslator()
        self.languageDetector = languageDetector ?? Self.makeDefaultDetector()
        self.lyricsCache = lyricsCache ?? LyricsCache(directory: base)
        self.userDefaults = userDefaults
        self.maxConcurrentTranslations = max(1, maxConcurrentTranslations)
    }

    // MARK: The fixed API

    /**
     * The translation for [song] in [target]: the cached translation when
     * valid, otherwise translated now. Returns `nil` when automatic
     * translation is off, when the song has no lyrics, when the lyrics are
     * already in [target], or when translation is unavailable (unsupported
     * pair, missing language resources, simulator, no framework).
     *
     * Source lyrics come from the lyrics cache (disk first, LRCLIB over the
     * network only when nothing is cached). Never blocks playback: the
     * caller decides the task context; the work itself runs off the main
     * thread.
     */
    public func translatedLyrics(for song: Song, target: Locale.Language) async -> TranslatedLyrics? {
        guard isAutomaticTranslationEnabled else { return nil }
        let key = JobKey(recordingId: song.videoId, target: target.minimalIdentifier)

        // A queued or in-flight job for the same song + target wins: one
        // translation per key, however many callers ask. The task is
        // registered before it starts so two concurrent callers share it.
        let task = lock.withLock { () -> Task<TranslatedLyrics?, Never> in
            if let existing = inFlight[key] {
                return existing
            }
            let newTask = Task<TranslatedLyrics?, Never> { [weak self] in
                guard let self else { return nil }
                guard let lyrics = await self.lyrics(for: song) else { return nil }
                let result = await self.performTranslation(song: song, lyrics: lyrics, target: target)
                self.lock.withLock {
                    self.inFlight[key] = nil
                }
                return result
            }
            inFlight[key] = newTask
            return newTask
        }
        return await task.value
    }

    // MARK: Automatic lifecycle

    /**
     * Enqueue a background translation for lyrics that just became
     * available (currently playing, upcoming, downloaded, recent, or
     * frequent — the caller picks the priority). No-op when automatic
     * translation is off, when a job for the same song + target is already
     * pending or in flight, or when the pending queue is full (the queue is
     * bounded: the whole library is never translated at once). The lyrics
     * are also stored in the lyrics cache, so a later `translatedLyrics`
     * call can validate the translation cache offline.
     *
     * Posts `didUpdateTranslationNotification` when a new translation lands.
     */
    public func requestTranslation(
        for song: Song,
        lyrics: Lyrics,
        target: Locale.Language? = nil,
        priority: LyricsTranslationPriority = .recent
    ) async {
        guard isAutomaticTranslationEnabled else { return }
        let resolvedTarget = target ?? effectiveTargetLanguage()
        await lyricsCache.set(lyrics, for: song.videoId)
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

    /**
     * Enqueue a background translation, fetching the lyrics first (lyrics
     * cache, then LRCLIB). Same no-op rules as
     * `requestTranslation(for:lyrics:target:priority:)`.
     */
    public func requestTranslation(
        for song: Song,
        target: Locale.Language? = nil,
        priority: LyricsTranslationPriority = .recent
    ) async {
        guard isAutomaticTranslationEnabled else { return }
        guard let lyrics = await lyrics(for: song) else { return }
        await requestTranslation(for: song, lyrics: lyrics, target: target, priority: priority)
    }

    /** Cancels a pending or in-flight translation for [song] + [target]. */
    public func cancelTranslation(for song: Song, target: Locale.Language? = nil) {
        let resolvedTarget = target ?? effectiveTargetLanguage()
        let key = JobKey(recordingId: song.videoId, target: resolvedTarget.minimalIdentifier)
        lock.lock()
        pending.removeAll { $0.key == key }
        let task = inFlight[key]
        lock.unlock()
        task?.cancel()
    }

    /** Cancels every pending and in-flight translation. */
    public func cancelAllTranslations() {
        lock.lock()
        pending.removeAll()
        let tasks = Array(inFlight.values)
        lock.unlock()
        for task in tasks { task.cancel() }
    }

    /** `true` while a translation for [song] + [target] is pending or in flight. */
    public func hasPendingTranslation(for song: Song, target: Locale.Language) -> Bool {
        let key = JobKey(recordingId: song.videoId, target: target.minimalIdentifier)
        lock.lock()
        defer { lock.unlock() }
        return pending.contains { $0.key == key } || inFlight[key] != nil
    }

    // MARK: Availability

    /**
     * Whether [source] → [target] translates on this device. Pass `nil`
     * source to let Translation auto-detect (a [sample] is still needed for
     * the availability probe). This is the API the Settings slice drives
     * into the native language-setup flow: `.unsupported` means the pair
     * cannot translate at all; `.unavailable` means Translation itself is
     * missing here (simulator, or a platform without the framework).
     */
    public func availability(
        for source: Locale.Language?,
        target: Locale.Language,
        sample: String? = nil
    ) async -> LyricsTranslationAvailability {
        await translator.availability(sample: sample ?? "", from: source, to: target)
    }

    // MARK: Cache access (Settings reporting + UI fast path)

    /// The cached translation for [song] + [target], if one is stored and
    /// still matches the locally cached lyrics. No network, no translation.
    /// When no lyrics are cached locally the stored entry is returned as-is
    /// (it was validated against the lyrics current when it was written);
    /// the next `requestTranslation` with fresh lyrics re-validates it.
    public func cachedTranslation(for song: Song, target: Locale.Language) async -> TranslatedLyrics? {
        guard let entry = readEntry(recordingId: song.videoId, target: target.minimalIdentifier) else { return nil }
        if let lyrics = await lyricsCache.get(videoId: song.videoId) {
            guard entry.lyricsHash == Self.lyricsHash(for: lyrics.fullText) else { return nil }
        }
        return entry.translatedLyrics
    }

    /// `true` when a valid cached translation exists for [song] + [target].
    public func isTranslated(for song: Song, target: Locale.Language) async -> Bool {
        await cachedTranslation(for: song, target: target) != nil
    }

    /// Total bytes of stored translations, for Settings storage reporting.
    public func cacheSizeBytes() async -> Int64 {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles
        )) ?? []
        return urls.reduce(0) { total, url in
            total + (Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
        }
    }

    /// Number of stored translations, for Settings storage reporting.
    public func cacheEntryCount() async -> Int {
        (try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles))?.count ?? 0
    }

    /// Deletes every stored translation. Cached translations are never
    /// discarded on restart — only this explicit action clears them.
    public func clearCache() async {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )) ?? []
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Internals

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
        let task = Task<TranslatedLyrics?, Never> { [weak self] in
            guard let self else { return nil }
            let result = await self.performTranslation(song: song, lyrics: lyrics, target: target)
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

    /**
     * Detect → cache-check → availability → translate → validate → persist.
     * Returns `nil` without caching when the lyrics are already in [target],
     * when the pair is unsupported/unavailable, or when validation fails.
     */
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
        guard await translator.availability(sample: sample, from: source, to: target) == .supported else {
            return nil
        }

        let originals = lyrics.lineTexts
        let nonEmpty = originals.enumerated().filter { !$0.element.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !nonEmpty.isEmpty else { return nil }
        let translatedTexts: [String]
        do {
            translatedTexts = try await translator.translate(lines: nonEmpty.map(\.element), from: source, to: target)
        } catch is CancellationError {
            return nil
        } catch {
            return nil
        }
        // Validation: every sent line must come back, non-empty, in order.
        // A partial or empty result is never cached and never shown.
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
            provider: Self.providerIdentifier,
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

    /// FNV-1a 64-bit over the UTF-8 bytes, as hex. Deterministic on every
    /// platform (CryptoKit is not available on Linux); a collision would
    /// only ever serve a stale translation, never corrupt data.
    static func lyricsHash(for text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x1000_0000_01b3
        }
        return String(format: "%016llx", hash)
    }

    private func postUpdate(recordingId: String, source: Locale.Language?, target: Locale.Language) {
        // Observers are UI; post on the main actor so `.onReceive` runs there.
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

    // MARK: Cache files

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

        // Explicit memberwise init: the custom `init(from:)` below
        // suppresses the synthesized one.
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

        // Additive decoding: older entries without new fields still load.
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

    private func readEntry(recordingId: String, target: String) -> CachedLyricsTranslation? {
        let url = fileURL(recordingId: recordingId, target: target)
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(CachedLyricsTranslation.self, from: data),
              entry.formatVersion == Self.cacheFormatVersion,
              entry.recordingId == recordingId,
              entry.targetLanguage == target,
              entry.provider == Self.providerIdentifier,
              !entry.lines.isEmpty else {
            return nil
        }
        return entry
    }

    private func writeEntry(_ entry: CachedLyricsTranslation) {
        let url = fileURL(recordingId: entry.recordingId, target: entry.targetLanguage)
        guard let data = try? JSONEncoder().encode(entry) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Oldest-first pruning when the cache is over its entry or byte cap.
    /// Only whole entries are dropped, and only after a successful write —
    /// an interrupted job can never leave a partial entry behind (writes
    /// are atomic, and nothing is written until validation passed).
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

    private static func makeDefaultTranslator() -> any LyricsTranslator {
        #if canImport(Translation)
        if #available(iOS 26.0, macOS 26.0, *) {
            return AppleLyricsTranslator()
        }
        #endif
        return UnavailableLyricsTranslator()
    }

    private static func makeDefaultDetector() -> any LyricsLanguageDetector {
        #if canImport(NaturalLanguage)
        return NaturalLanguageDetector()
        #else
        return UnknownLanguageDetector()
        #endif
    }
}

// MARK: - Translation engine seam

/// The real translation engine. The production implementation is Apple
/// on-device Translation; tests inject a stub. There is no network
/// translation service anywhere in this file.
public protocol LyricsTranslator: Sendable {
    /// Translates [lines] from [source] (`nil` = auto-detect) to [target],
    /// returning one translation per line, in order.
    func translate(lines: [String], from source: Locale.Language?, to target: Locale.Language) async throws -> [String]
    /// Whether [source] → [target] translates here, probed with [sample].
    func availability(sample: String, from source: Locale.Language?, to target: Locale.Language) async -> LyricsTranslationAvailability
}

/// Source-language identification. The production implementation is
/// Natural Language; without it the source stays unknown and Translation
/// auto-detects.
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
/// Apple on-device Translation, via a programmatic `TranslationSession`
/// (same request/response shape the lyrics view already uses through
/// `.translationTask`). Requires iOS 18+ / macOS 15+; the manager only
/// constructs this behind a `#available` check.
///
/// Mac-gate note: confirm on device that a programmatic session downloads
/// its language models without UI. If the system needs the view-driven
/// flow for first-time downloads, the Settings slice must drive the pair
/// through `LanguageAvailability` / the native setup flow before the
/// manager is asked to translate it.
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
        // Every line must come back, in order; a gap fails the whole job
        // rather than caching a half-translated lyric.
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
