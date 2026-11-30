import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Spotify sign-in: Authorization Code with PKCE (no client secret), as described at
// https://developer.spotify.com/documentation/web-api/tutorials/code-pkce-flow and
// https://developer.spotify.com/documentation/web-api/tutorials/refreshing-tokens.
// See SpotifyWebAPI.swift for the full list of verified facts.

/** Why a sign-in callback was rejected. */
enum SpotifyCallbackError: Error, Hashable, Sendable {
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

    var openShareError: OpenShareError {
        switch self {
        case .accessDenied: return .authorizationDenied(provider: .spotify)
        case .missingState, .stateMismatch, .unexpectedRedirect:
            return .providerUnavailable(provider: .spotify, reason: SpotifyMessages.unverifiedCallback)
        case let .authorizationError(code):
            return .providerUnavailable(provider: .spotify, reason: "Spotify sign-in failed (\(SpotifyTokenRequest.safeErrorCode(code))). Please try again.")
        case .missingCode:
            return .providerUnavailable(provider: .spotify, reason: SpotifyMessages.incompleteSignIn)
        }
    }
}

/** One authorization attempt: the /authorize URL and the secrets needed to finish it. */
struct SpotifyAuthorizationRequest: Sendable, Hashable {
    let clientID: String
    let redirectURI: URL
    let scopes: [String]
    let codeVerifier: String
    let state: String

    init(
        clientID: String, redirectURI: URL, scopes: [String],
        codeVerifier: String = OpenSharePKCE.makeCodeVerifier(), state: String = OpenSharePKCE.makeState()
    ) {
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.scopes = scopes
        self.codeVerifier = codeVerifier
        self.state = state
    }

    init(configuration: OpenShareSpotifyConfiguration) {
        self.init(clientID: configuration.clientID, redirectURI: configuration.redirectURI, scopes: configuration.scopes)
    }

    var codeChallenge: String { OpenSharePKCE.codeChallenge(for: codeVerifier) }

    /** GET https://accounts.spotify.com/authorize?… ; nil only if the URL can't be formed. */
    var url: URL? {
        let items: [(String, String)] = [
            ("client_id", clientID),
            ("response_type", "code"),
            ("redirect_uri", redirectURI.absoluteString),
            ("code_challenge_method", "S256"),
            ("code_challenge", codeChallenge),
            ("state", state),
            ("scope", scopes.joined(separator: " ")),
        ]
        let query = items.map { "\(SpotifyForm.encode($0.0))=\(SpotifyForm.encode($0.1))" }.joined(separator: "&")
        return URL(string: SpotifyEndpoints.authorizeURLString + "?" + query)
    }

    /**
     * The authorization code from the redirect, after checking it reached the
     * configured redirect URI and carries our `state` (compared in constant time).
     */
    func authorizationCode(from callback: URL) throws(SpotifyCallbackError) -> String {
        guard Self.matchesRedirect(callback, redirectURI) else { throw .unexpectedRedirect }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }
        guard let returnedState = value("state"), !returnedState.isEmpty else { throw .missingState }
        guard OpenSharePKCE.constantTimeEquals(returnedState, state) else { throw .stateMismatch }
        if let error = value("error") {
            throw error == "access_denied" ? .accessDenied : .authorizationError(error)
        }
        guard let code = value("code"), !code.isEmpty else { throw .missingCode }
        return code
    }

    static func matchesRedirect(_ callback: URL, _ redirect: URL) -> Bool {
        callback.scheme?.lowercased() == redirect.scheme?.lowercased()
            && (callback.host ?? "").lowercased() == (redirect.host ?? "").lowercased()
            && callback.port == redirect.port
            && callback.user == nil && callback.password == nil
            && normalizedPath(callback) == normalizedPath(redirect)
    }

    private static func normalizedPath(_ url: URL) -> String {
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? ""
        return path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}

extension SpotifyAuthorizationRequest: CustomStringConvertible, CustomDebugStringConvertible {
    /** Never prints the verifier or the state. */
    var description: String { "SpotifyAuthorizationRequest(scopes: \(scopes))" }
    var debugDescription: String { description }
}

