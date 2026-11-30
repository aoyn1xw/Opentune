import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

package actor OpenShareMatchingEngine {
    package nonisolated let policy: OpenShareMatchingPolicy

    private nonisolated let catalog: any OpenShareCatalogSearchProvider

    static let maxSearchPages = 3
    private let maxConcurrentSearches: Int
    private let retry: OpenShareRetryPolicy
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let limiter: OpenShareSearchLimiter
    private let now: @Sendable () -> Date
    private var cache: OpenShareSearchCache
    private var inFlight: [String: InFlightSearch] = [:]

    private struct InFlightSearch {
        let token: UUID
        let task: Task<OpenShareCatalogPage, any Error>
        let started: OpenShareSearchStartSignal
        var waiters: Int
    }

    package init(
        catalog: any OpenShareCatalogSearchProvider,
        policy: OpenShareMatchingPolicy = .default,
        maxConcurrentSearches: Int = 4,
        retry: OpenShareRetryPolicy = .default,
        limiter: OpenShareSearchLimiter? = nil,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) }
    ) {
        self.init(
            catalog: catalog, policy: policy, maxConcurrentSearches: maxConcurrentSearches, retry: retry,
            limiter: limiter, sleep: sleep, cacheCapacity: 1_000, cacheTTL: 3_600, now: { Date() }
        )
    }

    init(
        catalog: any OpenShareCatalogSearchProvider, policy: OpenShareMatchingPolicy, maxConcurrentSearches: Int,
        retry: OpenShareRetryPolicy, limiter: OpenShareSearchLimiter? = nil,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void, cacheCapacity: Int,
        cacheTTL: TimeInterval, now: @escaping @Sendable () -> Date
    ) {
        self.catalog = catalog
        self.policy = policy
        let clampedConcurrency = max(1, maxConcurrentSearches)
        self.maxConcurrentSearches = clampedConcurrency
        self.retry = retry
        self.sleep = sleep
        self.limiter = limiter ?? OpenShareSearchLimiter(limit: clampedConcurrency)
        self.now = now
        self.cache = OpenShareSearchCache(capacity: cacheCapacity, ttl: cacheTTL)
    }

    package func match(
        _ track: OpenShareTrack,
        onSearchStarted: (@Sendable () -> Void)? = nil,
        onScoring: (@Sendable () -> Void)? = nil
    ) async throws -> OpenShareMatchResult {
        try Task.checkCancellation()
        let progress = OpenShareMatchProgress(onSearchStarted: onSearchStarted, onScoring: onScoring)
        defer { progress.disarm() }
        return try await run(track, progress: progress)
    }

    private nonisolated func run(_ track: OpenShareTrack, progress: OpenShareMatchProgress) async throws -> OpenShareMatchResult {
        let source = OpenShareMatchScorer.SourceAnalysis(track)
        guard source.hasTitle else { return OpenShareMatchResult(classification: .unsupported) }

        var seen = Set<String>()
        var scored: [OpenShareMatchScorer.Scored] = []
        var result = OpenShareMatchResult(classification: .unmatched)
        let limit = max(20, policy.maxCandidates)
        for query in Self.queryPlans(for: track, title: source.title, version: source.version, limit: limit) {
            if result.accepted != nil { break }
            var continuation: String? = nil
            var pages = 0
            repeat {
                let page = try await sharedSearchPage(
                    query, continuation: continuation, key: Self.searchKey(query.text, isrc: source.isrc), progress: progress
                )
                try Task.checkCancellation()
                progress.scoring()
                for candidate in page.tracks where seen.insert(candidate.id).inserted {
                    scored.append(OpenShareMatchScorer.score(
                        source, candidate: candidate, policy: policy,
                        externalVerification: catalog.verifyRecording(source: track, candidate: candidate)
                    ))
                }
                result = OpenShareMatchScorer.result(OpenShareMatchScorer.rank(scored), policy: policy)
                continuation = page.continuation == continuation ? nil : page.continuation
                pages += 1
            } while result.accepted == nil && continuation != nil && pages < Self.maxSearchPages
        }
        try Task.checkCancellation()
        return result
    }

    package nonisolated func rank(_ candidates: [OpenShareCatalogTrack], for track: OpenShareTrack) -> [OpenShareMatchCandidate] {
        let source = OpenShareMatchScorer.SourceAnalysis(track)
        return OpenShareMatchScorer.rank(candidates, for: source, policy: policy, verify: { candidate in
            self.catalog.verifyRecording(source: track, candidate: candidate)
        }).map(\.candidate)
    }

    package func clearCache() {
        cache.removeAll()
    }

    package nonisolated static func queries(for track: OpenShareTrack) -> [String] {
        queryPlans(for: track).map(\.text)
    }

    package nonisolated static func queryPlans(for track: OpenShareTrack) -> [OpenShareCatalogQuery] {
        let parsed = OpenShareTrackNormalizer.parseTitle(track.title)
        return queryPlans(for: track, title: parsed, version: parsed.version.union(track.recordingVersion ?? []), limit: 20)
    }

    private static func queryPlans(
        for track: OpenShareTrack, title parsed: OpenShareTrackNormalizer.ParsedTitle, version: OpenShareRecordingVersion,
        limit: Int
    ) -> [OpenShareCatalogQuery] {
        guard !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let versionWords = queryWords.filter { version.contains($0.0) }.map(\.1)
        let primary = [parsed.displayCore] + versionWords + [track.artists.first?.name ?? ""]
        let fallback = [track.title, track.artistText]
        var plans: [OpenShareCatalogQuery] = []
        var seen = Set<String>()
        func append(_ parts: [String], kind: OpenShareCatalogQueryKind) {
            let text = parts.map { $0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
                .filter { !$0.isEmpty }.joined(separator: " ")
            guard !text.isEmpty, seen.insert(text.lowercased()).inserted else { return }
            plans.append(OpenShareCatalogQuery(text: text, track: track, limit: limit, kind: kind))
        }
        append(primary, kind: .text)
        if let isrc = OpenShareTrackNormalizer.normalizedISRC(track.isrc) {
            append([isrc], kind: .isrc)
        }
        if let album = track.album?.title.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
            append([parsed.displayCore] + versionWords + [track.artists.first?.name ?? "", album], kind: .titleArtistAlbum)
        }
        append(fallback, kind: .text)
        return plans
    }

    static func searchKey(_ text: String, isrc: String?) -> String {
        let folded = text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return isrc.map { "\(folded)\u{1F}\($0)" } ?? folded
    }

    private static let queryWords: [(OpenShareRecordingVersion, String)] = [
        (.live, "live"), (.remix, "remix"), (.acoustic, "acoustic"), (.instrumental, "instrumental"), (.cover, "cover"),
        (.karaoke, "karaoke"), (.spedUp, "sped up"), (.slowed, "slowed"), (.extended, "extended"),
        (.radioEdit, "radio edit"), (.demo, "demo"),
    ]

    private func sharedSearchPage(
        _ query: OpenShareCatalogQuery, continuation: String?, key: String, progress: OpenShareMatchProgress
    ) async throws -> OpenShareCatalogPage {
        let pageKey = continuation.map { "\(key)\u{1F}\($0)" } ?? key
        if let cached = cache.value(for: pageKey, now: now()) { return cached }
        try Task.checkCancellation()

        let token: UUID
        let task: Task<OpenShareCatalogPage, any Error>
        let started: OpenShareSearchStartSignal
        if var existing = inFlight[pageKey] {
            existing.waiters += 1
            inFlight[pageKey] = existing
            token = existing.token
            task = existing.task
            started = existing.started
        } else {
            let catalog = self.catalog
            let limiter = self.limiter
            let maxConcurrentSearches = self.maxConcurrentSearches
            let retry = self.retry
            let sleep = self.sleep
            let signal = OpenShareSearchStartSignal()
            token = UUID()
            started = signal
            task = Task { [weak self] in
                let page = try await Self.performSearch(
                    fetch: { try await Self.fetchPage(query, continuation: continuation, catalog: catalog) },
                    limiter: limiter, maxConcurrentSearches: maxConcurrentSearches, retry: retry, sleep: sleep, started: signal
                )
                await self?.store(page, for: pageKey)
                return page
            }
            inFlight[pageKey] = InFlightSearch(token: token, task: task, started: signal, waiters: 1)
        }
        defer { leave(key: pageKey, token: token) }
        started.whenStarted { progress.searchStarted() }
        return try await Self.awaitCancellably(task)
    }

    private func store(_ page: OpenShareCatalogPage, for key: String) {
        cache.insert(page, for: key, now: now())
    }

    private static func fetchPage(
        _ query: OpenShareCatalogQuery, continuation: String?, catalog: any OpenShareCatalogSearchProvider
    ) async throws -> OpenShareCatalogPage {
        if let paged = catalog as? OpenSharePagedCatalogSearchProvider {
            return try await paged.searchCatalogPage(query, continuation: continuation)
        }
        guard continuation == nil else { return OpenShareCatalogPage(tracks: [], continuation: nil) }
        return OpenShareCatalogPage(tracks: try await catalog.searchCatalog(query), continuation: nil)
    }

    private func leave(key: String, token: UUID) {
        guard var entry = inFlight[key], entry.token == token else { return }
        entry.waiters -= 1
        if entry.waiters <= 0 {
            inFlight[key] = nil
            entry.task.cancel()
        } else {
            inFlight[key] = entry
        }
    }

    private static func performSearch<T: Sendable>(
        fetch: @Sendable () async throws -> T,
        limiter: OpenShareSearchLimiter, maxConcurrentSearches: Int, retry: OpenShareRetryPolicy,
        sleep: @Sendable (TimeInterval) async throws -> Void, started: OpenShareSearchStartSignal
    ) async throws -> T {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let failure: any Error
            do {
                try await limiter.acquire(limit: maxConcurrentSearches)
                let value: T
                do {
                    try Task.checkCancellation()
                    started.fire()
                    value = try await fetch()
                } catch {
                    await limiter.release()
                    throw error
                }
                await limiter.release()
                try Task.checkCancellation()
                return value
            } catch {
                failure = error
            }
            if Task.isCancelled || isCancellation(failure) { throw CancellationError() }
            attempt += 1
            guard retry.isRetryable(failure),
                  let delay = retry.delay(forAttempt: attempt, retryAfter: retryAfter(failure)) else {
                throw OpenShareError.wrap(failure, fallback: { .destination($0) })
            }
            do {
                try await sleep(delay)
            } catch {
                if Task.isCancelled || isCancellation(error) { throw CancellationError() }
                throw OpenShareError.wrap(error, fallback: { .destination($0) })
            }
        }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let error = error as? OpenShareError { return error == .cancelled }
        if let error = error as? URLError { return error.code == .cancelled }
        return false
    }

    private static func retryAfter(_ error: any Error) -> TimeInterval? {
        if case let .rateLimited(seconds)? = error as? OpenShareError { return seconds.map(TimeInterval.init) }
        return nil
    }

    private static func awaitCancellably<T: Sendable>(_ task: Task<T, any Error>) async throws -> T {
        let box = OpenShareResumeOnce<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
                box.install(continuation)
                Task {
                    let result = await task.result
                    box.resume(with: result)
                }
            }
        } onCancel: {
            box.resume(with: .failure(CancellationError()))
        }
    }
}

