import Foundation
import XCTest
@testable import OpenShareCore

final class DetectionAndLossTests: XCTestCase {
    private func detect(_ text: String, _ filename: String?) -> OpenShareFileFormat? {
        OpenShareSerialization.detectFormat(data: Data(text.utf8), filename: filename)
    }

    func testRegistryListsEveryBuiltInFormat() {
        let formats = OpenShareSerialization.codecs.map(\.format)
        XCTAssertEqual(formats, [.openShare, .json, .csv, .xml, .propertyListXML, .propertyListBinary, .m3u, .m3u8, .pls, .xspf, .plainText, .appleMusicXML, .spotifyExport])
        XCTAssertEqual(OpenShareSerialization.encodableFormats, [.openShare, .json, .csv, .xml, .propertyListXML, .propertyListBinary, .m3u, .m3u8, .pls, .xspf, .plainText])
        XCTAssertEqual(OpenShareSerialization.decodableFormats, formats)
        XCTAssertEqual(OpenShareFileFormat.spotifyExport.rawValue, "spotifyexport")
        let native = OpenShareSerialization.codec(for: .openShare)
        XCTAssertEqual(native?.fileExtensions, ["openshare"])
        XCTAssertEqual(native?.typeIdentifier, "org.openshare.playlist")
        XCTAssertEqual(native?.mimeType, "application/vnd.openshare+json")
        XCTAssertNil(OpenShareSerialization.codec(for: OpenShareFileFormat(rawValue: "nope")))
        for codec in OpenShareSerialization.codecs {
            XCTAssertFalse(codec.displayName.isEmpty)
            XCTAssertFalse(codec.fileExtensions.isEmpty)
            XCTAssertFalse(codec.supportedFields.isEmpty)
            XCTAssertTrue(codec.supportedFields.contains(.trackTitle))
        }
    }

    func testFormatForFileExtension() {
        XCTAssertEqual(OpenShareSerialization.format(forFileExtension: "openshare"), .openShare)
        XCTAssertEqual(OpenShareSerialization.format(forFileExtension: ".CSV"), .csv)
        XCTAssertEqual(OpenShareSerialization.format(forFileExtension: "tsv"), .csv)
        XCTAssertEqual(OpenShareSerialization.format(forFileExtension: "json"), .json)
        XCTAssertEqual(OpenShareSerialization.format(forFileExtension: "xml"), .xml)
        XCTAssertEqual(OpenShareSerialization.format(forFileExtension: "plist"), .propertyListXML)
        XCTAssertEqual(OpenShareSerialization.format(forFileExtension: "bplist"), .propertyListBinary)
        XCTAssertEqual(OpenShareSerialization.format(forFileExtension: "m3u"), .m3u)
        XCTAssertEqual(OpenShareSerialization.format(forFileExtension: "M3U8"), .m3u8)
        XCTAssertEqual(OpenShareSerialization.format(forFileExtension: "pls"), .pls)
        XCTAssertEqual(OpenShareSerialization.format(forFileExtension: "xspf"), .xspf)
        XCTAssertEqual(OpenShareSerialization.format(forFileExtension: "txt"), .plainText)
        XCTAssertNil(OpenShareSerialization.format(forFileExtension: "mp3"))
        XCTAssertNil(OpenShareSerialization.format(forFileExtension: ""))
    }

    func testDetectionByExtension() {
        XCTAssertEqual(detect("Title,Artist\nA,B\n", "a.csv"), .csv)
        XCTAssertEqual(detect("just one column\nanother\n", "a.csv"), .csv)
        XCTAssertEqual(detect("Artist - Title\n", "a.txt"), .plainText)
        XCTAssertEqual(detect("/music/a.mp3\n", "a.m3u"), .m3u)
        XCTAssertEqual(detect("/music/a.mp3\n", "a.m3u8"), .m3u8)
        XCTAssertEqual(detect("#EXTM3U\n", "a.m3u8"), .m3u8)
        XCTAssertEqual(detect("#EXTM3U\n", "a.m3u"), .m3u)
        XCTAssertEqual(detect("{\"name\":\"x\",\"tracks\":[]}", "a.json"), .json)
        XCTAssertEqual(detect("{\"playlist\":{}}", "a.openshare"), .openShare)
        XCTAssertEqual(detect("File1=x\n", "a.pls"), .pls)
    }