/** application/x-www-form-urlencoded helpers. */
enum SpotifyForm {
    /** Only RFC 3986 unreserved ASCII stays literal; everything else (incl. space, +, &, =) is escaped. */
    private static let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    static func body(_ fields: [(String, String)]) -> Data {
        Data(fields.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&").utf8)
    }

    static func decode(_ body: Data) -> [String: String] {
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

/** An access token and what is needed to renew it. Kept only in the credential store. */
struct SpotifyToken: Codable, Hashable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
    var scopes: [String]
    var tokenType: String

    init(accessToken: String, refreshToken: String?, expiresAt: Date, scopes: [String], tokenType: String = "Bearer") {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scopes = scopes
        self.tokenType = tokenType
    }

    /** True when the token expires within [leeway] seconds of [now]. */
    func isExpired(leeway: TimeInterval = 60, now: Date = Date()) -> Bool {
        expiresAt.timeIntervalSince(now) <= leeway
    }
}

extension SpotifyToken: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /** Never prints secrets. */
    var description: String { "SpotifyToken(expiresAt: \(expiresAt), scopes: \(scopes), hasRefresh: \(refreshToken != nil))" }
    var debugDescription: String { description }
    /** Hides the stored properties from `dump` and string interpolation of containers. */
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

/** Builders and parsers for POST https://accounts.spotify.com/api/token (PKCE: client_id, no secret). */
enum SpotifyTokenRequest {
    static func authorizationCode(code: String, redirectURI: URL, clientID: String, codeVerifier: String) -> URLRequest? {
        make([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectURI.absoluteString),
            ("client_id", clientID),
            ("code_verifier", codeVerifier),
        ])
    }

    static func refresh(refreshToken: String, clientID: String) -> URLRequest? {
        make([
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", clientID),
        ])
    }

    private static func make(_ fields: [(String, String)]) -> URLRequest? {
        guard let url = URL(string: SpotifyEndpoints.tokenURLString) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = SpotifyForm.body(fields)
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        return request
    }

    struct Response: Decodable {
        let access_token: String
        let token_type: String?
        let scope: String?
        let expires_in: Double?
        let refresh_token: String?
    }

    struct ErrorResponse: Decodable {
        let error: String
    }

    /**
     * A token from a successful response. When a refresh returns no new refresh
     * token, [previous]'s is kept (Spotify: "continue using the existing token").
     */
    static func parseToken(_ data: Data, previous: SpotifyToken? = nil, now: Date = Date()) throws -> SpotifyToken {
        guard let response = try? JSONDecoder().decode(Response.self, from: data), !response.access_token.isEmpty else {
            throw OpenShareError.network("Spotify sent a sign-in response that couldn't be read.")
        }
        let refresh = (response.refresh_token?.isEmpty == false) ? response.refresh_token : previous?.refreshToken
        let scopes = response.scope.map { $0.split(separator: " ").map(String.init) } ?? previous?.scopes ?? []
        let lifetime = response.expires_in.flatMap { $0.isFinite ? $0 : nil } ?? 3600
        return SpotifyToken(
            accessToken: response.access_token,
            refreshToken: refresh,
            expiresAt: now.addingTimeInterval(min(max(0, lifetime), 86_400)),
            scopes: scopes,
            tokenType: response.token_type ?? "Bearer"
        )
    }

    /** Maps a failed token response; `invalid_grant` means the user must sign in again. Only the OAuth error code is quoted. */
    static func error(status: Int, data: Data) -> OpenShareError {
        let parsed = try? JSONDecoder().decode(ErrorResponse.self, from: data)
        switch parsed?.error {
        case "invalid_grant": return .authorizationRequired(provider: .spotify)
        case "invalid_client", "unauthorized_client":
            return .providerUnavailable(provider: .spotify, reason: SpotifyMessages.clientRejected)
        case let code?: return .network("Spotify sign-in failed (\(safeErrorCode(code))).")
        case nil: return .network("Spotify sign-in failed (HTTP \(status)).")
        }
    }

    /** An OAuth error code reduced to letters, digits and underscores, so nothing else from a response is echoed. */
    static func safeErrorCode(_ code: String) -> String {
        let cleaned = String(code.unicodeScalars.filter { OpenShareLinkSyntax.isASCIILetter($0) || OpenShareLinkSyntax.isASCIIDigit($0) || $0 == "_" }.prefix(40))
        return cleaned.isEmpty ? "unknown_error" : cleaned
    }
}
