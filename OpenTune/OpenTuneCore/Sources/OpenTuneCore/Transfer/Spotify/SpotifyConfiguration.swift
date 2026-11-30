import Foundation

/**
 * How this build may use the Spotify Web API. Spotify puts every new app in
 * development mode (at most 5 allowlisted users, owner needs Premium); only
 * extended quota mode opens it to everyone.
 */
public enum SpotifyAccessMode: String, Codable, Hashable, Sendable, CaseIterable {
    case disabled
    case development
    case production

    /** Parses an Info.plist value; anything unrecognised is `.disabled`. */
    public init(configValue: String?) {
        let raw = (configValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch raw {
        case "development", "dev", "developer": self = .development
        case "production", "prod", "extended", "extended-quota": self = .production
        default: self = .disabled
        }
    }
}

/** What kind of redirect URI is configured, and whether an iOS app can receive it. */
public enum SpotifyRedirectKind: Hashable, Sendable {
    /** e.g. `com.example.app://callback`. Spotify still accepts custom schemes. */
    case customScheme(String)
    /** An `https` redirect (iOS Universal Link / ASWebAuthenticationSession https callback). */
    case https(host: String, path: String)
    /** `http://127.0.0.1` / `http://[::1]`: valid for Spotify, but an iOS app can't receive it. */
    case loopback
    /** Rejected by Spotify (plain http to a non-loopback host, `localhost`) or malformed. */
    case invalid

    public init(_ url: URL?) {
        guard let url, let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { self = .invalid; return }
        let host = (url.host ?? "").lowercased()
        switch scheme {
        case "https":
            self = host.isEmpty || host == "localhost" ? .invalid : .https(host: host, path: url.path.isEmpty ? "/" : url.path)
        case "http":
            self = (host == "127.0.0.1" || host == "::1" || host == "[::1]") ? .loopback : .invalid
        default:
            self = .customScheme(scheme)
        }
    }

    /** True for redirects the iOS app can complete (custom scheme or https). */
    public var isUsableOnDevice: Bool {
        switch self {
        case .customScheme, .https: return true
        case .loopback, .invalid: return false
        }
    }
}

/** The build's Spotify settings (from Info.plist; credentials are never hardcoded). */
public struct SpotifyConfiguration: Hashable, Sendable {
    public static let clientIDKey = "OTSpotifyClientID"
    public static let redirectURIKey = "OTSpotifyRedirectURI"
    public static let accessModeKey = "OTSpotifyAccessMode"

    public static let unavailableMessage = "Direct Spotify import isn't enabled in this build. Use your Spotify data export instead."
    public static let developmentModeMessage = "This build's Spotify access is in development mode: only Spotify accounts the developer has added can sign in. Everyone else can import a Spotify data export."
    public static let notAllowlistedMessage = "Spotify didn't let this account use OpenTune: this build's Spotify access is limited to accounts the developer has added. Import your Spotify data export instead."

    public var clientID: String?
    public var redirectURI: URL?
    public var accessMode: SpotifyAccessMode
    public var scopes: [String]

    public init(clientID: String?, redirectURI: URL?, accessMode: SpotifyAccessMode, scopes: [String] = SpotifyScope.minimum) {
        let trimmed = clientID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientID = (trimmed?.isEmpty ?? true) ? nil : trimmed
        self.redirectURI = redirectURI
        self.accessMode = accessMode
        self.scopes = scopes
    }

    /** Reads the `OTSpotify…` keys; an unexpanded `$(VAR)` counts as empty. */
    public init(infoDictionary: [String: Any]?) {
        func string(_ key: String) -> String? {
            guard let value = infoDictionary?[key] as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty || trimmed.hasPrefix("$(") ? nil : trimmed
        }
        self.init(
            clientID: string(Self.clientIDKey),
            redirectURI: string(Self.redirectURIKey).flatMap(URL.init(string:)),
            accessMode: SpotifyAccessMode(configValue: string(Self.accessModeKey))
        )
    }

    public var redirectKind: SpotifyRedirectKind { SpotifyRedirectKind(redirectURI) }

    /** Client id present, redirect receivable on device, and not disabled. */
    public var isEnabled: Bool {
        clientID != nil && redirectKind.isUsableOnDevice && accessMode != .disabled
    }

    public func availability(isSignedIn: Bool) -> TransferAvailability {
        guard isEnabled else { return .unavailable(reason: Self.unavailableMessage) }
        switch accessMode {
        case .disabled: return .unavailable(reason: Self.unavailableMessage)
        case .development: return .restricted(reason: Self.developmentModeMessage)
        case .production: return isSignedIn ? .available : .requiresAuthorization
        }
    }

    public static let capabilities: TransferProviderCapabilities = [
        .playlists, .favorites, .savedAlbums, .playlistLinks, .isrc, .artwork, .descriptions, .trackOrder,
    ]

    public func descriptor(isSignedIn: Bool, accountName: String?) -> TransferProviderDescriptor {
        let summary: String
        if !isEnabled {
            summary = Self.unavailableMessage
        } else if isSignedIn {
            summary = "Import your playlists, Liked Songs and saved albums."
        } else {
            summary = "Sign in with Spotify to import your playlists, Liked Songs and saved albums."
        }
        return TransferProviderDescriptor(
            id: .spotify, displayName: TransferProviderID.spotify.displayName, systemImage: "music.note.list",
            summary: summary, availability: availability(isSignedIn: isSignedIn), capabilities: Self.capabilities,
            accountName: isSignedIn ? accountName : nil, alternative: .spotifyExport
        )
    }

    /** A fresh authorization attempt, or nil when the build isn't configured. */
    public func makeAuthorizationRequest() -> SpotifyAuthorizationRequest? {
        guard isEnabled, let clientID, let redirectURI else { return nil }
        return SpotifyAuthorizationRequest(clientID: clientID, redirectURI: redirectURI, scopes: scopes)
    }
}

public extension SpotifyConfiguration {
    /**
     * For a 403 on GET /playlists/{id}/items: Spotify only serves the contents of
     * playlists the user owns or collaborates on.
     */
    static func playlistNotReadableMessage(name: String?) -> String {
        let subject = name.map { "“\($0)”" } ?? "this playlist"
        return "Spotify only shares the songs of playlists you own or collaborate on, so OpenTune can't read \(subject). Copy its songs into a playlist of your own in Spotify, or import your Spotify data export."
    }

    /** `.privateOrInaccessible` from a playlist read becomes the clearer ownership message. */
    static func mapPlaylistReadError(_ error: Error, name: String?) -> Error {
        if case TransferError.privateOrInaccessible = error {
            return TransferError.providerUnavailable(provider: .spotify, reason: playlistNotReadableMessage(name: name))
        }
        return error
    }
}
