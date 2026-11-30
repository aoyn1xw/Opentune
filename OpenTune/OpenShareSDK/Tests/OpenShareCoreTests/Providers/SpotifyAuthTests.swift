import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OpenShareCore

final class SpotifyAuthTests: XCTestCase {
    override func setUp() {
        super.setUp()
        ProvidersStubURLProtocol.reset()
    }

    override func tearDown() {
        ProvidersStubURLProtocol.reset()
        super.tearDown()
    }

    private func request(state: String = "state-value-123", verifier: String = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") -> SpotifyAuthorizationRequest {
        SpotifyAuthorizationRequest(
            clientID: SpotifyFixtures.clientID, redirectURI: SpotifyFixtures.redirect,
            scopes: OpenShareSpotifyConfiguration.defaultScopes, codeVerifier: verifier, state: state
        )
    }

    // MARK: Configuration

    func testConfigurationValidity() {
        func config(_ id: String, _ redirect: String) -> OpenShareSpotifyConfiguration {
            OpenShareSpotifyConfiguration(clientID: id, redirectURI: URL(string: redirect)!)
        }
        XCTAssertTrue(config("testclientid123", "myapp://spotify-auth").isValid)
        XCTAssertTrue(config("  testclientid123\n", "com.example.app://callback").isValid)
        XCTAssertTrue(config("testclientid123", "https://example.org/spotify/callback").isValid)
        XCTAssertFalse(config("", "myapp://spotify-auth").isValid)
        XCTAssertFalse(config("   ", "myapp://spotify-auth").isValid)
        XCTAssertFalse(config("test-client", "myapp://spotify-auth").isValid)
        XCTAssertFalse(config("test client", "myapp://spotify-auth").isValid)
        XCTAssertFalse(config("$(SPOTIFY_CLIENT_ID)", "myapp://spotify-auth").isValid)
        XCTAssertFalse(config("testclientid123", "http://example.org/callback").isValid)
        XCTAssertFalse(config("testclientid123", "http://127.0.0.1:8080/callback").isValid)
        XCTAssertFalse(config("testclientid123", "http://localhost/callback").isValid)
        XCTAssertFalse(config("testclientid123", "https://localhost/callback").isValid)
        XCTAssertFalse(config("testclientid123", "javascript:alert(1)").isValid)
        XCTAssertFalse(config("testclientid123", "file:///tmp/callback").isValid)
        XCTAssertFalse(config("testclientid123", "callback").isValid)
        XCTAssertEqual(OpenShareSpotifyConfiguration.defaultScopes, ["playlist-read-private", "playlist-read-collaborative"])
        XCTAssertEqual(SpotifyFixtures.configuration.scopes, OpenShareSpotifyConfiguration.defaultScopes)
    }

    // MARK: Authorization request

