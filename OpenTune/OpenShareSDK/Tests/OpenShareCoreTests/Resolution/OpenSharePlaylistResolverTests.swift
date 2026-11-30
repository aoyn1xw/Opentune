import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OpenShareCore

/** Apple Music link recognition without MusicKit, as an app would wrap `AppleMusicLinkParser`. */
private struct AppleMusicLinksOnlyProvider: OpenShareProvider {
    var id: OpenShareProviderID { .appleMusic }
    var capabilities: OpenShareProviderCapabilities { [.publicPlaylists] }
    var urlPatterns: [OpenShareURLPattern] { AppleMusicLinkParser.urlPatterns }
    var authorizationRequirement: OpenShareAuthorizationRequirement { .required }
    func recognize(_ input: String) -> OpenShareLinkRecognition { AppleMusicLinkParser.recognize(input) }
    func playlist(for reference: OpenSharePlaylistReference, progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?) async throws -> OpenSharePlaylist {
        throw OpenShareError.providerUnavailable(provider: .appleMusic, reason: "Not available in tests.")
    }
}

/** A provider an application registers at run time, written only against the public API. */
private struct CommunityRadioProvider: OpenShareProvider {
    var id: OpenShareProviderID { "communityRadio" }
    var displayName: String { "Community Radio" }
    var capabilities: OpenShareProviderCapabilities { [.publicPlaylists] }
    var urlPatterns: [OpenShareURLPattern] {
        [OpenShareURLPattern(hosts: ["playlists.radio.example"], example: "https://playlists.radio.example/show/…")]
    }
    var authorizationRequirement: OpenShareAuthorizationRequirement { .none }

    func recognize(_ input: String) -> OpenShareLinkRecognition {
        if input.hasPrefix("radio:show:") {
            return .playlist(OpenSharePlaylistReference(provider: id, id: String(input.dropFirst("radio:show:".count))))
        }
        guard let components = URLComponents(string: input), components.host == "playlists.radio.example" else { return .notRecognized }
        let parts = components.path.split(separator: "/").map(String.init)
        guard parts.count == 2, parts[0] == "show" else {
            return .rejected(.notAPlaylist(reason: "That Community Radio link isn't a show playlist."))
        }
        return .playlist(OpenSharePlaylistReference(provider: id, id: parts[1]))
    }

    func playlist(for reference: OpenSharePlaylistReference, progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?) async throws -> OpenSharePlaylist {
        OpenSharePlaylist(title: "Show", source: OpenShareSource(provider: id, playlistID: reference.id))
    }
}

final class OpenSharePlaylistResolverTests: XCTestCase {
    private let playlistID = "0123456789abcdefABCDEF"
    private var registry: OpenShareProviderRegistry!
    private var resolver: OpenSharePlaylistResolver!

    override func setUp() {
        super.setUp()
        ProvidersStubURLProtocol.reset()
        let configuration = OpenShareSpotifyConfiguration(clientID: "testclientid123", redirectURI: URL(string: "myapp://spotify-auth")!)
        let spotify = SpotifyProvider(
            configuration: configuration, credentialStore: OpenShareInMemoryCredentialStore(), session: ProvidersStubURLProtocol.session()
        )
        registry = OpenShareProviderRegistry(providers: [spotify, AppleMusicLinksOnlyProvider()])
        resolver = OpenSharePlaylistResolver(registry: registry, session: ProvidersStubURLProtocol.session())
    }

    override func tearDown() {
        ProvidersStubURLProtocol.reset()
        super.tearDown()
    }

    private func spotifyReference(_ input: String, file: StaticString = #filePath, line: UInt = #line) {
        guard case let .playlist(reference) = resolver.detect(input) else {
            return XCTFail("Expected a playlist for \(input), got \(resolver.detect(input))", file: file, line: line)
        }
        XCTAssertEqual(reference.provider, .spotify, file: file, line: line)
        XCTAssertEqual(reference.kind, .playlist, file: file, line: line)
        XCTAssertEqual(reference.id, playlistID, file: file, line: line)
        XCTAssertNil(reference.storefront, file: file, line: line)
        XCTAssertEqual(reference.canonicalURL?.absoluteString, "https://open.spotify.com/playlist/\(playlistID)", file: file, line: line)
    }

