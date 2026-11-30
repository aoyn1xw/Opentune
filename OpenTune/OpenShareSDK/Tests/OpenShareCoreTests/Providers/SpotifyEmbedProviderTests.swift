import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OpenShareCore

/**
 * Tests for the credential-free Spotify embed-page provider. All page HTML below is
 * SYNTHETIC: it mirrors the live embed page's rendered text as observed 2026-11-30
 * (numbered rows, title/artist/duration lines, an `E` badge element before the artist
 * names) — it is not a copy of Spotify's page source.
 */
final class SpotifyEmbedProviderTests: XCTestCase {
    private let id = "0123456789abcdefABCDEF"

    override func setUp() {
        super.setUp()
        ProvidersStubURLProtocol.reset()
    }

    override func tearDown() {
        ProvidersStubURLProtocol.reset()
        super.tearDown()
    }

    private func provider() -> SpotifyEmbedProvider {
        SpotifyEmbedProvider(fetcher: OpenSharePublicPageFetcher(
            session: ProvidersStubURLProtocol.session(), sleep: { _ in }
        ))
    }

    private var reference: OpenSharePlaylistReference {
        OpenSharePlaylistReference(
            provider: .spotify, id: id,
            canonicalURL: URL(string: "https://open.spotify.com/playlist/\(id)")
        )
    }

    // MARK: Fixtures

    /** Five rows in the embed page's shape, including the explicit-badge variants. */
    private var embedHTML: String {
        """
        <!DOCTYPE html><html><head><title>Road Trip - Spotify | Spotify</title></head><body>
        <script type="application/json">{"fake": "1. Not A Track\\nNo Artist\\n9:99"}</script>
        <div><div>1.</div><div><h3>Babydoll</h3><div>Jamie Miller</div></div><div>02:58</div></div>
        <div><div>2.</div><div><h3>stupid song</h3><div><span>E</span><span>Olivia Rodrigo</span></div></div><div>03:29</div></div>
        <div><div>3.</div><div><h3>DtMF</h3><div>EBad Bunny</div></div><div>03:57</div></div>
        <div><div>4.</div><div><h3>PRIMA</h3><div>EADÉLA</div></div><div>03:01</div></div>
        <div><div>5.</div><div><h3>Rock &amp; Roll</h3><div>KAROL G, Judeline, rusowsky</div></div><div>03:45</div></div>
        <div><div><span>6.</span> <span>Same Line Title</span></div><div>Tate McRae</div><div>03:28</div></div>
        </body></html>
        """
    }

    private var oEmbedJSON: String {
        """
        {"title":"Road Trip","author_name":"Sam Example","author_url":"https://open.spotify.com/user/sam",\
        "thumbnail_url":"https://i.scdn.co/image/abc123","thumbnail_width":300,"thumbnail_height":300,\
        "type":"rich","provider_name":"Spotify"}
        """
    }

    private func stubEmbedPage(_ html: String? = nil, oEmbed: String? = nil, status: Int = 200) {
        let page = html ?? embedHTML
        let cover = oEmbed ?? oEmbedJSON
        ProvidersStubURLProtocol.install { request in
            guard let url = request.url else { throw URLError(.badURL) }
            if url.path.hasPrefix("/embed/playlist/") {
                return .init(status: status, body: Data(page.utf8))
            }
            if url.path == "/oembed" {
                return .json(cover)
            }
            return .init(status: 404)
        }
    }

    // MARK: Declaration

