import XCTest
@testable import OpenTuneCore

final class ParserTransferDetectionTests: XCTestCase {
    func detect(_ s: String, _ name: String?) -> TransferFileFormat? {
        TransferFileImporter.detectFormat(data: Data(s.utf8), filename: name)
    }

    func testDetectsEveryFormatByContent() {
        XCTAssertEqual(detect("Title,Artist,Album\nA,B,C\nD,E,F\n", nil), .csv)
        XCTAssertEqual(detect("Track Name;Artist Name(s)\nA;B\nC;D\n", "export.dat"), .csv)
        XCTAssertEqual(detect("[{\"title\":\"A\",\"artist\":\"B\"}]", nil), .json)
        XCTAssertEqual(detect("Daft Punk - One More Time\nQueen - Bohemian Rhapsody\n", nil), .text)
        XCTAssertEqual(detect("#EXTM3U\n#EXTINF:200,A - B\n/music/a.mp3\n", nil), .m3u)
        XCTAssertEqual(detect("\n[playlist]\nFile1=a.mp3\nNumberOfEntries=1\n", nil), .pls)
        XCTAssertEqual(detect("<?xml version=\"1.0\"?><playlist version=\"1\" xmlns=\"http://xspf.org/ns/0/\"><trackList/></playlist>", nil), .xspf)
        XCTAssertEqual(detect(AppleMusicFixture.library, nil), .appleMusicXML)
        XCTAssertEqual(detect(SpotifyFixture.playlist1, nil), .spotifyExport)
        XCTAssertEqual(detect(SpotifyFixture.library, nil), .spotifyExport)
        XCTAssertEqual(detect("{\"x\":1}", "YourLibrary.json"), .spotifyExport)
        XCTAssertEqual(TransferFileImporter.detectFormat(data: TestZip.make([("Spotify Account Data/Playlist1.json", Data(SpotifyFixture.playlist1.utf8))]), filename: nil), .spotifyExport)
        XCTAssertEqual(TransferFileImporter.detectFormat(data: TestZip.make([("readme.txt", Data("hi".utf8))]), filename: "x.zip"), .zipArchive)
    }

    func testDetectsByExtension() {
        XCTAssertEqual(detect("a.mp3\nb.mp3\n", "list.m3u8"), .m3u)
        XCTAssertEqual(detect("Song\n", "songs.csv"), .csv)
        XCTAssertEqual(detect("<x/>", "list.xspf"), .xspf)
        XCTAssertEqual(detect("File1=a.mp3", "list.pls"), .pls)
        XCTAssertEqual(detect("Song by Someone", "list.txt"), .text)
    }

    func testEncodingUTF8BOM() throws {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("Café - Olé\r\nB - C\r".utf8)
        let decoded = try XCTUnwrap(TransferTextDecoding.decode(data))
        XCTAssertEqual(decoded.encoding, .utf8)
        XCTAssertEqual(decoded.text, "Café - Olé\nB - C\n")
    }

    func testEncodingUTF16LEWithAndWithoutBOM() throws {
        let text = "Title,Artist\nBéla,Bartók\n"
        var withBOM = Data([0xFF, 0xFE])
        withBOM.append(try XCTUnwrap(text.data(using: .utf16LittleEndian)))
        let a = try XCTUnwrap(TransferTextDecoding.decode(withBOM))
        XCTAssertEqual(a.encoding, .utf16LittleEndian)
        XCTAssertEqual(a.text, text)
        let noBOM = try XCTUnwrap(text.data(using: .utf16LittleEndian))
        let b = try XCTUnwrap(TransferTextDecoding.decode(noBOM))
        XCTAssertEqual(b.encoding, .utf16LittleEndian)
        XCTAssertEqual(b.text, text)
        let be = try XCTUnwrap(text.data(using: .utf16BigEndian))
        XCTAssertEqual(TransferTextDecoding.decode(be)?.text, text)
        // And the whole pipeline parses it as CSV.
        let parsed = try TransferFileImporter.parse(data: withBOM, filename: "x.csv")
        XCTAssertEqual(parsed.playlists.first?.tracks?.first?.artists, ["Bartók"])
    }

