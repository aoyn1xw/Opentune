import XCTest
@testable import OpenTune

final class IntegrationTests: XCTestCase {
    func testWidgetSnapshotRoundTrip() {
        let original = WidgetSnapshot(
            nowPlaying: WidgetSongSummary(videoId: "vid1", title: "Track A", artist: "Artist A"),
            nowPlayingArtworkFile: "artwork-vid1.jpg",
            isPlaying: true,
            recentSongs: [
                WidgetSongSummary(videoId: "vid1", title: "Track A", artist: "Artist A"),
                WidgetSongSummary(videoId: "vid2", title: "Track B", artist: "Artist B")
            ],
            favoritePlaylists: [WidgetPlaylistSummary(id: "pl1", name: "Playlist 1", trackCount: 3)],
            dailyMix: WidgetMixSummary(id: "dailyMix", title: "Daily Mix", subtitle: "Subtitle", songs: []),
            stats: WidgetListeningStats(totalMinutes: 94, totalPlays: 20, topArtist: "Artist A", currentStreakDays: 2),
            recentlyAdded: [WidgetSongSummary(videoId: "vid3", title: "Track C", artist: "Artist C")],
            likedCount: 12,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        WidgetSnapshot.save(original)
        let loaded = WidgetSnapshot.load()
        XCTAssertEqual(loaded, original)
        XCTAssertTrue(loaded.hasSameContent(as: original))
    }

    func testDeepLinkRoundTrip() {
        let links: [OpenTuneDeepLink] = [
            .nowPlaying, .lyrics, .library,
            .playlist(id: "pl-1"),
            .mix(id: "dailyMix"),
            .play(videoId: "abc123", title: "A & B", artist: "C"),
            .search(query: "hello world")
        ]
        for link in links {
            XCTAssertEqual(OpenTuneDeepLink(url: link.url), link, link.url.absoluteString)
        }
        XCTAssertNil(OpenTuneDeepLink(url: URL(string: "https://example.com")!))
        XCTAssertNil(OpenTuneDeepLink(url: URL(string: "opentune://playlist")!))
    }

    @MainActor
    func testSpotlightIdentifierParsing() {
        let songId = SpotlightIndexer.identifier(forSong: "abc123")
        XCTAssertEqual(SpotlightIndexer.parseIdentifier(songId), .song(videoId: "abc123"))

        let playlistId = SpotlightIndexer.identifier(forPlaylist: "pl-99")
        XCTAssertEqual(SpotlightIndexer.parseIdentifier(playlistId), .playlist(id: "pl-99"))

        XCTAssertNil(SpotlightIndexer.parseIdentifier("song:"))
        XCTAssertNil(SpotlightIndexer.parseIdentifier("playlist:"))
        XCTAssertNil(SpotlightIndexer.parseIdentifier("unknown:123"))
    }
}
