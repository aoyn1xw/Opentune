import Foundation
import XCTest
@testable import OpenShareCore

final class AppleMusicLinkParserTests: XCTestCase {
    private func playlist(_ input: String, file: StaticString = #filePath, line: UInt = #line) -> OpenSharePlaylistReference? {
        guard case let .playlist(reference) = AppleMusicLinkParser.recognize(input) else {
            XCTFail("Expected a playlist for \(input), got \(AppleMusicLinkParser.recognize(input))", file: file, line: line)
            return nil
        }
        XCTAssertEqual(reference.provider, .appleMusic, file: file, line: line)
        return reference
    }

    private func assertRejected(_ input: String, notAPlaylist: Bool, file: StaticString = #filePath, line: UInt = #line) {
        switch AppleMusicLinkParser.recognize(input) {
        case .rejected(.notAPlaylist): XCTAssertTrue(notAPlaylist, "Expected .invalidURL for \(input)", file: file, line: line)
        case .rejected(.invalidURL): XCTAssertFalse(notAPlaylist, "Expected .notAPlaylist for \(input)", file: file, line: line)
        default: XCTFail("Expected a rejection for \(input), got \(AppleMusicLinkParser.recognize(input))", file: file, line: line)
        }
    }

    func testHostsAndPatterns() {
        XCTAssertEqual(AppleMusicLinkParser.hosts, ["music.apple.com", "embed.music.apple.com", "geo.music.apple.com", "itunes.apple.com"])
        XCTAssertFalse(AppleMusicLinkParser.urlPatterns.isEmpty)
        XCTAssertTrue(AppleMusicLinkParser.urlPatterns.allSatisfy { Set($0.hosts) == Set(AppleMusicLinkParser.hosts) })
    }

    func testCatalogPlaylistWithSlug() {
        let reference = playlist("https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb")
        XCTAssertEqual(reference?.kind, .playlist)
        XCTAssertEqual(reference?.id, "pl.f4d106fed2bd41149aaacabb233eb5eb")
        XCTAssertEqual(reference?.storefront, "us")
        XCTAssertEqual(reference?.canonicalURL?.absoluteString, "https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb")
    }

    func testCatalogPlaylistWithoutSlugAndUserPlaylists() {
        let reference = playlist("https://music.apple.com/ca/playlist/pl.u-8aAVZAPsoXV6e3?ls")
        XCTAssertEqual(reference?.id, "pl.u-8aAVZAPsoXV6e3")
        XCTAssertEqual(reference?.storefront, "ca")
        XCTAssertEqual(reference?.canonicalURL?.absoluteString, "https://music.apple.com/ca/playlist/pl.u-8aAVZAPsoXV6e3")
    }

    func testStorefrontIsLowercasedAndOptional() {
        XCTAssertEqual(playlist("https://music.apple.com/DE/playlist/x/pl.abc")?.storefront, "de")
        let geo = playlist("https://geo.music.apple.com/playlist/x/pl.abc?app=music")
        XCTAssertNil(geo?.storefront)
        XCTAssertEqual(geo?.canonicalURL?.absoluteString, "https://music.apple.com/playlist/x/pl.abc")
    }

    func testNonASCIISlugsSurviveInTheCanonicalURL() {
        let reference = playlist("https://music.apple.com/jp/playlist/%E3%83%88%E3%83%83%E3%83%97/pl.abc123?at=x")
        XCTAssertEqual(reference?.canonicalURL?.absoluteString, "https://music.apple.com/jp/playlist/%E3%83%88%E3%83%83%E3%83%97/pl.abc123")
    }

    func testLibraryPlaylist() {
        let reference = playlist("https://music.apple.com/library/playlist/p.MoGJYM3CYXW09B")
        XCTAssertEqual(reference?.kind, .libraryPlaylist)
        XCTAssertEqual(reference?.id, "p.MoGJYM3CYXW09B")
        XCTAssertNil(reference?.storefront)
        XCTAssertEqual(reference?.canonicalURL?.absoluteString, "https://music.apple.com/library/playlist/p.MoGJYM3CYXW09B")
        XCTAssertEqual(playlist("https://music.apple.com/us/playlist/my-mix/p.MoGJYM3CYXW09B")?.kind, .libraryPlaylist)
        assertRejected("https://music.apple.com/library/playlist/", notAPlaylist: false)
        assertRejected("https://music.apple.com/library/albums", notAPlaylist: true)
    }

    func testAlbum() {
        let reference = playlist("https://music.apple.com/gb/album/some-album/1440857781")
        XCTAssertEqual(reference?.kind, .album)
        XCTAssertEqual(reference?.id, "1440857781")
        XCTAssertEqual(reference?.storefront, "gb")
        XCTAssertEqual(reference?.canonicalURL?.absoluteString, "https://music.apple.com/gb/album/some-album/1440857781")
        // Legacy iTunes links write the id as "id…".
        let legacy = playlist("https://itunes.apple.com/us/album/some-album/id1440857781?uo=4")
        XCTAssertEqual(legacy?.id, "1440857781")
        XCTAssertEqual(legacy?.canonicalURL?.absoluteString, "https://music.apple.com/us/album/some-album/1440857781")
    }

