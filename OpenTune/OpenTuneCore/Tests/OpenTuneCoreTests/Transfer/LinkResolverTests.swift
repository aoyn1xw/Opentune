import XCTest
@testable import OpenTuneCore

final class LinkResolverTests: XCTestCase {
    private func ok(_ s: String, file: StaticString = #filePath, line: UInt = #line) -> ResolvedPlaylistLink? {
        switch PlaylistURLResolver.resolve(s) {
        case let .success(link): return link
        case let .failure(error):
            XCTFail("\(s) → \(error.userMessage)", file: file, line: line)
            return nil
        }
    }

    private func fail(_ s: String, file: StaticString = #filePath, line: UInt = #line) -> TransferError? {
        switch PlaylistURLResolver.resolve(s) {
        case let .success(link):
            XCTFail("\(s) unexpectedly resolved to \(link)", file: file, line: line)
            return nil
        case let .failure(error): return error
        }
    }

    // MARK: Apple Music

    func testApplePlaylistVariants() {
        let expected = ResolvedPlaylistLink(provider: .appleMusic, kind: .playlist, id: "pl.f4d106fed2bd41149aaacabb233eb5eb", storefront: "us")
        XCTAssertEqual(ok("https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb"), expected)
        XCTAssertEqual(ok("  https://music.apple.com/us/playlist/pl.f4d106fed2bd41149aaacabb233eb5eb\n"), expected)
        XCTAssertEqual(ok("https://embed.music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb"), expected)
        XCTAssertEqual(ok("music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb"), expected)
        XCTAssertEqual(ok("https://MUSIC.APPLE.COM/US/playlist/x/pl.f4d106fed2bd41149aaacabb233eb5eb?ls"), expected)
        XCTAssertEqual(ok("https://music.apple.com/gb/playlist/my-mix/pl.u-AkAmPlyUxvzBg")?.id, "pl.u-AkAmPlyUxvzBg")
        XCTAssertEqual(ok("https://music.apple.com/gb/playlist/my-mix/pl.u-AkAmPlyUxvzBg")?.storefront, "gb")
        XCTAssertEqual(ok("https://music.apple.com/playlist/x/pl.abc")?.storefront, nil)
        XCTAssertEqual(ok("https://music.apple.com/jp/playlist/%E3%83%88%E3%83%83%E3%83%97/pl.abc")?.id, "pl.abc")
    }

    func testAppleAlbumSongAndLegacy() {
        XCTAssertEqual(ok("https://music.apple.com/us/album/21/1440857755"),
                       ResolvedPlaylistLink(provider: .appleMusic, kind: .album, id: "1440857755", storefront: "us"))
        XCTAssertEqual(ok("https://music.apple.com/us/album/21/1440857755?i=1440857781"),
                       ResolvedPlaylistLink(provider: .appleMusic, kind: .track, id: "1440857781", storefront: "us"))
        XCTAssertEqual(ok("https://music.apple.com/us/song/rolling-in-the-deep/1440857781")?.kind, .track)
        XCTAssertEqual(ok("https://itunes.apple.com/us/album/21/id1440857755")?.id, "1440857755")
        XCTAssertNotNil(fail("https://music.apple.com/us/album/21/abc"))
        XCTAssertNotNil(fail("https://music.apple.com/us/album/21/1440857755?i=x1"))
    }

    func testAppleLibraryLinksArePrivate() {
        for s in ["https://music.apple.com/library/playlist/p.LV0PXNmsVYG6Mq",
                  "https://music.apple.com/us/playlist/my-list/p.LV0PXNmsVYG6Mq",
                  "https://music.apple.com/us/library/playlist/p.LV0PXNmsVYG6Mq"] {
            guard case .privateOrInaccessible = fail(s) else { return XCTFail("\(s) should be private") }
        }
    }

    func testAppleUnsupportedPages() {
        for s in ["https://music.apple.com/us/artist/adele/262836961",
                  "https://music.apple.com/us/station/x/ra.123",
                  "https://music.apple.com/us/playlist/x",
                  "https://music.apple.com/us/playlist/x/pl.",
                  "https://music.apple.com/us/playlist/x/pl.ab$cd",
                  "https://music.apple.com/",
                  "https://music.apple.com/us/browse"] {
            guard case .unsupportedURL = fail(s) else { return XCTFail("\(s) should be unsupported") }
        }
    }

    // MARK: Spotify

    func testSpotifyVariants() {
        let id = "37i9dQZF1DXcBWIGoYBM5M"
        let expected = ResolvedPlaylistLink(provider: .spotify, kind: .playlist, id: id)
        XCTAssertEqual(ok("https://open.spotify.com/playlist/\(id)"), expected)
        XCTAssertEqual(ok("https://open.spotify.com/playlist/\(id)?si=abc123&pt=x"), expected)
        XCTAssertEqual(ok("https://open.spotify.com/intl-de/playlist/\(id)"), expected)
        XCTAssertEqual(ok("https://open.spotify.com/embed/playlist/\(id)"), expected)
        XCTAssertEqual(ok("https://open.spotify.com/user/spotify/playlist/\(id)"), expected)
        XCTAssertEqual(ok("open.spotify.com/playlist/\(id)"), expected)
        XCTAssertEqual(ok("spotify:playlist:\(id)"), expected)
        XCTAssertEqual(ok("spotify:user:spotify:playlist:\(id)"), expected)
        XCTAssertEqual(ok("https://open.spotify.com/album/4aawyAB9vmqN3uQ7FjRGTy")?.kind, .album)
        XCTAssertEqual(ok("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC")?.kind, .track)
        XCTAssertEqual(ok("spotify:album:4aawyAB9vmqN3uQ7FjRGTy")?.kind, .album)
    }

