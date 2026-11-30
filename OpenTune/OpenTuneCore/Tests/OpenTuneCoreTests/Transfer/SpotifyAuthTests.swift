import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import OpenTuneCore

final class SpotifyAuthTests: XCTestCase {
    // MARK: SHA-256 (FIPS 180-4 / NIST examples)

    func testPortableSHA256KnownVectors() {
        XCTAssertEqual(SpotifySHA256.hex(SpotifySHA256.portableHash([])),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SpotifySHA256.hex(SpotifySHA256.portableHash(Array("abc".utf8))),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SpotifySHA256.hex(SpotifySHA256.portableHash(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        XCTAssertEqual(SpotifySHA256.hex(SpotifySHA256.portableHash(Array("The quick brown fox jumps over the lazy dog".utf8))),
                       "d7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592")
        let million = [UInt8](repeating: UInt8(ascii: "a"), count: 1_000_000)
        XCTAssertEqual(SpotifySHA256.hex(SpotifySHA256.portableHash(million)),
                       "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testPortableSHA256AgreesWithPlatformAcrossBlockBoundaries() {
        for length in [0, 1, 55, 56, 57, 63, 64, 65, 119, 120, 128, 1000] {
            let bytes = (0..<length).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
            XCTAssertEqual(SpotifySHA256.portableHash(bytes), SpotifySHA256.hash(Data(bytes)), "length \(length)")
        }
    }

    // MARK: PKCE

    /** RFC 7636 Appendix B: the published challenge is "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM" (CryptoKit agrees). */
    func testRFC7636AppendixBChallenge() {
        XCTAssertEqual(SpotifyPKCE.codeChallenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertEqual(SpotifyPKCE.base64URLEncoded(SpotifySHA256.portableHash(Array("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk".utf8))),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testVerifierLengthAndCharset() {
        for length in [10, 43, 64, 128, 500] {
            let verifier = SpotifyPKCE.makeCodeVerifier(length: length)
            XCTAssertTrue(SpotifyPKCE.isValidCodeVerifier(verifier), verifier)
            XCTAssertEqual(verifier.count, min(max(length, 43), 128))
        }
        XCTAssertNotEqual(SpotifyPKCE.makeCodeVerifier(), SpotifyPKCE.makeCodeVerifier())
        XCTAssertFalse(SpotifyPKCE.isValidCodeVerifier(String(repeating: "a", count: 42)))
        XCTAssertFalse(SpotifyPKCE.isValidCodeVerifier(String(repeating: "a", count: 42) + "+"))
    }

    func testStateIsBase64URLWithoutPadding() {
        let state = SpotifyPKCE.makeState()
        XCTAssertEqual(state.count, 43)
        XCTAssertFalse(state.contains("=") || state.contains("+") || state.contains("/"))
        XCTAssertNotEqual(state, SpotifyPKCE.makeState())
    }

    func testConstantTimeEquals() {
        XCTAssertTrue(SpotifyPKCE.constantTimeEquals("abc", "abc"))
        XCTAssertFalse(SpotifyPKCE.constantTimeEquals("abc", "abd"))
        XCTAssertFalse(SpotifyPKCE.constantTimeEquals("abc", "abcd"))
        XCTAssertTrue(SpotifyPKCE.constantTimeEquals("", ""))
    }

    // MARK: Authorize URL and callback

    private let redirect = URL(string: "com.opentune.ios.spotify://callback")!

    private func request() -> SpotifyAuthorizationRequest {
        SpotifyAuthorizationRequest(clientID: "client123", redirectURI: redirect,
                                    codeVerifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", state: "state-xyz")
    }

    func testAuthorizeURLParameters() throws {
        let url = request().url
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "accounts.spotify.com")
        XCTAssertEqual(url.path, "/authorize")
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["client_id"], "client123")
        XCTAssertEqual(query["response_type"], "code")
        XCTAssertEqual(query["redirect_uri"], "com.opentune.ios.spotify://callback")
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertEqual(query["code_challenge"], "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertEqual(query["state"], "state-xyz")
        XCTAssertEqual(query["scope"], "playlist-read-private playlist-read-collaborative user-library-read")
        XCTAssertNil(query["client_secret"])
        XCTAssertEqual(query.count, 7)
        // Spaces and reserved characters are percent-encoded, never "+".
        XCTAssertTrue(url.absoluteString.contains("scope=playlist-read-private%20playlist-read-collaborative%20user-library-read"))
        XCTAssertTrue(url.absoluteString.contains("redirect_uri=com.opentune.ios.spotify%3A%2F%2Fcallback"))
    }

    func testCallbackReturnsCodeWhenStateMatches() throws {
        let code = try request().authorizationCode(from: URL(string: "com.opentune.ios.spotify://callback?code=AUTH&state=state-xyz")!)
        XCTAssertEqual(code, "AUTH")
    }

    func testCallbackRejectsMismatchedState() {
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "com.opentune.ios.spotify://callback?code=AUTH&state=evil")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .stateMismatch)
        }
    }

    func testCallbackRejectsMissingState() {
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "com.opentune.ios.spotify://callback?code=AUTH")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .missingState)
        }
    }

    func testCallbackAccessDenied() {
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "com.opentune.ios.spotify://callback?error=access_denied&state=state-xyz")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .accessDenied)
            XCTAssertEqual(($0 as? SpotifyCallbackError)?.transferError, .authorizationDenied(provider: .spotify))
        }
        // An error with a forged state is reported as a state failure, not trusted.
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "com.opentune.ios.spotify://callback?error=access_denied&state=nope")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .stateMismatch)
        }
    }

    func testCallbackOtherErrorsAndMissingCode() {
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "com.opentune.ios.spotify://callback?error=server_error&state=state-xyz")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .authorizationError("server_error"))
        }
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "com.opentune.ios.spotify://callback?state=state-xyz")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .missingCode)
        }
        XCTAssertThrowsError(try request().authorizationCode(from: URL(string: "evil://callback?code=AUTH&state=state-xyz")!)) {
            XCTAssertEqual($0 as? SpotifyCallbackError, .unexpectedRedirect)
        }
    }

    // MARK: Token requests and responses

    func testTokenExchangeRequestIsFormEncodedWithoutSecret() throws {
        let request = SpotifyTokenRequest.authorizationCode(code: "c o+de", redirectURI: redirect, clientID: "client123", codeVerifier: "verifier")
        XCTAssertEqual(request.url, URL(string: "https://accounts.spotify.com/api/token")!)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let form = SpotifyForm.decode(try XCTUnwrap(request.httpBody))
        XCTAssertEqual(form, [
            "grant_type": "authorization_code", "code": "c o+de", "redirect_uri": "com.opentune.ios.spotify://callback",
            "client_id": "client123", "code_verifier": "verifier",
        ])
    }

    func testRefreshRequest() throws {
        let request = SpotifyTokenRequest.refresh(refreshToken: "R1", clientID: "client123")
        XCTAssertEqual(SpotifyForm.decode(try XCTUnwrap(request.httpBody)),
                       ["grant_type": "refresh_token", "refresh_token": "R1", "client_id": "client123"])
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testTokenParsingAndExpiry() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let json = #"{"access_token":"A1","token_type":"Bearer","scope":"playlist-read-private user-library-read","expires_in":3600,"refresh_token":"R1"}"#
        let token = try SpotifyTokenRequest.parseToken(Data(json.utf8), now: now)
        XCTAssertEqual(token.accessToken, "A1")
        XCTAssertEqual(token.refreshToken, "R1")
        XCTAssertEqual(token.expiresAt, now.addingTimeInterval(3600))
        XCTAssertEqual(token.scopes, ["playlist-read-private", "user-library-read"])
        XCTAssertFalse(token.isExpired(leeway: 60, now: now.addingTimeInterval(3000)))
        XCTAssertTrue(token.isExpired(leeway: 60, now: now.addingTimeInterval(3541)))
        XCTAssertTrue(token.isExpired(leeway: 0, now: now.addingTimeInterval(3600)))
        XCTAssertFalse(token.description.contains("A1") || token.description.contains("R1"))
    }

    func testRefreshTokenRotationKeepsOldWhenAbsent() throws {
        let previous = SpotifyToken(accessToken: "A1", refreshToken: "R1", expiresAt: Date(), scopes: ["user-library-read"])
        let kept = try SpotifyTokenRequest.parseToken(Data(#"{"access_token":"A2","token_type":"Bearer","expires_in":3600}"#.utf8), previous: previous)
        XCTAssertEqual(kept.accessToken, "A2")
        XCTAssertEqual(kept.refreshToken, "R1")
        XCTAssertEqual(kept.scopes, ["user-library-read"])
        let rotated = try SpotifyTokenRequest.parseToken(Data(#"{"access_token":"A3","expires_in":3600,"refresh_token":"R2","scope":""}"#.utf8), previous: previous)
        XCTAssertEqual(rotated.refreshToken, "R2")
    }

    func testTokenErrors() {
        XCTAssertEqual(SpotifyTokenRequest.error(status: 400, data: Data(#"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#.utf8)),
                       .notAuthorized(provider: .spotify))
        XCTAssertEqual(SpotifyTokenRequest.error(status: 429, data: Data(), retryAfter: "7"), .rateLimited(retryAfterSeconds: 7))
        XCTAssertThrowsError(try SpotifyTokenRequest.parseToken(Data("{}".utf8)))
    }

    // MARK: Token manager

    func testTokenManagerRefreshesOnceForConcurrentCallers() async throws {
        let refreshes = SpotifyTestCounter()
        let persisted = SpotifyTestBox<SpotifyToken?>(nil)
        let expired = SpotifyToken(accessToken: "old", refreshToken: "R1", expiresAt: Date().addingTimeInterval(-10), scopes: [])
        let manager = SpotifyTokenManager(token: expired, refresher: { token in
            await refreshes.increment()
            try await Task.sleep(nanoseconds: 50_000_000)
            return SpotifyToken(accessToken: "new", refreshToken: token.refreshToken, expiresAt: Date().addingTimeInterval(3600), scopes: [])
        }, persist: { await persisted.set($0) })

        async let a = manager.validAccessToken()
        async let b = manager.validAccessToken()
        async let c = manager.validAccessToken()
        let tokens = try await [a, b, c]
        XCTAssertEqual(tokens, ["new", "new", "new"])
        let refreshCount = await refreshes.value
        XCTAssertEqual(refreshCount, 1)
        let saved = await persisted.value
        XCTAssertEqual(saved?.accessToken, "new")
        XCTAssertEqual(saved?.refreshToken, "R1")

        // Valid token: no refresh. After a 401 invalidation: refresh again.
        _ = try await manager.validAccessToken()
        let afterValid = await refreshes.value
        XCTAssertEqual(afterValid, 1)
        await manager.invalidateAccessToken()
        _ = try await manager.validAccessToken()
        let afterInvalidate = await refreshes.value
        XCTAssertEqual(afterInvalidate, 2)
    }

    func testTokenManagerClearsTokenOnInvalidGrant() async {
        let persisted = SpotifyTestBox<SpotifyToken?>(SpotifyToken(accessToken: "x", refreshToken: "y", expiresAt: Date(), scopes: []))
        let manager = SpotifyTokenManager(
            token: SpotifyToken(accessToken: "old", refreshToken: "R1", expiresAt: .distantPast, scopes: []),
            refresher: { _ in throw TransferError.notAuthorized(provider: .spotify) },
            persist: { await persisted.set($0) }
        )
        do {
            _ = try await manager.validAccessToken()
            XCTFail("expected notAuthorized")
        } catch {
            XCTAssertEqual(error as? TransferError, .notAuthorized(provider: .spotify))
        }
        let signedIn = await manager.isSignedIn
        XCTAssertFalse(signedIn)
        let saved = await persisted.value
        XCTAssertNil(saved)
    }

    // MARK: Configuration

    func testConfigurationAvailability() {
        let redirect = URL(string: "com.opentune.ios.spotify://callback")
        XCTAssertEqual(SpotifyConfiguration(clientID: "", redirectURI: redirect, accessMode: .production).availability(isSignedIn: false),
                       .unavailable(reason: SpotifyConfiguration.unavailableMessage))
        XCTAssertEqual(SpotifyConfiguration(clientID: "id", redirectURI: redirect, accessMode: .disabled).availability(isSignedIn: true),
                       .unavailable(reason: "Direct Spotify import isn't enabled in this build. Use your Spotify data export instead."))
        XCTAssertEqual(SpotifyConfiguration(clientID: "id", redirectURI: redirect, accessMode: .development).availability(isSignedIn: false),
                       .restricted(reason: "This build's Spotify access is in development mode: only Spotify accounts the developer has added can sign in. Everyone else can import a Spotify data export."))
        XCTAssertEqual(SpotifyConfiguration(clientID: "id", redirectURI: redirect, accessMode: .production).availability(isSignedIn: false), .requiresAuthorization)
        XCTAssertEqual(SpotifyConfiguration(clientID: "id", redirectURI: redirect, accessMode: .production).availability(isSignedIn: true), .available)
        // Redirects an iOS app can't receive, or that Spotify rejects, disable the provider.
        for bad in ["http://localhost:8888/callback", "http://example.com/cb", "http://127.0.0.1:8000/callback"] {
            XCTAssertFalse(SpotifyConfiguration(clientID: "id", redirectURI: URL(string: bad), accessMode: .production).isEnabled, bad)
        }
        XCTAssertTrue(SpotifyConfiguration(clientID: "id", redirectURI: URL(string: "https://opentune.example/spotify/callback"), accessMode: .production).isEnabled)

        let descriptor = SpotifyConfiguration(clientID: "id", redirectURI: redirect, accessMode: .production).descriptor(isSignedIn: true, accountName: "Dylan")
        XCTAssertEqual(descriptor.id, .spotify)
        XCTAssertEqual(descriptor.alternative, .spotifyExport)
        XCTAssertEqual(descriptor.accountName, "Dylan")
        XCTAssertTrue(descriptor.capabilities.contains(.isrc))
    }

    func testConfigurationFromInfoDictionary() {
        let config = SpotifyConfiguration(infoDictionary: [
            "OTSpotifyClientID": "  abc  ", "OTSpotifyRedirectURI": "com.opentune.ios.spotify://callback", "OTSpotifyAccessMode": "Development",
        ])
        XCTAssertEqual(config.clientID, "abc")
        XCTAssertEqual(config.accessMode, .development)
        XCTAssertEqual(config.redirectKind, .customScheme("com.opentune.ios.spotify"))
        let unexpanded = SpotifyConfiguration(infoDictionary: ["OTSpotifyClientID": "$(OT_SPOTIFY_CLIENT_ID)", "OTSpotifyAccessMode": "production"])
        XCTAssertNil(unexpanded.clientID)
        XCTAssertFalse(unexpanded.isEnabled)
        XCTAssertEqual(SpotifyConfiguration(infoDictionary: nil).accessMode, .disabled)
        XCTAssertEqual(SpotifyAccessMode(configValue: "nonsense"), .disabled)
    }
}

actor SpotifyTestCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

actor SpotifyTestBox<T: Sendable> {
    private(set) var value: T
    init(_ value: T) { self.value = value }
    func set(_ newValue: T) { value = newValue }
}
