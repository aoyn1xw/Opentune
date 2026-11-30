import Foundation

/**
 * The host application's Spotify settings.
 *
 * The client id belongs to the app developer's own Spotify app (a public identifier; the
 * SDK ships none). Sign-in is Authorization Code with PKCE, so there is never a client secret.
 * New Spotify apps start in development mode: only up to five allowlisted accounts can use
 * them until Spotify grants extended quota.
 */
public struct OpenShareSpotifyConfiguration: Sendable, Hashable {
    /** The app developer's Spotify client id. */
    public var clientID: String
    /** The redirect registered in the Spotify dashboard: a custom scheme (`myapp://spotify-auth`) or an https universal link. */
    public var redirectURI: URL
    /** OAuth scopes to request. */
    public var scopes: [String]

    /**
     * Read-only playlist access. `playlist-read-private` covers the user's private playlists,
     * `playlist-read-collaborative` collaborative ones. No write scopes, and no profile scopes
     * (`display_name` and `id` from GET /me need none).
     */
    public static let defaultScopes: [String] = ["playlist-read-private", "playlist-read-collaborative"]

    public init(clientID: String, redirectURI: URL, scopes: [String] = OpenShareSpotifyConfiguration.defaultScopes) {
        self.clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.redirectURI = redirectURI
        self.scopes = scopes
    }

    /**
     * True when sign-in can work: a client id of ASCII letters and digits, and a redirect the
     * app can receive (a custom scheme or https). Plain `http` redirects are rejected, including
     * the loopback addresses Spotify itself accepts, because an app can't receive them; so is `localhost`.
     */
    public var isValid: Bool {
        guard clientID.utf8.count <= 64, OpenShareLinkSyntax.isAlphanumeric(clientID) else { return false }
        return SpotifyRedirectKind(redirectURI).isUsable
    }
}

/** What kind of redirect URI is configured, and whether an app can receive it. */
enum SpotifyRedirectKind: Hashable, Sendable {
    /** e.g. `com.example.app://callback`. Spotify still accepts custom schemes. */
    case customScheme(String)
    /** An https redirect (universal link / `ASWebAuthenticationSession` https callback). */
    case https(host: String, path: String)
    /** `http://127.0.0.1` / `http://[::1]`: valid for Spotify, but an app can't receive it. */
    case loopback
    /** Rejected by Spotify (plain http to a non-loopback host, `localhost`) or malformed. */
    case invalid

    private static let unusableSchemes: Set<String> = ["file", "javascript", "data", "ftp", "about", "blob", "mailto", "tel"]

    init(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { self = .invalid; return }
        let host = (url.host ?? "").lowercased()
        switch scheme {
        case "https":
            self = host.isEmpty || host == "localhost" || url.user != nil || url.password != nil
                ? .invalid : .https(host: host, path: url.path.isEmpty ? "/" : url.path)
        case "http":
            self = (host == "127.0.0.1" || host == "::1" || host == "[::1]") ? .loopback : .invalid
        default:
            self = Self.unusableSchemes.contains(scheme) ? .invalid : .customScheme(scheme)
        }
    }

    var isUsable: Bool {
        switch self {
        case .customScheme, .https: return true
        case .loopback, .invalid: return false
        }
    }
}

/** Spotify's endpoints. */
enum SpotifyEndpoints {
    static let authorizeURLString = "https://accounts.spotify.com/authorize"
    static let tokenURLString = "https://accounts.spotify.com/api/token"
    static let accountsHost = "accounts.spotify.com"
    static let apiBaseURLString = "https://api.spotify.com/v1"
    static let apiHost = "api.spotify.com"
    /** Where users remove an app's access; Spotify documents no token revocation endpoint. */
    static let manageAppsURLString = "https://www.spotify.com/account/apps/"
}

/** User-facing explanations of Spotify's access restrictions. */
enum SpotifyMessages {
    static let alternative = "You can import a Spotify account data export or a playlist file instead."

    static let notConfigured = "Spotify sign-in isn't set up in this app. \(alternative)"

    /** A 403 that names the development-mode allowlist. */
    static let notAllowlisted = "This app's Spotify access is in development mode, and this Spotify account isn't on the app's allowlist, so Spotify refused the request. Ask the app's developer to add the account. \(alternative)"

    static let clientRejected = "Spotify rejected this app's Spotify settings. \(alternative)"

    static let unverifiedCallback = "Spotify sign-in couldn't be verified, so it was stopped for your safety. Please try again."

    static let incompleteSignIn = "Spotify didn't finish signing you in. Please try again."

    static let couldNotStart = "Spotify sign-in couldn't start. Please try again."

    /** `OpenShareError.privateOrInaccessible` subject for a 403 that isn't about the allowlist. */
    static let playlistSubject = "This Spotify playlist"

    /**
     * `OpenShareError.notFound` subject for a 404. Spotify also answers 404 for some editorial and
     * algorithmic playlists that the Web API no longer serves to third-party apps, so a public
     * link that opens in Spotify can still be "not found" here.
     */
    static let playlistNotFoundSubject = "This Spotify playlist (playlists made by Spotify may not be available to third-party apps; \(alternativeLowercased))"

    private static let alternativeLowercased = "you can import a Spotify account data export or a playlist file instead"
}