    func testProviderDeclaration() {
        let provider = provider()
        XCTAssertEqual(provider.id, .spotify)
        XCTAssertEqual(provider.displayName, "Spotify")
        XCTAssertEqual(provider.authorizationRequirement, .none)
        XCTAssertNil(provider.authenticator)
        XCTAssertEqual(provider.capabilities, [.publicPlaylists, .artwork, .explicitFlags, .summaries, .shortLinks])
        XCTAssertFalse(provider.capabilities.contains(.isrc))
        XCTAssertFalse(provider.capabilities.contains(.albums))
        XCTAssertFalse(provider.capabilities.contains(.privatePlaylists))
        let hosts = Set(provider.urlPatterns.flatMap(\.hosts))
        XCTAssertEqual(hosts, ["open.spotify.com", "play.spotify.com", "spotify.link", "spotify.app.link"])
        XCTAssertTrue(provider.urlPatterns.contains { $0.hosts.isEmpty && $0.example.hasPrefix("spotify:playlist:") })
    }

    func testRecognize() {
        let provider = provider()
        XCTAssertEqual(provider.recognize("https://open.spotify.com/playlist/\(id)?si=abc"), .playlist(reference))
        XCTAssertEqual(provider.recognize("spotify:playlist:\(id)"), .playlist(reference))
        XCTAssertEqual(provider.recognize("https://open.spotify.com/embed/playlist/\(id)"), .playlist(reference))
        XCTAssertEqual(provider.recognize("https://spotify.link/abc"), .shortLink(URL(string: "https://spotify.link/abc")!))
        XCTAssertEqual(provider.recognize("https://music.apple.com/us/playlist/x/pl.abc"), .notRecognized)
        XCTAssertEqual(provider.recognize("http://open.spotify.com/playlist/\(id)"), .notRecognized)
        XCTAssertEqual(provider.recognize(""), .notRecognized)
        guard case .rejected(.notAPlaylist) = provider.recognize("https://open.spotify.com/track/\(id)") else {
            return XCTFail("A track link is Spotify's, but not a playlist")
        }
    }

    // MARK: Parsing

    func testPlaylistParsesRows() async throws {
        stubEmbedPage()
        let playlist = try await provider().playlist(for: reference, progress: nil)
        XCTAssertEqual(playlist.title, "Road Trip")
        XCTAssertEqual(playlist.tracks.count, 6, "The script block's fake row must not parse")
        XCTAssertEqual(playlist.tracks[0].title, "Babydoll")
        XCTAssertEqual(playlist.tracks[0].artists.map(\.name), ["Jamie Miller"])
        XCTAssertEqual(playlist.tracks[0].durationMs, 178_000)
        XCTAssertNil(playlist.tracks[0].isExplicit)
        XCTAssertEqual(playlist.tracks[1].title, "stupid song")
        XCTAssertEqual(playlist.tracks[1].isExplicit, true, "E badge as its own element")
        XCTAssertEqual(playlist.tracks[1].artists.map(\.name), ["Olivia Rodrigo"])
        XCTAssertEqual(playlist.tracks[2].title, "DtMF")
        XCTAssertEqual(playlist.tracks[2].isExplicit, true, "E badge glued to the first artist")
        XCTAssertEqual(playlist.tracks[2].artists.map(\.name), ["Bad Bunny"])
        XCTAssertEqual(playlist.tracks[3].title, "PRIMA")
        XCTAssertNil(playlist.tracks[3].isExplicit, "An artist name that merely starts with E is not a badge")
        XCTAssertEqual(playlist.tracks[3].artists.map(\.name), ["EADÉLA"])
        XCTAssertEqual(playlist.tracks[4].title, "Rock & Roll", "HTML entities are decoded")
        XCTAssertEqual(playlist.tracks[4].artists.map(\.name), ["KAROL G", "Judeline", "rusowsky"])
        XCTAssertEqual(playlist.tracks[5].title, "Same Line Title", "Number and title may share a line")
        XCTAssertEqual(playlist.tracks[5].durationMs, 208_000)
        XCTAssertNil(playlist.metadata?["possiblyTruncated"], "Six tracks are not truncated")
        XCTAssertEqual(playlist.artwork?.url.absoluteString, "https://i.scdn.co/image/abc123")
        XCTAssertEqual(playlist.source.provider, .spotify)
        XCTAssertEqual(playlist.source.playlistID, id)
        // Every track keeps its position, and nothing is invented.
        XCTAssertEqual(playlist.tracks.map(\.position), [0, 1, 2, 3, 4, 5])
        XCTAssertTrue(playlist.tracks.allSatisfy { $0.isrc == nil && $0.album == nil && $0.sourceID == nil })
    }

