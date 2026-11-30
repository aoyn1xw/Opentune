import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Spotify sign-in: Authorization Code with PKCE (no client secret), as described at
// https://developer.spotify.com/documentation/web-api/tutorials/code-pkce-flow and
// https://developer.spotify.com/documentation/web-api/tutorials/refreshing-tokens.
// See SpotifyWebAPI.swift for the full list of verified facts.

/** PKCE (RFC 7636) values: the code verifier, its S256 challenge and the OAuth `state`. */
public enum SpotifyPKCE {
    /** RFC 7636 §4.1 "unreserved" characters: ALPHA / DIGIT / "-" / "." / "_" / "~". */
    public static let unreservedCharacters: [Character] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    public static let verifierLengthRange = 43...128

    /** A high-entropy verifier of [length] (clamped to 43...128) unreserved characters. */
    public static func makeCodeVerifier(length: Int = 64) -> String {
        var rng = SystemRandomNumberGenerator()
        return makeCodeVerifier(length: length, using: &rng)
    }

    public static func makeCodeVerifier<R: RandomNumberGenerator>(length: Int = 64, using rng: inout R) -> String {
        let count = min(max(length, verifierLengthRange.lowerBound), verifierLengthRange.upperBound)
        var result = ""
        result.reserveCapacity(count)
        for _ in 0..<count {
            // `Int.random(in:using:)` is uniform (no modulo bias).
            result.append(unreservedCharacters[Int.random(in: 0..<unreservedCharacters.count, using: &rng)])
        }
        return result
    }

    /** True when [verifier] has a legal length and only unreserved characters. */
    public static func isValidCodeVerifier(_ verifier: String) -> Bool {
        verifierLengthRange.contains(verifier.count) && verifier.allSatisfy { unreservedCharacters.contains($0) }
    }

    /** BASE64URL(SHA256(ASCII(verifier))) without padding (RFC 7636 §4.2, method S256). */
    public static func codeChallenge(for verifier: String) -> String {
        base64URLEncoded(SpotifySHA256.hash(verifier))
    }

    /** An unguessable `state` value: 32 random bytes, base64url (43 characters). */
    public static func makeState() -> String {
        var rng = SystemRandomNumberGenerator()
        return makeState(using: &rng)
    }

    public static func makeState<R: RandomNumberGenerator>(using rng: inout R) -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in bytes.indices { bytes[i] = UInt8.random(in: .min ... .max, using: &rng) }
        return base64URLEncoded(bytes)
    }

    public static func base64URLEncoded(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /** Compares two strings in time that depends only on their lengths. */
    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8), b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for i in a.indices { difference |= a[i] ^ b[i] }
        return difference == 0
    }
}

/** Scopes OpenTune asks for; nothing that can modify the account. */
public enum SpotifyScope {
    /** Needed by GET /me/playlists to list the user's private playlists. */
    public static let playlistReadPrivate = "playlist-read-private"
    /** Needed by GET /me/playlists to include collaborative playlists. */
    public static let playlistReadCollaborative = "playlist-read-collaborative"
    /** Needed by GET /me/tracks (Liked Songs) and GET /me/albums (saved albums). */
    public static let userLibraryRead = "user-library-read"

    /**
     * The minimum set. `user-read-private` / `user-read-email` are deliberately not
     * requested: they only add country, product and email to GET /me, which OpenTune
     * doesn't use (display_name and id don't need them). No write scopes.
     */
    public static let minimum: [String] = [playlistReadPrivate, playlistReadCollaborative, userLibraryRead]
}

public enum SpotifyEndpoints {
    public static let authorize = URL(string: "https://accounts.spotify.com/authorize")!
    public static let token = URL(string: "https://accounts.spotify.com/api/token")!
    public static let apiBase = URL(string: "https://api.spotify.com/v1")!
    public static let apiHost = "api.spotify.com"
    /** Where users can remove OpenTune's access (Spotify has no token revocation endpoint). */
    public static let manageAppsURL = URL(string: "https://www.spotify.com/account/apps/")!
}

