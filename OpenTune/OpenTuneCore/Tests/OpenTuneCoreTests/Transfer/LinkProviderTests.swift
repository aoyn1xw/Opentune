import XCTest
@testable import OpenTuneCore

private struct StubYouTube: YouTubeMusicCollectionLoading {
    var result: Result<CollectionPage, Innertube.Failure>
    var expectBrowseId: String?
    func collection(_ browseId: String) async throws -> CollectionPage {
        if let expectBrowseId { XCTAssertEqual(browseId, expectBrowseId) }
        return try result.get()
    }
}

private struct StubSpotify: SpotifyPlaylistLoading {
    func playlist(id: String) async throws -> SourcePlaylist {
        SourcePlaylist(id: id, providerID: .spotify, name: "From Spotify", tracks: [])
    }
}

private struct StubApple: AppleMusicCatalogLinkLoading {
    func playlist(for link: ResolvedPlaylistLink) async throws -> SourcePlaylist {
        SourcePlaylist(id: link.id, providerID: .appleMusic, kind: link.kind == .album ? .album : .playlist, name: "From Apple", tracks: [])
    }
}

final class LinkProviderTests: XCTestCase {
    private let ytLink = ResolvedPlaylistLink(provider: .youtubeMusic, kind: .playlist, id: "PL4fGSI1pDJn6puJdseH2Rt9sMvt9E2M4i")

    func testYouTubePlaylistMapsSongsWithExactVideoIds() async throws {
        let page = CollectionPage(
            title: "Top Hits", subtitle: "Playlist • YouTube Music", thumbnailUrl: "https://lh3/x=w120-h120", description: " Fresh ",
            songs: [
                Song(videoId: "dQw4w9WgXcQ", title: "Never Gonna Give You Up", artist: "Rick Astley", durationText: "3:33", albumName: "Whenever You Need Somebody", isExplicit: false),
                Song(videoId: "abcdefghijk", title: "Duet", artist: "A & B", durationText: nil, isVideo: true),
            ]
        )
        let provider = PlaylistLinkTransferProvider(
            link: ytLink, spotify: nil, appleMusic: nil,
            youtubeMusic: StubYouTube(result: .success(page), expectBrowseId: "VLPL4fGSI1pDJn6puJdseH2Rt9sMvt9E2M4i")
        )
        let playlists = try await provider.playlists()
        XCTAssertEqual(playlists.count, 1)
        let playlist = playlists[0]
        XCTAssertEqual(playlist.providerID, .youtubeMusic)
        XCTAssertEqual(playlist.name, "Top Hits")
        XCTAssertEqual(playlist.description, "Fresh")
        XCTAssertEqual(playlist.ownerName, "Playlist • YouTube Music")
        let tracks = try XCTUnwrap(playlist.tracks)
        XCTAssertEqual(tracks.map(\.position), [0, 1])
        XCTAssertEqual(tracks[0].identifiers.providerIds["youtubeMusic"], "dQw4w9WgXcQ")
        XCTAssertEqual(tracks[0].durationMs, 213_000)
        XCTAssertEqual(tracks[0].album, "Whenever You Need Somebody")
        XCTAssertEqual(tracks[1].artists, ["A", "B"])
        XCTAssertNil(tracks[1].durationMs)
        let again = try await provider.tracks(for: SourcePlaylist(id: ytLink.id, providerID: .youtubeMusic, name: "x"))
        XCTAssertEqual(again, tracks)
    }

    func testYouTubeAlbumUsesBrowseIdDirectly() async throws {
        let link = ResolvedPlaylistLink(provider: .youtubeMusic, kind: .album, id: "MPREb_4pL8gzRtw1p")
        let page = CollectionPage(title: "Album", subtitle: "", thumbnailUrl: nil, description: nil, songs: [Song(videoId: "dQw4w9WgXcQ", title: "T", artist: "A")])
        let provider = PlaylistLinkTransferProvider(link: link, spotify: nil, appleMusic: nil,
                                                    youtubeMusic: StubYouTube(result: .success(page), expectBrowseId: "MPREb_4pL8gzRtw1p"))
        let playlist = try await provider.load()
        XCTAssertEqual(playlist.kind, .album)
        XCTAssertNil(playlist.ownerName)
    }

    func testYouTubeErrorsMap() async {
        let cases: [(Result<CollectionPage, Innertube.Failure>, TransferError)] = [
            (.success(CollectionPage(title: "", subtitle: "", thumbnailUrl: nil, description: nil, songs: [])), .privateOrInaccessible("This YouTube Music playlist")),
            (.failure(.badResponse(404)), .notFound("This YouTube Music playlist")),
            (.failure(.badResponse(403)), .privateOrInaccessible("This YouTube Music playlist")),
            (.failure(.rateLimited(retryAfterSeconds: 30)), .rateLimited(retryAfterSeconds: 30)),
        ]
        for (result, expected) in cases {
            let provider = PlaylistLinkTransferProvider(link: ytLink, spotify: nil, appleMusic: nil, youtubeMusic: StubYouTube(result: result))
            do {
                _ = try await provider.load()
                XCTFail("expected \(expected)")
            } catch let error as TransferError {
                XCTAssertEqual(error, expected)
            } catch {
                XCTFail("unexpected \(error)")
            }
        }
    }

    func testSpotifyAndAppleDelegateOrReportUnavailable() async throws {
        let spotifyLink = try PlaylistURLResolver.resolve("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M").get()
        let withLoader = PlaylistLinkTransferProvider(link: spotifyLink, spotify: StubSpotify(), appleMusic: nil)
        let loaded = try await withLoader.load()
        XCTAssertEqual(loaded.id, "37i9dQZF1DXcBWIGoYBM5M")
        let withoutLoader = PlaylistLinkTransferProvider(link: spotifyLink, spotify: nil, appleMusic: nil)
        let descriptor = await withoutLoader.descriptor()
        XCTAssertFalse(descriptor.availability.isUsable)
        XCTAssertEqual(descriptor.alternative, .spotifyExport)
        do {
            _ = try await withoutLoader.load()
            XCTFail("expected providerUnavailable")
        } catch let TransferError.providerUnavailable(provider, reason) {
            XCTAssertEqual(provider, .spotify)
            XCTAssertFalse(reason.isEmpty)
        }

        let appleProvider = try PlaylistLinkTransferProvider(string: "https://music.apple.com/us/album/21/1440857755", spotify: nil, appleMusic: StubApple())
        let apple = try await appleProvider.load()
        XCTAssertEqual(apple.kind, .album)
        let appleDescriptor = await appleProvider.descriptor()
        XCTAssertEqual(appleDescriptor.availability, .available)
        XCTAssertEqual(appleDescriptor.id, .playlistLink)
    }

    func testInvalidStringThrowsResolverError() {
        XCTAssertThrowsError(try PlaylistLinkTransferProvider(string: "file:///etc/passwd", spotify: nil, appleMusic: nil)) { error in
            guard case TransferError.unsupportedURL = error else { return XCTFail("\(error)") }
        }
    }
}