    private func invalid(_ input: String, file: StaticString = #filePath, line: UInt = #line) -> OpenShareError? {
        guard case let .invalid(error) = resolver.detect(input) else {
            XCTFail("Expected .invalid for \(input.prefix(80)), got \(resolver.detect(input))", file: file, line: line)
            return nil
        }
        return error
    }

    private func assertInvalidURL(_ input: String, file: StaticString = #filePath, line: UInt = #line) {
        guard case .invalidURL? = invalid(input, file: file, line: line) else {
            return XCTFail("Expected .invalidURL for \(input.prefix(80)), got \(resolver.detect(input))", file: file, line: line)
        }
    }

    private func assertNotAPlaylist(_ input: String, file: StaticString = #filePath, line: UInt = #line) {
        guard case .notAPlaylist? = invalid(input, file: file, line: line) else {
            return XCTFail("Expected .notAPlaylist for \(input), got \(resolver.detect(input))", file: file, line: line)
        }
    }

    // MARK: Spotify forms

    func testSpotifyLinkForms() {
        spotifyReference("https://open.spotify.com/playlist/\(playlistID)")
        spotifyReference("  https://open.spotify.com/playlist/\(playlistID)\n")
        spotifyReference("https://open.spotify.com/intl-de/playlist/\(playlistID)")
        spotifyReference("https://open.spotify.com/user/someone/playlist/\(playlistID)")
        spotifyReference("https://open.spotify.com/embed/playlist/\(playlistID)")
        spotifyReference("https://open.spotify.com/intl-pt/embed/playlist/\(playlistID)?utm_source=generator")
        spotifyReference("https://play.spotify.com/playlist/\(playlistID)")
        spotifyReference("https://OPEN.Spotify.com/playlist/\(playlistID)/")
        spotifyReference("https://open.spotify.com:443/playlist/\(playlistID)")
        spotifyReference("spotify:playlist:\(playlistID)")
        spotifyReference("spotify:user:someone:playlist:\(playlistID)")
        spotifyReference("open.spotify.com/playlist/\(playlistID)")
        spotifyReference("open.spotify.com/intl-fr/playlist/\(playlistID)?si=abc")
    }

    func testSpotifyTrackingParametersAreStripped() {
        spotifyReference("https://open.spotify.com/playlist/\(playlistID)?si=4f1c2d3e4a5b6c7d&utm_source=copy-link&pt=abcdef&nd=1#fragment")
    }

    func testSpotifyNonPlaylistLinksAreRejected() {
        assertNotAPlaylist("https://open.spotify.com/album/\(playlistID)")
        assertNotAPlaylist("https://open.spotify.com/track/\(playlistID)?si=abc")
        assertNotAPlaylist("https://open.spotify.com/artist/\(playlistID)")
        assertNotAPlaylist("https://open.spotify.com/episode/\(playlistID)")
        assertNotAPlaylist("https://open.spotify.com/show/\(playlistID)")
        assertNotAPlaylist("https://open.spotify.com/collection/tracks")
        assertNotAPlaylist("https://open.spotify.com/")
        assertNotAPlaylist("https://open.spotify.com/search/foo")
        assertNotAPlaylist("spotify:track:\(playlistID)")
        assertNotAPlaylist("spotify:album:\(playlistID)")
        assertNotAPlaylist("spotify:user:someone:collection")
        if case let .notAPlaylist(reason)? = invalid("https://open.spotify.com/album/\(playlistID)") {
            XCTAssertTrue(reason.contains("album"))
        }
    }

    func testSpotifyMalformedIDsAreRejected() {
        assertInvalidURL("https://open.spotify.com/playlist/short")
        assertInvalidURL("https://open.spotify.com/playlist/\(playlistID)X")
        assertInvalidURL("https://open.spotify.com/playlist/0123456789abcdefABCD-_")
        assertInvalidURL("https://open.spotify.com/playlist/0123456789abcdefABCD%2F")
        assertInvalidURL("https://open.spotify.com/playlist/")
        assertInvalidURL("https://open.spotify.com/playlist")
        assertInvalidURL("spotify:playlist:")
        assertInvalidURL("spotify:playlist:not-an-id")
        assertInvalidURL("spotify:playlist:\(playlistID):extra")
        assertInvalidURL("https://open.spotify.com/playlist/०१२३४५६७८९abcdefABCDEF")
    }

