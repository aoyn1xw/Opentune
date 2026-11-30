import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OpenShareCore

/** A value shared between a test and `@Sendable` closures. */
final class ProvidersTestBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    @discardableResult
    func update<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&stored)
    }
}

/**
 * Answers every request of a session from a closure; nothing reaches the network.
 * A 3xx stub is delivered as an ordinary response, which is what a session that refuses
 * automatic redirects hands to its caller.
 */
final class ProvidersStubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Stub: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var body = Data()
        /** Seconds to wait before answering. */
        var delay: TimeInterval = 0

        static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> Stub {
            var all = headers
            all["Content-Type"] = "application/json"
            return Stub(status: status, headers: all, body: Data(text.utf8))
        }

        static func redirect(_ location: String, status: Int = 302) -> Stub {
            Stub(status: status, headers: ["Location": location])
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> Stub

    private static let state = ProvidersTestBox<(handler: Handler?, requests: [URLRequest])>((nil, []))

    static func install(_ handler: @escaping Handler) {
        state.update { $0 = (handler, []) }
    }

    static func reset() {
        state.update { $0 = (nil, []) }
    }

    /** Every request seen since `install`, with form bodies restored to `httpBody`. */
    static var requests: [URLRequest] { state.value.requests }

    static func requests(toHost host: String) -> [URLRequest] {
        requests.filter { $0.url?.host == host }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProvidersStubURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var recorded = request
        if recorded.httpBody == nil, let stream = recorded.httpBodyStream {
            recorded.httpBody = Self.read(stream)
        }
        let handler = Self.state.update { state -> Handler? in
            state.requests.append(recorded)
            return state.handler
        }
        guard let handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let stub: Stub
        do {
            stub = try handler(recorded)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let respond: @Sendable () -> Void = { [self] in
            guard let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !stub.body.isEmpty { client?.urlProtocol(self, didLoad: stub.body) }
            client?.urlProtocolDidFinishLoading(self)
        }
        if stub.delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + stub.delay, execute: respond)
        } else {
            respond()
        }
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/** Runs [body] and returns the `OpenShareError` it throws; fails the test when it doesn't throw one. */
func providersAssertThrows<T>(
    _ body: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line
) async -> OpenShareError? {
    do {
        _ = try await body()
        XCTFail("Expected an error", file: file, line: line)
        return nil
    } catch let error as OpenShareError {
        return error
    } catch {
        XCTFail("Expected an OpenShareError, got \(type(of: error))", file: file, line: line)
        return nil
    }
}