/** Why a sign-in callback was rejected. */
public enum SpotifyCallbackError: Error, Hashable, Sendable {
    /** The callback didn't go to the configured redirect URI. */
    case unexpectedRedirect
    /** No `state` came back: possibly a forged callback. */
    case missingState
    /** The `state` didn't match the one sent: possibly a forged callback. */
    case stateMismatch
    /** The user declined (`error=access_denied`). */
    case accessDenied
    /** Any other `error` value Spotify returned. */
    case authorizationError(String)
    /** No `code` came back. */
    case missingCode

    public var transferError: TransferError {
        switch self {
        case .accessDenied: return .authorizationDenied(provider: .spotify)
        case .missingState, .stateMismatch, .unexpectedRedirect:
            return .providerUnavailable(provider: .spotify, reason: "Spotify sign-in couldn't be verified, so it was stopped for your safety. Please try again.")
        case let .authorizationError(code):
            return .providerUnavailable(provider: .spotify, reason: "Spotify sign-in failed (\(code)). Please try again.")
        case .missingCode:
            return .providerUnavailable(provider: .spotify, reason: "Spotify didn't finish signing you in. Please try again.")
        }
    }
}

/** One authorization attempt: the /authorize URL and the secrets needed to finish it. */
public struct SpotifyAuthorizationRequest: Sendable, Hashable {
    public let clientID: String
    public let redirectURI: URL
    public let scopes: [String]
    public let codeVerifier: String
    public let state: String

    public init(
        clientID: String, redirectURI: URL, scopes: [String] = SpotifyScope.minimum,
        codeVerifier: String = SpotifyPKCE.makeCodeVerifier(), state: String = SpotifyPKCE.makeState()
    ) {
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.scopes = scopes
        self.codeVerifier = codeVerifier
        self.state = state
    }

    public var codeChallenge: String { SpotifyPKCE.codeChallenge(for: codeVerifier) }

    /** GET https://accounts.spotify.com/authorize?... */
    public var url: URL {
        var components = URLComponents(url: SpotifyEndpoints.authorize, resolvingAgainstBaseURL: false)!
        let items: [URLQueryItem] = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
        ]
        components.percentEncodedQuery = items
            .map { "\(SpotifyForm.encode($0.name))=\(SpotifyForm.encode($0.value ?? ""))" }
            .joined(separator: "&")
        return components.url!
    }

    /**
     * The authorization code from the redirect, after checking it reached the
     * configured redirect URI and carries our `state` (compared in constant time).
     */
    public func authorizationCode(from callback: URL) throws(SpotifyCallbackError) -> String {
        guard Self.matchesRedirect(callback, redirectURI) else { throw .unexpectedRedirect }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }
        guard let returnedState = value("state"), !returnedState.isEmpty else { throw .missingState }
        guard SpotifyPKCE.constantTimeEquals(returnedState, state) else { throw .stateMismatch }
        if let error = value("error") {
            throw error == "access_denied" ? .accessDenied : .authorizationError(error)
        }
        guard let code = value("code"), !code.isEmpty else { throw .missingCode }
        return code
    }

    static func matchesRedirect(_ callback: URL, _ redirect: URL) -> Bool {
        callback.scheme?.lowercased() == redirect.scheme?.lowercased()
            && (callback.host ?? "").lowercased() == (redirect.host ?? "").lowercased()
            && normalizedPath(callback) == normalizedPath(redirect)
    }

    private static func normalizedPath(_ url: URL) -> String {
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? ""
        return path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}

