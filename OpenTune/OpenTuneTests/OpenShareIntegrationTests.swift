import OpenShare
import OpenTuneCore
import XCTest
@testable import OpenTune

/** OpenTune's side of OpenShare: the destination adapter's mapping and the single, SDK-owned entry point. */
final class OpenShareIntegrationTests: XCTestCase {
    func testCatalogTrackCarriesTheSongAndMapsItsMetadata() throws {
        let song = Song(
            videoId: "abc123def45", title: "Track A", artist: "Artist A & Artist B", thumbnailUrl: "https://example.com/w120-h120/a.jpg",
            durationText: "3:20", albumName: "Album A", isVideo: false, isExplicit: true
        )

        let track = OpenTuneDestinationAdapter.catalogTrack(song)

        XCTAssertEqual(track.id, "abc123def45")
        XCTAssertEqual(track.title, "Track A")
        XCTAssertEqual(track.artists, ["Artist A", "Artist B"])
        XCTAssertEqual(track.album, "Album A")
        XCTAssertEqual(track.durationMs, 200_000)
        XCTAssertEqual(track.isExplicit, true)
        XCTAssertFalse(track.isUnofficial)
        XCTAssertEqual(try OpenTuneDestinationAdapter.song(from: track), song, "the song comes back unchanged for insertion")
    }

    func testMusicVideosAreMarkedUnofficialAndUnknownDurationsStayUnknown() {
        let video = Song(videoId: "vid", title: "Live Clip", artist: "Artist", isVideo: true)
        let track = OpenTuneDestinationAdapter.catalogTrack(video)
        XCTAssertTrue(track.isUnofficial)
        XCTAssertNil(track.durationMs)
        XCTAssertNil(track.isExplicit)
        XCTAssertNil(track.artworkURL)
    }

    func testTrackWithoutItsSongPayloadIsRefused() {
        let foreign = OpenShareCatalogTrack(id: "x", title: "X", artists: ["Y"])
        XCTAssertThrowsError(try OpenTuneDestinationAdapter.song(from: foreign))
        var mismatched = OpenTuneDestinationAdapter.catalogTrack(Song(videoId: "a", title: "A", artist: "B"))
        mismatched.id = "other"
        XCTAssertThrowsError(try OpenTuneDestinationAdapter.song(from: mismatched))
    }

    func testCatalogFailuresMapToRetryableOpenShareErrors() {
        XCTAssertEqual(OpenTuneDestinationAdapter.error(for: .rateLimited(retryAfterSeconds: 7)), .rateLimited(retryAfterSeconds: 7))
        guard case .network = OpenTuneDestinationAdapter.error(for: .badResponse(500)) else { return XCTFail("expected a network error") }
    }

    @MainActor
    func testISRCPlanIsAnsweredEmptyBecauseTheCatalogHasNoISRCIndex() async throws {
        // YouTube Music has no ISRC lookup and its results carry no ISRCs, so the adapter
        // answers the ISRC plan empty instead of spending a request on a bare-ISRC search
        // that cannot match; the track's candidates were already searched by the text plan.
        // This test touches no network: the empty page is returned before any search runs.
        let adapter = OpenTuneDestinationAdapter(library: Library())
        let source = OpenShareTrack(
            title: "Blinding Lights", artists: [OpenShareArtist(name: "The Weeknd")], isrc: "USUG11904206"
        )
        let query = OpenShareCatalogQuery(text: "USUG11904206", track: source, kind: .isrc)
        let page = try await adapter.searchCatalogPage(query, continuation: nil)
        XCTAssertTrue(page.tracks.isEmpty)
        XCTAssertNil(page.continuation)
        // The single-shot entry answers the same way, so the engine moves on to the next plan.
        let singleShot = try await adapter.searchCatalog(query)
        XCTAssertTrue(singleShot.isEmpty)
    }

    func testEntryPointUsesTheExactTitleAndOnlyOpenShareFilesAreRoutedToIt() {
        XCTAssertEqual(OpenShareEntry.title, "Transfer Playlists with Open Share")
        XCTAssertEqual(OpenShareEntry.symbol, "arrow.left.arrow.right")
        XCTAssertTrue(OpenShareCenter.handles(URL(fileURLWithPath: "/tmp/Mix.openshare")))
        XCTAssertTrue(OpenShareCenter.handles(URL(fileURLWithPath: "/tmp/Mix.OPENSHARE")))
        XCTAssertFalse(OpenShareCenter.handles(URL(fileURLWithPath: "/tmp/Mix.csv")))
        XCTAssertFalse(OpenShareCenter.handles(URL(string: "https://example.com/Mix.openshare")!))
    }

    @MainActor
    func testOpenTuneConfiguresTheSDKAndPresentsItsInterface() {
        let center = OpenShareCenter(library: Library())
        XCTAssertEqual(center.configuration.destination.identity.displayName, "OpenTune")
        XCTAssertTrue(center.configuration.destination is OpenTuneDestinationAdapter)
        XCTAssertTrue(center.configuration.providers.contains { $0.id == .appleMusic })
        XCTAssertNotNil(center.configuration.onOpenPlaylist)
        XCTAssertNil(center.presentation)

        center.present(.link("https://music.apple.com/us/playlist/x/pl.u-abc"))

        // What RootView puts in the sheet is the SDK's own view, built from this presentation.
        guard case .link? = center.presentation?.source else { return XCTFail("expected the link to be passed to the SDK") }
        _ = OpenShareTransferView(configuration: center.configuration, source: center.presentation?.source ?? .none)
    }
}