    func testProgressReportsLoadedCountWithoutTotal() async throws {
        stubEmbedPage()
        let seen = ProvidersTestBox<OpenShareRetrievalProgress?>(nil)
        _ = try await provider().playlist(for: reference) { progress in seen.update { $0 = progress } }
        XCTAssertEqual(seen.value?.loadedTracks, 6)
        XCTAssertNil(seen.value?.totalTracks, "The embed page states no total")
    }

    func testSummaryUsesPageTitleAndOEmbedCover() async throws {
        stubEmbedPage()
        let summary = try await provider().summary(for: reference)
        XCTAssertEqual(summary.title, "Road Trip")
        XCTAssertEqual(summary.trackCount, 6)
        XCTAssertEqual(summary.artwork?.url.absoluteString, "https://i.scdn.co/image/abc123")
        XCTAssertEqual(summary.source.playlistID, id)
    }

    func testEmptyPlaylistIsEmptyNotAnError() async throws {
        stubEmbedPage(
            """
            <!DOCTYPE html><html><head><title>Empty - Spotify | Spotify</title></head><body>
            <div><h1>Empty</h1></div>
            </body></html>
            """, oEmbed: #"{"title":"Empty"}"#
        )
        let playlist = try await provider().playlist(for: reference, progress: nil)
        XCTAssertEqual(playlist.title, "Empty")
        XCTAssertTrue(playlist.tracks.isEmpty)
    }

    func testZeroTracksWithoutTitleIsALayoutError() async throws {
        stubEmbedPage("<!DOCTYPE html><html><head></head><body><div>Something else entirely</div></body></html>")
        let error = await providersAssertThrows(try await provider().playlist(for: reference, progress: nil))
        guard case let .unsupportedFormat(message) = error else {
            return XCTFail("Expected a layout-change error, got \(String(describing: error))")
        }
        XCTAssertTrue(message.contains("changed the way"), message)
        XCTAssertTrue(message.contains("Import a playlist file"), message)
    }

    func testRowsWithoutDurationsAreALayoutError() async throws {
        stubEmbedPage(
            """
            <!DOCTYPE html><html><head><title>No Times - Spotify | Spotify</title></head><body>
            <div><div>1.</div><div><h3>Song One</h3><div>Some Artist</div></div><div>no time here</div></div>
            </body></html>
            """
        )
        let error = await providersAssertThrows(try await provider().playlist(for: reference, progress: nil))
        guard case .unsupportedFormat = error else {
            return XCTFail("Expected a layout-change error, got \(String(describing: error))")
        }
    }

    func testExactly100TracksIsPossiblyTruncated() async throws {
        var rows = "<!DOCTYPE html><html><head><title>Big - Spotify | Spotify</title></head><body>"
        for number in 1...100 {
            rows += "<div><div>\(number).</div><div><h3>Song \(number)</h3><div>Artist \(number)</div></div><div>03:00</div></div>"
        }
        rows += "</body></html>"
        stubEmbedPage(rows)
        let retrieved = try await provider().retrieve(reference)
        XCTAssertEqual(retrieved.tracks.count, 100)
        XCTAssertTrue(retrieved.possiblyTruncated)
        let playlist = try await provider().playlist(for: reference, progress: nil)
        XCTAssertTrue(playlist.metadata?["possiblyTruncated"] == .bool(true))
        XCTAssertNil(playlist.metadata?["expectedTotal"])
    }

