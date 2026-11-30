import Foundation
import XCTest
@testable import OpenShareCore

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

final class OpenShareLogRedactorExtendedKeyTests: XCTestCase {
    func testAPIKeyCookieSessionAndAuthValues() {
        XCTAssertFalse(OpenShareLogRedactor.redact("api_key=sk-live-123456&keep=1").contains("sk-live-123456"))
        XCTAssertFalse(OpenShareLogRedactor.redact(#"{"api-key": "abc123", "keep": "yes"}"#).contains("abc123"))
        XCTAssertFalse(OpenShareLogRedactor.redact("cookie=session-cookie-value&keep=1").contains("session-cookie-value"))
        XCTAssertFalse(OpenShareLogRedactor.redact("session=abcdef123456&keep=1").contains("abcdef123456"))
        XCTAssertFalse(OpenShareLogRedactor.redact("auth=sekret-value&keep=1").contains("sekret-value"))
        XCTAssertFalse(OpenShareLogRedactor.redact(#"{"secret": "shh-secret", "password": "hunter2"}"#).contains("shh-secret"))
        XCTAssertTrue(OpenShareLogRedactor.redact("api_key=sk-live-123456&keep=1").contains("keep=1"))
    }
}

final class OpenShareErrorWrapTests: XCTestCase {
    private struct CallbackError: LocalizedError {
        var errorDescription: String? { "Callback failed: https://example.com/cb?code=secret-code-123&state=secret-state" }
    }

    func testWrapDoesNotEchoUnderlyingDetailByDefault() {
        let mapped = OpenShareError.wrap(CallbackError())
        XCTAssertEqual(mapped, .network("The operation couldn't be completed."))
        XCTAssertFalse(mapped.userMessage.contains("secret-code-123"))
        XCTAssertFalse(mapped.userMessage.contains("secret-state"))
    }

    func testWrapKeepsTheCallersFallbackChoice() {
        XCTAssertEqual(
            OpenShareError.wrap(CallbackError()) { .destination($0) },
            .destination("The operation couldn't be completed.")
        )
    }

    func testWrapOptInDetailIsRedactedFirst() {
        let mapped = OpenShareError.wrap(CallbackError(), includeUnderlyingDetail: true)
        XCTAssertFalse(mapped.userMessage.contains("secret-code-123"))
        XCTAssertFalse(mapped.userMessage.contains("secret-state"))
        XCTAssertTrue(mapped.userMessage.contains("code=<redacted>"))
        XCTAssertTrue(mapped.userMessage.contains("state=<redacted>"))
    }

    func testWrapPassesOpenShareErrorsThrough() {
        XCTAssertEqual(OpenShareError.wrap(OpenShareError.notFound("The file")), .notFound("The file"))
    }

    func testWrapKeepsCancellationAndURLErrorMapping() {
        XCTAssertEqual(OpenShareError.wrap(CancellationError()), .cancelled)
        XCTAssertEqual(
            OpenShareError.wrap(URLError(.notConnectedToInternet)),
            .network("You're offline. Connect to the internet and try again.")
        )
    }
}

final class OpenShareCredentialValueScanTests: XCTestCase {
    private func document(
        title: String = "Mix", description: String? = nil, ownerName: String? = nil,
        trackTitle: String = "One", trackMetadata: OpenShareMetadata? = nil, playlistMetadata: OpenShareMetadata? = nil
    ) -> OpenShareDocument {
        OpenShareDocument(playlist: OpenSharePlaylist(
            title: title,
            source: OpenShareSource(provider: .file, ownerName: ownerName),
            description: description,
            tracks: [OpenShareTrack(title: trackTitle, metadata: trackMetadata)],
            metadata: playlistMetadata
        ))
    }

    func testOrdinaryTextPasses() {
        let doc = document(
            description: "Songs for the drive — a token of appreciation for the band, recorded live in session.",
            trackTitle: "Bearer of Bad News"
        )
        XCTAssertTrue(OpenShareDocumentValidator.credentialIssues(in: doc).isEmpty)
        XCTAssertTrue(OpenShareDocumentValidator.validate(doc).isValid)
    }

    func testCredentialAssignmentInDescriptionIsFlagged() {
        let doc = document(description: "Exported with access_token=abc123def456")
        let issues = OpenShareDocumentValidator.credentialIssues(in: doc)
        XCTAssertEqual(issues.map(\.path), ["playlist.description"])
        XCTAssertFalse(issues.contains { $0.message.contains("abc123def456") }, "issues must never carry the value")
        XCTAssertFalse(OpenShareDocumentValidator.validate(doc).isValid)
    }

    func testJWTInTrackTitleIsFlagged() {
        let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
        let doc = document(trackTitle: jwt)
        XCTAssertEqual(OpenShareDocumentValidator.credentialIssues(in: doc).map(\.path), ["playlist.tracks[0].title"])
    }

    func testBearerTokenAndKnownPrefixesAreFlagged() {
        XCTAssertTrue(OpenShareDocumentValidator.looksLikeCredentialValue("Authorization: Bearer abcdefghij1234567890"))
        XCTAssertTrue(OpenShareDocumentValidator.looksLikeCredentialValue("key is ghp_abcdefghij1234567890"))
        XCTAssertTrue(OpenShareDocumentValidator.looksLikeCredentialValue("key is sk-abcdefghij1234567890"))
        XCTAssertTrue(OpenShareDocumentValidator.looksLikeCredentialValue("key is AKIAIOSFODNN7EXAMPLE"))
        XCTAssertFalse(OpenShareDocumentValidator.looksLikeCredentialValue("Live at the Blue Note, 2024"))
    }

    func testCredentialValueInMetadataIsFlagged() {
        let doc = document(playlistMetadata: ["note": .string("password: hunter2")])
        XCTAssertEqual(
            OpenShareDocumentValidator.credentialIssues(in: doc).map(\.path),
            ["playlist.metadata.note"]
        )
        let keyed = document(playlistMetadata: ["session": .string("abc")])
        XCTAssertTrue(OpenShareDocumentValidator.credentialIssues(in: keyed).contains { $0.path == "playlist.metadata.session" })
    }
}

final class OpenShareDecodeValidationTests: XCTestCase {
    private func openshareJSON(description: String? = nil, trackTitle: String = "One", metadata: String? = nil) -> Data {
        var playlist = "\"title\":\"T\",\"source\":{\"provider\":\"file\"},\"tracks\":[{\"title\":\"\(trackTitle)\",\"position\":0}]"
        if let description { playlist += ",\"description\":\"\(description)\"" }
        if let metadata { playlist += ",\"metadata\":\(metadata)" }
        return Data("{\"format\":\"OpenShare\",\"schemaVersion\":1,\"exportedAt\":\"2026-01-01T00:00:00Z\",\"playlist\":{\(playlist)}}".utf8)
    }

    func testDecodeRejectsCredentialInDescription() {
        assertThrowsOpenShareError(
            try OpenShareSerialization.decode(openshareJSON(description: "access_token=abc123def456"), filename: "a.openshare"),
            isValidationFailure
        )
    }

    func testDecodeRejectsCredentialKeyInMetadata() {
        assertThrowsOpenShareError(
            try OpenShareSerialization.decode(openshareJSON(metadata: "{\"token\": \"abc\"}"), filename: "a.openshare"),
            isValidationFailure
        )
    }

    func testDecodeRejectsDeeplyNestedJSON() {
        let nested = String(repeating: "{\"a\":", count: 70) + "1" + String(repeating: "}", count: 70)
        let json = "{\"format\":\"OpenShare\",\"schemaVersion\":1,\"exportedAt\":\"2026-01-01T00:00:00Z\",\"playlist\":{\"title\":\"T\",\"source\":{\"provider\":\"file\"},\"tracks\":[],\"metadata\":{\"deep\":\(nested)}}}"
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data(json.utf8), filename: "a.openshare")) { error in
            guard case let .malformedFile(detail) = error else { return false }
            return detail.contains("nested too deeply")
        }
    }

    func testDecodeRejectsDeeplyNestedXML() {
        let nested = String(repeating: "<a>", count: 70) + String(repeating: "</a>", count: 70)
        let xml = "<playlist>\(nested)</playlist>"
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data(xml.utf8), filename: "a.xspf")) { error in
            guard case let .malformedFile(detail) = error else { return false }
            return detail.contains("nested too deeply")
        }
    }

    func testDecodeAcceptsOrdinaryNesting() throws {
        let decoded = try OpenShareSerialization.decode(openshareJSON(description: "Songs for the drive."), filename: "a.openshare")
        XCTAssertEqual(decoded.documents.first?.playlist.tracks.map(\.title), ["One"])
    }
}

final class OpenShareArtworkHostsTests: XCTestCase {
    func testAllowsProviderHostsAndSubdomains() {
        for host in ["i.scdn.co", "mosaic.scdn.co", "image-cdn-ak.spotifycdn.com", "image-cdn-fa.spotifycdn.com", "is1-ssl.mzstatic.com", "is5-ssl.mzstatic.com", "a1.mzstatic.com"] {
            XCTAssertTrue(OpenShareArtworkHosts.isAllowed(host: host), host)
        }
    }

    func testRefusesOtherHosts() {
        for host in ["example.com", "evil-scdn.co", "scdn.co.evil.com", "mzstatic.com.evil.com", "spotify.com", "open.spotify.com", ""] {
            XCTAssertFalse(OpenShareArtworkHosts.isAllowed(host: host), host)
        }
        XCTAssertTrue(OpenShareArtworkHosts.isAllowed(host: "IS1-SSL.MZSTATIC.COM"))
    }
}
