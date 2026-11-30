import Foundation

// The source side of OpenShare: providers turn a playlist link into an `OpenSharePlaylist`.
// Applications register additional providers at run time through `OpenShareProviderRegistry`
// (or `OpenShareConfiguration.providers`); nothing in the SDK needs to change.

/** What a provider can supply. Only advertise what the implementation really returns. */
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
    /** Metadata (title, artwork, track count) can be fetched without the tracklist, for previews. */
    public static let summaries = OpenShareProviderCapabilities(rawValue: 1 << 8)
    public static let shortLinks = OpenShareProviderCapabilities(rawValue: 1 << 9)
}

/** Whether the user must sign in before a provider can return playlists. */
public enum OpenShareAuthorizationRequirement: String, Codable, Hashable, Sendable {
    /** No user sign-in is ever needed. */
    case none
    /** Every request needs the user's authorization (e.g. Spotify OAuth, MusicKit permission). */
    case required
}

public enum OpenShareAuthorizationStatus: Hashable, Sendable {
    case notRequired
    case authorized(account: String?)
    case notAuthorized
    /** The provider can't be authorized in this build; the reason is shown to the user. */
    case unavailable(reason: String)

    package var isUsable: Bool {
        switch self {
        case .notRequired, .authorized: return true
        case .notAuthorized, .unavailable: return false
        }
    }
}

/** How long generated documents holding a provider's metadata may be kept. */
public enum OpenShareMetadataRetention: String, Codable, Hashable, Sendable {
    /** The generated document may be kept in SDK storage and exported by the user. */
    case allowed
    /** The document is only a working file: it is deleted when the transfer ends and export isn't offered. */
    case transferOnly
}

/** A URL shape a provider recognizes, for documentation and "supported links" UI. */
public struct OpenShareURLPattern: Hashable, Sendable {
    /** Lowercase hosts, e.g. `["open.spotify.com"]`. Empty for non-URL identifiers such as `spotify:` URIs. */
    public var hosts: [String]
    /** An example the user can recognize, e.g. "https://open.spotify.com/playlist/…". */
    public var example: String

    public init(hosts: [String], example: String) {
        self.hosts = hosts
        self.example = example
    }
}

/** A playlist link, understood: which provider, what kind of collection, and its identifier. */
public struct OpenSharePlaylistReference: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case playlist
        /** A playlist in the signed-in user's own library. */
        case libraryPlaylist
        case album
    }

    public var provider: OpenShareProviderID
    public var kind: Kind
    public var id: String
    public var storefront: String?
    /** The link with tracking parameters removed. */
    public var canonicalURL: URL?

    public init(provider: OpenShareProviderID, kind: Kind = .playlist, id: String, storefront: String? = nil, canonicalURL: URL? = nil) {
        self.provider = provider
        self.kind = kind
        self.id = id
        self.storefront = storefront
        self.canonicalURL = canonicalURL
    }
}

/** What a provider makes of an input string without touching the network. */
public enum OpenShareLinkRecognition: Hashable, Sendable {
    /** Not this provider's link at all. */
    case notRecognized
    /** This provider's playlist link. */
    case playlist(OpenSharePlaylistReference)
    /** This provider's short link; it must be expanded (see `OpenSharePlaylistResolver`) before it can be read. */
    case shortLink(URL)
    /** This provider's link, but not one that can be transferred (a track, an artist, a radio…). */
    case rejected(OpenShareError)
}

/** Progress of a tracklist download, reported from real page loads. */
public struct OpenShareRetrievalProgress: Hashable, Sendable {
    public var loadedTracks: Int
    /** The provider's reported total; nil when it doesn't say. */
    public var totalTracks: Int?

    public init(loadedTracks: Int, totalTracks: Int? = nil) {
        self.loadedTracks = loadedTracks
        self.totalTracks = totalTracks
    }
}

/**
 * A source of playlists.
 *
 * Implementations own their pagination (returning the complete accessible tracklist),
 * error mapping (throwing `OpenShareError`) and rate-limit handling (waiting out short
 * `Retry-After` delays and throwing `OpenShareError.rateLimited` for long ones).
 * They must use the service's official, authorized API and must not scrape or bypass access controls.
 */
public protocol OpenShareProvider: Sendable {
    var id: OpenShareProviderID { get }
    var displayName: String { get }
    var capabilities: OpenShareProviderCapabilities { get }
    var urlPatterns: [OpenShareURLPattern] { get }
    var authorizationRequirement: OpenShareAuthorizationRequirement { get }
    var metadataRetention: OpenShareMetadataRetention { get }
    /** The object that signs the user in, when `authorizationRequirement` is `.required`. */
    var authenticator: (any OpenShareAuthenticationProvider)? { get }

    /** Classifies [input] syntactically. Must not perform I/O. */
    func recognize(_ input: String) -> OpenShareLinkRecognition

    /** Title, artwork and track count without the tracklist. Throws `unsupportedFormat` when `.summaries` isn't a capability. */
    func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary

    /** The playlist with every accessible track, in order, following pagination to the end. */
    func playlist(
        for reference: OpenSharePlaylistReference,
        progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?
    ) async throws -> OpenSharePlaylist
}

public extension OpenShareProvider {
    var displayName: String { id.displayName }
    var metadataRetention: OpenShareMetadataRetention { .allowed }
    var authenticator: (any OpenShareAuthenticationProvider)? { nil }

    func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary {
        throw OpenShareError.unsupportedFormat("\(displayName) doesn't offer playlist previews.")
    }

    /** The current authorization status, from the authenticator when there is one. */
    func authorizationStatus() async -> OpenShareAuthorizationStatus {
        guard authorizationRequirement == .required else { return .notRequired }
        guard let authenticator else { return .unavailable(reason: "\(displayName) sign-in isn't available in this app.") }
        return await authenticator.status()
    }
}

/**
 * Presents a provider's web sign-in. The official UI supplies an implementation backed by
 * `ASWebAuthenticationSession`; headless callers supply their own.
 */
public protocol OpenShareAuthorizationContext: Sendable {
    /**
     * Opens [url] for the user to sign in and returns the callback URL the provider redirected to.
     * [callbackURL] is the registered redirect URI (a custom scheme or an https universal link).
     * Throws `OpenShareError.authorizationCancelled` when the user dismisses it.
     */
    func authenticate(at url: URL, callbackURL: URL) async throws -> URL
}

/** Signs a user in to a provider and keeps the resulting credentials (in the Keychain on Apple platforms). */
public protocol OpenShareAuthenticationProvider: Sendable {
    var provider: OpenShareProviderID { get }
    func status() async -> OpenShareAuthorizationStatus
    /** Runs the sign-in. Providers with a native permission prompt (MusicKit) ignore [context]. */
    func authorize(using context: any OpenShareAuthorizationContext) async throws
    /** Forgets the stored credentials. */
    func signOut() async
}

/**
 * The providers an `OpenShareClient` can use. Later registrations with the same id replace earlier ones.
 */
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

    /** Registered providers in registration order. */
    public var providers: [any OpenShareProvider] {
        lock.lock()
        defer { lock.unlock() }
        return ordered
    }

    public func provider(for id: OpenShareProviderID) -> (any OpenShareProvider)? {
        providers.first { $0.id == id }
    }
}
