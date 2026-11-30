import Foundation

/** Capabilities that a music or lyrics provider can advertise. */
public struct ProviderCapability: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let search = ProviderCapability(rawValue: 1 << 0)
    public static let home = ProviderCapability(rawValue: 1 << 1)
    public static let browse = ProviderCapability(rawValue: 1 << 2)
    public static let stream = ProviderCapability(rawValue: 1 << 3)
    public static let radio = ProviderCapability(rawValue: 1 << 4)
    public static let lyrics = ProviderCapability(rawValue: 1 << 5)
    public static let offlineDownload = ProviderCapability(rawValue: 1 << 6)

    public static let allCatalog: ProviderCapability = [
        .search, .home, .browse, .stream, .radio, .offlineDownload
    ]
}

/** User-friendly, structured network and provider errors. */
public enum StructuredNetworkError: Error, LocalizedError, CustomStringConvertible, Sendable, Equatable {
    case offline
    case timeout
    case rateLimited(retryAfterSeconds: Int?)
    case unauthorized
    case notFound
    case serverError(statusCode: Int)
    case decodingFailed(String)
    case unplayable(String)
    case noStream
    case cancelled
    case unknown(String)

    public var userMessage: String {
        switch self {
        case .offline:
            return "You appear to be offline. Check your internet connection and try again."
        case .timeout:
            return "The request timed out. Please try again."
        case let .rateLimited(retryAfter):
            if let retryAfter {
                return "Too many requests. Please wait \(retryAfter) seconds and try again."
            }
            return "Too many requests right now. Please try again shortly."
        case .unauthorized:
            return "Authentication is required or has expired."
        case .notFound:
            return "The requested item could not be found."
        case let .serverError(code):
            return "The music service returned an error (HTTP \(code)). Please try again later."
        case let .decodingFailed(detail):
            return "Received an unexpected response format (\(detail))."
        case let .unplayable(reason):
            return reason.isEmpty ? "This track cannot be played." : reason
        case .noStream:
            return "No compatible audio stream is available for this track."
        case .cancelled:
            return "The request was cancelled."
        case let .unknown(detail):
            return detail.isEmpty ? "An unexpected network error occurred." : detail
        }
    }

    public var description: String { userMessage }
    public var errorDescription: String? { userMessage }

    public static func from(_ error: Error) -> StructuredNetworkError {
        if let structured = error as? StructuredNetworkError {
            return structured
        }
        if error is CancellationError {
            return .cancelled
        }
        if let failure = error as? Innertube.Failure {
            switch failure {
            case let .unplayable(reason):
                return .unplayable(reason)
            case let .badResponse(code):
                switch code {
                case 401, 403: return .unauthorized
                case 404: return .notFound
                case 429: return .rateLimited(retryAfterSeconds: nil)
                default: return .serverError(statusCode: code)
                }
            case .noStream:
                return .noStream
            case let .rateLimited(seconds):
                return .rateLimited(retryAfterSeconds: seconds)
            }
        }
        let urlError = error as? URLError
        if let urlError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return .offline
            case .timedOut:
                return .timeout
            case .cancelled:
                return .cancelled
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return .offline
            default:
                return .unknown(urlError.localizedDescription)
            }
        }
        return .unknown(error.localizedDescription)
    }
}

/** Abstraction for a music catalog & streaming backend (e.g. InnerTube). */
public protocol MusicCatalogProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    var capabilities: ProviderCapability { get }

    func home() async throws -> [HomeShelf]
    func search(_ query: String, params: String?) async throws -> [SearchResult]
    func browseArtist(_ browseId: String) async throws -> ArtistPage
    func browseCollection(_ browseId: String) async throws -> CollectionPage
    func watchQueue(videoId: String) async throws -> [Song]
    func stream(videoId: String) async throws -> Innertube.Stream
}

public extension MusicCatalogProvider {
    func search(_ query: String) async throws -> [SearchResult] {
        try await search(query, params: nil)
    }
}

/** Abstraction for a lyrics backend (e.g. LRCLIB). */
public protocol LyricsProvider: Sendable {
    var id: String { get }
    var displayName: String { get }

    func lyrics(title: String, artist: String, durationMs: Int64) async throws -> Lyrics?
}

/** Default YouTube Music InnerTube catalog provider with in-flight request deduplication. */
public actor InnertubeCatalogProvider: MusicCatalogProvider {
    public nonisolated let id = "innertube"
    public nonisolated let displayName = "YouTube Music"
    public nonisolated let capabilities: ProviderCapability = .allCatalog

    private let client: Innertube
    private let homeDeduplicator = AsyncRequestDeduplicator<String, [HomeShelf]>()
    private let searchDeduplicator = AsyncRequestDeduplicator<String, [SearchResult]>()
    private let artistDeduplicator = AsyncRequestDeduplicator<String, ArtistPage>()
    private let collectionDeduplicator = AsyncRequestDeduplicator<String, CollectionPage>()
    private let queueDeduplicator = AsyncRequestDeduplicator<String, [Song]>()
    private let streamDeduplicator = AsyncRequestDeduplicator<String, Innertube.Stream>()

    public init(client: Innertube = .shared) {
        self.client = client
    }

    public func home() async throws -> [HomeShelf] {
        do {
            return try await homeDeduplicator.execute(key: "home") { [client] in
                let json = try await client.home()
                return InnertubeParser.parseHome(json)
            }
        } catch {
            throw StructuredNetworkError.from(error)
        }
    }

    public func search(_ query: String, params: String? = nil) async throws -> [SearchResult] {
        let key = "\(query)::\(params ?? "")"
        do {
            return try await searchDeduplicator.execute(key: key) { [client] in
                let json = try await client.search(query, params: params)
                return InnertubeParser.parseSearch(json)
            }
        } catch {
            throw StructuredNetworkError.from(error)
        }
    }

    public func browseArtist(_ browseId: String) async throws -> ArtistPage {
        do {
            return try await artistDeduplicator.execute(key: browseId) { [client] in
                let json = try await client.browse(browseId)
                return InnertubeParser.parseArtist(json)
            }
        } catch {
            throw StructuredNetworkError.from(error)
        }
    }

    public func browseCollection(_ browseId: String) async throws -> CollectionPage {
        do {
            return try await collectionDeduplicator.execute(key: browseId) { [client] in
                let json = try await client.browse(browseId)
                return InnertubeParser.parseCollection(json)
            }
        } catch {
            throw StructuredNetworkError.from(error)
        }
    }

    public func watchQueue(videoId: String) async throws -> [Song] {
        do {
            return try await queueDeduplicator.execute(key: videoId) { [client] in
                let json = try await client.next(videoId)
                return InnertubeParser.parseWatchQueue(json)
            }
        } catch {
            throw StructuredNetworkError.from(error)
        }
    }

    public func stream(videoId: String) async throws -> Innertube.Stream {
        do {
            return try await streamDeduplicator.execute(key: videoId) { [client] in
                try await client.stream(videoId)
            }
        } catch {
            throw StructuredNetworkError.from(error)
        }
    }
}

/** Default LRCLIB-backed lyrics provider. */
public struct LrclibLyricsProvider: LyricsProvider {
    public let id = "lrclib"
    public let displayName = "LRCLIB"
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func lyrics(title: String, artist: String, durationMs: Int64) async throws -> Lyrics? {
        do {
            return try await Lrclib.lookup(title: title, artist: artist, durationMs: durationMs, session: session)
        } catch {
            throw StructuredNetworkError.from(error)
        }
    }
}
