import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/** The signed-in Spotify user, as far as GET /me says without extra scopes. */
struct SpotifyUser: Hashable, Sendable {
    var id: String
    var displayName: String?
}

/**
 * Signs a user in to Spotify (Authorization Code with PKCE, no client secret), keeps the
 * tokens in the credential store, and refreshes the access token when it is about to expire —
 * one refresh at a time, shared by concurrent callers.
 *
 * Spotify documents no token revocation endpoint: `signOut()` forgets the tokens on this
 * device, and users remove the app's access at https://www.spotify.com/account/apps/.
 * Tokens and authorization codes never appear in thrown errors or descriptions.
 */
public actor SpotifyAuthenticator: OpenShareAuthenticationProvider {
    public nonisolated let provider: OpenShareProviderID = .spotify

    /** Where users remove this app's access to their Spotify account. */
    public static let manageAccessURLString = SpotifyEndpoints.manageAppsURLString

    private let configuration: OpenShareSpotifyConfiguration
    private let store: any OpenShareCredentialStore
    /** Token endpoint requests are never retried: an authorization code works once. */
    private let accounts: OpenShareHTTPClient
    private let api: OpenShareHTTPClient
    private let leeway: TimeInterval
    private let now: @Sendable () -> Date

    private var loaded = false
    private var token: SpotifyToken?
    private var accountName: String?
    private var forceRefresh = false
    private var refreshTask: Task<SpotifyToken, any Error>?

    init(
        configuration: OpenShareSpotifyConfiguration, store: any OpenShareCredentialStore, session: URLSession,
        api: OpenShareHTTPClient, leeway: TimeInterval = 60, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.store = store
        self.accounts = OpenShareHTTPClient(session: session, retry: .none, maxConcurrentRequests: 1)
        self.api = api
        self.leeway = leeway
        self.now = now
    }

    /** Credential store keys, namespaced by client id so two Spotify apps never share tokens. */
    nonisolated var tokenKey: String { "spotify.token.\(configuration.clientID)" }
    nonisolated var accountKey: String { "spotify.account.\(configuration.clientID)" }

    // MARK: OpenShareAuthenticationProvider

    public func status() async -> OpenShareAuthorizationStatus {
        guard configuration.isValid else { return .unavailable(reason: SpotifyMessages.notConfigured) }
        load()
        return token == nil ? .notAuthorized : .authorized(account: accountName)
    }

    /**
     * Runs the sign-in: opens Spotify's authorization page through [context], validates the
     * callback (redirect URI and `state`), exchanges the code for tokens and stores them.
     * An account that a development-mode Spotify app hasn't allowlisted is signed out again and
     * reported as `OpenShareError.providerUnavailable`.
     */
    public func authorize(using context: any OpenShareAuthorizationContext) async throws {
        guard configuration.isValid else {
            throw OpenShareError.providerUnavailable(provider: .spotify, reason: SpotifyMessages.notConfigured)
        }
        let request = SpotifyAuthorizationRequest(configuration: configuration)
        guard let url = request.url else {
            throw OpenShareError.providerUnavailable(provider: .spotify, reason: SpotifyMessages.couldNotStart)
        }
        let callback: URL
        do {
            callback = try await context.authenticate(at: url, callbackURL: configuration.redirectURI)
        } catch let error as OpenShareError {
            throw error == .cancelled ? OpenShareError.authorizationCancelled : error
        } catch {
            if OpenShareTransport.isCancellation(error) { throw OpenShareError.authorizationCancelled }
            // The underlying error isn't quoted: it can carry the callback URL.
            throw OpenShareError.providerUnavailable(provider: .spotify, reason: SpotifyMessages.couldNotStart)
        }
        let code: String
        do {
            code = try request.authorizationCode(from: callback)
        } catch {
            throw error.openShareError
        }
        guard let exchange = SpotifyTokenRequest.authorizationCode(
            code: code, redirectURI: request.redirectURI, clientID: request.clientID, codeVerifier: request.codeVerifier
        ) else {
            throw OpenShareError.providerUnavailable(provider: .spotify, reason: SpotifyMessages.couldNotStart)
        }
        let fresh: SpotifyToken
        do {
            fresh = try await requestToken(exchange, previous: nil)
        } catch OpenShareError.authorizationRequired {
            // invalid_grant on the exchange: the code expired or was already used.
            throw OpenShareError.providerUnavailable(provider: .spotify, reason: SpotifyMessages.incompleteSignIn)
        }
        try setToken(fresh)

        do {
            let user = try await currentUser()
            setAccountName(user.displayName ?? user.id)
        } catch let error as OpenShareError {
            // A development-mode app answers 403 for accounts that aren't on its allowlist.
            if case .providerUnavailable = error {
                await signOut()
                throw error
            }
            // Other profile failures (offline, rate limit) leave the sign-in in place.
        } catch {
            if OpenShareTransport.isCancellation(error) { throw error }
        }
    }

    /**
     * Forgets the stored tokens. Spotify has no revocation endpoint; the user removes the
     * app's access at spotify.com/account/apps.
     */
    public func signOut() async {
        refreshTask?.cancel()
        refreshTask = nil
        forceRefresh = false
        loaded = true
        token = nil
        accountName = nil
        try? store.setData(nil, forKey: tokenKey)
        try? store.setData(nil, forKey: accountKey)
    }

    // MARK: Tokens

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let data = try? store.data(forKey: tokenKey) {
            token = try? JSONDecoder().decode(SpotifyToken.self, from: data)
        }
        if token != nil, let data = try? store.data(forKey: accountKey) {
            accountName = OpenShareProviderText.clean(String(data: data, encoding: .utf8))
        }
    }

    private func setToken(_ newToken: SpotifyToken) throws {
        refreshTask?.cancel()
        refreshTask = nil
        forceRefresh = false
        loaded = true
        accountName = nil
        do {
            try store.setData(nil, forKey: accountKey)
            try store.setData(try JSONEncoder().encode(newToken), forKey: tokenKey)
        } catch {
            token = nil
            throw OpenShareError.storage("The Spotify sign-in couldn't be saved on this device.")
        }
        token = newToken
    }

    private func setAccountName(_ name: String) {
        accountName = name
        try? store.setData(Data(name.utf8), forKey: accountKey)
    }

    /** Marks the access token as rejected (HTTP 401) so the next call refreshes it. */
    func invalidateAccessToken() {
        if token != nil { forceRefresh = true }
    }

    /** A usable access token, refreshed first when it expires within the leeway (60 s). */
    func validAccessToken() async throws -> String {
        guard configuration.isValid else {
            throw OpenShareError.providerUnavailable(provider: .spotify, reason: SpotifyMessages.notConfigured)
        }
        load()
        guard let current = token else { throw OpenShareError.authorizationRequired(provider: .spotify) }
        if !forceRefresh, !current.isExpired(leeway: leeway, now: now()) { return current.accessToken }
        if let refreshTask { return try await refreshTask.value.accessToken }

        let task = Task<SpotifyToken, any Error> { try await self.refresh(current) }
        refreshTask = task
        do {
            let fresh = try await task.value
            if refreshTask == task {
                refreshTask = nil
                forceRefresh = false
                token = fresh
                if let data = try? JSONEncoder().encode(fresh) { try? store.setData(data, forKey: tokenKey) }
            }
            return fresh.accessToken
        } catch {
            if refreshTask == task {
                refreshTask = nil
                if case OpenShareError.authorizationRequired = error {
                    // The refresh token is expired or revoked (invalid_grant): the user must sign in again.
                    await signOut()
                }
            }
            throw error
        }
    }

    private nonisolated func refresh(_ token: SpotifyToken) async throws -> SpotifyToken {
        guard let refreshToken = token.refreshToken, !refreshToken.isEmpty,
              let request = SpotifyTokenRequest.refresh(refreshToken: refreshToken, clientID: configuration.clientID) else {
            throw OpenShareError.authorizationRequired(provider: .spotify)
        }
        return try await requestToken(request, previous: token)
    }

    private nonisolated func requestToken(_ request: URLRequest, previous: SpotifyToken?) async throws -> SpotifyToken {
        let result = try await accounts.send(request, allowedHosts: [SpotifyEndpoints.accountsHost])
        guard (200..<300).contains(result.response.statusCode) else {
            throw SpotifyTokenRequest.error(status: result.response.statusCode, data: result.data)
        }
        return try SpotifyTokenRequest.parseToken(result.data, previous: previous, now: now())
    }

    // MARK: Authorized requests

    /**
     * GET [url] on the Web API with the user's token. A 401 triggers exactly one refresh and
     * retry; a second 401 means the user must sign in again. Other statuses are returned.
     * The token is only ever sent to `api.spotify.com` (enforced by the HTTP client's host allow-list).
     */
    func authorizedGET(_ url: URL) async throws -> (data: Data, response: HTTPURLResponse) {
        var refreshedAfter401 = false
        while true {
            let accessToken = try await validAccessToken()
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpShouldHandleCookies = false
            request.timeoutInterval = 30
            let result = try await api.send(request, allowedHosts: [SpotifyEndpoints.apiHost])
            guard result.response.statusCode == 401 else { return result }
            guard !refreshedAfter401 else { throw OpenShareError.authorizationRequired(provider: .spotify) }
            refreshedAfter401 = true
            invalidateAccessToken()
        }
    }

    /** GET /me: `id` and `display_name` (no extra scopes needed). */
    func currentUser() async throws -> SpotifyUser {
        guard let url = URL(string: SpotifyEndpoints.apiBaseURLString + "/me") else {
            throw OpenShareError.network("Spotify's address couldn't be formed.")
        }
        let result = try await authorizedGET(url)
        let data = try SpotifyWebAPI.checked(result, notFoundSubject: "Your Spotify profile", forbiddenSubject: "Your Spotify profile")
        guard let dto = try? JSONDecoder().decode(SpotifyDTO.User.self, from: data), let id = dto.id ?? dto.account_id, !id.isEmpty else {
            throw OpenShareError.network("Spotify sent a profile that couldn't be read.")
        }
        return SpotifyUser(id: id, displayName: OpenShareProviderText.clean(dto.display_name))
    }
}