    func testSongsAndOtherPagesAreRejected() {
        assertRejected("https://music.apple.com/us/album/some-album/1440857781?i=1440857907", notAPlaylist: true)
        assertRejected("https://music.apple.com/us/song/some-song/1440857907", notAPlaylist: true)
        assertRejected("https://music.apple.com/us/artist/someone/159260351", notAPlaylist: true)
        assertRejected("https://music.apple.com/us/station/pure-pop/ra.686227433", notAPlaylist: true)
        assertRejected("https://music.apple.com/us/music-video/a-video/1445949265", notAPlaylist: true)
        assertRejected("https://music.apple.com/us/curator/apple-music-pop/976439548", notAPlaylist: true)
        assertRejected("https://music.apple.com/us/browse", notAPlaylist: true)
        assertRejected("https://music.apple.com/us", notAPlaylist: true)
        assertRejected("https://music.apple.com/", notAPlaylist: true)
        if case let .rejected(.notAPlaylist(reason)) = AppleMusicLinkParser.recognize("https://music.apple.com/us/album/a/1?i=2") {
            XCTAssertTrue(reason.contains("single song"))
        }
    }

    func testMalformedIDsAreRejected() {
        assertRejected("https://music.apple.com/us/playlist/todays-hits", notAPlaylist: false)
        assertRejected("https://music.apple.com/us/playlist/todays-hits/pl.", notAPlaylist: false)
        assertRejected("https://music.apple.com/us/playlist/todays-hits/pl.abc_def", notAPlaylist: false)
        assertRejected("https://music.apple.com/us/playlist/todays-hits/pl.\(String(repeating: "a", count: 65))", notAPlaylist: false)
        assertRejected("https://music.apple.com/us/playlist/todays-hits/1440857781", notAPlaylist: false)
        assertRejected("https://music.apple.com/us/album/some-album/pl.abc", notAPlaylist: false)
        assertRejected("https://music.apple.com/us/album/some-album", notAPlaylist: false)
        assertRejected("https://music.apple.com/us/album/some-album/\(String(repeating: "1", count: 21))", notAPlaylist: false)
    }

    func testOtherLinksAreNotRecognized() {
        for input in [
            "", "   ", "https://open.spotify.com/playlist/0123456789abcdefABCDEF", "https://apple.com/us/playlist/x/pl.abc",
            "https://music.apple.com.evil.example/us/playlist/x/pl.abc", "http://music.apple.com/us/playlist/x/pl.abc",
            "https://user:pw@music.apple.com/us/playlist/x/pl.abc", "https://music.apple.com:8443/us/playlist/x/pl.abc",
            "music://music.apple.com/us/playlist/x/pl.abc", "https://music.apple.com/us/playlist/x/pl.abc more",
        ] {
            XCTAssertEqual(AppleMusicLinkParser.recognize(input), .notRecognized, input)
        }
    }

    func testIdentifierShapes() {
        XCTAssertTrue(AppleMusicLinkParser.isCatalogPlaylistID("pl.u-8aAVZAPsoXV6e3"))
        XCTAssertFalse(AppleMusicLinkParser.isCatalogPlaylistID("p.MoGJYM3CYXW09B"))
        XCTAssertTrue(AppleMusicLinkParser.isLibraryPlaylistID("p.MoGJYM3CYXW09B"))
        XCTAssertFalse(AppleMusicLinkParser.isLibraryPlaylistID("pl.abc"))
        XCTAssertTrue(AppleMusicLinkParser.isNumericID("1440857781"))
        XCTAssertFalse(AppleMusicLinkParser.isNumericID("१२३"))
        XCTAssertFalse(AppleMusicLinkParser.isNumericID(""))
    }
}

