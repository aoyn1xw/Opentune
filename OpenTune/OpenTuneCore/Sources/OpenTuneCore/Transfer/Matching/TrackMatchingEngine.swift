import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * Matches source tracks against OpenTune's catalog.
 *
 * Per track: remembered recording ids first (ISRC, then provider ids), then at
 * most two catalog queries ("core title + version words + primary artist", and
 * the raw "title artists" only when the first found nothing auto-acceptable).
 * Identical queries from different tracks share one in-flight request and a
 * bounded result cache; a limiter bounds concurrent catalog searches; transient
 * network failures are retried with `RetryPolicy`, cancellation never is and is
 * reported promptly as `CancellationError`. Exact/high results are remembered.
 * No track metadata leaves the device except as catalog search queries.
 */
public actor TrackMatchingEngine: TrackMatching {
    /** Most candidates kept in a result. */
    public static let maxCandidates = 5

    private let catalog: any TransferCatalog
    private let memory: (any TransferMatchMemory)?
    public nonisolated let thresholds: MatchThresholds
    private let retry: RetryPolicy
    private let limiter: TransferSearchLimiter
    private let cache: ResponseCache<String, [Song]>
    private var inFlight: [String: InFlightSearch] = [:]

    private struct InFlightSearch {
        let token: UUID
        let task: Task<[Song], Error>
        var waiters: Int
    }

    public init(
        catalog: any TransferCatalog, memory: (any TransferMatchMemory)? = nil, thresholds: MatchThresholds = .default,
        maxConcurrentSearches: Int = 4, retry: RetryPolicy = .default
    ) {
        self.catalog = catalog
        self.memory = memory
        self.thresholds = thresholds
        self.retry = retry
        self.limiter = TransferSearchLimiter(limit: maxConcurrentSearches)
        self.cache = ResponseCache(capacity: 1_000, ttl: 3_600)
    }

    // MARK: - Matching

    public func match(_ track: SourceTrack) async throws -> TrackMatchResult {
        try Task.checkCancellation()
        guard !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return TrackMatchResult(sourceTrackID: track.id, classification: .unsupported)
        }

        if let memory {
            if let isrc = track.identifiers.isrc, let song = await memory.song(forISRC: isrc) {
                try Task.checkCancellation()
                return accepted(track, TrackMatchScorer.recordingMatch(song, reason: "Same ISRC"))
            }
            for provider in track.identifiers.providerIds.keys.sorted() {
                guard let id = track.identifiers.providerIds[provider], !id.isEmpty else { continue }
                if let song = await memory.song(forProvider: provider, id: id) {
                    try Task.checkCancellation()
                    return accepted(track, TrackMatchScorer.recordingMatch(song, reason: "Matched before"))
                }
            }
        }

        var scored: [String: MatchCandidate] = [:]
        var order: [String] = []
        for (index, query) in Self.queries(for: track).enumerated() {
            if index > 0, let best = scored.values.map(\.score).max(), best >= thresholds.high { break }
            let songs = try await sharedSearch(query)
            try Task.checkCancellation()
            for song in songs {
                let candidate = TrackMatchScorer.score(track, candidate: song, thresholds: thresholds)
                if let existing = scored[song.videoId] {
                    if candidate.score > existing.score { scored[song.videoId] = candidate }
                } else {
                    scored[song.videoId] = candidate
                    order.append(song.videoId)
                }
            }
        }

        let ranked = TrackMatchScorer.rank(order.compactMap { scored[$0] })
        let (classification, best) = TrackMatchScorer.classify(track, candidates: ranked, thresholds: thresholds)
        let top = Array(ranked.prefix(Self.maxCandidates))
        if classification.isAutoAccepted, let best {
            await memory?.remember(best.song, for: track)
            try Task.checkCancellation()
            return TrackMatchResult(
                sourceTrackID: track.id, classification: classification, candidates: top, decision: .autoAccepted,
                chosen: best.song
            )
        }
        return TrackMatchResult(sourceTrackID: track.id, classification: classification, candidates: top, decision: .pending)
    }

    /** Catalog results for a user-typed [query], scored against [track], best first. */
    public func search(_ query: String, for track: SourceTrack) async throws -> [MatchCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let songs = try await sharedSearch(trimmed)
        try Task.checkCancellation()
        var seen = Set<String>()
        let candidates = songs.filter { seen.insert($0.videoId).inserted }.map {
            TrackMatchScorer.score(track, candidate: $0, thresholds: thresholds)
        }
        return TrackMatchScorer.rank(candidates)
    }

    // MARK: - Queries

    /** Up to two distinct catalog queries for [track], most specific first. */
    static func queries(for track: SourceTrack) -> [String] {
        let parsed = TrackNormalizationService.parseTitle(track.title)
        let versionWords = queryWords.filter { parsed.version.contains($0.0) }.map(\.1)
        let primary = [parsed.displayCore] + versionWords + [track.primaryArtist]
        let fallback = [track.title, track.artistLine]
        var out: [String] = []
        var keys = Set<String>()
        for parts in [primary, fallback] {
            let query = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !query.isEmpty, keys.insert(queryKey(query)).inserted else { continue }
            out.append(query)
        }
        return out
    }

    /** Dedupe/cache key: case-folded, whitespace collapsed. */
    static func queryKey(_ query: String) -> String {
        query.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static let queryWords: [(RecordingVersion, String)] = [
        (.live, "live"), (.remix, "remix"), (.acoustic, "acoustic"), (.instrumental, "instrumental"), (.cover, "cover"),
        (.karaoke, "karaoke"), (.spedUp, "sped up"), (.slowed, "slowed"), (.extended, "extended"),
        (.radioEdit, "radio edit"), (.demo, "demo"),
    ]

    // MARK: - Shared, cached, limited, retried searches

    private func sharedSearch(_ query: String) async throws -> [Song] {
        let key = Self.queryKey(query)
        if let cached = await cache.value(for: key) { return cached }
        try Task.checkCancellation()

        let token: UUID
        let task: Task<[Song], Error>
        if var existing = inFlight[key] {
            existing.waiters += 1
            inFlight[key] = existing
            token = existing.token
            task = existing.task
        } else {
            let catalog = self.catalog
            let limiter = self.limiter
            let retry = self.retry
            let cache = self.cache
            token = UUID()
            task = Task {
                try await Self.performSearch(query, key: key, catalog: catalog, limiter: limiter, retry: retry, cache: cache)
            }
            inFlight[key] = InFlightSearch(token: token, task: task, waiters: 1)
        }
        defer { leave(key: key, token: token) }
        return try await Self.awaitCancellably(task)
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

    private static func performSearch(
        _ query: String, key: String, catalog: any TransferCatalog, limiter: TransferSearchLimiter, retry: RetryPolicy,
        cache: ResponseCache<String, [Song]>
    ) async throws -> [Song] {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                try await limiter.acquire()
                let songs: [Song]
                do {
                    songs = try await catalog.searchSongs(query)
                    await limiter.release()
                } catch {
                    await limiter.release()
                    throw error
                }
                try Task.checkCancellation()
                await cache.insert(songs, for: key)
                return songs
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                if let urlError = error as? URLError, urlError.code == .cancelled { throw CancellationError() }
                attempt += 1
                guard isTransient(error, retry: retry),
                      let delay = retry.delay(forAttempt: attempt, retryAfter: retryAfter(error)) else { throw error }
                try await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            }
        }
    }

    static func isTransient(_ error: Error, retry: RetryPolicy) -> Bool {
        if retry.isRetryable(error: error) { return true }
        switch error {
        case let structured as StructuredNetworkError:
            switch structured {
            case .timeout, .rateLimited: return true
            case let .serverError(code): return retry.isRetryable(status: code)
            default: return false
            }
        case let failure as Innertube.Failure:
            switch failure {
            case .rateLimited: return true
            case let .badResponse(code): return retry.isRetryable(status: code)
            default: return false
            }
        case let transfer as TransferError:
            if case .rateLimited = transfer { return true }
            return false
        default:
            return false
        }
    }

    private static func retryAfter(_ error: Error) -> TimeInterval? {
        switch error {
        case let StructuredNetworkError.rateLimited(seconds): return seconds.map(TimeInterval.init)
        case let Innertube.Failure.rateLimited(seconds): return seconds.map(TimeInterval.init)
        case let TransferError.rateLimited(seconds): return seconds.map(TimeInterval.init)
        default: return nil
        }
    }

    /** Waits for a shared task's value, but throws `CancellationError` as soon as the caller is cancelled. */
    private static func awaitCancellably<T: Sendable>(_ task: Task<T, Error>) async throws -> T {
        let box = ResumeOnce<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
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

    private func accepted(_ track: SourceTrack, _ candidate: MatchCandidate) -> TrackMatchResult {
        TrackMatchResult(
            sourceTrackID: track.id, classification: .exact, candidates: [candidate], decision: .autoAccepted,
            chosen: candidate.song
        )
    }
}

/** Resumes a continuation exactly once, whichever of completion or cancellation comes first. */
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var pending: Result<T, Error>?
    private var finished = false

    func install(_ continuation: CheckedContinuation<T, Error>) {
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

    func resume(with result: Result<T, Error>) {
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

/**
 * A counting semaphore for async code: at most `limit` holders at once, FIFO
 * waiters, and a waiter that is cancelled leaves the queue and throws.
 */
public actor TransferSearchLimiter {
    public nonisolated let limit: Int
    private var available: Int
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    public init(limit: Int) {
        self.limit = max(1, limit)
        self.available = max(1, limit)
    }

    public func acquire() async throws {
        try Task.checkCancellation()
        if available > 0 {
            available -= 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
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

    public func release() {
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