    func testDetectionByContent() throws {
        let document = SerializationFixtures.richDocument()
        for format in OpenShareSerialization.encodableFormats {
            let encoded = try SerializationFixtures.encode(document, format)
            let detected = OpenShareSerialization.detectFormat(data: encoded.data, filename: nil)
            // Without a name the two M3U flavours can't be told apart, and a bare track list is only ever a guess.
            let expected: OpenShareFileFormat = format == .m3u8 ? .m3u : format
            XCTAssertEqual(detected, expected, "content of \(format)")
            XCTAssertEqual(OpenShareSerialization.detectFormat(data: encoded.data, filename: encoded.suggestedFilename), format, "named \(format)")
        }
        XCTAssertEqual(detect("[playlist]\nFile1=http://a/b\n", nil), .pls)
        XCTAssertEqual(detect("Title;Artist\nA;B\nC;D\n", nil), .csv)
        XCTAssertEqual(detect("[{\"title\":\"x\"}]", nil), .json)
        XCTAssertEqual(detect("Daft Punk - One More Time\nQueen - Bohemian Rhapsody\n", nil), .plainText)
    }

    func testContentOverridesAMisleadingExtension() throws {
        let document = SerializationFixtures.richDocument()
        let openShare = try SerializationFixtures.encode(document, .openShare).data
        XCTAssertEqual(OpenShareSerialization.detectFormat(data: openShare, filename: "playlist.json"), .openShare)
        XCTAssertEqual(OpenShareSerialization.detectFormat(data: openShare, filename: "playlist.txt"), .openShare)
        let compact = try SerializationFixtures.encode(document, .openShare, options: OpenShareEncodingOptions(prettyPrinted: false)).data
        XCTAssertEqual(OpenShareSerialization.detectFormat(data: compact, filename: "playlist.json"), .openShare)

        // Four kinds of ".xml".
        let plist = try SerializationFixtures.encode(document, .propertyListXML).data
        XCTAssertEqual(OpenShareSerialization.detectFormat(data: plist, filename: "a.xml"), .propertyListXML)
        XCTAssertEqual(OpenShareSerialization.detectFormat(data: Data(ImportCodecTests.appleMusicXML.utf8), filename: "a.xml"), .appleMusicXML)
        XCTAssertEqual(OpenShareSerialization.detectFormat(data: Data(ImportCodecTests.appleMusicXML.utf8), filename: "Library.plist"), .appleMusicXML)
        XCTAssertEqual(OpenShareSerialization.detectFormat(data: try SerializationFixtures.encode(document, .xspf).data, filename: "a.xml"), .xspf)
        XCTAssertEqual(OpenShareSerialization.detectFormat(data: try SerializationFixtures.encode(document, .xml).data, filename: "a.xml"), .xml)
        XCTAssertEqual(OpenShareSerialization.detectFormat(data: try SerializationFixtures.encode(document, .propertyListBinary).data, filename: "a.plist"), .propertyListBinary)

        // A UTF-16 OpenShare XML file is still recognized.
        let utf16 = try XCTUnwrap(SerializationFixtures.text(try SerializationFixtures.encode(document, .xml)).data(using: .utf16))
        XCTAssertEqual(OpenShareSerialization.detectFormat(data: utf16, filename: "a.xml"), .xml)
    }