    func testAuthorizationURLContents() throws {
        let url = try XCTUnwrap(request().url)
        XCTAssertTrue(url.absoluteString.hasPrefix("https://accounts.spotify.com/authorize?"))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(items.count, 7)
        XCTAssertEqual(query["response_type"], "code")
        XCTAssertEqual(query["client_id"], "testclientid123")
        XCTAssertEqual(query["redirect_uri"], "myapp://spotify-auth")
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertEqual(query["code_challenge"], "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertEqual(query["state"], "state-value-123")
        XCTAssertEqual(query["scope"], "playlist-read-private playlist-read-collaborative")
        XCTAssertNil(query["client_secret"])
        XCTAssertFalse(url.absoluteString.contains("dBjftJeZ4CVP"), "The verifier must never be in the authorization URL")
        XCTAssertTrue(url.absoluteString.contains("redirect_uri=myapp%3A%2F%2Fspotify-auth"))
        XCTAssertTrue(url.absoluteString.contains("scope=playlist-read-private%20playlist-read-collaborative"))
    }

    func testEachRequestGetsFreshSecrets() {
        let first = SpotifyAuthorizationRequest(configuration: SpotifyFixtures.configuration)
        let second = SpotifyAuthorizationRequest(configuration: SpotifyFixtures.configuration)
        XCTAssertNotEqual(first.state, second.state)
        XCTAssertNotEqual(first.codeVerifier, second.codeVerifier)
        XCTAssertTrue(OpenSharePKCE.isValidCodeVerifier(first.codeVerifier))
        XCTAssertFalse("\(first)".contains(first.state))
        XCTAssertFalse("\(first)".contains(first.codeVerifier))
        XCTAssertFalse(String(reflecting: first).contains(first.codeVerifier))
    }

    // MARK: Callback validation

    func testCallbackWithMatchingStateYieldsTheCode() throws {
        let code = try request().authorizationCode(from: URL(string: "myapp://spotify-auth?code=abc123&state=state-value-123")!)
        XCTAssertEqual(code, "abc123")
        XCTAssertEqual(try request().authorizationCode(from: URL(string: "MYAPP://spotify-auth/?state=state-value-123&code=abc")!), "abc")
    }

    func testCallbackStateMismatchIsRejected() {
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "myapp://spotify-auth?code=abc123&state=other")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .stateMismatch)
        }
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "myapp://spotify-auth?code=abc123")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .missingState)
        }
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "myapp://spotify-auth?code=abc123&state=")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .missingState)
        }
        // A forged "access_denied" without our state isn't trusted either.
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "myapp://spotify-auth?error=access_denied&state=forged")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .stateMismatch)
        }
        guard case .providerUnavailable(.spotify, _) = SpotifyCallbackError.stateMismatch.openShareError else {
            return XCTFail("A state mismatch must stop the sign-in")
        }
    }

    func testCallbackAccessDenied() {
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "myapp://spotify-auth?error=access_denied&state=state-value-123")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .accessDenied)
        }
        XCTAssertEqual(SpotifyCallbackError.accessDenied.openShareError, .authorizationDenied(provider: .spotify))
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "myapp://spotify-auth?error=server_error&state=state-value-123")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .authorizationError("server_error"))
        }
    }

    func testCallbackMissingCode() {
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "myapp://spotify-auth?state=state-value-123")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .missingCode)
        }
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "myapp://spotify-auth?code=&state=state-value-123")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .missingCode)
        }
    }

    func testCallbackToAnotherRedirectIsRejected() {
        for raw in [
            "otherapp://spotify-auth?code=abc&state=state-value-123",
            "myapp://other-host?code=abc&state=state-value-123",
            "myapp://spotify-auth/extra?code=abc&state=state-value-123",
            "https://spotify-auth/?code=abc&state=state-value-123",
            "myapp://user@spotify-auth?code=abc&state=state-value-123",
        ] {
            XCTAssertThrowsError(try request().authorizationCode(from: URL(string: raw)!), raw) {
                XCTAssertEqual($0 as? SpotifyCallbackError, .unexpectedRedirect)
            }
        }
        let https = SpotifyAuthorizationRequest(
            clientID: "testclientid123", redirectURI: URL(string: "https://example.org/spotify/callback")!,
            scopes: [], codeVerifier: String(repeating: "a", count: 43), state: "s1"
        )
        XCTAssertEqual(try https.authorizationCode(from: URL(string: "https://example.org/spotify/callback?code=c&state=s1")!), "c")
        XCTAssertThrowsError(try https.authorizationCode(from: URL(string: "https://example.org.evil.example/spotify/callback?code=c&state=s1")!))
        XCTAssertThrowsError(try https.authorizationCode(from: URL(string: "https://example.org:8443/spotify/callback?code=c&state=s1")!))
        XCTAssertThrowsError(try https.authorizationCode(from: URL(string: "http://example.org/spotify/callback?code=c&state=s1")!))
    }

    // MARK: Token requests

    func testTokenRequestsCarryNoClientSecret() throws {
        let exchange = try XCTUnwrap(SpotifyTokenRequest.authorizationCode(
            code: "the code/+&=", redirectURI: SpotifyFixtures.redirect, clientID: "testclientid123", codeVerifier: "verifier~1"
        ))
        XCTAssertEqual(exchange.url?.absoluteString, "https://accounts.spotify.com/api/token")
        XCTAssertEqual(exchange.httpMethod, "POST")
        XCTAssertEqual(exchange.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        XCTAssertNil(exchange.value(forHTTPHeaderField: "Authorization"))
        XCTAssertLessThanOrEqual(exchange.timeoutInterval, 30)
        let fields = SpotifyForm.decode(try XCTUnwrap(exchange.httpBody))
        XCTAssertEqual(fields, [
            "grant_type": "authorization_code", "code": "the code/+&=", "redirect_uri": "myapp://spotify-auth",
            "client_id": "testclientid123", "code_verifier": "verifier~1",
        ])
        XCTAssertEqual(
            String(data: try XCTUnwrap(exchange.httpBody), encoding: .utf8),
            "grant_type=authorization_code&code=the%20code%2F%2B%26%3D&redirect_uri=myapp%3A%2F%2Fspotify-auth&client_id=testclientid123&code_verifier=verifier~1"
        )

        let refresh = try XCTUnwrap(SpotifyTokenRequest.refresh(refreshToken: "r1", clientID: "testclientid123"))
        XCTAssertEqual(SpotifyForm.decode(try XCTUnwrap(refresh.httpBody)), ["grant_type": "refresh_token", "refresh_token": "r1", "client_id": "testclientid123"])
    }

    func testTokenParsing() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let token = try SpotifyTokenRequest.parseToken(Data(SpotifyFixtures.tokenJSON().utf8), now: now)
        XCTAssertEqual(token.accessToken, SpotifyFixtures.newAccessToken)
        XCTAssertEqual(token.refreshToken, "refresh-token-value-2")
        XCTAssertEqual(token.expiresAt, now.addingTimeInterval(3_600))
        XCTAssertEqual(token.scopes, ["playlist-read-private", "playlist-read-collaborative"])
        XCTAssertFalse(token.isExpired(now: now))
        XCTAssertTrue(token.isExpired(leeway: 60, now: now.addingTimeInterval(3_541)))
        XCTAssertFalse(token.isExpired(leeway: 60, now: now.addingTimeInterval(3_539)))

        // A refresh response without a refresh token keeps the existing one.
        let refreshed = try SpotifyTokenRequest.parseToken(Data(SpotifyFixtures.tokenJSON(access: "a2", refresh: nil).utf8), previous: token, now: now)
        XCTAssertEqual(refreshed.accessToken, "a2")
        XCTAssertEqual(refreshed.refreshToken, "refresh-token-value-2")

        XCTAssertThrowsError(try SpotifyTokenRequest.parseToken(Data("<html>".utf8)))
        XCTAssertThrowsError(try SpotifyTokenRequest.parseToken(Data(#"{"access_token":""}"#.utf8)))
    }

    func testTokenErrorMapping() {
        XCTAssertEqual(SpotifyTokenRequest.error(status: 400, data: Data(#"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#.utf8)), .authorizationRequired(provider: .spotify))
        guard case .providerUnavailable(.spotify, _) = SpotifyTokenRequest.error(status: 400, data: Data(#"{"error":"invalid_client"}"#.utf8)) else {
            return XCTFail("invalid_client means the app's settings are wrong")
        }
        XCTAssertEqual(SpotifyTokenRequest.error(status: 500, data: Data()), .network("Spotify sign-in failed (HTTP 500)."))
        let odd = SpotifyTokenRequest.error(status: 400, data: Data(#"{"error":"weird <b>code</b> \#(SpotifyFixtures.refreshToken)"}"#.utf8))
        SpotifyFixtures.assertNoSecrets(in: odd)
    }

    func testTokenDescriptionsHideSecrets() throws {
        let token = SpotifyToken(accessToken: SpotifyFixtures.oldAccessToken, refreshToken: SpotifyFixtures.refreshToken, expiresAt: Date(), scopes: ["a"])
        var dumped = ""
        dump(token, to: &dumped)
        for text in ["\(token)", String(describing: token), String(reflecting: token), "\([token])", "\(Optional(token) as Any)", dumped] {
            XCTAssertFalse(text.contains(SpotifyFixtures.oldAccessToken), text)
            XCTAssertFalse(text.contains(SpotifyFixtures.refreshToken), text)
        }
    }

    // MARK: Sign-in flow

    func testAuthorizeExchangesTheCodeAndStoresTheToken() async throws {
        let store = OpenShareInMemoryCredentialStore()
        let provider = SpotifyFixtures.provider(store: store)
        let authenticator = try XCTUnwrap(provider.authenticator)
        let before = await authenticator.status()
        XCTAssertEqual(before, .notAuthorized)

        ProvidersStubURLProtocol.install { request in
            if SpotifyFixtures.isToken(request) { return .json(SpotifyFixtures.tokenJSON()) }
            if request.url?.absoluteString == "https://api.spotify.com/v1/me" {
                return .json(#"{"id":"user123","display_name":" Test  User "}"#)
            }
            return .json("{}", status: 500)
        }
        let context = StubAuthorizationContext { _, state in
            URL(string: "myapp://spotify-auth?code=\(SpotifyFixtures.authorizationCode)&state=\(state)")!
        }
        try await authenticator.authorize(using: context)

        // The sign-in page was opened with the configured redirect and a PKCE challenge.
        XCTAssertEqual(context.opened.value.count, 1)
        XCTAssertEqual(context.opened.value.first?.callback, SpotifyFixtures.redirect)
        let query = context.authorizationQuery
        XCTAssertEqual(query["client_id"], SpotifyFixtures.clientID)
        XCTAssertEqual(query["code_challenge_method"], "S256")

        // The exchange: form-encoded, PKCE verifier matching the challenge, no client secret.
        let tokenRequests = ProvidersStubURLProtocol.requests.filter(SpotifyFixtures.isToken)
        XCTAssertEqual(tokenRequests.count, 1)
        let exchange = try XCTUnwrap(tokenRequests.first)
        XCTAssertEqual(exchange.httpMethod, "POST")
        XCTAssertNil(exchange.value(forHTTPHeaderField: "Authorization"))
        let form = SpotifyForm.decode(try XCTUnwrap(exchange.httpBody))
        XCTAssertEqual(form["grant_type"], "authorization_code")
        XCTAssertEqual(form["code"], SpotifyFixtures.authorizationCode)
        XCTAssertEqual(form["redirect_uri"], "myapp://spotify-auth")
        XCTAssertEqual(form["client_id"], SpotifyFixtures.clientID)
        XCTAssertNil(form["client_secret"])
        let verifier = try XCTUnwrap(form["code_verifier"])
        XCTAssertTrue(OpenSharePKCE.isValidCodeVerifier(verifier))
        XCTAssertEqual(OpenSharePKCE.codeChallenge(for: verifier), query["code_challenge"])

        // The profile request used the new token, on the API host only.
        let me = try XCTUnwrap(ProvidersStubURLProtocol.requests.first { $0.url?.path == "/v1/me" })
        XCTAssertEqual(me.value(forHTTPHeaderField: "Authorization"), "Bearer \(SpotifyFixtures.newAccessToken)")

        // Stored under a key namespaced by client id, as JSON.
        let stored = try XCTUnwrap(try store.data(forKey: "spotify.token.testclientid123"))
        let token = try JSONDecoder().decode(SpotifyToken.self, from: stored)
        XCTAssertEqual(token.accessToken, SpotifyFixtures.newAccessToken)
        XCTAssertEqual(token.refreshToken, "refresh-token-value-2")
        let after = await authenticator.status()
        XCTAssertEqual(after, .authorized(account: "Test User"))

        // A new provider over the same store is signed in; another client id is not.
        let again = SpotifyFixtures.provider(store: store)
        let againStatus = await again.authorizationStatus()
        XCTAssertEqual(againStatus, .authorized(account: "Test User"))
        let other = SpotifyFixtures.provider(store: store, configuration: OpenShareSpotifyConfiguration(clientID: "otherclientid456", redirectURI: SpotifyFixtures.redirect))
        let otherStatus = await other.authorizationStatus()
        XCTAssertEqual(otherStatus, .notAuthorized)

        await authenticator.signOut()
        XCTAssertNil(try store.data(forKey: "spotify.token.testclientid123"))
        XCTAssertNil(try store.data(forKey: "spotify.account.testclientid123"))
        let signedOut = await authenticator.status()
        XCTAssertEqual(signedOut, .notAuthorized)
    }

    func testAuthorizeDeniedByTheUser() async throws {
        let store = OpenShareInMemoryCredentialStore()
        let authenticator = try XCTUnwrap(SpotifyFixtures.provider(store: store).authenticator)
        ProvidersStubURLProtocol.install { _ in .json("{}", status: 500) }
        let context = StubAuthorizationContext { _, state in URL(string: "myapp://spotify-auth?error=access_denied&state=\(state)")! }
        let error = await providersAssertThrows(try await authenticator.authorize(using: context))
        XCTAssertEqual(error, .authorizationDenied(provider: .spotify))
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 0)
        XCTAssertNil(try store.data(forKey: SpotifyFixtures.tokenKey))
    }

    func testAuthorizeRejectsForgedCallbacksBeforeAnyTokenRequest() async throws {
        let store = OpenShareInMemoryCredentialStore()
        let authenticator = try XCTUnwrap(SpotifyFixtures.provider(store: store).authenticator)
        ProvidersStubURLProtocol.install { _ in .json(SpotifyFixtures.tokenJSON()) }
        let callbacks = [
            "myapp://spotify-auth?code=\(SpotifyFixtures.authorizationCode)&state=attacker-state",
            "myapp://spotify-auth?code=\(SpotifyFixtures.authorizationCode)",
            "evilapp://spotify-auth?code=\(SpotifyFixtures.authorizationCode)&state=STATE",
            "myapp://spotify-auth?state=STATE",
        ]
        for raw in callbacks {
            let context = StubAuthorizationContext { _, state in URL(string: raw.replacingOccurrences(of: "STATE", with: state))! }
            let error = await providersAssertThrows(try await authenticator.authorize(using: context))
            guard case .providerUnavailable(.spotify, _)? = error else { return XCTFail("Expected .providerUnavailable for \(raw)") }
            if let error { SpotifyFixtures.assertNoSecrets(in: error) }
        }
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 0)
        XCTAssertNil(try store.data(forKey: SpotifyFixtures.tokenKey))
    }

    func testAuthorizeCancelled() async throws {
        let authenticator = try XCTUnwrap(SpotifyFixtures.provider(store: OpenShareInMemoryCredentialStore()).authenticator)
        let cancelled = await providersAssertThrows(try await authenticator.authorize(using: StubAuthorizationContext { _, _ in throw OpenShareError.authorizationCancelled }))
        XCTAssertEqual(cancelled, .authorizationCancelled)
        let taskCancelled = await providersAssertThrows(try await authenticator.authorize(using: StubAuthorizationContext { _, _ in throw CancellationError() }))
        XCTAssertEqual(taskCancelled, .authorizationCancelled)
    }

    func testAuthorizeWithAccountOutsideTheDevelopmentAllowlistSignsOutAgain() async throws {
        let store = OpenShareInMemoryCredentialStore()
        let authenticator = try XCTUnwrap(SpotifyFixtures.provider(store: store).authenticator)
        ProvidersStubURLProtocol.install { request in
            if SpotifyFixtures.isToken(request) { return .json(SpotifyFixtures.tokenJSON()) }
            return .json(#"{"error":{"status":403,"message":"Check settings on developer.spotify.com/dashboard, the user may not be registered."}}"#, status: 403)
        }
        let context = StubAuthorizationContext { _, state in URL(string: "myapp://spotify-auth?code=\(SpotifyFixtures.authorizationCode)&state=\(state)")! }
        let error = await providersAssertThrows(try await authenticator.authorize(using: context))
        guard case let .providerUnavailable(.spotify, reason)? = error else { return XCTFail("Expected .providerUnavailable, got \(String(describing: error))") }
        XCTAssertTrue(reason.contains("development mode"))
        XCTAssertTrue(reason.contains("allowlist"))
        XCTAssertNil(try store.data(forKey: SpotifyFixtures.tokenKey))
        let status = await authenticator.status()
        XCTAssertEqual(status, .notAuthorized)
    }

    func testAuthorizeSurvivesAProfileOutage() async throws {
        let store = OpenShareInMemoryCredentialStore()
        let provider = SpotifyFixtures.provider(store: store, retry: .none)
        let authenticator = try XCTUnwrap(provider.authenticator)
        ProvidersStubURLProtocol.install { request in
            SpotifyFixtures.isToken(request) ? .json(SpotifyFixtures.tokenJSON()) : .json("{}", status: 503)
        }
        let context = StubAuthorizationContext { _, state in URL(string: "myapp://spotify-auth?code=\(SpotifyFixtures.authorizationCode)&state=\(state)")! }
        try await authenticator.authorize(using: context)
        let status = await authenticator.status()
        XCTAssertEqual(status, .authorized(account: nil))
    }

    func testFailedExchangeNeverLeaksTheCode() async throws {
        let store = OpenShareInMemoryCredentialStore()
        let authenticator = try XCTUnwrap(SpotifyFixtures.provider(store: store).authenticator)
        ProvidersStubURLProtocol.install { _ in
            .json(#"{"error":"invalid_grant","error_description":"Invalid authorization code \#(SpotifyFixtures.authorizationCode)"}"#, status: 400)
        }
        let context = StubAuthorizationContext { _, state in URL(string: "myapp://spotify-auth?code=\(SpotifyFixtures.authorizationCode)&state=\(state)")! }
        let error = await providersAssertThrows(try await authenticator.authorize(using: context))
        guard case .providerUnavailable(.spotify, _)? = error else { return XCTFail("Expected .providerUnavailable, got \(String(describing: error))") }
        if let error { SpotifyFixtures.assertNoSecrets(in: error) }
        XCTAssertEqual(ProvidersStubURLProtocol.requests.filter(SpotifyFixtures.isToken).count, 1, "The token endpoint is never retried")
        XCTAssertNil(try store.data(forKey: SpotifyFixtures.tokenKey))
    }

    func testUnconfiguredProviderIsUnavailable() async throws {
        let configuration = OpenShareSpotifyConfiguration(clientID: "", redirectURI: SpotifyFixtures.redirect)
        let provider = SpotifyFixtures.provider(store: OpenShareInMemoryCredentialStore(), configuration: configuration)
        let status = await provider.authorizationStatus()
        guard case .unavailable = status else { return XCTFail("Expected .unavailable, got \(status)") }
        XCTAssertFalse(status.isUsable)
        ProvidersStubURLProtocol.install { _ in .json("{}") }
        let context = StubAuthorizationContext { _, _ in URL(string: "myapp://spotify-auth")! }
        let authorizeError = await providersAssertThrows(try await XCTUnwrap(provider.authenticator).authorize(using: context))
        guard case .providerUnavailable(.spotify, _)? = authorizeError else { return XCTFail("Expected .providerUnavailable") }
        let summaryError = await providersAssertThrows(try await provider.summary(for: SpotifyFixtures.reference))
        guard case .providerUnavailable(.spotify, _)? = summaryError else { return XCTFail("Expected .providerUnavailable") }
        XCTAssertEqual(context.opened.value.count, 0)
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 0)
    }

    // MARK: Refresh

    func testExpiringTokenIsRefreshedOnceForConcurrentCallers() async throws {
        let store = try SpotifyFixtures.signedInStore(expiresIn: 30)
        let provider = SpotifyFixtures.provider(store: store)
        ProvidersStubURLProtocol.install { request in
            guard SpotifyFixtures.isToken(request) else { return .json("{}", status: 500) }
            var stub = ProvidersStubURLProtocol.Stub.json(SpotifyFixtures.tokenJSON(refresh: nil))
            stub.delay = 0.1
            return stub
        }
        let authenticator = provider.spotifyAuthenticator
        let tokens = try await withThrowingTaskGroup(of: String.self) { group -> [String] in
            for _ in 0..<8 { group.addTask { try await authenticator.validAccessToken() } }
            var all: [String] = []
            for try await token in group { all.append(token) }
            return all
        }
        XCTAssertEqual(tokens, Array(repeating: SpotifyFixtures.newAccessToken, count: 8))
        let refreshes = ProvidersStubURLProtocol.requests.filter(SpotifyFixtures.isToken)
        XCTAssertEqual(refreshes.count, 1)
        let form = SpotifyForm.decode(try XCTUnwrap(refreshes.first?.httpBody))
        XCTAssertEqual(form, ["grant_type": "refresh_token", "refresh_token": SpotifyFixtures.refreshToken, "client_id": SpotifyFixtures.clientID])

        // The new access token is persisted and the old refresh token kept (the response had none).
        let stored = try JSONDecoder().decode(SpotifyToken.self, from: try XCTUnwrap(try store.data(forKey: SpotifyFixtures.tokenKey)))
        XCTAssertEqual(stored.accessToken, SpotifyFixtures.newAccessToken)
        XCTAssertEqual(stored.refreshToken, SpotifyFixtures.refreshToken)

        // Fresh now: no further refresh.
        _ = try await authenticator.validAccessToken()
        XCTAssertEqual(ProvidersStubURLProtocol.requests.filter(SpotifyFixtures.isToken).count, 1)
    }

    func testFreshTokenIsNotRefreshed() async throws {
        let provider = SpotifyFixtures.provider(store: try SpotifyFixtures.signedInStore(expiresIn: 3_600))
        ProvidersStubURLProtocol.install { _ in .json("{}", status: 500) }
        let token = try await provider.spotifyAuthenticator.validAccessToken()
        XCTAssertEqual(token, SpotifyFixtures.oldAccessToken)
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 0)
    }

    func testInvalidGrantOnRefreshClearsTheTokens() async throws {
        let store = try SpotifyFixtures.signedInStore(expiresIn: -10)
        let provider = SpotifyFixtures.provider(store: store)
        ProvidersStubURLProtocol.install { request in
            SpotifyFixtures.isToken(request)
                ? .json(#"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#, status: 400)
                : .json(SpotifyFixtures.metadataJSON)
        }
        let error = await providersAssertThrows(try await provider.summary(for: SpotifyFixtures.reference))
        XCTAssertEqual(error, .authorizationRequired(provider: .spotify))
        if let error { SpotifyFixtures.assertNoSecrets(in: error) }
        XCTAssertNil(try store.data(forKey: SpotifyFixtures.tokenKey))
        let status = await provider.authorizationStatus()
        XCTAssertEqual(status, .notAuthorized)
        XCTAssertEqual(ProvidersStubURLProtocol.requests(toHost: "api.spotify.com").count, 0, "No API call without a valid token")
    }

    func testTransientRefreshFailureKeepsTheTokens() async throws {
        let store = try SpotifyFixtures.signedInStore(expiresIn: -10)
        let provider = SpotifyFixtures.provider(store: store)
        ProvidersStubURLProtocol.install { _ in .json("{}", status: 503) }
        let error = await providersAssertThrows(try await provider.spotifyAuthenticator.validAccessToken())
        guard case .network? = error else { return XCTFail("Expected .network, got \(String(describing: error))") }
        XCTAssertNotNil(try store.data(forKey: SpotifyFixtures.tokenKey))
        let status = await provider.authorizationStatus()
        XCTAssertEqual(status, .authorized(account: nil))
    }

    func testExpiredTokenWithoutRefreshTokenRequiresSignIn() async throws {
        let store = try SpotifyFixtures.signedInStore(expiresIn: -10, refreshToken: nil)
        let provider = SpotifyFixtures.provider(store: store)
        ProvidersStubURLProtocol.install { _ in .json("{}") }
        let error = await providersAssertThrows(try await provider.spotifyAuthenticator.validAccessToken())
        XCTAssertEqual(error, .authorizationRequired(provider: .spotify))
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 0)
        XCTAssertNil(try store.data(forKey: SpotifyFixtures.tokenKey))
    }

    func testSignedOutProviderRequiresAuthorization() async {
        let provider = SpotifyFixtures.provider(store: OpenShareInMemoryCredentialStore())
        ProvidersStubURLProtocol.install { _ in .json(SpotifyFixtures.metadataJSON) }
        let error = await providersAssertThrows(try await provider.playlist(for: SpotifyFixtures.reference, progress: nil))
        XCTAssertEqual(error, .authorizationRequired(provider: .spotify))
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 0)
    }
}
