import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct RetryPolicy: Sendable, Equatable {
    public var maxRetries: Int
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    public var jitter: Double
    public var maxRetryAfter: TimeInterval

    public init(maxRetries: Int = 3, baseDelay: TimeInterval = 0.5, maxDelay: TimeInterval = 8, jitter: Double = 0.2, maxRetryAfter: TimeInterval = 10) {
        self.maxRetries = maxRetries
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.jitter = min(max(jitter, 0), 1)
        self.maxRetryAfter = maxRetryAfter
    }

    public static let `default` = RetryPolicy()
    public static let quick = RetryPolicy(maxRetries: 1, baseDelay: 0.4, maxDelay: 1)
    public static let download = RetryPolicy(maxRetries: 4, baseDelay: 1, maxDelay: 30, jitter: 0.2, maxRetryAfter: 60)
    public static let none = RetryPolicy(maxRetries: 0)

    public func isRetryable(status: Int) -> Bool {
        status == 429 || status == 408 || (500...599).contains(status)
    }

    public func isRetryable(error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .badServerResponse:
            return true
        default:
            return false
        }
    }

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

    private static let httpDateLock = NSLock()
    private static let httpDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()

    public static func parseRetryAfter(_ value: String?, now: Date = Date()) -> TimeInterval? {
        guard let raw = value?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if let seconds = TimeInterval(raw) { return max(0, seconds) }
        let parsed: Date? = httpDateLock.withLock {
            httpDateFormatter.date(from: raw)
        }
        guard let date = parsed else { return nil }
        return max(0, date.timeIntervalSince(now))
    }
}

public enum OpenTuneNetwork {
    public static let apiSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = false
        config.requestCachePolicy = .useProtocolCachePolicy
        config.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 24 * 1024 * 1024)
        return URLSession(configuration: config)
    }()

    public static let mediaSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    public static let artworkSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 24
        config.waitsForConnectivity = false
        config.urlCache = URLCache(memoryCapacity: 12 * 1024 * 1024, diskCapacity: 48 * 1024 * 1024)
        return URLSession(configuration: config)
    }()
}

public actor ProviderRateLimiter {
    public static let innertube = ProviderRateLimiter(maxBurst: 8, refillPerSecond: 6)
    public static let lrclib = ProviderRateLimiter(maxBurst: 4, refillPerSecond: 2.5)

    private let maxBurst: Double
    private let refillPerSecond: Double
    private var tokens: Double
    private var lastRefill: Date
    private var penaltyUntil: Date?

    public init(maxBurst: Double, refillPerSecond: Double) {
        self.maxBurst = max(1, maxBurst)
        self.refillPerSecond = max(0.5, refillPerSecond)
        self.tokens = max(1, maxBurst)
        self.lastRefill = Date()
    }

    public func noteRateLimited(retryAfter: TimeInterval?) {
        let delay = min(max(retryAfter ?? 2.0, 0.5), 30.0)
        penaltyUntil = Date().addingTimeInterval(delay)
        tokens = 0
    }

    public func acquire(interactive: Bool = false) async throws {
        try Task.checkCancellation()
        let now = Date()
        if let penaltyUntil, penaltyUntil > now {
            let wait = penaltyUntil.timeIntervalSince(now)
            if !interactive || wait <= 2.0 {
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
        refill(at: Date())
        if interactive {
            tokens = max(0, tokens - 1)
            return
        }
        while tokens < 1 {
            try Task.checkCancellation()
            let deficit = 1 - tokens
            let waitSeconds = min(1.0, max(0.05, deficit / refillPerSecond))
            try await Task.sleep(nanoseconds: UInt64(waitSeconds * 1_000_000_000))
            refill(at: Date())
        }
        tokens -= 1
    }

    private func refill(at now: Date) {
        let elapsed = max(0, now.timeIntervalSince(lastRefill))
        lastRefill = now
        tokens = min(maxBurst, tokens + elapsed * refillPerSecond)
    }
}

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

    public func value(for key: Key, orFetch fetch: @Sendable () async throws -> Value) async throws -> Value {
        if let hit = value(for: key) { return hit }
        let fresh = try await fetch()
        insert(fresh, for: key)
        return fresh
    }
}