    // MARK: Apple Music forms

    func testAppleMusicCatalogPlaylist() {
        guard case let .playlist(reference) = resolver.detect("https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb?itsct=music_box&itscg=30200&ls=1&app=music&at=1000lHKX") else {
            return XCTFail("Expected a playlist")
        }
        XCTAssertEqual(reference.provider, .appleMusic)
        XCTAssertEqual(reference.kind, .playlist)
        XCTAssertEqual(reference.id, "pl.f4d106fed2bd41149aaacabb233eb5eb")
        XCTAssertEqual(reference.storefront, "us")
        XCTAssertEqual(reference.canonicalURL?.absoluteString, "https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb")
    }

    func testAppleMusicStorefrontsAndShortForm() {
        guard case let .playlist(british) = resolver.detect("https://music.apple.com/GB/playlist/pl.u-8aAVZAPsoXV6e3") else {
            return XCTFail("Expected a playlist")
        }
        XCTAssertEqual(british.storefront, "gb")
        XCTAssertEqual(british.id, "pl.u-8aAVZAPsoXV6e3")
        XCTAssertEqual(british.canonicalURL?.absoluteString, "https://music.apple.com/gb/playlist/pl.u-8aAVZAPsoXV6e3")

        guard case let .playlist(bare) = resolver.detect("music.apple.com/jp/playlist/x/pl.abc123") else {
            return XCTFail("Expected a playlist for a bare host")
        }
        XCTAssertEqual(bare.storefront, "jp")

        guard case let .playlist(embedded) = resolver.detect("https://embed.music.apple.com/de/playlist/mix/pl.abc123") else {
            return XCTFail("Expected a playlist for the embed host")
        }
        XCTAssertEqual(embedded.storefront, "de")
        XCTAssertEqual(embedded.canonicalURL?.host, "music.apple.com")
    }

    func testAppleMusicLibraryPlaylist() {
        guard case let .playlist(reference) = resolver.detect("https://music.apple.com/library/playlist/p.MoGJYM3CYXW09B?l=en-GB") else {
            return XCTFail("Expected a library playlist")
        }
        XCTAssertEqual(reference.kind, .libraryPlaylist)
        XCTAssertEqual(reference.id, "p.MoGJYM3CYXW09B")
        XCTAssertNil(reference.storefront)
        XCTAssertEqual(reference.canonicalURL?.absoluteString, "https://music.apple.com/library/playlist/p.MoGJYM3CYXW09B")
    }

    func testAppleMusicAlbum() {
        guard case let .playlist(reference) = resolver.detect("https://music.apple.com/fr/album/some-album/1440857781?uo=4") else {
            return XCTFail("Expected an album")
        }
        XCTAssertEqual(reference.kind, .album)
        XCTAssertEqual(reference.id, "1440857781")
        XCTAssertEqual(reference.storefront, "fr")
        XCTAssertEqual(reference.canonicalURL?.absoluteString, "https://music.apple.com/fr/album/some-album/1440857781")
    }

    func testAppleMusicNonPlaylistLinksAreRejected() {
        assertNotAPlaylist("https://music.apple.com/us/album/some-album/1440857781?i=1440857907")
        assertNotAPlaylist("https://music.apple.com/us/song/some-song/1440857907")
        assertNotAPlaylist("https://music.apple.com/us/artist/someone/159260351")
        assertNotAPlaylist("https://music.apple.com/us/station/pure-pop/ra.686227433")
        assertNotAPlaylist("https://music.apple.com/us/browse")
        assertNotAPlaylist("https://music.apple.com/")
        assertInvalidURL("https://music.apple.com/us/playlist/todays-hits")
        assertInvalidURL("https://music.apple.com/us/playlist/todays-hits/pl.bad_id!")
        assertInvalidURL("https://music.apple.com/us/album/some-album/not-a-number")
    }

    // MARK: Rejections

    func testEmptyInput() {
        XCTAssertEqual(resolver.detect(""), .empty)
        XCTAssertEqual(resolver.detect("   \n\t "), .empty)
    }

