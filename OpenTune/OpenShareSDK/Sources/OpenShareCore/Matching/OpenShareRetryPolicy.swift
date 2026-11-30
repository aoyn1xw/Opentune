import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * When a failed request is worth repeating, and how long to wait first:
 * exponential backoff with jitter, capped, and a service's `Retry-After`
 * (`OpenShareError.rateLimited(retryAfterSeconds:)`) honoured when it asks for
 * a wait of at most `maxRetryAfter`.
 */
public struct OpenShareRetryPolicy: Sendable, Hashable {
    /** Most retries after the first attempt; 0 never retries. */
    public var maxRetries: Int
    /** Wait before the first retry; doubles with each further one. */
    public var baseDelay: TimeInterval
    /** Longest backoff wait. */
    public var maxDelay: TimeInterval
    /** Fraction of each backoff delay randomised, 0...1, so many clients don't retry in lockstep. */
    public var jitter: Double
    /** A `Retry-After` longer than this isn't waited out; the error goes to the caller instead. */
    public var maxRetryAfter: TimeInterval

    /** A policy; `jitter` is clamped to 0...1. */
    public init(
        maxRetries: Int = 3, baseDelay: TimeInterval = 0.5, maxDelay: TimeInterval = 8, jitter: Double = 0.2,
        maxRetryAfter: TimeInterval = 30
    ) {
        self.maxRetries = maxRetries
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.jitter = min(max(jitter, 0), 1)
        self.maxRetryAfter = maxRetryAfter
    }

    /** Three retries, 0.5 s doubling up to 8 s, 20 % jitter, `Retry-After` up to 30 s. */
    public static let `default` = OpenShareRetryPolicy()
    /** Never retries. */
    public static let none = OpenShareRetryPolicy(maxRetries: 0)

    /**
     * The wait before retry number [attempt] (1-based), or nil for "give up".
     * A [retryAfter] the service asked for is used as is when it is at most
     * `maxRetryAfter`, and means giving up when it is longer. [random] is in
     * 0...1 and spreads the backoff delay by `jitter`.
     */
    public func delay(forAttempt attempt: Int, retryAfter: TimeInterval? = nil, random: Double = .random(in: 0...1)) -> TimeInterval? {
        guard attempt >= 1, attempt <= maxRetries else { return nil }
        if let retryAfter {
            guard retryAfter <= maxRetryAfter else { return nil }
            return max(0, retryAfter)
        }
        let exponential = min(max(0, maxDelay), max(0, baseDelay) * pow(2, Double(attempt - 1)))
        let spread = exponential * jitter
        return max(0, exponential - spread + spread * 2 * min(max(random, 0), 1))
    }

    /**
     * Whether [error] usually passes on its own: `OpenShareError.rateLimited` / `.network`, and
     * `URLError` timeouts, lost or refused connections and bad server responses. Never cancellation.
     */
    public func isRetryable(_ error: any Error) -> Bool {
        if error is CancellationError { return false }
        if let error = error as? OpenShareError {
            switch error {
            case .rateLimited, .network: return true
            default: return false
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .networkConnectionLost, .cannotConnectToHost, .badServerResponse: return true
            default: return false
            }
        }
        return false
    }

    /** HTTP statuses worth retrying: 408, 429 and 5xx. */
    public func isRetryable(status: Int) -> Bool {
        status == 429 || status == 408 || (500...599).contains(status)
    }

    /** Seconds from a `Retry-After` header value: delta-seconds or an HTTP date relative to [now]. Nil when unreadable. */
    public static func parseRetryAfter(_ value: String?, now: Date = Date()) -> TimeInterval? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let seconds = TimeInterval(raw) { return seconds.isFinite ? max(0, seconds) : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: raw) else { return nil }
        return max(0, date.timeIntervalSince(now))
    }
}