private final class OpenShareResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, any Error>?
    private var pending: Result<T, any Error>?
    private var finished = false

    func install(_ continuation: CheckedContinuation<T, any Error>) {
        lock.lock()
        if let pending {
            finished = true
            self.pending = nil
            lock.unlock()
            continuation.resume(with: pending)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume(with result: Result<T, any Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        guard let continuation else {
            if pending == nil { pending = result }
            lock.unlock()
            return
        }
        finished = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(with: result)
    }
}

final class OpenShareSearchStartSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var hasStarted = false
    private var handlers: [@Sendable () -> Void] = []

    func whenStarted(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        if hasStarted {
            lock.unlock()
            handler()
            return
        }
        handlers.append(handler)
        lock.unlock()
    }

    func fire() {
        lock.lock()
        guard !hasStarted else {
            lock.unlock()
            return
        }
        hasStarted = true
        let pending = handlers
        handlers = []
        lock.unlock()
        for handler in pending { handler() }
    }
}

final class OpenShareMatchProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var onSearchStarted: (@Sendable () -> Void)?
    private var onScoring: (@Sendable () -> Void)?

    init(onSearchStarted: (@Sendable () -> Void)?, onScoring: (@Sendable () -> Void)?) {
        self.onSearchStarted = onSearchStarted
        self.onScoring = onScoring
    }

    func searchStarted() {
        lock.lock()
        let callback = onSearchStarted
        onSearchStarted = nil
        lock.unlock()
        callback?()
    }

    func scoring() {
        lock.lock()
        let callback = onScoring
        onScoring = nil
        lock.unlock()
        callback?()
    }

    func disarm() {
        lock.lock()
        onSearchStarted = nil
        onScoring = nil
        lock.unlock()
    }
}