    func testUnrecognizedAndMalformedInputThrows() {
        var garbage = Data([0x00, 0x01, 0x02, 0xFF, 0xFE, 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        for i in 0..<400 { garbage.append(UInt8(truncatingIfNeeded: i &* 37 &+ 11)) }
        XCTAssertNil(OpenShareSerialization.detectFormat(data: garbage, filename: nil))
        XCTAssertNil(OpenShareSerialization.detectFormat(data: garbage, filename: "song.mp3"))
        XCTAssertNil(OpenShareSerialization.detectFormat(data: Data(), filename: "a.csv"))
        assertThrowsOpenShareError(try OpenShareSerialization.decode(garbage), isUnsupported)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data(), filename: "a.csv"), isMalformed)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data(), filename: nil, format: .openShare), isMalformed)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data("x".utf8), format: OpenShareFileFormat(rawValue: "nope")), isUnsupported)
        // Binary data forced through each reader fails cleanly instead of producing junk tracks or crashing.
        for format in OpenShareSerialization.decodableFormats {
            assertThrowsOpenShareError(try OpenShareSerialization.decode(garbage, filename: nil, format: format), isMalformed)
        }
    }

    func testTruncatedJSONThrowsForJSONFormats() {
        for format in [OpenShareFileFormat.openShare, .json, .spotifyExport] {
            assertThrowsOpenShareError(try OpenShareSerialization.decode(Data("{\"a\": [1, 2".utf8), filename: nil, format: format), isMalformed)
        }
    }

    func testLossReports() throws {
        let document = SerializationFixtures.richDocument()
        for format in [OpenShareFileFormat.openShare, .propertyListXML, .propertyListBinary] {
            let report = OpenShareSerialization.lossReport(for: document, format: format)
            XCTAssertTrue(report.isLossless, "\(format)")
            XCTAssertEqual(report.format, format)
            XCTAssertEqual(report.notes, [])
        }
        let m3u = OpenShareSerialization.lossReport(for: document, format: .m3u)
        XCTAssertEqual(m3u.lostFields, [
            .playlistDescription, .playlistSource, .playlistArtwork, .playlistDates, .playlistMetadata, .trackISRC, .trackSourceID,
            .trackReleaseDate, .trackExplicit, .trackRecordingVersion, .trackDiscNumber, .trackNumber, .trackArtwork,
            .trackIdentifiers, .trackMetadata,
        ])
        XCTAssertEqual(m3u.omittedTrackCount, 1)

        let csv = OpenShareSerialization.lossReport(for: document, format: .csv)
        XCTAssertTrue(csv.lostFields.contains(.playlistTitle))
        XCTAssertFalse(csv.lostFields.contains(.trackISRC))
        XCTAssertEqual(csv.omittedTrackCount, 0)
        XCTAssertTrue(csv.notes.contains { $0.contains("file name") })

        XCTAssertEqual(OpenShareSerialization.lossReport(for: document, format: .plainText).lostFields.count, 19)
        XCTAssertEqual(OpenShareSerialization.lossReport(for: document, format: .xspf).omittedTrackCount, 0)

        // Only fields the document actually uses count as lost.
        let minimal = OpenShareDocument(playlist: OpenSharePlaylist(
            title: "Minimal", source: OpenShareSource(provider: .file),
            tracks: [OpenShareTrack(title: "One", artists: [OpenShareArtist(name: "A")], sourceURL: URL(string: "https://example.com/1"))]
        ))
        XCTAssertEqual(OpenShareSerialization.fieldsUsed(by: minimal), [.playlistTitle, .trackTitle, .trackArtists, .trackSourceURL])
        XCTAssertTrue(OpenShareSerialization.lossReport(for: minimal, format: .m3u).isLossless)
        XCTAssertTrue(OpenShareSerialization.lossReport(for: minimal, format: .pls).isLossless)
        XCTAssertEqual(OpenShareSerialization.lossReport(for: minimal, format: .plainText).lostFields, [.playlistTitle, .trackSourceURL])
        var withISRC = minimal
        withISRC.playlist.tracks[0].isrc = "USUG11904206"
        XCTAssertEqual(OpenShareSerialization.lossReport(for: withISRC, format: .m3u).lostFields, [.trackISRC])
        XCTAssertEqual(try SerializationFixtures.encode(withISRC, .m3u).lossReport.lostFields, [.trackISRC])
        XCTAssertEqual(OpenShareSerialization.lossReport(for: withISRC, format: .xspf).lostFields, [])

        var withTransfer = minimal
        withTransfer.transfer = OpenShareTransferRecord(transferID: "t", destination: "OpenTune")
        XCTAssertEqual(OpenShareSerialization.lossReport(for: withTransfer, format: .xml).lostFields, [.transferRecord])
        XCTAssertTrue(OpenShareSerialization.lossReport(for: withTransfer, format: .openShare).isLossless)

        let readOnly = OpenShareSerialization.lossReport(for: minimal, format: .appleMusicXML)
        XCTAssertEqual(readOnly.omittedTrackCount, 1)
        XCTAssertFalse(readOnly.isLossless)
        XCTAssertEqual(OpenShareSerialization.fieldsUsed(by: document).count, OpenShareField.allCases.count - 1)
    }

    func testSafeFilename() {
        func name(_ title: String, _ format: OpenShareFileFormat = .csv) -> String { OpenShareSerialization.safeFilename(for: title, format: format) }
        XCTAssertEqual(name("Road Trip"), "Road Trip.csv")
        XCTAssertEqual(name("Road Trip", .openShare), "Road Trip.openshare")
        XCTAssertEqual(name("x", .m3u8), "x.m3u8")
        XCTAssertEqual(name("x", .propertyListBinary), "x.bplist")
        XCTAssertEqual(name("../../etc/passwd"), "etc passwd.csv")
        XCTAssertEqual(name("..\\..\\Windows\\System32"), "Windows System32.csv")
        XCTAssertEqual(name("a/b\\c:d*e?f\"g<h>i|j"), "a b c d e f g h i j.csv")
        XCTAssertEqual(name("line\nbreak\ttab\u{0}nul\u{7}bell"), "line break tab nul bell.csv")
        XCTAssertEqual(name(""), "Playlist.csv")
        XCTAssertEqual(name("   "), "Playlist.csv")
        XCTAssertEqual(name("..."), "Playlist.csv")
        XCTAssertEqual(name("/"), "Playlist.csv")
        XCTAssertEqual(name(".hidden"), "hidden.csv")
        XCTAssertEqual(name("..hidden.."), "hidden.csv")
        XCTAssertEqual(name("-rf ~"), "rf ~.csv")
        XCTAssertEqual(name("CON"), "Playlist CON.csv")
        XCTAssertEqual(name("nul"), "Playlist nul.csv")
        XCTAssertEqual(name("com1.backup"), "Playlist com1.backup.csv")
        XCTAssertEqual(name("LPT9"), "Playlist LPT9.csv")
        XCTAssertEqual(name("Console"), "Console.csv")
        XCTAssertEqual(name("夏の歌 🚗 Été"), "夏の歌 🚗 Été.csv")
        XCTAssertEqual(name("evil\u{202E}fdp.exe"), "evilfdp.exe.csv")
        XCTAssertEqual(name("trailing dots... "), "trailing dots.csv")

        let long = name(String(repeating: "a", count: 5000))
        XCTAssertEqual(long, String(repeating: "a", count: 100) + ".csv")
        let longEmoji = name(String(repeating: "👨‍👩‍👧", count: 500))
        XCTAssertLessThanOrEqual(longEmoji.utf8.count, 200)
        XCTAssertTrue(longEmoji.hasSuffix(".csv"))
        XCTAssertFalse(longEmoji.unicodeScalars.contains { $0.value == 0xFFFD })

        for title in ["../../etc/passwd", "a/b", "\\\\server\\share", "~/.ssh/id_rsa", "C:\\x", "\u{0}", "..", "."] {
            let result = name(title)
            XCTAssertFalse(result.contains("/") || result.contains("\\") || result.contains(":") || result.contains("\u{0}"), result)
            XCTAssertFalse(result.hasPrefix("."), result)
            XCTAssertEqual((result as NSString).lastPathComponent, result)
        }
    }

    func testCustomCodecRegistrationReplacesAndExtendsBuiltIns() throws {
        struct Custom: OpenShareFormatCodec {
            var format: OpenShareFileFormat
            var displayName: String { "Custom" }
            var fileExtensions: [String] { ["cstm"] }
            var mimeType: String { "application/x-custom" }
            var typeIdentifier: String { "com.example.custom" }
            var canEncode: Bool { true }
            var canDecode: Bool { true }
            var supportedFields: Set<OpenShareField> { [.trackTitle] }
            func detectionScore(data: Data, filename: String?) -> Int { data.starts(with: Data("CSTM".utf8)) ? 99 : 0 }
            func decode(_ data: Data, filename: String?, options: OpenShareDecodingOptions) throws -> OpenShareDecodedFile {
                let titles = String(decoding: data.dropFirst(5), as: UTF8.self).split(separator: "|").map(String.init)
                let playlist = OpenSharePlaylist(title: "", source: OpenShareSource(provider: .file), tracks: titles.map { OpenShareTrack(title: $0, position: 7) })
                return OpenShareDecodedFile(format: format, documents: [OpenShareDocument(playlist: playlist)])
            }
            func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String]) {
                (Data(("CSTM|" + document.playlist.tracks.dropLast().map(\.title).joined(separator: "|")).utf8), 1, ["drops the last track"])
            }
        }
        let format = OpenShareFileFormat(rawValue: "custom-test")
        OpenShareSerialization.register(Custom(format: format))
        defer { OpenShareSerialization.unregister(format) }
        XCTAssertTrue(OpenShareSerialization.encodableFormats.contains(format))
        XCTAssertEqual(OpenShareSerialization.format(forFileExtension: "cstm"), format)

        let document = SerializationFixtures.richDocument()
        let encoded = try OpenShareSerialization.encode(document, format: format)
        XCTAssertEqual(encoded.suggestedFilename, "Road Trip 🚗 — 夏の歌.cstm")
        XCTAssertEqual(encoded.lossReport.omittedTrackCount, 1)
        XCTAssertFalse(encoded.lossReport.lostFields.contains(.trackTitle))
        XCTAssertTrue(encoded.lossReport.lostFields.contains(.trackArtists))
        XCTAssertEqual(OpenShareSerialization.lossReport(for: document, format: format), encoded.lossReport, "previewed by encoding")
        let decoded = try OpenShareSerialization.decode(encoded.data)
        XCTAssertEqual(decoded.format, format)
        XCTAssertEqual(decoded.documents.first?.playlist.tracks.map(\.position), [0, 1, 2, 3], "positions are normalized whatever a codec returns")

        // A custom codec for a built-in format replaces it until it is unregistered.
        OpenShareSerialization.register(Custom(format: .pls))
        XCTAssertEqual(OpenShareSerialization.codec(for: .pls)?.displayName, "Custom")
        XCTAssertEqual(OpenShareSerialization.codecs.count, 14)
        OpenShareSerialization.unregister(.pls)
        XCTAssertEqual(OpenShareSerialization.codec(for: .pls)?.displayName, "PLS")
    }
}
