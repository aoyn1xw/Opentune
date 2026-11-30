import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * When a failed request is worth repeating, and how long to wait first:
 * exponential backoff with jitter, capped, and a server's `Retry-After`
 * honoured when it asks for a reasonable wait.
 */
public struct RetryPolicy: Sendable, Equatable {
    public var maxRetries: Int
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    /** Fraction of each delay randomised, 0...1, so many clients don't retry in lockstep. */
    public var jitter: Double
    /** A `Retry-After` longer than this isn't waited out; the error goes to the caller instead. */
    public var maxRetryAfter: TimeInterval

    public init(maxRetries: Int = 3, baseDelay: TimeInterval = 0.5, maxDelay: TimeInterval = 8, jitter: Double = 0.2, maxRetryAfter: TimeInterval = 10) {
        self.maxRetries = maxRetries
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.jitter = min(max(jitter, 0), 1)
        self.maxRetryAfter = maxRetryAfter
    }

    public static let `default` = RetryPolicy()
    /** For stream lookups, where another client is tried next anyway. */
    public static let quick = RetryPolicy(maxRetries: 1, baseDelay: 0.4, maxDelay: 1)
    /**
     * For downloads: a song is worth several attempts over tens of seconds
     * before the job gives up and waits for an explicit retry.
     */
    public static let download = RetryPolicy(maxRetries: 4, baseDelay: 1, maxDelay: 30, jitter: 0.2, maxRetryAfter: 60)
    public static let none = RetryPolicy(maxRetries: 0)

    /** True for answers that usually pass: throttling and server trouble. */
    public func isRetryable(status: Int) -> Bool {
        status == 429 || status == 408 || (500...599).contains(status)
    }

    /** True for transport failures that usually pass; being offline or cancelled doesn't. */
    public func isRetryable(error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .badServerResponse:
            return true
        default:
            return false
        }
    }

    /**
     * The wait before retry number [attempt] (1-based), or nil when no retry
     * should happen. [random] is in 0...1 and spreads the delay by `jitter`.
     */
    public func delay(forAttempt attempt: Int, retryAfter: TimeInterval? = nil, random: Double = Double.random(in: 0...1)) -> TimeInterval? {
        guard attempt >= 1, attempt <= maxRetries else { return nil }
        if let retryAfter {
            guard retryAfter <= maxRetryAfter else { return nil }
            return max(0, retryAfter)
        }
        let exponential = min(maxDelay, baseDelay * pow(2, Double(attempt - 1)))
        let spread = exponential * jitter
        return max(0, exponential - spread + spread * 2 * min(max(random, 0), 1))
    }

    /** Seconds from a `Retry-After` header: delta-seconds or an HTTP date. */
    public static func parseRetryAfter(_ value: String?, now: Date = Date()) -> TimeInterval? {
        guard let raw = value?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if let seconds = TimeInterval(raw) { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: raw) else { return nil }
        return max(0, date.timeIntervalSince(now))
    }
}

/**
 * A small in-memory cache of parsed responses with a time to live and a
 * bounded size; the oldest entries go first when it's full.
 */
public actor ResponseCache<Key: Hashable & Sendable, Value: Sendable> {
    private struct Entry {
        let value: Value
        let expires: Date
        var lastUsed: Date
    }

    private var entries: [Key: Entry] = [:]
    public let capacity: Int
    public let ttl: TimeInterval
    private let clock: @Sendable () -> Date

    public init(capacity: Int = 64, ttl: TimeInterval = 300, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.capacity = max(1, capacity)
        self.ttl = ttl
        self.clock = clock
    }

    public var count: Int { entries.count }

    public func value(for key: Key) -> Value? {
        let now = clock()
        guard var entry = entries[key] else { return nil }
        guard entry.expires > now else {
            entries[key] = nil
            return nil
        }
        entry.lastUsed = now
        entries[key] = entry
        return entry.value
    }

    public func insert(_ value: Value, for key: Key) {
        let now = clock()
        entries[key] = Entry(value: value, expires: now.addingTimeInterval(ttl), lastUsed: now)
        guard entries.count > capacity else { return }
        entries = entries.filter { $0.value.expires > now }
        while entries.count > capacity, let oldest = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key {
            entries[oldest] = nil
        }
    }

    public func removeAll() {
        entries.removeAll()
    }

    /** A cached value, or the operation's, which is then cached. */
    public func value(for key: Key, orFetch fetch: @Sendable () async throws -> Value) async throws -> Value {
        if let hit = value(for: key) { return hit }
        let fresh = try await fetch()
        insert(fresh, for: key)
        return fresh
    }
}
