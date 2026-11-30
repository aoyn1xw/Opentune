import XCTest
@testable import OpenTuneCore

final class AppleMusicNormalizerTests: XCTestCase {
    func testCatalogSongMapsAllFields() {
        let date = Date(timeIntervalSince1970: 1_295_568_000) // 2011-01-21 00:00 UTC
        let record = AppleMusicTrackRecord(
            id: "1440857781", title: " Rolling in the Deep ", artistName: "Adele", albumTitle: "21",
            durationSeconds: 228.293, isrc: "gb-bkS-10-00327", releaseDate: date, contentRating: .clean,
            url: URL(string: "https://music.apple.com/us/album/21/1440857755?i=1440857781")
        )
        let track = AppleMusicNormalizer.sourceTrack(record, position: 3)
        XCTAssertEqual(track.id, "3-1440857781")
        XCTAssertEqual(track.position, 3)
        XCTAssertEqual(track.title, "Rolling in the Deep")
        XCTAssertEqual(track.artists, ["Adele"])
        XCTAssertEqual(track.album, "21")
        XCTAssertEqual(track.durationMs, 228_293)
        XCTAssertEqual(track.releaseDate, "2011-01-21")
        XCTAssertEqual(track.isExplicit, false)
        XCTAssertEqual(track.identifiers.isrc, "GBBKS1000327")
        XCTAssertEqual(track.identifiers.providerIds, ["appleMusic": "1440857781"])
        XCTAssertEqual(track.identifiers.sourceURL, "https://music.apple.com/us/album/21/1440857755?i=1440857781")
    }

    func testLibrarySongKeepsLibraryIdAndCatalogIdSeparately() {
        let withCatalog = AppleMusicTrackRecord(id: "i.kGp0eMuWXoPX", title: "T", artistName: "A", catalogId: "1440857781")
        XCTAssertEqual(
            AppleMusicNormalizer.sourceTrack(withCatalog, position: 0).identifiers.providerIds,
            ["appleMusic": "1440857781", "appleMusicLibrary": "i.kGp0eMuWXoPX"]
        )
        let libraryOnly = AppleMusicTrackRecord(id: "i.kGp0eMuWXoPX", title: "T", artistName: "A")
        XCTAssertEqual(AppleMusicNormalizer.sourceTrack(libraryOnly, position: 0).identifiers.providerIds, ["appleMusicLibrary": "i.kGp0eMuWXoPX"])
        let bogusCatalog = AppleMusicTrackRecord(id: "i.x", title: "T", artistName: "A", catalogId: "not-a-number")
        XCTAssertNil(AppleMusicNormalizer.sourceTrack(bogusCatalog, position: 0).identifiers.providerIds["appleMusic"])
    }

    func testMissingFieldsStayMissing() {
        let record = AppleMusicTrackRecord(id: "1", title: "Song", artistName: "", albumTitle: "  ", durationSeconds: 0, isrc: "nope")
        let track = AppleMusicNormalizer.sourceTrack(record, position: 0)
        XCTAssertEqual(track.artists, [])
        XCTAssertNil(track.album)
        XCTAssertNil(track.durationMs)
        XCTAssertNil(track.isExplicit)
        XCTAssertNil(track.releaseDate)
        XCTAssertNil(track.identifiers.isrc)
        XCTAssertNil(AppleMusicNormalizer.sourceTrack(
            AppleMusicTrackRecord(id: "1", title: "S", artistName: "A", durationSeconds: .nan), position: 0).durationMs)
    }

    func testExplicitAndMusicVideoIncluded() {
        let video = AppleMusicTrackRecord(id: "1", title: "V", artistName: "A", contentRating: .explicit, isMusicVideo: true)
        let track = AppleMusicNormalizer.sourceTrack(video, position: 0)
        XCTAssertEqual(track.isExplicit, true)
        XCTAssertEqual(track.title, "V")
    }

    func testDuplicatesGetDistinctIdsAndPositions() {
        let r = AppleMusicTrackRecord(id: "1440857781", title: "T", artistName: "A")
        let tracks = AppleMusicNormalizer.sourceTracks([r, r, r])
        XCTAssertEqual(tracks.map(\.position), [0, 1, 2])
        XCTAssertEqual(Set(tracks.map(\.id)).count, 3)
    }

    func testSplitArtistName() {
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("Adele"), ["Adele"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("Kendrick Lamar & SZA"), ["Kendrick Lamar", "SZA"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("A, B & C"), ["A", "B", "C"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("Calvin Harris feat. Rihanna"), ["Calvin Harris", "Rihanna"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("A ft. B"), ["A", "B"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("A featuring B & C"), ["A", "B", "C"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("A (feat. B)"), ["A", "B"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("A & B feat. C, D & E"), ["A", "B", "C", "D", "E"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("Tyler, The Creator"), ["Tyler, The Creator"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("A & a"), ["A"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("Featherweight"), ["Featherweight"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("AC/DC"), ["AC/DC"])
        XCTAssertEqual(AppleMusicNormalizer.splitArtistName("  "), [])
    }

    func testISRCBatchingAndFill() {
        let records = (0..<250).map { AppleMusicTrackRecord(id: "i.\($0)", title: "T", artistName: "A", catalogId: "\(1000 + $0)") }
            + [AppleMusicTrackRecord(id: "i.dup", title: "T", artistName: "A", catalogId: "1000"),
               AppleMusicTrackRecord(id: "i.has", title: "T", artistName: "A", isrc: "USRC17607839", catalogId: "9"),
               AppleMusicTrackRecord(id: "i.none", title: "T", artistName: "A")]
        let batches = AppleMusicNormalizer.catalogIdsMissingISRC(records)
        XCTAssertEqual(batches.map(\.count), [100, 100, 50])
        XCTAssertFalse(batches.joined().contains("9"))
        let filled = AppleMusicNormalizer.fillingISRC(records, from: ["1000": "GBBKS1000327", "9": "XX0000000000"])
        XCTAssertEqual(filled[0].isrc, "GBBKS1000327")
        XCTAssertEqual(filled[250].isrc, "GBBKS1000327")
        XCTAssertEqual(filled[251].isrc, "USRC17607839")
        XCTAssertNil(filled[252].isrc)
    }

    func testArtworkTemplate() {
        XCTAssertEqual(AppleMusicNormalizer.artworkURL(template: "https://x/{w}x{h}bb.jpg", size: 600), "https://x/600x600bb.jpg")
    }
}
