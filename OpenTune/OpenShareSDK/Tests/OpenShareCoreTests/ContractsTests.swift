import XCTest
@testable import OpenShareCore

final class ContractsTests: XCTestCase {
    func testProviderIDCodesAsString() throws {
        let data = try JSONEncoder().encode([OpenShareProviderID.spotify])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "[\"spotify\"]")
    }

    /** The schema example from the format documentation: minimal, hand-written, no ids or positions. */
    func testMinimalHandWrittenDocumentLoads() throws {
        let json = """
        {
          "format": "OpenShare",
          "schemaVersion": 1,
          "exportedAt": "2026-01-02T03:04:05Z",
          "playlist": {
            "title": "Playlist title",
            "source": { "provider": "spotify", "playlistID": "source-identifier" },
            "tracks": [ { "title": "One" }, { "title": "Two", "artists": [ { "name": "Someone" } ] } ]
          }
        }
        """
        let decoded = try OpenShareSerialization.decode(Data(json.utf8), filename: "minimal.openshare")
        let playlist = try XCTUnwrap(decoded.documents.first?.playlist)
        XCTAssertEqual(decoded.format, .openShare)
        XCTAssertEqual(playlist.tracks.map(\.title), ["One", "Two"])
        XCTAssertEqual(playlist.tracks.map(\.position), [0, 1])
        XCTAssertEqual(Set(playlist.tracks.map(\.id)).count, 2)
        XCTAssertEqual(playlist.source.provider, .spotify)
        XCTAssertTrue(OpenShareDocumentValidator.validate(try XCTUnwrap(decoded.documents.first)).isValid)
    }
}