package actor OpenShareSearchLimiter {
    package static let shared = OpenShareSearchLimiter(limit: 8)

    nonisolated let limit: Int
    private var inFlight = 0
    private var waiters: [(id: UUID, cap: Int, continuation: CheckedContinuation<Void, any Error>)] = []

    package init(limit: Int = 8) {
        self.limit = max(1, limit)
    }

    var freeSlots: Int { max(0, limit - inFlight) }

    func acquire(limit requestedLimit: Int? = nil) async throws {
        try Task.checkCancellation()
        let cap = max(1, min(limit, requestedLimit ?? limit))
        if inFlight < cap {
            inFlight += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append((id, cap, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    func release() {
        inFlight = max(0, inFlight - 1)
        if let index = waiters.firstIndex(where: { inFlight < $0.cap }) {
            inFlight += 1
            waiters.remove(at: index).continuation.resume()
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}

struct OpenShareSearchCache {
    private struct Entry {
        let value: OpenShareCatalogPage
        let expires: Date
        var lastUsed: UInt64
    }

    let capacity: Int
    let ttl: TimeInterval
    private var entries: [String: Entry] = [:]
    private var tick: UInt64 = 0

    init(capacity: Int, ttl: TimeInterval) {
        self.capacity = max(1, capacity)
        self.ttl = ttl
    }

    var count: Int { entries.count }

    mutating func value(for key: String, now: Date) -> OpenShareCatalogPage? {
        guard var entry = entries[key] else { return nil }
        guard entry.expires > now else {
            entries[key] = nil
            return nil
        }
        tick += 1
        entry.lastUsed = tick
        entries[key] = entry
        return entry.value
    }

    mutating func insert(_ value: OpenShareCatalogPage, for key: String, now: Date) {
        tick += 1
        entries[key] = Entry(value: value, expires: now.addingTimeInterval(ttl), lastUsed: tick)
        guard entries.count > capacity else { return }
        entries = entries.filter { $0.value.expires > now }
        guard entries.count > capacity else { return }
        let excess = entries.count - capacity + capacity / 10
        let oldest = entries.sorted { $0.value.lastUsed < $1.value.lastUsed }.prefix(excess).map(\.key)
        for key in oldest { entries[key] = nil }
    }

    mutating func removeAll() {
        entries.removeAll()
    }
}