    func testSpotifyRejections() {
        XCTAssertEqual(fail("https://spotify.link/abcDEF123"), .unsupportedURL("Open the short link in a browser and copy the full link"))
        XCTAssertEqual(fail("https://spotify.app.link/abc"), .unsupportedURL("Open the short link in a browser and copy the full link"))
        for s in ["https://open.spotify.com/playlist/short",
                  "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M!",
                  "https://open.spotify.com/artist/0TnOYISbd1XYRBk9myaseg",
                  "https://open.spotify.com/collection/tracks",
                  "https://open.spotify.com/",
                  "spotify:playlist:",
                  "spotify:artist:0TnOYISbd1XYRBk9myaseg",
                  "spotify:user:me:collection"] {
            guard case .unsupportedURL = fail(s) else { return XCTFail("\(s) should be unsupported") }
        }
    }

    // MARK: YouTube

    func testYouTubeVariants() {
        let id = "PL4fGSI1pDJn6puJdseH2Rt9sMvt9E2M4i"
        let expected = ResolvedPlaylistLink(provider: .youtubeMusic, kind: .playlist, id: id)
        XCTAssertEqual(ok("https://music.youtube.com/playlist?list=\(id)"), expected)
        XCTAssertEqual(ok("https://music.youtube.com/playlist?list=VL\(id)"), expected)
        XCTAssertEqual(ok("https://www.youtube.com/playlist?list=\(id)&si=x"), expected)
        XCTAssertEqual(ok("https://youtube.com/playlist?list=\(id)"), expected)
        XCTAssertEqual(ok("https://m.youtube.com/playlist?list=\(id)"), expected)
        XCTAssertEqual(ok("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=\(id)"), expected)
        XCTAssertEqual(ok("https://music.youtube.com/browse/VL\(id)"), expected)
        XCTAssertEqual(ok("https://music.youtube.com/playlist?list=OLAK5uy_kRWVVJR0IjvLgVd6ZqQeH1uS7c0TQ8Ylo")?.kind, .playlist)
        XCTAssertEqual(ok("https://music.youtube.com/playlist?list=RDCLAK5uy_lBNUteBRencHzKelu5iDHwLF6mYqjL-JU")?.kind, .playlist)
        XCTAssertEqual(ok("https://music.youtube.com/browse/MPREb_4pL8gzRtw1p"),
                       ResolvedPlaylistLink(provider: .youtubeMusic, kind: .album, id: "MPREb_4pL8gzRtw1p"))
        XCTAssertEqual(ok("https://music.youtube.com/watch?v=dQw4w9WgXcQ")?.kind, .track)
        XCTAssertEqual(ok("https://youtu.be/dQw4w9WgXcQ")?.kind, .track)
    }

    func testYouTubeRejections() {
        guard case .privateOrInaccessible = fail("https://music.youtube.com/playlist?list=LM") else { return XCTFail("LM is private") }
        guard case .privateOrInaccessible = fail("https://www.youtube.com/playlist?list=WL") else { return XCTFail("WL is private") }
        for s in ["https://music.youtube.com/playlist",
                  "https://music.youtube.com/playlist?list=",
                  "https://music.youtube.com/playlist?list=PL<script>",
                  "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=RDdQw4w9WgXcQ",
                  "https://music.youtube.com/channel/UC123",
                  "https://www.youtube.com/watch?v=short"] {
            guard case .unsupportedURL = fail(s) else { return XCTFail("\(s) should be unsupported") }
        }
    }

    // MARK: Hostile and malformed input

    func testRejectsOtherSchemesAndHosts() {
        let hostile = [
            "", "   ",
            "http://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "data:text/html,<script>alert(1)</script>",
            "ftp://music.apple.com/us/playlist/x/pl.abc",
            "opentune://import?url=https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M",
            "https://music.apple.com.evil.example/us/playlist/x/pl.abc",
            "https://evil.example/music.apple.com/us/playlist/x/pl.abc",
            "https://open.spotify.com@evil.example/playlist/37i9dQZF1DXcBWIGoYBM5M",
            "https://user:pass@open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M",
            "https://open.spotify.com:8443/playlist/37i9dQZF1DXcBWIGoYBM5M",
            "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M https://evil.example",
            "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M\u{0}",
            "https://xn--msic-0ra.apple.com/us/playlist/x/pl.abc",
            "https://müsic.apple.com/us/playlist/x/pl.abc",
            "https://open.spotify.com/playlist/%2e%2e%2f%2e%2e",
            "https://open.spotify.com/playlist/../../etc/passwd",
            "https://" + String(repeating: "a", count: 3000) + ".com",
            "not a url at all",
        ]
        for s in hostile {
            switch PlaylistURLResolver.resolve(s) {
            case let .success(link): XCTFail("\(s.prefix(80)) resolved to \(link)")
            case let .failure(error):
                switch error {
                case .unsupportedURL, .privateOrInaccessible: XCTAssertFalse(error.userMessage.isEmpty)
                default: XCTFail("\(s.prefix(80)) gave \(error)")
                }
            }
        }
    }

    func testMessagesAreReadable() {
        XCTAssertTrue(fail("http://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")?.userMessage.contains("https") ?? false)
        XCTAssertTrue(fail("https://example.com/x")?.userMessage.contains("example.com") ?? false)
        XCTAssertTrue(fail("file:///etc/passwd")?.userMessage.contains("file:") ?? false)
    }
}
