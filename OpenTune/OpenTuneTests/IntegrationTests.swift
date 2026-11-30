import XCTest
@testable import OpenTune

final class IntegrationTests: XCTestCase {
    func testWidgetSnapshotRoundTrip() {
        let original = WidgetSnapshot(
            nowPlayingTitle: "Time",
            nowPlayingArtist: "Pink Floyd",
            isPlaying: true,
            recentSongs: [
                WidgetSongSummary(videoId: "vid1", title: "Time", artist: "Pink Floyd"),
                WidgetSongSummary(videoId: "vid2", title: "Money", artist: "Pink Floyd")
            ],
            likedCount: 12,
            totalListeningMinutes: 94,
            dailyMixTitle: "Classic Rock Mix",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        WidgetSnapshot.save(original)
        let loaded = WidgetSnapshot.load()
        XCTAssertEqual(loaded, original)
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
