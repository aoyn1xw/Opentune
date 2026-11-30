import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct OpenShareRetryPolicy: Sendable, Hashable {
    public var maxRetries: Int
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    public var jitter: Double
    public var maxRetryAfter: TimeInterval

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

    public static let `default` = OpenShareRetryPolicy()
    public static let none = OpenShareRetryPolicy(maxRetries: 0)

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

    public func isRetryable(status: Int) -> Bool {
        status == 429 || status == 408 || (500...599).contains(status)
    }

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
