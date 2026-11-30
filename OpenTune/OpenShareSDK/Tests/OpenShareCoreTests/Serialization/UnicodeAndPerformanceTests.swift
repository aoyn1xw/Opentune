import Foundation
import XCTest
@testable import OpenShareCore

final class UnicodeAndPerformanceTests: XCTestCase {
    static let titles = [
        "夜に駆ける / 群青 （ライブ）",                 // CJK with full-width punctuation
        "مرحبا بالعالم، שלום עולם",                 // right-to-left scripts
        "Cafe\u{301} Nai\u{308}ve A\u{30A}ngstro\u{308}m", // combining marks, deliberately not precomposed
        "👨‍👩‍👧‍👦 🏳️‍🌈 👍🏽 🇯🇵",                          // ZWJ sequences, skin tones, flags
        "Ａｌｐｈａ ℌ𝔢𝔩𝔩𝔬 𝟙𝟚𝟛 \u{1F600}",            // full-width, astral plane
        "ไทย ภาษา हिन्दी 한국어 ελληνικά",
    ]

    private func unicodeDocument() -> OpenShareDocument {
        let tracks = Self.titles.enumerated().map { index, title in
            OpenShareTrack(
                id: "u\(index)", title: title, artists: [OpenShareArtist(name: "Björk & \(title)")],
                album: OpenShareAlbum(title: "Альбом \(title)"), sourceURL: URL(string: "https://example.com/\(index)"), position: index
            )
        }
        return OpenShareDocument(
            playlist: OpenSharePlaylist(id: "u", title: "プレイリスト 🎧 قائمة", description: Self.titles.joined(separator: "\n"), source: OpenShareSource(provider: .file), tracks: tracks),
            exportedAt: SerializationFixtures.exportedAt
        )
    }

    func testUnicodeSurvivesEveryWritableFormatExactly() throws {
        let document = unicodeDocument()
        for format in OpenShareSerialization.encodableFormats {
            let playlist = try SerializationFixtures.roundTrip(document, format)
            XCTAssertEqual(playlist.tracks.count, Self.titles.count, "\(format)")
            for (original, read) in zip(document.playlist.tracks, playlist.tracks) {
                // Compared scalar by scalar: `==` on String would hide a normalization change.
                XCTAssertEqual(SerializationFixtures.scalars(read.title), SerializationFixtures.scalars(original.title), "\(format)")
                XCTAssertEqual(SerializationFixtures.scalars(read.artistText), SerializationFixtures.scalars(original.artistText), "\(format)")
                if OpenShareSerialization.codec(for: format)?.supportedFields.contains(.trackAlbum) == true {
                    XCTAssertEqual(SerializationFixtures.scalars(read.album?.title ?? ""), SerializationFixtures.scalars(original.album?.title ?? ""), "\(format)")
                }
            }
            if OpenShareSerialization.codec(for: format)?.supportedFields.contains(.playlistTitle) == true {
                XCTAssertEqual(SerializationFixtures.scalars(playlist.title), SerializationFixtures.scalars(document.playlist.title), "\(format)")
            }
            if OpenShareSerialization.codec(for: format)?.supportedFields.contains(.playlistDescription) == true {
                XCTAssertEqual(SerializationFixtures.scalars(playlist.description ?? ""), SerializationFixtures.scalars(document.playlist.description ?? ""), "\(format)")
            }
        }
    }

    func testEveryWritableFormatKeepsOrderAndDuplicates() throws {
        // The same recording five times between distinct neighbours, every entry with a location so no format omits any.
        var tracks: [OpenShareTrack] = []
        for i in 0..<12 {
            let repeated = i % 2 == 0
            tracks.append(OpenShareTrack(
                id: "d\(i)", title: repeated ? "Same Song" : "Other \(i)", artists: [OpenShareArtist(name: repeated ? "Same Artist" : "Artist \(i)")],
                sourceURL: URL(string: repeated ? "https://example.com/same" : "https://example.com/\(i)"), position: i
            ))
        }
        let document = OpenShareDocument(playlist: OpenSharePlaylist(id: "d", title: "Dupes", source: OpenShareSource(provider: .file), tracks: tracks))
        for format in OpenShareSerialization.encodableFormats {
            let encoded = try SerializationFixtures.encode(document, format)
            XCTAssertEqual(encoded.lossReport.omittedTrackCount, 0, "\(format)")
            let playlist = try SerializationFixtures.roundTrip(document, format)
            XCTAssertEqual(playlist.tracks.map(\.title), tracks.map(\.title), "\(format)")
            XCTAssertEqual(playlist.tracks.map(\.artistText), tracks.map(\.artistText), "\(format)")
            XCTAssertEqual(playlist.tracks.map(\.position), Array(0..<12), "\(format)")
            XCTAssertEqual(Set(playlist.tracks.map(\.id)).count, 12, "\(format): every entry has its own id")
        }
    }

