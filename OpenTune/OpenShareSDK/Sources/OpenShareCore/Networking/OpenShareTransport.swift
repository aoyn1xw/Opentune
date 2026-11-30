import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * Stops URLSession from following redirects on its own, so that a credential is never
 * forwarded to another host and every hop can be validated by the caller. The 3xx response
 * is delivered as the task's response.
 */
final class OpenShareRedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/** One HTTP exchange without automatic redirects and, optionally, with a bound on the body size. */
enum OpenShareTransport {
    enum BodyLimit: Sendable {
        case unlimited
        /** Stop reading after this many bytes and return what was read. */
        case truncate(Int)
        /** Throw `BodyTooLarge` when the body is longer than this many bytes. */
        case fail(Int)
    }

    struct BodyTooLarge: Error {}
    struct NotHTTP: Error {}

    static func data(for request: URLRequest, session: URLSession, limit: BodyLimit = .unlimited) async throws -> (data: Data, response: HTTPURLResponse) {
        let delegate = OpenShareRedirectRefuser()
        #if canImport(FoundationNetworking)
        // swift-corelibs-foundation has no streaming `bytes(for:)`: the limit is applied to the received body.
        let (data, response) = try await session.data(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse else { throw NotHTTP() }
        switch limit {
        case .unlimited: return (data, http)
        case let .truncate(cap): return (Data(data.prefix(Swift.max(0, cap))), http)
        case let .fail(cap):
            guard data.count <= cap else { throw BodyTooLarge() }
            return (data, http)
        }
        #else
        let cap: Int
        let truncates: Bool
        switch limit {
        case .unlimited:
            let (data, response) = try await session.data(for: request, delegate: delegate)
            guard let http = response as? HTTPURLResponse else { throw NotHTTP() }
            return (data, http)
        case let .truncate(value): (cap, truncates) = (Swift.max(0, value), true)
        case let .fail(value): (cap, truncates) = (Swift.max(0, value), false)
        }
        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw NotHTTP()
        }
        if !truncates, response.expectedContentLength > Int64(cap) {
            bytes.task.cancel()
            throw BodyTooLarge()
        }
        var data = Data()
        if request.httpMethod?.uppercased() != "HEAD" {
            for try await byte in bytes {
                if data.count >= cap {
                    bytes.task.cancel()
                    if truncates { break }
                    throw BodyTooLarge()
                }
                data.append(byte)
            }
        }
        return (data, http)
        #endif
    }

    static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }
}
