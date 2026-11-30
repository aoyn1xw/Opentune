import Foundation
import XCTest
@testable import OpenShareCore

/** Documents and helpers shared by the serialization tests. */
enum SerializationFixtures {
    static let exportedAt = Date(timeIntervalSince1970: 1_700_000_100)

    /** Five tracks exercising every field, Unicode, a duplicate recording and tracks with nothing but a title. */
    static func richDocument() -> OpenShareDocument {
        let weeknd = OpenShareTrack(
            id: "t-1", title: "Blinding Lights", artists: [OpenShareArtist(name: "The Weeknd", identifiers: [OpenShareIdentifier(provider: .spotify, value: "1Xyo4u8uXC1ZmMpatF05PJ")])],
            album: OpenShareAlbum(title: "After Hours", artists: [OpenShareArtist(name: "The Weeknd")], releaseDate: "2020-03-20", upc: "00602508924224"),
            durationMs: 200_040, isrc: "USUG11904206", sourceID: "0VjIjW4GlUZAMYd2vXMi3b",
            sourceURL: URL(string: "https://open.spotify.com/track/0VjIjW4GlUZAMYd2vXMi3b"), releaseDate: "2020-03-20", isExplicit: false,
            recordingVersion: [.remaster, .radioEdit], discNumber: 1, trackNumber: 9,
            artwork: OpenShareArtwork(url: URL(string: "https://i.scdn.co/image/abc?size=640&v=2")!, width: 640, height: 640),
            position: 0, identifiers: [OpenShareIdentifier(provider: .appleMusic, value: "1499378108")],
            metadata: ["note": .string("added on the road"), "plays": .number(3), "tags": .array([.string("a"), .bool(true)])]
        )
        let yoasobi = OpenShareTrack(
            id: "t-2", title: "夜に駆ける", artists: [OpenShareArtist(name: "YOASOBI")],
            sourceURL: URL(string: "https://open.spotify.com/track/3dPtXHP0oXQ4HCWHsOA9js"), position: 1
        )
        let hebrew = OpenShareTrack(
            id: "t-3", title: "שלום \"quoted\", comma", artists: [OpenShareArtist(name: "Earth, Wind & Fire"), OpenShareArtist(name: "Beyoncé")],
            album: OpenShareAlbum(title: "Tom & Jerry <Deluxe>"), durationMs: 61_000,
            sourceURL: URL(string: "https://example.com/t/3?a=1&b=2"), position: 2
        )
        var duplicate = weeknd
        duplicate.id = "t-4"
        duplicate.position = 3
        let bare = OpenShareTrack(id: "t-5", title: "Cafe\u{301} 👨‍👩‍👧 [Live]", position: 4)
        let playlist = OpenSharePlaylist(
            id: "pl-1", title: "Road Trip 🚗 — 夏の歌", description: "Line one\nLine two & <tags> \"q\"",
            source: OpenShareSource(
                provider: .spotify, playlistID: "37i9dQZF1DXcBWIGoYBM5M", url: URL(string: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"),
                storefront: "us", ownerName: "Dylan"
            ),
            artwork: OpenShareArtwork(url: URL(string: "https://example.com/cover.jpg")!, width: 300, height: 300),
            createdAt: Date(timeIntervalSince1970: 1_600_000_000), modifiedAt: Date(timeIntervalSince1970: 1_650_000_000),
            tracks: [weeknd, yoasobi, hebrew, duplicate, bare],
            metadata: ["mood": .string("sunny"), "nested": .object(["k": .number(1.5)])]
        )
        return OpenShareDocument(playlist: playlist, exportedAt: exportedAt)
    }

    /** [count] tracks with a realistic amount of metadata each. */
    static func largeDocument(count: Int) -> OpenShareDocument {
        var tracks: [OpenShareTrack] = []
        tracks.reserveCapacity(count)
        for i in 0..<count {
            tracks.append(OpenShareTrack(
                id: "t\(i)", title: "Track \(i), “quoted” & <more>", artists: [OpenShareArtist(name: "Artist \(i % 97)"), OpenShareArtist(name: "Guest \(i % 13)")],
                album: OpenShareAlbum(title: "Album \(i % 500)"), durationMs: Int64(180_000 + i), isrc: String(format: "USAAA%07d", i),
                sourceID: "id\(i)", sourceURL: URL(string: "https://example.com/track/\(i)"), releaseDate: "2020-01-01",
                isExplicit: i % 2 == 0, discNumber: 1, trackNumber: i % 20 + 1, position: i
            ))
        }
        return OpenShareDocument(
            playlist: OpenSharePlaylist(id: "big", title: "Big", source: OpenShareSource(provider: .file), tracks: tracks),
            exportedAt: exportedAt
        )
    }

    static func encode(_ document: OpenShareDocument, _ format: OpenShareFileFormat, options: OpenShareEncodingOptions = .default) throws -> OpenShareEncodedFile {
        try OpenShareSerialization.encode(document, format: format, options: options)
    }

    /** Encodes then decodes with the same format, expecting one playlist back. */
    static func roundTrip(_ document: OpenShareDocument, _ format: OpenShareFileFormat, file: StaticString = #filePath, line: UInt = #line) throws -> OpenSharePlaylist {
        let encoded = try encode(document, format)
        let decoded = try OpenShareSerialization.decode(encoded.data, filename: encoded.suggestedFilename, format: format)
        XCTAssertEqual(decoded.format, format, file: file, line: line)
        XCTAssertEqual(decoded.documents.count, 1, file: file, line: line)
        return try XCTUnwrap(decoded.documents.first?.playlist, file: file, line: line)
    }

    static func text(_ file: OpenShareEncodedFile) -> String {
        String(decoding: file.data, as: UTF8.self)
    }

    static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("openshare-serialization-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func scalars(_ s: String) -> [UInt32] { s.unicodeScalars.map(\.value) }
}

extension XCTestCase {
    /** Asserts [expression] throws an `OpenShareError` accepted by [matches]. */
    func assertThrowsOpenShareError<T>(
        _ expression: @autoclosure () throws -> T, file: StaticString = #filePath, line: UInt = #line,
        _ matches: (OpenShareError) -> Bool
    ) {
        do {
            _ = try expression()
            XCTFail("Expected an OpenShareError", file: file, line: line)
        } catch let error as OpenShareError {
            XCTAssertTrue(matches(error), "Unexpected error: \(error)", file: file, line: line)
        } catch {
            XCTFail("Expected an OpenShareError, got \(error)", file: file, line: line)
        }
    }

    func isMalformed(_ error: OpenShareError) -> Bool {
        if case .malformedFile = error { return true }
        return false
    }

    func isValidationFailure(_ error: OpenShareError) -> Bool {
        if case .validationFailed = error { return true }
        return false
    }

    func isUnsupported(_ error: OpenShareError) -> Bool {
        if case .unsupportedFormat = error { return true }
        return false
    }
}