    func testMissingMetadataStaysNilInEveryFormat() throws {
        let track = OpenShareTrack(id: "only", title: "Only A Title", sourceURL: URL(string: "https://example.com/only"))
        let document = OpenShareDocument(playlist: OpenSharePlaylist(id: "m", title: "Minimal", source: OpenShareSource(provider: .file), tracks: [track]))
        for format in OpenShareSerialization.encodableFormats {
            let playlist = try SerializationFixtures.roundTrip(document, format)
            let read = try XCTUnwrap(playlist.tracks.first, "\(format)")
            XCTAssertEqual(read.title, "Only A Title", "\(format)")
            XCTAssertEqual(read.artists, [], "\(format)")
            XCTAssertNil(read.album, "\(format)")
            XCTAssertNil(read.durationMs, "\(format)")
            XCTAssertNil(read.isrc, "\(format)")
            XCTAssertNil(read.sourceID, "\(format)")
            XCTAssertNil(read.releaseDate, "\(format)")
            XCTAssertNil(read.isExplicit, "\(format)")
            XCTAssertNil(read.recordingVersion, "\(format)")
            XCTAssertNil(read.discNumber, "\(format)")
            XCTAssertNil(read.trackNumber, "\(format)")
            XCTAssertNil(read.artwork, "\(format)")
            XCTAssertNil(read.identifiers, "\(format)")
            XCTAssertNil(read.metadata, "\(format)")
            XCTAssertNil(playlist.description, "\(format)")
            XCTAssertNil(playlist.artwork, "\(format)")
            XCTAssertNil(playlist.createdAt, "\(format)")
            XCTAssertEqual(playlist.source, OpenShareSource(provider: .file), "\(format)")
        }
    }

    func testEmptyPlaylistsEncodeEverywhere() throws {
        let document = OpenShareDocument(playlist: OpenSharePlaylist(id: "e", title: "Empty", source: OpenShareSource(provider: .file)))
        for format in OpenShareSerialization.encodableFormats {
            let encoded = try SerializationFixtures.encode(document, format)
            XCTAssertEqual(encoded.lossReport.omittedTrackCount, 0)
            guard format != .plainText else {
                XCTAssertTrue(encoded.data.isEmpty, "an empty track list is an empty text file")
                continue
            }
            XCTAssertEqual(try SerializationFixtures.roundTrip(document, format).tracks, [], "\(format)")
        }
    }

    // MARK: - Large playlists

    private func assertLargeRoundTrip(_ format: OpenShareFileFormat, file: StaticString = #filePath, line: UInt = #line) throws {
        let count = OpenShareLimits.maxTracksPerPlaylist
        let document = SerializationFixtures.largeDocument(count: count)
        let start = Date()
        let encoded = try OpenShareSerialization.encode(document, format: format)
        let encodedAt = Date()
        let decoded = try OpenShareSerialization.decode(encoded.data, filename: encoded.suggestedFilename)
        let elapsed = Date().timeIntervalSince(start)
        print("[\(format)] \(count) tracks: \(encoded.data.count / 1024) KB, encode \(String(format: "%.2f", encodedAt.timeIntervalSince(start))) s, decode \(String(format: "%.2f", Date().timeIntervalSince(encodedAt))) s")

        XCTAssertEqual(decoded.format, format, file: file, line: line)
        let tracks = try XCTUnwrap(decoded.documents.first, file: file, line: line).playlist.tracks
        XCTAssertEqual(tracks.count, count, file: file, line: line)
        XCTAssertEqual(tracks.first?.title, document.playlist.tracks.first?.title, file: file, line: line)
        XCTAssertEqual(tracks.last?.title, document.playlist.tracks.last?.title, file: file, line: line)
        XCTAssertEqual(tracks[count / 2].artists.map(\.name), document.playlist.tracks[count / 2].artists.map(\.name), file: file, line: line)
        XCTAssertEqual(tracks.last?.position, count - 1, file: file, line: line)
        XCTAssertEqual(tracks.last?.durationMs, document.playlist.tracks.last?.durationMs, file: file, line: line)
        XCTAssertLessThan(elapsed, 20, "\(format) took \(elapsed) s for \(count) tracks", file: file, line: line)
    }

    func testLargePlaylistOpenShare() throws {
        try assertLargeRoundTrip(.openShare)
    }

    func testLargePlaylistCSV() throws {
        try assertLargeRoundTrip(.csv)
    }

    func testLargePlaylistXML() throws {
        try assertLargeRoundTrip(.xml)
    }

    func testLargePlaylistOtherFormatsStayLinear() throws {
        let document = SerializationFixtures.largeDocument(count: OpenShareLimits.maxTracksPerPlaylist)
        let start = Date()
        for format in [OpenShareFileFormat.json, .m3u8, .pls, .xspf, .plainText, .propertyListBinary] {
            let encoded = try OpenShareSerialization.encode(document, format: format)
            let decoded = try OpenShareSerialization.decode(encoded.data, filename: encoded.suggestedFilename)
            XCTAssertEqual(decoded.documents.first?.playlist.tracks.count, OpenShareLimits.maxTracksPerPlaylist, "\(format)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 60)
        XCTAssertLessThan(OpenShareDocumentValidator.validate(document).issues.count, 5)
    }
}
