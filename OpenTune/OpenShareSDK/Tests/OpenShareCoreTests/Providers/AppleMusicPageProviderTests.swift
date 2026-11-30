import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OpenShareCore

/**
 * Tests for the credential-free Apple Music page provider and the iTunes Search
 * enricher. All page payloads below are SYNTHETIC: the JSON-LD mirrors the schema.org
 * MusicPlaylist shape and the server-data blob mirrors the nested-JSON shape the live
 * pages expose as observed 2026-11-30 — they are not copies of Apple's page source.
 * The blob fixture deliberately carries a token field to prove it is never used.
 */
final class AppleMusicPageProviderTests: XCTestCase {
    private let playlistID = "pl.f4d106fed2bd41149aaacabb233eb5eb"

    override func setUp() {
        super.setUp()
        ProvidersStubURLProtocol.reset()
    }

    override func tearDown() {
        ProvidersStubURLProtocol.reset()
        super.tearDown()
    }

    private func provider() -> AppleMusicPageProvider {
        AppleMusicPageProvider(fetcher: OpenSharePublicPageFetcher(
            session: ProvidersStubURLProtocol.session(), sleep: { _ in }
        ))
    }

    private var reference: OpenSharePlaylistReference {
        OpenSharePlaylistReference(
            provider: .appleMusic, id: playlistID, storefront: "us",
            canonicalURL: URL(string: "https://music.apple.com/us/playlist/todays-hits/\(playlistID)")
        )
    }

    // MARK: Fixtures

    private var jsonLDHTML: String {
        """
        <!DOCTYPE html><html><head>
        <title>Today's Hits - Playlist - Apple Music</title>
        <meta name="description" content="Today's Hits is home to the biggest songs in pop, hip-hop, R&amp;B and more. 70 Songs.">
        <meta property="og:image" content="https://is1-ssl.mzstatic.com/image/thumb/Music/abc/600x600bb.jpg">
        <script type="application/ld+json">
        {"@context":"https://schema.org","@type":"MusicPlaylist","name":"Today's Hits",
        "track":[
        {"@type":"MusicRecording","name":"Housewife","byArtist":{"@type":"MusicGroup","name":"Tate McRae"},"duration":"PT3M28S","inAlbum":{"@type":"MusicAlbum","name":"So Close To What"}},
        {"@type":"MusicRecording","name":"stupid song","byArtist":{"@type":"MusicGroup","name":"Olivia Rodrigo"},"duration":"PT3M29S","inAlbum":{"@type":"MusicAlbum","name":"you seem pretty sad for a girl so in love"}},
        {"@type":"MusicRecording","name":"DtMF","byArtist":{"@type":"MusicGroup","name":"Bad Bunny"},"duration":"PT3M57S"}
        ]}
        </script>
        </head><body></body></html>
        """
    }

    private var blobHTML: String {
        """
        <!DOCTYPE html><html><head>
        <title>Chill Mix - Playlist - Apple Music</title>
        <meta name="description" content="Songs to unwind to. 2 Songs.">
        </head><body>
        <script>
        window.__APPLE_MUSIC_DATA__ = {"data":{"sections":[{"items":[
        {"title":"Housewife","subtitle":"Tate McRae","duration":"3:28"},
        {"title":"stupid song","subtitle":"Olivia Rodrigo","duration":"3:29"}
        ]}]},"token":"this-token-must-never-be-used","developerToken":"neither-must-this"};
        </script>
        </body></html>
        """
    }

