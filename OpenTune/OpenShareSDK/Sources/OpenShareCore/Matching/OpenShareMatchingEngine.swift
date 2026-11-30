import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * Deterministic, heuristic matching of source tracks against a destination catalog.
 *
 * Per track: up to four catalog searches (a text query, the source ISRC, a
 * title + primary artist + album query, and the raw "title artists" fallback, in that
 * order, stopping as soon as one is accepted), each paged (up to `maxSearchPages`
 * pages, stopping as soon as one is accepted) and scored by fixed rules (ISRC, title,
 * artists, duration, recording version, album, disc/track number, release year).
 * Identical searches from different tracks share one in-flight request and a bounded
 * result cache; a limiter bounds concurrent catalog searches; rate limits and transient
 * network failures are retried with `OpenShareRetryPolicy`; cancellation never is and
 * is reported promptly as `CancellationError`.
 *
 * Scores are internal heuristics for ordering and thresholds, not probabilities.
 * The engine never produces `OpenShareMatchClassification.unavailable`; that tier is
 * reserved for destination adapters that know a recording can't be used.
 */
package actor OpenShareMatchingEngine {
    /** The policy every match is decided with. */
    package nonisolated let policy: OpenShareMatchingPolicy

    /**
     * The catalog. Immutable and `Sendable`, so scoring — which runs off the actor — can ask it
     * for an external verification verdict per candidate without hopping back onto the actor.
     */
    private nonisolated let catalog: any OpenShareCatalogSearchProvider

    /** Most pages fetched for one query plan before giving up on that plan. */
    static let maxSearchPages = 3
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

    /**
     * An engine searching [catalog]. At most [maxConcurrentSearches] catalog searches run at
     * once; failed searches are retried per [retry], waiting with [sleep] (injectable for tests).
     */
    package init(
        catalog: any OpenShareCatalogSearchProvider,
        policy: OpenShareMatchingPolicy = .default,
        maxConcurrentSearches: Int = 4,
        retry: OpenShareRetryPolicy = .default,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) }
    ) {
        self.init(
            catalog: catalog, policy: policy, maxConcurrentSearches: maxConcurrentSearches, retry: retry, sleep: sleep,
            cacheCapacity: 1_000, cacheTTL: 3_600, now: { Date() }
        )
    }

    /** As the initializer above, with the result cache's size, lifetime and clock exposed for tests. */
    init(
        catalog: any OpenShareCatalogSearchProvider, policy: OpenShareMatchingPolicy, maxConcurrentSearches: Int,
        retry: OpenShareRetryPolicy, sleep: @escaping @Sendable (TimeInterval) async throws -> Void, cacheCapacity: Int,
        cacheTTL: TimeInterval, now: @escaping @Sendable () -> Date
    ) {
        self.catalog = catalog
        self.policy = policy
        self.retry = retry
        self.sleep = sleep
        self.limiter = OpenShareSearchLimiter(limit: maxConcurrentSearches)
        self.now = now
        self.cache = OpenShareSearchCache(capacity: cacheCapacity, ttl: cacheTTL)
    }

    // MARK: - Matching

    /**
     * Matches one track. Returns a result for every outcome that is about the track
     * (unmatched, ambiguous, unsupported…). Throws `CancellationError` promptly when the task
     * is cancelled, and `OpenShareError` (.network / .rateLimited / .destination…) when the
     * catalog search keeps failing after retries.
     *
     * [onSearchStarted] is called once, when the first catalog search for this track actually
     * begins (after waiting for a concurrency slot); it isn't called when every result comes
     * from the cache. [onScoring] is called once, when results are first being scored. Neither
     * is called after `match` has returned or thrown. Both may be called from any thread.
     */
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

    /** The match itself, off the actor so that tracks are normalized and scored in parallel. */
    private nonisolated func run(_ track: OpenShareTrack, progress: OpenShareMatchProgress) async throws -> OpenShareMatchResult {
        // Normalized once per match, not per candidate.
        let source = OpenShareMatchScorer.SourceAnalysis(track)
        guard source.hasTitle else { return OpenShareMatchResult(classification: .unsupported) }

        var seen = Set<String>()
        var scored: [OpenShareMatchScorer.Scored] = []
        var result = OpenShareMatchResult(classification: .unmatched)
        let limit = max(20, policy.maxCandidates)
        for query in Self.queryPlans(for: track, title: source.title, version: source.version, limit: limit) {
            if result.accepted != nil { break }
            // Page this plan until a match is accepted, the pages run out, or the page cap
            // is hit, scoring each page as it arrives; an exact match buried below junk on
            // the first page is still found.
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
                // A continuation that repeats the one just used means the provider is
                // looping; treat it as the last page.
                continuation = page.continuation == continuation ? nil : page.continuation
                pages += 1
            } while result.accepted == nil && continuation != nil && pages < Self.maxSearchPages
        }
        try Task.checkCancellation()
        return result
    }

    /**
     * Scores an explicit list of candidates without searching (used for manual review).
     * Every candidate is returned once (the first occurrence of each id), best first, with
     * its reasons; none is dropped for a low score.
     */
    package nonisolated func rank(_ candidates: [OpenShareCatalogTrack], for track: OpenShareTrack) -> [OpenShareMatchCandidate] {
        let source = OpenShareMatchScorer.SourceAnalysis(track)
        return OpenShareMatchScorer.rank(candidates, for: source, policy: policy, verify: { candidate in
            self.catalog.verifyRecording(source: track, candidate: candidate)
        }).map(\.candidate)
    }

    /** Drops cached search results. Searches already in flight are unaffected. */
    package func clearCache() {
        cache.removeAll()
    }

    // MARK: - Queries

    /**
     * Search query texts the engine would issue for a track, most useful first (max 4):
     * "core title + version words + primary artist", the source ISRC, "core title +
     * version words + primary artist + album", then the raw "title artists". Empty for a
     * track without a title. See `queryPlans(for:)` for the same searches with their kind.
     */
    package nonisolated static func queries(for track: OpenShareTrack) -> [String] {
        queryPlans(for: track).map(\.text)
    }

    /**
     * Search plans the engine would issue for a track, most useful first (max 4): the
     * text query, the source ISRC (for adapters that can search by recording
     * identifier), the title + primary artist + album query, and the raw "title artists"
     * fallback. Empty for a track without a title. Plans whose text duplicates an
     * earlier plan are dropped.
     */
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

    /**
     * What makes two searches the same request: the query text, case-insensitively, and the
     * source ISRC, since adapters may search by the ISRC of the query's track.
     */
    static func searchKey(_ text: String, isrc: String?) -> String {
        let folded = text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return isrc.map { "\(folded)\u{1F}\($0)" } ?? folded
    }

    private static let queryWords: [(OpenShareRecordingVersion, String)] = [
        (.live, "live"), (.remix, "remix"), (.acoustic, "acoustic"), (.instrumental, "instrumental"), (.cover, "cover"),
        (.karaoke, "karaoke"), (.spedUp, "sped up"), (.slowed, "slowed"), (.extended, "extended"),
        (.radioEdit, "radio edit"), (.demo, "demo"),
    ]

    // MARK: - Shared, cached, limited, retried searches

    /**
     * One page of one query plan, shared, cached and limited like a whole search.
     * The page key is the search key plus the continuation, so different pages of the
     * same query are different requests. A catalog that doesn't page answers its first
     * page from `searchCatalog(_:)` and has no later pages.
     */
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
            let retry = self.retry
            let sleep = self.sleep
            let signal = OpenShareSearchStartSignal()
            token = UUID()
            started = signal
            task = Task { [weak self] in
                let page = try await Self.performSearch(
                    fetch: { try await Self.fetchPage(query, continuation: continuation, catalog: catalog) },
                    limiter: limiter, retry: retry, sleep: sleep, started: signal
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

    /** One page from [catalog]: its paged search when it has one, else the single-shot search as the only page. */
    private static func fetchPage(
        _ query: OpenShareCatalogQuery, continuation: String?, catalog: any OpenShareCatalogSearchProvider
    ) async throws -> OpenShareCatalogPage {
        if let paged = catalog as? OpenSharePagedCatalogSearchProvider {
            return try await paged.searchCatalogPage(query, continuation: continuation)
        }
        guard continuation == nil else { return OpenShareCatalogPage(tracks: [], continuation: nil) }
        return OpenShareCatalogPage(tracks: try await catalog.searchCatalog(query), continuation: nil)
    }

    /** One waiter is done; the last one out cancels a still-running search nobody needs. */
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

    /** One catalog fetch with a concurrency slot, retried per [retry]. Throws `CancellationError` or `OpenShareError`. */
    private static func performSearch<T: Sendable>(
        fetch: @Sendable () async throws -> T,
        limiter: OpenShareSearchLimiter, retry: OpenShareRetryPolicy,
        sleep: @Sendable (TimeInterval) async throws -> Void, started: OpenShareSearchStartSignal
    ) async throws -> T {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let failure: any Error
            do {
                try await limiter.acquire()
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

    /** Waits for a shared task's value, but throws `CancellationError` as soon as the caller is cancelled. */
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

/** Resumes a continuation exactly once, whichever of completion or cancellation comes first. */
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

/** Tells the matches waiting on one shared search when it has really begun (it holds a concurrency slot). */
final class OpenShareSearchStartSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var hasStarted = false
    private var handlers: [@Sendable () -> Void] = []

    /** Calls [handler] when the search begins, or right away when it already has. */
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

/** One match's progress callbacks: each fires at most once, and never after the match is over. */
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

/**
 * A counting semaphore for async code: at most `limit` holders at once, FIFO
 * waiters, and a waiter that is cancelled leaves the queue and throws without
 * taking a slot.
 */
actor OpenShareSearchLimiter {
    nonisolated let limit: Int
    private var available: Int
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    init(limit: Int) {
        self.limit = max(1, limit)
        self.available = max(1, limit)
    }

    /** Slots not held right now. */
    var freeSlots: Int { available }

    func acquire() async throws {
        try Task.checkCancellation()
        if available > 0 {
            available -= 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    func release() {
        if waiters.isEmpty {
            available = min(limit, available + 1)
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}

/**
 * Catalog pages by search key (and continuation), with a time to live and a bounded size; when
 * it is full, expired entries go first, then the least recently used.
 */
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
        // Evict a batch, so a long playlist of distinct tracks doesn't pay for a scan per insert.
        let excess = entries.count - capacity + capacity / 10
        let oldest = entries.sorted { $0.value.lastUsed < $1.value.lastUsed }.prefix(excess).map(\.key)
        for key in oldest { entries[key] = nil }
    }

    mutating func removeAll() {
        entries.removeAll()
    }
}