final class AppleMusicNormalizerTests: XCTestCase {
    func testSplitArtistName() {
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("Daft Punk"), ["Daft Punk"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("A & B"), ["A", "B"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("A, B & C"), ["A", "B", "C"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("Tyler, The Creator"), ["Tyler, The Creator"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("A feat. B"), ["A", "B"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("A ft. B & C"), ["A", "B", "C"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("A Featuring B"), ["A", "B"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("A (feat. B)"), ["A", "B"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("A & a"), ["A"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("  "), [])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("AC/DC"), ["AC/DC"])
    }

    func testReleaseDateFormatting() {
        XCTAssertEqual(AppleMusicNormalizer.formatReleaseDate(Date(timeIntervalSince1970: 1_295_568_000)), "2011-01-21")
        XCTAssertEqual(AppleMusicNormalizer.formatReleaseDate(Date(timeIntervalSince1970: 0)), "1970-01-01")
        XCTAssertEqual(AppleMusicNormalizer.formatReleaseDate(Date(timeIntervalSince1970: 86_399)), "1970-01-01")
    }

    func testISRCNormalization() {
        XCTAssertEqual(AppleMusicNormalizer.normalizedISRC("us-rc1-76-07839"), "USRC17607839")
        XCTAssertEqual(AppleMusicNormalizer.normalizedISRC("GBAYE0601498"), "GBAYE0601498")
        XCTAssertNil(AppleMusicNormalizer.normalizedISRC("GBAYE06014"))
        XCTAssertNil(AppleMusicNormalizer.normalizedISRC("12AYE0601498"))
        XCTAssertNil(AppleMusicNormalizer.normalizedISRC("GBAYE06014AB"))
        XCTAssertNil(AppleMusicNormalizer.normalizedISRC(nil))
        XCTAssertNil(AppleMusicNormalizer.normalizedISRC(""))
    }

    func testCatalogTrackMapping() throws {
        let artwork = OpenShareArtwork(url: try XCTUnwrap(URL(string: "https://is1-ssl.mzstatic.example/image/1024x1024bb.jpg")), width: 1_024, height: 1_024)
        let record = AppleMusicTrackRecord(
            id: "1440857907", title: "  A Song ", artistName: "First, Second & Third", albumTitle: " An Album ",
            durationSeconds: 215.4567, isrc: "us-um7-18-00001", releaseDate: Date(timeIntervalSince1970: 1_295_568_000),
            contentRating: .explicit, url: URL(string: "https://music.apple.com/us/album/an-album/1440857781?i=1440857907"),
            discNumber: 2, trackNumber: 7, artwork: artwork
        )
        let track = AppleMusicNormalizer.track(record, position: 4)
        XCTAssertEqual(track.title, "A Song")
        XCTAssertEqual(track.artists.map(\.name), ["First", "Second", "Third"])
        XCTAssertEqual(track.album, OpenShareAlbum(title: "An Album", releaseDate: "2011-01-21"))
        XCTAssertEqual(track.durationMs, 215_457)
        XCTAssertEqual(track.isrc, "USUM71800001")
        XCTAssertEqual(track.sourceID, "1440857907")
        XCTAssertEqual(track.sourceURL?.absoluteString, "https://music.apple.com/us/album/an-album/1440857781?i=1440857907")
        XCTAssertEqual(track.releaseDate, "2011-01-21")
        XCTAssertEqual(track.isExplicit, true)
        XCTAssertEqual(track.discNumber, 2)
        XCTAssertEqual(track.trackNumber, 7)
        XCTAssertEqual(track.artwork, artwork)
        XCTAssertEqual(track.position, 4)
        XCTAssertNil(track.metadata)
        XCTAssertEqual(AppleMusicNormalizer.track(AppleMusicTrackRecord(id: "1", title: "T", artistName: "A", contentRating: .clean), position: 0).isExplicit, false)
    }

    func testUnavailableAndLibraryEntriesKeepOnlyWhatExists() {
        // An entry the catalog no longer offers: a title and artist, nothing else. Nothing is invented.
        let bare = AppleMusicNormalizer.track(AppleMusicTrackRecord(id: "i.AbCdEf123", title: "Gone Song", artistName: "Someone"), position: 0)
        XCTAssertEqual(bare.title, "Gone Song")
        XCTAssertEqual(bare.artists.map(\.name), ["Someone"])
        XCTAssertNil(bare.album)
        XCTAssertNil(bare.durationMs)
        XCTAssertNil(bare.isrc)
        XCTAssertNil(bare.sourceID)
        XCTAssertNil(bare.sourceURL)
        XCTAssertNil(bare.releaseDate)
        XCTAssertNil(bare.isExplicit)
        XCTAssertNil(bare.discNumber)
        XCTAssertNil(bare.trackNumber)
        XCTAssertNil(bare.artwork)
        XCTAssertEqual(bare.metadata, [AppleMusicNormalizer.libraryIDKey: .string("i.AbCdEf123")])

        // A library item that is also in the catalog.
        let linked = AppleMusicNormalizer.track(
            AppleMusicTrackRecord(id: "i.AbCdEf123", title: "Song", artistName: "Someone", durationSeconds: 0, isrc: "nonsense", discNumber: 0, catalogID: "1440857907"),
            position: 1
        )
        XCTAssertEqual(linked.sourceID, "1440857907")
        XCTAssertNil(linked.durationMs)
        XCTAssertNil(linked.isrc)
        XCTAssertNil(linked.discNumber)
        XCTAssertEqual(linked.metadata, [AppleMusicNormalizer.libraryIDKey: .string("i.AbCdEf123")])
    }

    func testTracksKeepOrderDuplicatesAndPositions() {
        let records = ["a", "b", "a", "c"].map { AppleMusicTrackRecord(id: "100", title: $0, artistName: "X") }
        let tracks = AppleMusicNormalizer.tracks(records)
        XCTAssertEqual(tracks.map(\.title), ["a", "b", "a", "c"])
        XCTAssertEqual(tracks.map(\.position), [0, 1, 2, 3])
        XCTAssertEqual(Set(tracks.map(\.id)).count, 4)
    }
}
