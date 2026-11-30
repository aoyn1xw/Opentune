import XCTest
@testable import OpenTuneCore

/// Tests for `LyricsTranslationManager`. The real Apple Translation engine
/// is not available here (and never works in the simulator), so every test
/// injects a stub translator and a stub language detector; what is tested
/// is the manager's own behaviour — cache round-trip and invalidation,
/// validation, dedup, queueing, cancellation, and settings persistence.
/// The stub never stands in for the production engine.
final class LyricsTranslationTests: XCTestCase {

    // MARK: Stubs

    private actor StubTranslator: LyricsTranslator {
        enum Behavior { case prefixed, identity, short, throwing }

        var calls = 0
        var behavior: Behavior = .prefixed
        var availabilityResult: LyricsTranslationAvailability = .supported
        var delayNanoseconds: UInt64 = 0
        var blockFirstCall = false
        private var blocked = false
        private var gateContinuation: CheckedContinuation<Void, Never>?

        func setBehavior(_ value: Behavior) { behavior = value }
        func setAvailabilityResult(_ value: LyricsTranslationAvailability) { availabilityResult = value }
        func setDelay(_ value: UInt64) { delayNanoseconds = value }
        func setBlockFirstCall(_ value: Bool) { blockFirstCall = value }
        func releaseGate() {
            gateContinuation?.resume()
            gateContinuation = nil
        }

        func translate(lines: [String], from source: Locale.Language?, to target: Locale.Language) async throws -> [String] {
            calls += 1
            if blockFirstCall, !blocked {
                blocked = true
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    gateContinuation = continuation
                }
            }
            if delayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            }
            switch behavior {
            case .prefixed: return lines.map { "T:\($0)" }
            case .identity: return lines
            case .short: return Array(lines.dropLast())
            case .throwing: throw LyricsTranslationError.unavailable
            }
        }

        func availability(sample: String, from source: Locale.Language?, to target: Locale.Language) async -> LyricsTranslationAvailability {
            availabilityResult
        }
    }

    private struct StubDetector: LyricsLanguageDetector, Sendable {
        var language: Locale.Language?
        func dominantLanguage(for text: String) -> Locale.Language? { language }
    }

    // MARK: Helpers

    private static let spanish = Locale.Language(identifier: "es")
    private static let english = Locale.Language(identifier: "en")

    private func makeManager(
        translator: StubTranslator,
        detectorLanguage: Locale.Language? = spanish,
        maxConcurrent: Int = 2
    ) throws -> (manager: LyricsTranslationManager, dir: URL, lyricsCache: LyricsCache) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lyricsCache = LyricsCache(directory: dir)
        let manager = LyricsTranslationManager(
            baseDirectory: dir,
            translator: translator,
            languageDetector: StubDetector(language: detectorLanguage),
            lyricsCache: lyricsCache,
            maxConcurrentTranslations: maxConcurrent
        )
        return (manager, dir, lyricsCache)
    }

    private func song(_ videoId: String = "abc123") -> Song {
        Song(videoId: videoId, title: "Test Song", artist: "Test Artist")
    }

    private func syncedLyrics(_ texts: String...) -> Lyrics {
        .synced(texts.enumerated().map { index, text in
            LyricLine(startMs: Int64(index * 2000), endMs: Int64(index * 2000 + 2000), text: text)
        }, source: "LRCLIB")
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: @escaping () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await condition()
    }

    // MARK: Cache

    func testTranslationCachesAndSurvivesRestart() async throws {
        let stub = StubTranslator()
        let (manager, dir, lyricsCache) = try makeManager(translator: stub)
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = song()
        let lyrics = syncedLyrics("Hola mundo", "Cómo estás")
        await lyricsCache.set(lyrics, for: song.videoId)

        let first = await manager.translatedLyrics(for: song, target: Self.english)
        XCTAssertEqual(first?.lines.count, 2)
        XCTAssertEqual(first?.lines[0].translated, "T:Hola mundo")
        XCTAssertEqual(first?.lines[0].startTime, 0.0)
        XCTAssertEqual(first?.lines[1].endTime, 4.0)
        XCTAssertEqual(await stub.calls, 1)

        // Second call: cache hit, no new translation.
        let second = await manager.translatedLyrics(for: song, target: Self.english)
        XCTAssertEqual(second?.lines[1].translated, "T:Cómo estás")
        XCTAssertEqual(await stub.calls, 1)

        // A fresh manager over the same directory: the cache (and the
        // lyrics cache) survived the restart; still no new translation.
        let restarted = LyricsTranslationManager(
            baseDirectory: dir, translator: stub,
            languageDetector: StubDetector(language: Self.spanish)
        )
        let third = await restarted.translatedLyrics(for: song, target: Self.english)
        XCTAssertEqual(third?.lines[0].translated, "T:Hola mundo")
        XCTAssertEqual(await stub.calls, 1)
        XCTAssertEqual(await restarted.cacheEntryCount(), 1)
        XCTAssertGreaterThan(await restarted.cacheSizeBytes(), 0)
    }

    func testLyricsChangeInvalidatesCache() async throws {
        let stub = StubTranslator()
        let (manager, dir, lyricsCache) = try makeManager(translator: stub)
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = song()
        await lyricsCache.set(syncedLyrics("Hola mundo"), for: song.videoId)
        XCTAssertNotNil(await manager.translatedLyrics(for: song, target: Self.english))
        XCTAssertEqual(await stub.calls, 1)

        // Same song, new lyrics: the stored hash no longer matches.
        await lyricsCache.set(syncedLyrics("Buenos días"), for: song.videoId)
        let retranslated = await manager.translatedLyrics(for: song, target: Self.english)
        XCTAssertEqual(retranslated?.lines[0].translated, "T:Buenos días")
        XCTAssertEqual(await stub.calls, 2)
    }

    func testPlainLyricsHaveNoTimings() async throws {
        let stub = StubTranslator()
        let (manager, dir, lyricsCache) = try makeManager(translator: stub)
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = song()
        await lyricsCache.set(.plain("Hola\nMundo", source: "LRCLIB"), for: song.videoId)
        let result = await manager.translatedLyrics(for: song, target: Self.english)
        XCTAssertEqual(result?.lines.count, 2)
        XCTAssertNil(result?.lines[0].startTime)
        XCTAssertNil(result?.lines[0].endTime)
    }

    // MARK: Validation and availability

    func testSameLanguageSkipsTranslation() async throws {
        let stub = StubTranslator()
        let (manager, dir, lyricsCache) = try makeManager(translator: stub, detectorLanguage: Self.english)
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = song()
        await lyricsCache.set(syncedLyrics("Hello world"), for: song.videoId)
        XCTAssertNil(await manager.translatedLyrics(for: song, target: Self.english))
        XCTAssertEqual(await stub.calls, 0)
    }

    func testMismatchedLineCountIsNotCached() async throws {
        let stub = StubTranslator()
        await stub.setBehavior(.short)
        let (manager, dir, lyricsCache) = try makeManager(translator: stub)
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = song()
        await lyricsCache.set(syncedLyrics("Uno", "Dos"), for: song.videoId)
        XCTAssertNil(await manager.translatedLyrics(for: song, target: Self.english))
        XCTAssertEqual(await stub.calls, 1)
        // Not cached: a retry translates again instead of serving a partial result.
        XCTAssertNil(await manager.translatedLyrics(for: song, target: Self.english))
        XCTAssertEqual(await stub.calls, 2)
        XCTAssertEqual(await manager.cacheEntryCount(), 0)
    }

    func testUnsupportedPairReturnsNil() async throws {
        let stub = StubTranslator()
        await stub.setAvailabilityResult(.unsupported)
        let (manager, dir, lyricsCache) = try makeManager(translator: stub)
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = song()
        await lyricsCache.set(syncedLyrics("Hola"), for: song.videoId)
        XCTAssertEqual(await manager.availability(for: nil, target: Self.english, sample: "Hola"), .unsupported)
        XCTAssertNil(await manager.translatedLyrics(for: song, target: Self.english))
        XCTAssertEqual(await stub.calls, 0)
    }

    // MARK: Dedup and queueing

    func testDuplicateRequestsTranslateOnce() async throws {
        let stub = StubTranslator()
        await stub.setDelay(100_000_000)
        let (manager, dir, lyricsCache) = try makeManager(translator: stub)
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = song()
        await lyricsCache.set(syncedLyrics("Hola"), for: song.videoId)
        async let a = manager.translatedLyrics(for: song, target: Self.english)
        async let b = manager.translatedLyrics(for: song, target: Self.english)
        let (ra, rb) = await (a, b)
        XCTAssertEqual(ra?.lines[0].translated, "T:Hola")
        XCTAssertEqual(rb?.lines[0].translated, "T:Hola")
        XCTAssertEqual(await stub.calls, 1)
    }

    func testRequestTranslationPostsNotificationAndDedups() async throws {
        let stub = StubTranslator()
        let (manager, dir, _) = try makeManager(translator: stub)
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = song()
        let lyrics = syncedLyrics("Hola mundo")

        let posted = expectation(
            forNotification: LyricsTranslationManager.didUpdateTranslationNotification,
            object: manager
        ) { notification in
            (notification.userInfo?[LyricsTranslationManager.notificationRecordingIdKey] as? String) == song.videoId
                && (notification.userInfo?[LyricsTranslationManager.notificationTargetLanguageKey] as? String) == "en"
        }
        // Enqueued twice: the second is a no-op, one translation happens.
        await manager.requestTranslation(for: song, lyrics: lyrics, target: Self.english, priority: .nowPlaying)
        await manager.requestTranslation(for: song, lyrics: lyrics, target: Self.english, priority: .nowPlaying)
        await fulfillment(of: [posted], timeout: 5)
        XCTAssertEqual(await stub.calls, 1)
        XCTAssertNotNil(await manager.cachedTranslation(for: song, target: Self.english))
    }

    func testCancelPendingTranslation() async throws {
        let stub = StubTranslator()
        await stub.setBlockFirstCall(true)
        let (manager, dir, _) = try makeManager(translator: stub, maxConcurrent: 1)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = song("first")
        let second = song("second")

        await manager.requestTranslation(for: first, lyrics: syncedLyrics("Uno"), target: Self.english, priority: .nowPlaying)
        await manager.requestTranslation(for: second, lyrics: syncedLyrics("Dos"), target: Self.english, priority: .recent)
        // The first job is blocked inside the stub; the second is pending.
        XCTAssertTrue(await waitUntil { manager.hasPendingTranslation(for: second, target: Self.english) })
        manager.cancelTranslation(for: second, target: Self.english)
        XCTAssertFalse(manager.hasPendingTranslation(for: second, target: Self.english))
        await stub.releaseGate()
        XCTAssertTrue(await waitUntil { !manager.hasPendingTranslation(for: first, target: Self.english) })
        // Only the first song was ever translated.
        XCTAssertEqual(await stub.calls, 1)
        XCTAssertNil(await manager.cachedTranslation(for: second, target: Self.english))
    }

    // MARK: Settings and cache management

    func testTranslationModePersists() {
        let manager = LyricsTranslationManager.shared
        let original = manager.translationMode
        defer { manager.translationMode = original }
        manager.translationMode = .translatedOnly
        // A fresh instance reads the same UserDefaults value.
        XCTAssertEqual(LyricsTranslationManager().translationMode, .translatedOnly)
        manager.translationMode = .original
        XCTAssertEqual(LyricsTranslationManager().translationMode, .original)
    }

    func testAutomaticOffReturnsNilEvenWithCache() async throws {
        let stub = StubTranslator()
        let (manager, dir, lyricsCache) = try makeManager(translator: stub)
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = song()
        await lyricsCache.set(syncedLyrics("Hola"), for: song.videoId)
        XCTAssertNotNil(await manager.translatedLyrics(for: song, target: Self.english))

        let shared = LyricsTranslationManager.shared
        let wasEnabled = shared.isAutomaticTranslationEnabled
        defer { shared.isAutomaticTranslationEnabled = wasEnabled }
        shared.isAutomaticTranslationEnabled = false
        // The manager under test reads the same shared defaults.
        XCTAssertNil(await manager.translatedLyrics(for: song, target: Self.english))
        XCTAssertEqual(await stub.calls, 1)
    }

    func testClearCacheRemovesEntriesAndReportsSize() async throws {
        let stub = StubTranslator()
        let (manager, dir, lyricsCache) = try makeManager(translator: stub)
        defer { try? FileManager.default.removeItem(at: dir) }
        let song = song()
        await lyricsCache.set(syncedLyrics("Hola"), for: song.videoId)
        XCTAssertNotNil(await manager.translatedLyrics(for: song, target: Self.english))
        XCTAssertEqual(await manager.cacheEntryCount(), 1)
        XCTAssertGreaterThan(await manager.cacheSizeBytes(), 0)

        await manager.clearCache()
        XCTAssertEqual(await manager.cacheEntryCount(), 0)
        XCTAssertEqual(await manager.cacheSizeBytes(), 0)
        // Clearing forces a fresh translation next time.
        XCTAssertNotNil(await manager.translatedLyrics(for: song, target: Self.english))
        XCTAssertEqual(await stub.calls, 2)
    }
}