    private var iTunesEmptyJSON: String { #"{"resultCount":0,"results":[]}"# }

    private var iTunesMatchJSON: String {
        """
        {"resultCount":1,"results":[
        {"trackName":"Housewife","artistName":"Tate McRae","collectionName":"So Close To What","trackTimeMillis":208000,
        "trackExplicitness":"notExplicit","discNumber":1,"trackNumber":3,"releaseDate":"2025-02-21T08:00:00Z",
        "artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/xyz/100x100bb.jpg"}
        ]}
        """
    }

    private func stubPage(_ html: String? = nil, iTunes: String? = nil, status: Int = 200) {
        let page = html ?? jsonLDHTML
        let enrichment = iTunes ?? iTunesEmptyJSON
        ProvidersStubURLProtocol.install { request in
            guard let url = request.url else { throw URLError(.badURL) }
            if url.host == "music.apple.com" {
                return .init(status: status, body: Data(page.utf8))
            }
            if url.host == "itunes.apple.com" {
                return .json(enrichment)
            }
            return .init(status: 404)
        }
    }

    // MARK: Declaration

    func testProviderDeclaration() {
        let provider = provider()
        XCTAssertEqual(provider.id, .appleMusic)
        XCTAssertEqual(provider.displayName, "Apple Music")
        XCTAssertEqual(provider.authorizationRequirement, .none)
        XCTAssertNil(provider.authenticator)
        XCTAssertEqual(
            provider.capabilities,
            [.publicPlaylists, .albums, .artwork, .descriptions, .explicitFlags, .releaseDates, .summaries]
        )
        XCTAssertFalse(provider.capabilities.contains(.isrc))
        XCTAssertFalse(provider.capabilities.contains(.privatePlaylists))
    }

    func testRecognize() {
        let provider = provider()
        guard case let .playlist(playlist) = provider.recognize("https://music.apple.com/us/playlist/todays-hits/\(playlistID)") else {
            return XCTFail("Expected a playlist reference")
        }
        XCTAssertEqual(playlist, reference)
        guard case let .playlist(album) = provider.recognize("https://music.apple.com/us/album/so-close-to-what/1792345678") else {
            return XCTFail("Expected an album reference")
        }
        XCTAssertEqual(album.provider, .appleMusic)
        XCTAssertEqual(album.kind, .album)
        XCTAssertEqual(album.id, "1792345678")
        XCTAssertEqual(album.storefront, "us")
        guard case .rejected(.privateOrInaccessible) = provider.recognize("https://music.apple.com/library/playlist/p.abc123") else {
            return XCTFail("A library playlist has no public page and must be rejected")
        }
        XCTAssertEqual(provider.recognize("https://music.apple.com/us/song/housewife/1792345678"), .notRecognized)
        XCTAssertEqual(provider.recognize("https://open.spotify.com/playlist/0123456789abcdefABCDEF"), .notRecognized)
    }

    // MARK: JSON-LD

    func testJSONLDPlaylist() async throws {
        stubPage()
        let retrieved = try await provider().retrieve(reference, enrich: false)
        XCTAssertEqual(retrieved.title, "Today's Hits")
        XCTAssertEqual(retrieved.expectedTotal, 70)
        XCTAssertTrue(retrieved.isPartial, "3 tracks read of 70 stated")
        XCTAssertEqual(retrieved.tracks.count, 3)
        XCTAssertEqual(retrieved.tracks[0].title, "Housewife")
        XCTAssertEqual(retrieved.tracks[0].artists.map(\.name), ["Tate McRae"])
        XCTAssertEqual(retrieved.tracks[0].durationMs, 208_000, "PT3M28S")
        XCTAssertEqual(retrieved.tracks[0].album?.title, "So Close To What")
        XCTAssertEqual(retrieved.tracks[1].durationMs, 209_000)
        XCTAssertEqual(retrieved.tracks[2].title, "DtMF")
        XCTAssertNil(retrieved.tracks[2].album)
        XCTAssertEqual(retrieved.description, "Today's Hits is home to the biggest songs in pop, hip-hop, R&B and more.")
        XCTAssertEqual(retrieved.artwork?.url.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/Music/abc/600x600bb.jpg")
    }

    func testPlaylistReportsExpectedTotalInMetadata() async throws {
        stubPage()
        let playlist = try await provider().playlist(for: reference, progress: nil)
        XCTAssertTrue(playlist.metadata?["expectedTotal"] == .number(70))
        XCTAssertEqual(playlist.source.storefront, "us")
        XCTAssertEqual(playlist.source.playlistID, playlistID)
        XCTAssertEqual(playlist.tracks.map(\.position), [0, 1, 2])
        XCTAssertTrue(playlist.tracks.allSatisfy { $0.isrc == nil }, "The page carries no ISRCs")
    }

    func testProgressReportsLoadedAgainstExpectedTotal() async throws {
        stubPage()
        let seen = ProvidersTestBox<OpenShareRetrievalProgress?>(nil)
        _ = try await provider().playlist(for: reference) { progress in seen.update { $0 = progress } }
        XCTAssertEqual(seen.value?.loadedTracks, 3)
        XCTAssertEqual(seen.value?.totalTracks, 70)
    }

    func testSummaryUsesExpectedTotal() async throws {
        stubPage()
        let summary = try await provider().summary(for: reference)
        XCTAssertEqual(summary.title, "Today's Hits")
        XCTAssertEqual(summary.trackCount, 70, "The page's stated total, not the parsed count")
    }

    // MARK: Server-data blob

    func testServerBlobPlaylistIgnoresTokens() async throws {
        stubPage(blobHTML)
        let retrieved = try await provider().retrieve(reference, enrich: false)
        XCTAssertEqual(retrieved.title, "Chill Mix")
        XCTAssertEqual(retrieved.expectedTotal, 2)
        XCTAssertFalse(retrieved.isPartial)
        XCTAssertEqual(retrieved.tracks.count, 2)
        XCTAssertEqual(retrieved.tracks[0].title, "Housewife")
        XCTAssertEqual(retrieved.tracks[0].artists.map(\.name), ["Tate McRae"])
        XCTAssertEqual(retrieved.tracks[0].durationMs, 208_000)
        XCTAssertEqual(retrieved.tracks[1].title, "stupid song")
        XCTAssertEqual(retrieved.tracks[1].durationMs, 209_000)
        // The blob's token fields were parsed past, never used: no request carried them,
        // and no track metadata holds them.
        let requests = ProvidersStubURLProtocol.requests
        XCTAssertTrue(requests.allSatisfy { request in
            request.url?.host == "music.apple.com" || request.url?.host == "itunes.apple.com"
        }, "Only the page and the public iTunes Search API are ever fetched")
        XCTAssertTrue(requests.allSatisfy { !($0.url?.absoluteString.contains("token") ?? false) })
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        XCTAssertTrue(retrieved.tracks.allSatisfy { track in
            track.metadata?.values.allSatisfy { $0.stringValue?.contains("token") != true } ?? true
        })
    }

    // MARK: Failures

    func testEmptyPlaylistIsEmptyNotAnError() async throws {
        stubPage(
            """
            <!DOCTYPE html><html><head>
            <title>Empty - Playlist - Apple Music</title>
            <meta name="description" content="Nothing here yet. 0 Songs.">
            </head><body></body></html>
            """
        )
        let playlist = try await provider().playlist(for: reference, progress: nil)
        XCTAssertEqual(playlist.title, "Empty")
        XCTAssertTrue(playlist.tracks.isEmpty)
    }

    func testZeroTracksWithoutTitleIsALayoutError() async throws {
        stubPage("<!DOCTYPE html><html><head></head><body><div>Something else entirely</div></body></html>")
        let error = await providersAssertThrows(try await provider().playlist(for: reference, progress: nil))
        guard case let .unsupportedFormat(message) = error else {
            return XCTFail("Expected a layout-change error, got \(String(describing: error))")
        }
        XCTAssertTrue(message.contains("changed the way"), message)
        XCTAssertTrue(message.contains("Import a playlist file"), message)
    }

    func testTracksWithoutDurationsAreALayoutError() async throws {
        stubPage(
            """
            <!DOCTYPE html><html><head>
            <title>No Times - Playlist - Apple Music</title>
            <meta name="description" content="No durations anywhere. 2 Songs.">
            <script type="application/ld+json">
            {"@type":"MusicPlaylist","name":"No Times","track":[
            {"@type":"MusicRecording","name":"Song One","byArtist":{"name":"Some Artist"}},
            {"@type":"MusicRecording","name":"Song Two","byArtist":{"name":"Other Artist"}}
            ]}
            </script>
            </head><body></body></html>
            """
        )
        let error = await providersAssertThrows(try await provider().playlist(for: reference, progress: nil))
        guard case .unsupportedFormat = error else {
            return XCTFail("Expected a layout-change error, got \(String(describing: error))")
        }
    }

    func testPrivateOrDeletedPlaylistIsNotFound() async throws {
        stubPage(status: 404)
        let error = await providersAssertThrows(try await provider().playlist(for: reference, progress: nil))
        guard case .notFound = error else {
            return XCTFail("Expected .notFound, got \(String(describing: error))")
        }
    }

    func testLibraryPlaylistCannotBeRead() async throws {
        let library = OpenSharePlaylistReference(provider: .appleMusic, kind: .libraryPlaylist, id: "p.abc123")
        let error = await providersAssertThrows(try await provider().playlist(for: library, progress: nil))
        guard case .privateOrInaccessible = error else {
            return XCTFail("Expected .privateOrInaccessible, got \(String(describing: error))")
        }
    }

    // MARK: iTunes Search enrichment

    func testEnrichmentFillsMissingFieldsWithoutOverwriting() async throws {
        stubPage(iTunes: iTunesMatchJSON)
        let playlist = try await provider().playlist(for: reference, progress: nil)
        let housewife = try XCTUnwrap(playlist.tracks.first)
        XCTAssertEqual(housewife.album?.title, "So Close To What", "Already on the page; enrichment must not overwrite it")
        XCTAssertEqual(housewife.durationMs, 208_000, "Already on the page")
        XCTAssertEqual(housewife.isExplicit, false, "Filled from trackExplicitness")
        XCTAssertEqual(housewife.discNumber, 1)
        XCTAssertEqual(housewife.trackNumber, 3)
        XCTAssertEqual(housewife.releaseDate, "2025-02-21")
        // The third track has no album on the page; the iTunes match is for Housewife only,
        // so it stays unenriched rather than taking another song's album.
        XCTAssertNil(playlist.tracks[2].album)
    }

    func testEnrichmentFailureDegradesToPageData() async throws {
        let jsonLDHTML = self.jsonLDHTML
        ProvidersStubURLProtocol.install { request in
            guard let url = request.url else { throw URLError(.badURL) }
            if url.host == "music.apple.com" { return .init(status: 200, body: Data(jsonLDHTML.utf8)) }
            if url.host == "itunes.apple.com" { return .init(status: 500) }
            return .init(status: 404)
        }
        let playlist = try await provider().playlist(for: reference, progress: nil)
        XCTAssertEqual(playlist.tracks.count, 3, "A failed enrichment must not fail the transfer")
        XCTAssertEqual(playlist.tracks[0].title, "Housewife")
        XCTAssertNil(playlist.tracks[0].isExplicit)
    }

    func testEnrichmentWithNoMatchLeavesTrackUnchanged() async throws {
        stubPage() // iTunes stub returns zero results
        let playlist = try await provider().playlist(for: reference, progress: nil)
        XCTAssertNil(playlist.tracks[0].isExplicit)
        XCTAssertNil(playlist.tracks[0].releaseDate)
    }

    func testEnrichmentOnlyQueriesITunesSearch() async throws {
        stubPage(iTunes: iTunesMatchJSON)
        _ = try await provider().playlist(for: reference, progress: nil)
        let searchRequests = ProvidersStubURLProtocol.requests(toHost: "itunes.apple.com")
        XCTAssertEqual(searchRequests.count, 3, "One search per track")
        XCTAssertTrue(searchRequests.allSatisfy { request in
            request.url?.path == "/search" && (request.url?.query?.contains("media=music") ?? false)
        })
        XCTAssertTrue(searchRequests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
    }
}
