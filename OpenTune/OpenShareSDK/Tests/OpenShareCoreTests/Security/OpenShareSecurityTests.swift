import Foundation
import XCTest
@testable import OpenShareCore

final class OpenShareCredentialStoreTests: XCTestCase {
    func testInMemoryStoreRoundTrip() throws {
        let store = OpenShareInMemoryCredentialStore()
        XCTAssertNil(try store.data(forKey: "a"))
        try store.setData(Data("one".utf8), forKey: "a")
        try store.setData(Data("two".utf8), forKey: "b")
        XCTAssertEqual(try store.data(forKey: "a"), Data("one".utf8))
        try store.setData(Data("uno".utf8), forKey: "a")
        XCTAssertEqual(try store.data(forKey: "a"), Data("uno".utf8))
        try store.setData(nil, forKey: "a")
        XCTAssertNil(try store.data(forKey: "a"))
        XCTAssertEqual(try store.data(forKey: "b"), Data("two".utf8))
        try store.setData(nil, forKey: "missing")
    }

    func testInMemoryStoresAreIndependent() throws {
        let first = OpenShareInMemoryCredentialStore()
        let second = OpenShareInMemoryCredentialStore()
        try first.setData(Data("x".utf8), forKey: "k")
        XCTAssertNil(try second.data(forKey: "k"))
    }

    func testPlatformDefaultMatchesThePlatform() {
        let store = OpenShareCredentialStores.platformDefault(service: "org.openshare.sdk.tests")
        #if canImport(Security)
        XCTAssertTrue(store is OpenShareKeychainCredentialStore)
        #else
        XCTAssertTrue(store is OpenShareInMemoryCredentialStore)
        #endif
    }

    #if canImport(Security)
    func testKeychainStoreRoundTrip() throws {
        let store = OpenShareKeychainCredentialStore(service: "org.openshare.sdk.tests.\(UUID().uuidString)")
        let key = "round-trip"
        do {
            try store.setData(Data("first".utf8), forKey: key)
        } catch {
            throw XCTSkip("The Keychain isn't available in this test environment.")
        }
        defer { try? store.setData(nil, forKey: key) }
        XCTAssertEqual(try store.data(forKey: key), Data("first".utf8))
        try store.setData(Data("second".utf8), forKey: key)
        XCTAssertEqual(try store.data(forKey: key), Data("second".utf8))
        XCTAssertNil(try store.data(forKey: "other"))
        try store.setData(nil, forKey: key)
        XCTAssertNil(try store.data(forKey: key))
        try store.setData(nil, forKey: key)
    }
    #endif
}

final class OpenSharePKCETests: XCTestCase {
    func testRFC7636AppendixBVector() {
        XCTAssertEqual(
            OpenSharePKCE.codeChallenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )
    }