/** application/x-www-form-urlencoded helpers. */
public enum SpotifyForm {
    /** Only RFC 3986 unreserved ASCII stays literal; everything else (incl. space, +, &, =) is escaped. */
    private static let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    public static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    public static func body(_ fields: [(String, String)]) -> Data {
        Data(fields.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&").utf8)
    }

    public static func decode(_ body: Data) -> [String: String] {
        guard let string = String(data: body, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for pair in string.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let value = parts.count > 1 ? (String(parts[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "") : ""
            result[key] = value
        }
        return result
    }
}

/** An access token and what is needed to renew it. Stored only in the Keychain. */
public struct SpotifyToken: Codable, Hashable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    public var scopes: [String]
    public var tokenType: String

    public init(accessToken: String, refreshToken: String?, expiresAt: Date, scopes: [String], tokenType: String = "Bearer") {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scopes = scopes
        self.tokenType = tokenType
    }

    /** True when the token expires within [leeway] seconds of [now]. */
    public func isExpired(leeway: TimeInterval = 60, now: Date = Date()) -> Bool {
        expiresAt.timeIntervalSince(now) <= leeway
    }

    public func hasScopes(_ required: [String]) -> Bool {
        Set(required).isSubset(of: Set(scopes))
    }
}

extension SpotifyToken: CustomStringConvertible, CustomDebugStringConvertible {
    /** Never prints secrets. */
    public var description: String { "SpotifyToken(expiresAt: \(expiresAt), scopes: \(scopes), hasRefresh: \(refreshToken != nil))" }
    public var debugDescription: String { description }
}

/** Builders and parsers for POST https://accounts.spotify.com/api/token (PKCE: client_id, no secret). */
public enum SpotifyTokenRequest {
    public static func authorizationCode(code: String, redirectURI: URL, clientID: String, codeVerifier: String) -> URLRequest {
        make([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectURI.absoluteString),
            ("client_id", clientID),
            ("code_verifier", codeVerifier),
        ])
    }

    public static func refresh(refreshToken: String, clientID: String) -> URLRequest {
        make([
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", clientID),
        ])
    }

    private static func make(_ fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: SpotifyEndpoints.token)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = SpotifyForm.body(fields)
        request.timeoutInterval = 30
        return request
    }

    struct Response: Decodable {
        let access_token: String
        let token_type: String?
        let scope: String?
        let expires_in: Double
        let refresh_token: String?
    }

    struct ErrorResponse: Decodable {
        let error: String
        let error_description: String?
    }

    /**
     * A token from a successful response. When a refresh returns no new refresh
     * token, [previous]'s is kept (Spotify: "continue using the existing token").
     */
    public static func parseToken(_ data: Data, previous: SpotifyToken? = nil, now: Date = Date()) throws -> SpotifyToken {
        guard let response = try? JSONDecoder().decode(Response.self, from: data), !response.access_token.isEmpty else {
            throw TransferError.network("Spotify sent a sign-in response OpenTune couldn't read.")
        }
        let refresh = (response.refresh_token?.isEmpty == false) ? response.refresh_token : previous?.refreshToken
        let scopes = response.scope.map { $0.split(separator: " ").map(String.init) } ?? previous?.scopes ?? []
        return SpotifyToken(
            accessToken: response.access_token,
            refreshToken: refresh,
            expiresAt: now.addingTimeInterval(max(0, response.expires_in)),
            scopes: scopes,
            tokenType: response.token_type ?? "Bearer"
        )
    }

    /** Maps a failed token response; `invalid_grant` means the user must sign in again. */
    public static func error(status: Int, data: Data, retryAfter: String? = nil) -> TransferError {
        let parsed = try? JSONDecoder().decode(ErrorResponse.self, from: data)
        if status == 429 {
            return .rateLimited(retryAfterSeconds: RetryPolicy.parseRetryAfter(retryAfter).map { Int($0.rounded(.up)) })
        }
        switch parsed?.error {
        case "invalid_grant": return .notAuthorized(provider: .spotify)
        case "invalid_client":
            return .providerUnavailable(provider: .spotify, reason: "This build's Spotify app settings were rejected by Spotify. Use your Spotify data export instead.")
        case let code?: return .network("Spotify sign-in failed (\(code)).")
        case nil: return .network("Spotify sign-in failed (HTTP \(status)).")
        }
    }
}

