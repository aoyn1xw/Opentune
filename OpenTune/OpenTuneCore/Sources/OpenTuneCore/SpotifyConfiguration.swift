import Foundation

/**
 * How this build may use the Spotify Web API. Spotify puts every new app in
 * development mode (at most 5 allowlisted users, owner needs Premium); only
 * extended quota mode opens it to everyone.
 *
 * TEMPORARY SHIM (retirement of the old OpenTune Transfer stack, 2026-11-30):
 * the old stack's `SpotifyConfiguration` was deleted with it; this slimmed
 * version keeps only what `OpenShareCenter` still reads (`clientID`,
 * `redirectURI`, `isEnabled`). The provider-removal slice owns deleting this
 * file outright when it removes Spotify OAuth registration.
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

    public var clientID: String?
    public var redirectURI: URL?
    public var accessMode: SpotifyAccessMode

    /** Reads the `OTSpotify…` keys; an unexpanded `$(VAR)` counts as empty. */
    public init(infoDictionary: [String: Any]?) {
        func string(_ key: String) -> String? {
            guard let value = infoDictionary?[key] as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty || trimmed.hasPrefix("$(") ? nil : trimmed
        }
        let trimmedID = string(Self.clientIDKey)
        self.clientID = trimmedID
        self.redirectURI = string(Self.redirectURIKey).flatMap(URL.init(string:))
        self.accessMode = SpotifyAccessMode(configValue: string(Self.accessModeKey))
    }

    public var redirectKind: SpotifyRedirectKind { SpotifyRedirectKind(redirectURI) }

    /** Client id present, redirect receivable on device, and not disabled. */
    public var isEnabled: Bool {
        clientID != nil && redirectKind.isUsableOnDevice && accessMode != .disabled
    }
}