    func testEncodingUTF32BOM() throws {
        var data = Data([0xFF, 0xFE, 0x00, 0x00])
        data.append(try XCTUnwrap("Ünïcode".data(using: .utf32LittleEndian)))
        XCTAssertEqual(TransferTextDecoding.decode(data)?.text, "Ünïcode")
    }

    func testEncodingWindows1252() throws {
        // "Beyoncé – Halo" with é = 0xE9 and en dash = 0x96 in Windows-1252; invalid UTF-8.
        let data = Data([0x42, 0x65, 0x79, 0x6F, 0x6E, 0x63, 0xE9, 0x20, 0x96, 0x20, 0x48, 0x61, 0x6C, 0x6F])
        let decoded = try XCTUnwrap(TransferTextDecoding.decode(data))
        XCTAssertEqual(decoded.encoding, .windowsCP1252)
        XCTAssertEqual(decoded.text, "Beyoncé – Halo")
        let parsed = TransferFileImporter.parseText(decoded.text, playlistName: "x")
        XCTAssertEqual(parsed.playlists[0].tracks?[0].artists, ["Beyoncé"])
        XCTAssertEqual(parsed.playlists[0].tracks?[0].title, "Halo")
    }

    func testLatin1FallbackForBytesUndefinedIn1252() throws {
        let data = Data([0x41, 0x81, 0xE9])
        let decoded = try XCTUnwrap(TransferTextDecoding.decode(data))
        XCTAssertEqual(decoded.encoding, .isoLatin1)
        XCTAssertEqual(decoded.text.unicodeScalars.last, "é")
    }

    func testDeterministicIDsAcrossReparse() throws {
        let csv = Data("Playlist,Title,Artist\nA,x,y\nB,z,w\nA,x,y\n".utf8)
        let one = try TransferFileImporter.parse(data: csv, filename: "f.csv")
        let two = try TransferFileImporter.parse(data: csv, filename: "f.csv")
        XCTAssertEqual(one.playlists.map(\.id), two.playlists.map(\.id))
        XCTAssertEqual(one.playlists.flatMap { $0.tracks!.map(\.id) }, two.playlists.flatMap { $0.tracks!.map(\.id) })
        XCTAssertTrue(one.playlists[0].id.hasPrefix("file-"))
        XCTAssertEqual(one.playlists[0].tracks?.map(\.id), ["f-0-0", "f-0-1"])
    }

    func testEmptyAndUnknownInput() {
        XCTAssertThrowsError(try TransferFileImporter.parse(data: Data(), filename: "x.csv"))
    }

    func testFileURLParsingAndSizeCheck() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ot-transfer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Road Trip.m3u")
        try Data("#EXTINF:100,A - B\nhttps://example.com/a.mp3\n".utf8).write(to: url)
        let parsed = try TransferFileImporter.parse(fileAt: url)
        XCTAssertEqual(parsed.format, .m3u)
        XCTAssertEqual(parsed.playlists.first?.name, "Road Trip")
        XCTAssertEqual(parsed.playlists.first?.tracks?.first?.remoteURL, "https://example.com/a.mp3")
    }

    func testFileTransferProvider() async throws {
        let parsed = TransferFileImporter.parseText("A - B\nC - D", playlistName: "Pasted")
        let provider = FileTransferProvider(parsed: parsed, providerID: .text, sourceName: "Pasted text")
        let d = await provider.descriptor()
        XCTAssertEqual(d.id, .text)
        XCTAssertEqual(d.availability, .available)
        XCTAssertTrue(d.capabilities.contains(.trackOrder))
        let lists = try await provider.playlists()
        XCTAssertEqual(lists.count, 1)
        XCTAssertEqual(lists[0].providerID, .text)
        let tracks = try await provider.tracks(for: lists[0])
        XCTAssertEqual(tracks.map(\.title), ["B", "D"])
        var missing = lists[0]
        missing.id = "nope"
        do {
            _ = try await provider.tracks(for: missing)
            XCTFail("expected notFound")
        } catch {}
    }
}