/** Performs token exchange and refresh. */
public struct SpotifyAuthClient: Sendable {
    public let clientID: String
    public let redirectURI: URL
    private let session: URLSession
    private let now: @Sendable () -> Date

    public init(clientID: String, redirectURI: URL, session: URLSession = .shared, now: @escaping @Sendable () -> Date = { Date() }) {
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.session = session
        self.now = now
    }

    public func exchange(code: String, codeVerifier: String) async throws -> SpotifyToken {
        let request = SpotifyTokenRequest.authorizationCode(code: code, redirectURI: redirectURI, clientID: clientID, codeVerifier: codeVerifier)
        return try await send(request, previous: nil)
    }

    public func refresh(_ token: SpotifyToken) async throws -> SpotifyToken {
        guard let refreshToken = token.refreshToken else { throw TransferError.notAuthorized(provider: .spotify) }
        return try await send(SpotifyTokenRequest.refresh(refreshToken: refreshToken, clientID: clientID), previous: token)
    }

    private func send(_ request: URLRequest, previous: SpotifyToken?) async throws -> SpotifyToken {
        try Task.checkCancellation()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw SpotifyWebAPI.mapTransportError(error)
        }
        guard let http = response as? HTTPURLResponse else { throw TransferError.network("Spotify didn't answer.") }
        guard (200..<300).contains(http.statusCode) else {
            throw SpotifyTokenRequest.error(status: http.statusCode, data: data, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
        }
        return try SpotifyTokenRequest.parseToken(data, previous: previous, now: now())
    }
}

/**
 * Holds the current token, refreshes it when it's about to expire (one refresh
 * at a time, shared by concurrent callers) and persists every change.
 */
public actor SpotifyTokenManager {
    public typealias Refresher = @Sendable (SpotifyToken) async throws -> SpotifyToken
    public typealias Persister = @Sendable (SpotifyToken?) async -> Void

    private var token: SpotifyToken?
    private var forceRefresh = false
    private var refreshTask: Task<SpotifyToken, Error>?
    private let refresher: Refresher
    private let persist: Persister
    private let leeway: TimeInterval
    private let now: @Sendable () -> Date

    public init(
        token: SpotifyToken?, leeway: TimeInterval = 60, now: @escaping @Sendable () -> Date = { Date() },
        refresher: @escaping Refresher, persist: @escaping Persister
    ) {
        self.token = token
        self.leeway = leeway
        self.now = now
        self.refresher = refresher
        self.persist = persist
    }

    public var currentToken: SpotifyToken? { token }
    public var isSignedIn: Bool { token != nil }

    public func setToken(_ newToken: SpotifyToken?) async {
        refreshTask?.cancel()
        refreshTask = nil
        forceRefresh = false
        token = newToken
        await persist(newToken)
    }

    /** Marks the access token as rejected (HTTP 401) so the next call refreshes it. */
    public func invalidateAccessToken() {
        if token != nil { forceRefresh = true }
    }

    /** A usable access token, refreshing first when needed. */
    public func validAccessToken() async throws -> String {
        guard let current = token else { throw TransferError.notAuthorized(provider: .spotify) }
        if !forceRefresh, !current.isExpired(leeway: leeway, now: now()) { return current.accessToken }
        if let refreshTask { return try await refreshTask.value.accessToken }

        let refresher = self.refresher
        let task = Task<SpotifyToken, Error> { try await refresher(current) }
        refreshTask = task
        do {
            let fresh = try await task.value
            if refreshTask == task {
                refreshTask = nil
                forceRefresh = false
                token = fresh
                await persist(fresh)
            }
            return fresh.accessToken
        } catch {
            if refreshTask == task { refreshTask = nil }
            if case TransferError.notAuthorized = error {
                // The refresh token is expired or revoked: the user must sign in again.
                token = nil
                forceRefresh = false
                await persist(nil)
            }
            throw error
        }
    }
}