    func testFewerThan100TracksIsNotTruncated() async throws {
        var rows = "<!DOCTYPE html><html><head><title>Small - Spotify | Spotify</title></head><body>"
        for number in 1...99 {
            rows += "<div><div>\(number).</div><div><h3>Song \(number)</h3><div>Artist \(number)</div></div><div>03:00</div></div>"
        }
        rows += "</body></html>"
        stubEmbedPage(rows)
        let retrieved = try await provider().retrieve(reference)
        XCTAssertEqual(retrieved.tracks.count, 99)
        XCTAssertFalse(retrieved.possiblyTruncated)
    }

    // MARK: Network behaviour

    func testPrivateOrDeletedPlaylistIsNotFound() async throws {
        stubEmbedPage(status: 404)
        let error = await providersAssertThrows(try await provider().playlist(for: reference, progress: nil))
        guard case .notFound = error else {
            return XCTFail("Expected .notFound, got \(String(describing: error))")
        }
    }

    func testRateLimitRetriesOnceThenSucceeds() async throws {
        let calls = ProvidersTestBox(0)
        let embedHTML = self.embedHTML
        let oEmbedJSON = self.oEmbedJSON
        ProvidersStubURLProtocol.install { request in
            guard let url = request.url else { throw URLError(.badURL) }
            if url.path.hasPrefix("/embed/playlist/") {
                let count = calls.update { $0 += 1; return $0 }
                if count == 1 {
                    return .init(status: 429, headers: ["Retry-After": "1"])
                }
                return .init(status: 200, body: Data(embedHTML.utf8))
            }
            if url.path == "/oembed" { return .json(oEmbedJSON) }
            return .init(status: 404)
        }
        let playlist = try await provider().playlist(for: reference, progress: nil)
        XCTAssertEqual(playlist.tracks.count, 6)
        XCTAssertEqual(ProvidersStubURLProtocol.requests(toHost: "open.spotify.com").count, 3, "Embed twice + oEmbed once")
    }

    func testRateLimitTwiceIsReported() async throws {
        let oEmbedJSON = self.oEmbedJSON
        ProvidersStubURLProtocol.install { request in
            guard let url = request.url else { throw URLError(.badURL) }
            if url.path.hasPrefix("/embed/playlist/") {
                return .init(status: 429, headers: ["Retry-After": "1"])
            }
            if url.path == "/oembed" { return .json(oEmbedJSON) }
            return .init(status: 404)
        }
        let error = await providersAssertThrows(try await provider().playlist(for: reference, progress: nil))
        guard case .rateLimited = error else {
            return XCTFail("Expected .rateLimited, got \(String(describing: error))")
        }
    }

    func testOnlyPublicHostsNoAuthHeadersNoMainPlayerPage() async throws {
        stubEmbedPage()
        _ = try await provider().playlist(for: reference, progress: nil)
        let requests = ProvidersStubURLProtocol.requests
        XCTAssertFalse(requests.isEmpty)
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil }, "No credentials are ever sent")
        XCTAssertTrue(requests.allSatisfy { $0.url?.host == "open.spotify.com" })
        XCTAssertTrue(requests.allSatisfy { request in
            let path = request.url?.path ?? ""
            return path.hasPrefix("/embed/playlist/") || path == "/oembed"
        }, "Never the main web player page, never an internal API")
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent")?.contains("Mozilla") == true })
    }

    func testOEmbedFailureDegradesToPageOnly() async throws {
        let embedHTML = self.embedHTML
        ProvidersStubURLProtocol.install { request in
            guard let url = request.url else { throw URLError(.badURL) }
            if url.path.hasPrefix("/embed/playlist/") { return .init(status: 200, body: Data(embedHTML.utf8)) }
            if url.path == "/oembed" { return .init(status: 500) }
            return .init(status: 404)
        }
        let playlist = try await provider().playlist(for: reference, progress: nil)
        XCTAssertEqual(playlist.tracks.count, 6)
        XCTAssertEqual(playlist.title, "Road Trip")
        XCTAssertNil(playlist.artwork, "A failed oEmbed must not fail the transfer")
    }
}