    func testInsecureAndForeignSchemesAreRejected() {
        assertInvalidURL("http://open.spotify.com/playlist/\(playlistID)")
        assertInvalidURL("HTTP://open.spotify.com/playlist/\(playlistID)")
        assertInvalidURL("file:///etc/passwd")
        assertInvalidURL("file://open.spotify.com/playlist/\(playlistID)")
        assertInvalidURL("javascript:alert(1)")
        assertInvalidURL("javascript://open.spotify.com/playlist/\(playlistID)")
        assertInvalidURL("data:text/html;base64,PHNjcmlwdD4=")
        assertInvalidURL("ftp://open.spotify.com/playlist/\(playlistID)")
        assertInvalidURL("blob:https://open.spotify.com/\(playlistID)")
        assertInvalidURL("myapp://open.spotify.com/playlist/\(playlistID)")
        assertInvalidURL("https:open.spotify.com/playlist/\(playlistID)")
        assertInvalidURL("//open.spotify.com/playlist/\(playlistID)")
        assertInvalidURL("just some words")
        assertInvalidURL("playlist")
        if case let .invalidURL(reason)? = invalid("http://open.spotify.com/playlist/\(playlistID)") {
            XCTAssertTrue(reason.contains("https"))
        }
    }

    func testCredentialsPortsAndIPLiteralsAreRejected() {
        assertInvalidURL("https://user:pass@open.spotify.com/playlist/\(playlistID)")
        assertInvalidURL("https://user@open.spotify.com/playlist/\(playlistID)")
        assertInvalidURL("https://open.spotify.com@evil.example/playlist/\(playlistID)")
        assertInvalidURL("https://open.spotify.com:8443/playlist/\(playlistID)")
        assertInvalidURL("https://open.spotify.com:80/playlist/\(playlistID)")
        assertInvalidURL("https://127.0.0.1/playlist/\(playlistID)")
        assertInvalidURL("https://192.168.1.10/playlist/\(playlistID)")
        assertInvalidURL("https://[::1]/playlist/\(playlistID)")
        assertInvalidURL("https://[2001:db8::1]/playlist/\(playlistID)")
        assertInvalidURL("https://2130706433/playlist/\(playlistID)")
        assertInvalidURL("https://0x7f.0.0.1/playlist/\(playlistID)")
        assertInvalidURL("https:///playlist/\(playlistID)")
    }

    func testUnsupportedHosts() {
        XCTAssertEqual(invalid("https://example.com/playlist/\(playlistID)"), .unsupportedProvider(host: "example.com"))
        XCTAssertEqual(invalid("https://open.spotify.com.evil.example/playlist/\(playlistID)"), .unsupportedProvider(host: "open.spotify.com.evil.example"))
        XCTAssertEqual(invalid("https://evil.example/open.spotify.com/playlist/\(playlistID)"), .unsupportedProvider(host: "evil.example"))
        XCTAssertEqual(invalid("https://evil.example/#@open.spotify.com/playlist/\(playlistID)"), .unsupportedProvider(host: "evil.example"))
        XCTAssertEqual(invalid("https://www.youtube.com/playlist?list=PL1234567890"), .unsupportedProvider(host: "www.youtube.com"))
        XCTAssertEqual(invalid("https://spotify.com/playlist/\(playlistID)"), .unsupportedProvider(host: "spotify.com"))
        // A bare host is only completed for hosts a registered provider lists.
        assertInvalidURL("example.com/playlist/\(playlistID)")
    }

    func testOverlongInputIsRejected() {
        let long = "https://open.spotify.com/playlist/\(playlistID)?x=" + String(repeating: "a", count: OpenShareLimits.maxURLLength)
        assertInvalidURL(long)
        let justUnder = "https://open.spotify.com/playlist/\(playlistID)?x=" + String(repeating: "a", count: 1_000)
        spotifyReference(justUnder)
    }

    func testWhitespaceAndControlCharactersAreRejected() {
        assertInvalidURL("https://open.spotify.com/playlist/\(playlistID) https://open.spotify.com/playlist/\(playlistID)")
        assertInvalidURL("https://open.spotify.com/play list/\(playlistID)")
        assertInvalidURL("https://open.spotify.com/playlist/\(playlistID)\nextra")
        assertInvalidURL("https://open.spotify.com/playlist/\(playlistID)\u{0}")
        assertInvalidURL("https://open.spotify.com/playlist/\u{7}\(playlistID)")
        assertInvalidURL("https://open.spotify.com\\@evil.example/playlist/\(playlistID)")
        assertInvalidURL("https://open.spotify.com/playlist/\u{202E}\(playlistID)")
        assertInvalidURL("spotify:playlist:\(playlistID) x")
    }

