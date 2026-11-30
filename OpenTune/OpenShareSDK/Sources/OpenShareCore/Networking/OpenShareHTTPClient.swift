import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * HTTPS client with timeouts, bounded concurrency, retry with backoff and `Retry-After` handling.
 *
 * Redirects are never followed automatically: `send` returns a 3xx response to its caller
 * (so an `Authorization` header can't be forwarded to another host), and `fetch` follows
 * them by hand, validating each hop.
 */
public actor OpenShareHTTPClient {
    /** Waits the given number of seconds; injected so tests don't really wait. */
    public typealias Sleeper = @Sendable (TimeInterval) async throws -> Void

    /** Longest any single request may take, in seconds. */
    public static let maxRequestTimeout: TimeInterval = 30

    private let session: URLSession
    private let retry: OpenShareRetryPolicy
    private let maxConcurrentRequests: Int
    private let sleep: Sleeper
    private var inFlight = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(
        session: URLSession = .shared,
        retry: OpenShareRetryPolicy = .default,
        maxConcurrentRequests: Int = 2,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) }
    ) {
        self.session = session
        self.retry = retry
        self.maxConcurrentRequests = max(1, maxConcurrentRequests)
        self.sleep = sleep
    }

    /**
     * Sends [request], which must be https to a host in [allowedHosts] (default port, no credentials in the URL).
     *
     * 408, 429, 5xx and transient connection errors are retried per the policy. A 429 whose
     * `Retry-After` is at most `policy.maxRetryAfter` is waited out; otherwise
     * `OpenShareError.rateLimited(retryAfterSeconds:)` is thrown. Any other status — and a 408/5xx
     * that outlived its retries — is returned for the caller to map (401, 403, 404…).
     * Throws `OpenShareError`; cancellation surfaces as `CancellationError`.
     */
    public func send(_ request: URLRequest, allowedHosts: Set<String>) async throws -> (data: Data, response: HTTPURLResponse) {
        guard let url = request.url else { throw OpenShareError.invalidURL(reason: "The request has no address.") }
        if let problem = OpenShareLinkSyntax.hopProblem(url) {
            throw OpenShareError.invalidURL(reason: "The request wasn't sent because \(problem).")
        }
        let allowed = Set(allowedHosts.map { $0.lowercased() })
        guard let host = OpenShareLinkSyntax.normalizedHost(url), allowed.contains(host) else {
            throw OpenShareError.invalidURL(reason: "The request wasn't sent because its host isn't one this provider uses.")
        }
        var request = request
        if request.timeoutInterval <= 0 || request.timeoutInterval > Self.maxRequestTimeout {
            request.timeoutInterval = Self.maxRequestTimeout
        }

        var attempt = 0
        while true {
            try Task.checkCancellation()
            let result: (data: Data, response: HTTPURLResponse)
            await acquire()
            do {
                result = try await OpenShareTransport.data(for: request, session: session)
                release()
            } catch {
                release()
                if OpenShareTransport.isCancellation(error) || Task.isCancelled { throw CancellationError() }
                if retry.isRetryable(error) {
                    attempt += 1
                    if let delay = retry.delay(forAttempt: attempt) {
                        try await pause(delay)
                        continue
                    }
                }
                throw Self.mapTransport(error)
            }

            let status = result.response.statusCode
            if status == 429 {
                let retryAfter = OpenShareRetryPolicy.parseRetryAfter(result.response.value(forHTTPHeaderField: "Retry-After"))
                attempt += 1
                if let delay = retry.delay(forAttempt: attempt, retryAfter: retryAfter) {
                    try await pause(delay)
                    continue
                }
                throw OpenShareError.rateLimited(retryAfterSeconds: retryAfter.map { Int(min($0, 86_400).rounded(.up)) })
            }
            if retry.isRetryable(status: status) {
                attempt += 1
                if let delay = retry.delay(forAttempt: attempt) {
                    try await pause(delay)
                    continue
                }
            }
            return result
        }
    }

    /**
     * Downloads a small public resource such as playlist artwork. Https only; no cookies,
     * credentials or `Authorization` header are sent; redirects are followed by hand (https only,
     * at most `OpenShareLimits.maxRedirects`). Only a 2xx body of at most [maxBytes] is returned;
     * a longer one throws `OpenShareError.fileTooLarge`.
     *
     * Every hop — the first URL and each redirect target — must be on a host in
     * [allowedHostSuffixes] (the host itself or a subdomain; defaults to the artwork hosts in
     * `OpenShareArtworkHosts`). A hop anywhere else throws `.invalidURL` before it is requested.
     */
    public func fetch(_ url: URL, maxBytes: Int, allowedHostSuffixes: [String] = OpenShareArtworkHosts.allowedSuffixes) async throws -> Data {
        var current = url
        var seen: Set<String> = []
        for _ in 0...OpenShareLimits.maxRedirects {
            try Task.checkCancellation()
            if let problem = OpenShareLinkSyntax.hopProblem(current) {
                throw OpenShareError.invalidURL(reason: "The download was refused because \(problem).")
            }
            guard let host = OpenShareLinkSyntax.normalizedHost(current),
                  allowedHostSuffixes.contains(where: { host == $0.lowercased() || host.hasSuffix("." + $0.lowercased()) }) else {
                throw OpenShareError.invalidURL(reason: "The download was refused because its host isn't one Open Share downloads artwork from.")
            }
            guard seen.insert(current.absoluteString).inserted else { break }
            var request = URLRequest(url: current, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.maxRequestTimeout)
            request.httpMethod = "GET"
            request.httpShouldHandleCookies = false

            let result: (data: Data, response: HTTPURLResponse)
            await acquire()
            do {
                result = try await OpenShareTransport.data(for: request, session: session, limit: .fail(max(0, maxBytes)))
                release()
            } catch {
                release()
                if OpenShareTransport.isCancellation(error) || Task.isCancelled { throw CancellationError() }
                if error is OpenShareTransport.BodyTooLarge { throw OpenShareError.fileTooLarge(limitBytes: Int64(max(0, maxBytes))) }
                throw Self.mapTransport(error)
            }

            let status = result.response.statusCode
            switch status {
            case 200..<300:
                return result.data
            case 300..<400:
                guard let location = result.response.value(forHTTPHeaderField: "Location"),
                      let next = URL(string: location, relativeTo: current)?.absoluteURL else {
                    throw OpenShareError.network("The download was redirected nowhere.")
                }
                current = next
            case 404, 410:
                throw OpenShareError.notFound("The file")
            case 429:
                let retryAfter = OpenShareRetryPolicy.parseRetryAfter(result.response.value(forHTTPHeaderField: "Retry-After"))
                throw OpenShareError.rateLimited(retryAfterSeconds: retryAfter.map { Int(min($0, 86_400).rounded(.up)) })
            default:
                throw OpenShareError.network("The download failed (HTTP \(status)).")
            }
        }
        throw OpenShareError.network("The download was redirected too many times.")
    }

    // MARK: Concurrency

    private func acquire() async {
        if inFlight < maxConcurrentRequests {
            inFlight += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            inFlight -= 1
        } else {
            // The slot passes straight to the next waiter.
            waiters.removeFirst().resume()
        }
    }

    private func pause(_ seconds: TimeInterval) async throws {
        do {
            try await sleep(seconds)
        } catch {
            throw CancellationError()
        }
    }

    private static func mapTransport(_ error: any Error) -> OpenShareError {
        if error is OpenShareTransport.NotHTTP { return .network("The service sent a response that couldn't be read.") }
        // Never echo an underlying error's text: it can contain the request URL.
        return OpenShareError.wrap(error) { _ in .network("Couldn't reach the service. Try again.") }
    }
}
