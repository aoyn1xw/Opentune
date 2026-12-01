import Foundation

public struct OpenShareProviderCapabilities: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let publicPlaylists = OpenShareProviderCapabilities(rawValue: 1 << 0)
    public static let privatePlaylists = OpenShareProviderCapabilities(rawValue: 1 << 1)
    public static let albums = OpenShareProviderCapabilities(rawValue: 1 << 2)
    public static let isrc = OpenShareProviderCapabilities(rawValue: 1 << 3)
    public static let artwork = OpenShareProviderCapabilities(rawValue: 1 << 4)
    public static let descriptions = OpenShareProviderCapabilities(rawValue: 1 << 5)
    public static let explicitFlags = OpenShareProviderCapabilities(rawValue: 1 << 6)
    public static let releaseDates = OpenShareProviderCapabilities(rawValue: 1 << 7)
    public static let summaries = OpenShareProviderCapabilities(rawValue: 1 << 8)
    public static let shortLinks = OpenShareProviderCapabilities(rawValue: 1 << 9)
    public static let batches = OpenShareProviderCapabilities(rawValue: 1 << 10)
}

public enum OpenShareAuthorizationRequirement: String, Codable, Hashable, Sendable {
    case none
    case required
}

public enum OpenShareAuthorizationStatus: Hashable, Sendable {
    case notRequired
    case authorized(account: String?)
    case notAuthorized
    case unavailable(reason: String)

    package var isUsable: Bool {
        switch self {
        case .notRequired, .authorized: return true
        case .notAuthorized, .unavailable: return false
        }
    }
}

public enum OpenShareMetadataRetention: String, Codable, Hashable, Sendable {
    case allowed
    case transferOnly
}

public struct OpenShareURLPattern: Hashable, Sendable {
    public var hosts: [String]
    public var example: String

    public init(hosts: [String], example: String) {
        self.hosts = hosts
        self.example = example
    }
}

public struct OpenSharePlaylistReference: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case playlist
        case libraryPlaylist
        case album
    }

    public var provider: OpenShareProviderID
    public var kind: Kind
    public var id: String
    public var storefront: String?
    public var canonicalURL: URL?

    public init(provider: OpenShareProviderID, kind: Kind = .playlist, id: String, storefront: String? = nil, canonicalURL: URL? = nil) {
        self.provider = provider
        self.kind = kind
        self.id = id
        self.storefront = storefront
        self.canonicalURL = canonicalURL
    }
}

public enum OpenShareLinkRecognition: Hashable, Sendable {
    case notRecognized
    case playlist(OpenSharePlaylistReference)
    case shortLink(URL)
    case rejected(OpenShareError)
}

public struct OpenShareRetrievalProgress: Hashable, Sendable {
    public var loadedTracks: Int
    public var totalTracks: Int?

    public init(loadedTracks: Int, totalTracks: Int? = nil) {
        self.loadedTracks = loadedTracks
        self.totalTracks = totalTracks
    }
}

public struct OpenSharePlaylistBatch: Hashable, Sendable {
    public var tracks: [OpenShareTrack]
    public var totalTracks: Int?
    public var nextOffset: Int?

    public init(tracks: [OpenShareTrack], totalTracks: Int? = nil, nextOffset: Int? = nil) {
        self.tracks = tracks
        self.totalTracks = totalTracks
        self.nextOffset = nextOffset
    }
}

public protocol OpenShareProvider: Sendable {
    var id: OpenShareProviderID { get }
    var displayName: String { get }
    var capabilities: OpenShareProviderCapabilities { get }
    var urlPatterns: [OpenShareURLPattern] { get }
    var authorizationRequirement: OpenShareAuthorizationRequirement { get }
    var metadataRetention: OpenShareMetadataRetention { get }
    var authenticator: (any OpenShareAuthenticationProvider)? { get }

    func recognize(_ input: String) -> OpenShareLinkRecognition

    func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary

    func playlist(
        for reference: OpenSharePlaylistReference,
        progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?
    ) async throws -> OpenSharePlaylist

    func playlistBatch(for reference: OpenSharePlaylistReference, offset: Int, limit: Int) async throws -> OpenSharePlaylistBatch
}

public extension OpenShareProvider {
    var displayName: String { id.displayName }
    var metadataRetention: OpenShareMetadataRetention { .allowed }
    var authenticator: (any OpenShareAuthenticationProvider)? { nil }

    func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary {
        throw OpenShareError.unsupportedFormat("\(displayName) doesn't offer playlist previews.")
    }

    func playlistBatch(for reference: OpenSharePlaylistReference, offset: Int, limit: Int) async throws -> OpenSharePlaylistBatch {
        throw OpenShareError.unsupportedFormat("\(displayName) playlists can't be read in batches.")
    }

    func authorizationStatus() async -> OpenShareAuthorizationStatus {
        guard authorizationRequirement == .required else { return .notRequired }
        guard let authenticator else { return .unavailable(reason: "\(displayName) sign-in isn't available in this app.") }
        return await authenticator.status()
    }
}

public protocol OpenShareAuthorizationContext: Sendable {
    func authenticate(at url: URL, callbackURL: URL) async throws -> URL
}

public protocol OpenShareAuthenticationProvider: Sendable {
    var provider: OpenShareProviderID { get }
    func status() async -> OpenShareAuthorizationStatus
    func authorize(using context: any OpenShareAuthorizationContext) async throws
    func signOut() async
}

public final class OpenShareProviderRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var ordered: [any OpenShareProvider]

    public init(providers: [any OpenShareProvider] = []) {
        ordered = []
        for provider in providers { register(provider) }
    }

    public func register(_ provider: any OpenShareProvider) {
        lock.lock()
        defer { lock.unlock() }
        if let index = ordered.firstIndex(where: { $0.id == provider.id }) {
            ordered[index] = provider
        } else {
            ordered.append(provider)
        }
    }

    public func unregister(_ id: OpenShareProviderID) {
        lock.lock()
        defer { lock.unlock() }
        ordered.removeAll { $0.id == id }
    }

    public var providers: [any OpenShareProvider] {
        lock.lock()
        defer { lock.unlock() }
        return ordered
    }

    public func provider(for id: OpenShareProviderID) -> (any OpenShareProvider)? {
        providers.first { $0.id == id }
    }
}