    // MARK: Short links

    func testShortLinksAreDetectedNotResolved() {
        XCTAssertEqual(
            resolver.detect("https://spotify.link/AbCdEfGhIj"),
            .shortLink(provider: .spotify, url: URL(string: "https://spotify.link/AbCdEfGhIj")!)
        )
        XCTAssertEqual(
            resolver.detect("spotify.app.link/XyZ?_p=c1"),
            .shortLink(provider: .spotify, url: URL(string: "https://spotify.app.link/XyZ?_p=c1")!)
        )
        assertInvalidURL("http://spotify.link/AbCdEfGhIj")
        assertNotAPlaylist("https://spotify.link/")
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 0)
    }

    func testResolveReturnsPlaylistLinksWithoutAnyRequest() async throws {
        let reference = try await resolver.resolve("https://open.spotify.com/playlist/\(playlistID)?si=x")
        XCTAssertEqual(reference.id, playlistID)
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 0)
    }

    func testResolveThrowsForEmptyAndInvalidInput() async {
        let empty = await providersAssertThrows(try await resolver.resolve("  "))
        guard case .invalidURL? = empty else { return XCTFail("Expected .invalidURL") }
        let unsupported = await providersAssertThrows(try await resolver.resolve("https://example.com/x"))
        XCTAssertEqual(unsupported, .unsupportedProvider(host: "example.com"))
        let track = await providersAssertThrows(try await resolver.resolve("https://open.spotify.com/track/\(playlistID)"))
        guard case .notAPlaylist? = track else { return XCTFail("Expected .notAPlaylist") }
    }

    func testShortLinkExpandsThroughTwoHops() async throws {
        let id = playlistID
        ProvidersStubURLProtocol.install { request in
            switch request.url?.absoluteString {
            case "https://spotify.link/AbCdEfGhIj": return .redirect("https://spotify.app.link/AbCdEfGhIj?_p=c1", status: 307)
            case "https://spotify.app.link/AbCdEfGhIj?_p=c1": return .redirect("https://open.spotify.com/playlist/\(id)?si=tracking&utm_medium=share")
            default: return .json("", status: 500)
            }
        }
        let reference = try await resolver.resolve("https://spotify.link/AbCdEfGhIj")
        XCTAssertEqual(reference, OpenSharePlaylistReference(
            provider: .spotify, kind: .playlist, id: id, canonicalURL: URL(string: "https://open.spotify.com/playlist/\(id)")
        ))
        let requests = ProvidersStubURLProtocol.requests
        XCTAssertEqual(requests.map { $0.url?.host }, ["spotify.link", "spotify.app.link"])
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "HEAD" })
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil && $0.value(forHTTPHeaderField: "Cookie") == nil })
        XCTAssertTrue(requests.allSatisfy { $0.timeoutInterval <= 30 })
    }

    func testRelativeRedirectsAreResolvedAgainstTheCurrentHop() async throws {
        let id = playlistID
        ProvidersStubURLProtocol.install { request in
            switch request.url?.absoluteString {
            case "https://spotify.link/a": return .redirect("/b")
            case "https://spotify.link/b": return .redirect("https://open.spotify.com/playlist/\(id)")
            default: return .json("", status: 500)
            }
        }
        let reference = try await resolver.resolve("https://spotify.link/a")
        XCTAssertEqual(reference.id, id)
    }

    func testRedirectToUnlistedHostIsRefused() async {
        let id = playlistID
        ProvidersStubURLProtocol.install { _ in .redirect("https://evil.example/playlist/\(id)") }
        let error = await providersAssertThrows(try await resolver.resolve("https://spotify.link/AbCdEfGhIj"))
        guard case .invalidURL? = error else { return XCTFail("Expected .invalidURL, got \(String(describing: error))") }
        XCTAssertEqual(ProvidersStubURLProtocol.requests.map { $0.url?.host }, ["spotify.link"])
    }

    func testRedirectToAnotherProvidersHostIsRefused() async {
        ProvidersStubURLProtocol.install { _ in .redirect("https://music.apple.com/us/playlist/x/pl.abc123") }
        let error = await providersAssertThrows(try await resolver.resolve("https://spotify.link/AbCdEfGhIj"))
        guard case .invalidURL? = error else { return XCTFail("Expected .invalidURL, got \(String(describing: error))") }
    }

    func testDowngradeToHTTPIsRefused() async {
        let id = playlistID
        ProvidersStubURLProtocol.install { _ in .redirect("http://open.spotify.com/playlist/\(id)") }
        let error = await providersAssertThrows(try await resolver.resolve("https://spotify.link/AbCdEfGhIj"))
        guard case .invalidURL? = error else { return XCTFail("Expected .invalidURL, got \(String(describing: error))") }
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 1)
    }

    func testRedirectsWithCredentialsOrPortsAreRefused() async {
        let id = playlistID
        for location in ["https://u:p@open.spotify.com/playlist/\(id)", "https://open.spotify.com:8443/playlist/\(id)", "javascript:alert(1)", "file:///etc/passwd"] {
            ProvidersStubURLProtocol.install { _ in .redirect(location) }
            let error = await providersAssertThrows(try await resolver.resolve("https://spotify.link/AbCdEfGhIj"))
            guard case .invalidURL? = error else { return XCTFail("Expected .invalidURL for \(location), got \(String(describing: error))") }
            XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 1, location)
        }
    }

    func testRedirectLoopIsRefused() async {
        ProvidersStubURLProtocol.install { request in
            request.url?.path == "/a" ? .redirect("https://spotify.link/b") : .redirect("https://spotify.link/a")
        }
        let error = await providersAssertThrows(try await resolver.resolve("https://spotify.link/a"))
        guard case let .invalidURL(reason)? = error else { return XCTFail("Expected .invalidURL, got \(String(describing: error))") }
        XCTAssertTrue(reason.contains("loop"))
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 2)
    }

    func testTooManyRedirectsAreRefused() async {
        ProvidersStubURLProtocol.install { request in
            let n = Int(request.url?.lastPathComponent ?? "") ?? 0
            return .redirect("https://spotify.link/\(n + 1)")
        }
        let error = await providersAssertThrows(try await resolver.resolve("https://spotify.link/0"))
        guard case let .invalidURL(reason)? = error else { return XCTFail("Expected .invalidURL, got \(String(describing: error))") }
        XCTAssertTrue(reason.contains("too many"))
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, OpenShareLimits.maxRedirects)
    }

    func testHeadNotAllowedFallsBackToGet() async throws {
        let id = playlistID
        ProvidersStubURLProtocol.install { request in
            if request.httpMethod == "HEAD" { return ProvidersStubURLProtocol.Stub(status: 405, headers: ["Allow": "GET"]) }
            var stub = ProvidersStubURLProtocol.Stub.redirect("https://open.spotify.com/playlist/\(id)?si=x")
            stub.body = Data(repeating: 0x20, count: 64 * 1024)
            return stub
        }
        let reference = try await resolver.resolve("https://spotify.link/AbCdEfGhIj")
        XCTAssertEqual(reference.id, id)
        XCTAssertEqual(ProvidersStubURLProtocol.requests.map(\.httpMethod), ["HEAD", "GET"])
    }

    func testShortLinkThatDoesNotRedirectIsNotAPlaylist() async {
        ProvidersStubURLProtocol.install { _ in ProvidersStubURLProtocol.Stub(status: 200, body: Data("<html>open in app</html>".utf8)) }
        let error = await providersAssertThrows(try await resolver.resolve("https://spotify.link/AbCdEfGhIj"))
        guard case .invalidURL? = error else { return XCTFail("Expected .invalidURL, got \(String(describing: error))") }
    }

    func testShortLinkToATrackIsRejectedAsNotAPlaylist() async {
        let id = playlistID
        ProvidersStubURLProtocol.install { _ in .redirect("https://open.spotify.com/track/\(id)") }
        let error = await providersAssertThrows(try await resolver.resolve("https://spotify.link/AbCdEfGhIj"))
        guard case .notAPlaylist? = error else { return XCTFail("Expected .notAPlaylist, got \(String(describing: error))") }
    }

    func testMissingShortLinkAndTransportFailures() async {
        ProvidersStubURLProtocol.install { _ in .json("", status: 404) }
        let missing = await providersAssertThrows(try await resolver.resolve("https://spotify.link/gone"))
        XCTAssertEqual(missing, .notFound("That short link"))
        ProvidersStubURLProtocol.install { _ in throw URLError(.timedOut) }
        let timeout = await providersAssertThrows(try await resolver.resolve("https://spotify.link/slow"))
        guard case .network? = timeout else { return XCTFail("Expected .network") }
    }

    func testCancelledResolutionThrowsCancellation() async {
        ProvidersStubURLProtocol.install { _ in ProvidersStubURLProtocol.Stub(status: 302, headers: ["Location": "https://spotify.link/next"], delay: 5) }
        let resolver = resolver!
        let task = Task { try await resolver.resolve("https://spotify.link/AbCdEfGhIj") }
        try? await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    // MARK: Custom providers

    func testProviderRegisteredAtRunTimeIsDetected() {
        XCTAssertEqual(invalid("https://playlists.radio.example/show/morning-42"), .unsupportedProvider(host: "playlists.radio.example"))
        registry.register(CommunityRadioProvider())

        XCTAssertEqual(
            resolver.detect("https://playlists.radio.example/show/morning-42?utm_campaign=x&keep=1#top"),
            .playlist(OpenSharePlaylistReference(
                provider: "communityRadio", id: "morning-42", canonicalURL: URL(string: "https://playlists.radio.example/show/morning-42?keep=1")
            ))
        )
        XCTAssertEqual(
            resolver.detect("playlists.radio.example/show/evening"),
            .playlist(OpenSharePlaylistReference(
                provider: "communityRadio", id: "evening", canonicalURL: URL(string: "https://playlists.radio.example/show/evening")
            ))
        )
        XCTAssertEqual(resolver.detect("radio:show:late-night"), .playlist(OpenSharePlaylistReference(provider: "communityRadio", id: "late-night")))
        assertNotAPlaylist("https://playlists.radio.example/about")
        assertInvalidURL("http://playlists.radio.example/show/morning-42")
        spotifyReference("https://open.spotify.com/playlist/\(playlistID)")

        registry.unregister("communityRadio")
        XCTAssertEqual(invalid("https://playlists.radio.example/show/morning-42"), .unsupportedProvider(host: "playlists.radio.example"))
    }

    func testSupportedProvidersDescription() {
        XCTAssertEqual(resolver.supportedProvidersDescription, "Spotify and Apple Music playlist links")
        registry.register(CommunityRadioProvider())
        XCTAssertEqual(resolver.supportedProvidersDescription, "Spotify, Apple Music and Community Radio playlist links")
        registry.unregister(.appleMusic)
        registry.unregister("communityRadio")
        XCTAssertEqual(resolver.supportedProvidersDescription, "Spotify playlist links")
        XCTAssertEqual(OpenSharePlaylistResolver(registry: OpenShareProviderRegistry()).supportedProvidersDescription, "Playlist links")
    }

    // MARK: Tracking parameters

    func testStrippingTracking() throws {
        func strip(_ raw: String) throws -> String {
            OpenSharePlaylistResolver.strippingTracking(try XCTUnwrap(URL(string: raw))).absoluteString
        }
        XCTAssertEqual(try strip("https://open.spotify.com/playlist/abc?si=123&utm_source=x&UTM_Medium=y&feature=share"), "https://open.spotify.com/playlist/abc")
        XCTAssertEqual(try strip("https://music.apple.com/us/album/a/1?i=2&itsct=x&itscg=y&at=z&ct=c&mt=1&uo=4&ls=1&app=music&l=fr"), "https://music.apple.com/us/album/a/1?i=2&l=fr")
        XCTAssertEqual(try strip("https://example.org/p?list=PL1&pt=a&nd=1&context=c&dl_branch=1&_branch_match_id=9#frag"), "https://example.org/p?list=PL1")
        XCTAssertEqual(try strip("https://example.org/p?q=a%20b&name=caf%C3%A9"), "https://example.org/p?q=a%20b&name=caf%C3%A9")
        XCTAssertEqual(try strip("https://example.org/p"), "https://example.org/p")
        XCTAssertEqual(try strip("https://example.org/p#section"), "https://example.org/p")
        XCTAssertEqual(try strip("https://example.org/p?simple=1&site=2"), "https://example.org/p?simple=1&site=2")
    }
}