    func testBase64URLOfTheAppendixBOctets() {
        let octets: [UInt8] = [
            116, 24, 223, 180, 151, 153, 224, 37, 79, 250, 96, 125, 216, 173, 187, 186, 22, 212, 37, 77, 105, 214, 191, 240,
            91, 88, 5, 88, 83, 132, 141, 121,
        ]
        XCTAssertEqual(OpenSharePKCE.base64URLEncoded(octets), "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        XCTAssertEqual(OpenSharePKCE.base64URLEncoded([0xfb, 0xff]), "-_8")
    }

    func testVerifiersAreValidAndClamped() {
        let verifier = OpenSharePKCE.makeCodeVerifier()
        XCTAssertEqual(verifier.count, 64)
        XCTAssertTrue(OpenSharePKCE.isValidCodeVerifier(verifier))
        XCTAssertEqual(OpenSharePKCE.makeCodeVerifier(length: 1).count, 43)
        XCTAssertEqual(OpenSharePKCE.makeCodeVerifier(length: 500).count, 128)
        XCTAssertNotEqual(OpenSharePKCE.makeCodeVerifier(), OpenSharePKCE.makeCodeVerifier())
        var rngA = SystemRandomNumberGenerator()
        XCTAssertTrue(OpenSharePKCE.isValidCodeVerifier(OpenSharePKCE.makeCodeVerifier(length: 50, using: &rngA)))
    }

    func testVerifierValidation() {
        XCTAssertFalse(OpenSharePKCE.isValidCodeVerifier(String(repeating: "a", count: 42)))
        XCTAssertTrue(OpenSharePKCE.isValidCodeVerifier(String(repeating: "a", count: 43)))
        XCTAssertFalse(OpenSharePKCE.isValidCodeVerifier(String(repeating: "a", count: 129)))
        XCTAssertFalse(OpenSharePKCE.isValidCodeVerifier(String(repeating: "a", count: 42) + "+"))
        XCTAssertFalse(OpenSharePKCE.isValidCodeVerifier(String(repeating: "a", count: 42) + "é"))
    }

    func testStateIsUnguessableLengthAndURLSafe() {
        let state = OpenSharePKCE.makeState()
        XCTAssertEqual(state.count, 43)
        XCTAssertNotEqual(state, OpenSharePKCE.makeState())
        XCTAssertTrue(state.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
    }

    func testConstantTimeEquals() {
        XCTAssertTrue(OpenSharePKCE.constantTimeEquals("", ""))
        XCTAssertTrue(OpenSharePKCE.constantTimeEquals("abc123", "abc123"))
        XCTAssertFalse(OpenSharePKCE.constantTimeEquals("abc123", "abc124"))
        XCTAssertFalse(OpenSharePKCE.constantTimeEquals("xbc123", "abc123"))
        XCTAssertFalse(OpenSharePKCE.constantTimeEquals("abc", "abcd"))
        XCTAssertFalse(OpenSharePKCE.constantTimeEquals("abcd", "abc"))
        XCTAssertFalse(OpenSharePKCE.constantTimeEquals("abc", ""))
        XCTAssertTrue(OpenSharePKCE.constantTimeEquals("é✓", "é✓"))
    }
}

final class OpenShareLogRedactorTests: XCTestCase {
    private let secret = "BQD-s3cr3t_Token.Value~123"

    func testBearerTokens() {
        let redacted = OpenShareLogRedactor.redact("GET /v1/me Authorization: Bearer \(secret) -> 200")
        XCTAssertFalse(redacted.contains(secret))
        XCTAssertTrue(redacted.contains("GET /v1/me"))
        XCTAssertTrue(redacted.contains("-> 200"))
        XCTAssertFalse(OpenShareLogRedactor.redact("token was bearer \(secret)").contains(secret))
    }

    func testAuthorizationHeadersOfAnyScheme() {
        XCTAssertFalse(OpenShareLogRedactor.redact("authorization: Basic dXNlcjpwYXNz").contains("dXNlcjpwYXNz"))
        XCTAssertFalse(OpenShareLogRedactor.redact(#"{"Authorization": "Bearer \#(secret)"}"#).contains(secret))
        XCTAssertFalse(OpenShareLogRedactor.redact("Authorization=\(secret)").contains(secret))
    }

    func testQueryAndFormValues() {
        let text = "myapp://spotify-auth?code=AQBcode123&state=st4te-value&other=keep"
        let redacted = OpenShareLogRedactor.redact(text)
        XCTAssertFalse(redacted.contains("AQBcode123"))
        XCTAssertFalse(redacted.contains("st4te-value"))
        XCTAssertTrue(redacted.contains("other=keep"))

        let form = "grant_type=refresh_token&refresh_token=AQDrefresh&client_id=testclientid123&code_verifier=verif-1&client_secret=shh&access_token=acc"
        let cleaned = OpenShareLogRedactor.redact(form)
        for value in ["AQDrefresh", "verif-1", "shh", "=acc"] { XCTAssertFalse(cleaned.contains(value), value) }
        XCTAssertTrue(cleaned.contains("grant_type=refresh_token"))
        XCTAssertTrue(cleaned.contains("client_id=testclientid123"))
    }

    func testJSONValues() {
        let json = #"{"access_token":"\#(secret)","token_type":"Bearer","expires_in":3600,"refresh_token": "AQD\"esc\"aped","scope":"playlist-read-private","code": 12345}"#
        let redacted = OpenShareLogRedactor.redact(json)
        XCTAssertFalse(redacted.contains(secret))
        XCTAssertFalse(redacted.contains("AQD"))
        XCTAssertFalse(redacted.contains("aped"))
        XCTAssertFalse(redacted.contains("12345"))
        XCTAssertTrue(redacted.contains(#""expires_in":3600"#))
        XCTAssertTrue(redacted.contains("playlist-read-private"))
    }

    func testOrdinaryTextIsUntouched() {
        let text = "Loaded 120 of 120 tracks from https://open.spotify.com/playlist/0123456789abcdefABCDEF; decode=ok barcode=5 states=3"
        XCTAssertEqual(OpenShareLogRedactor.redact(text), text)
    }

    func testURLs() throws {
        let url = try XCTUnwrap(URL(string: "https://user:hunter2@accounts.example.org/cb?code=abc123&keep=1#access_token=frag-secret"))
        let redacted = OpenShareLogRedactor.redact(url)
        for value in ["hunter2", "user:", "abc123", "frag-secret"] { XCTAssertFalse(redacted.contains(value), value) }
        XCTAssertTrue(redacted.contains("accounts.example.org/cb"))
        XCTAssertTrue(redacted.contains("keep=1"))
    }
}
