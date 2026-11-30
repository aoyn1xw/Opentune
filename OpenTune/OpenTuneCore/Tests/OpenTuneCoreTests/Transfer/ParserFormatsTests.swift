import XCTest
@testable import OpenTuneCore

final class ParserTransferFormatsTests: XCTestCase {
    // MARK: TXT

    func testTextArrangements() throws {
        let text = """
        # My list
        // another comment

        1. Daft Punk - One More Time
        02) Queen – Bohemian Rhapsody
        Radiohead — Karma Police
        Bohemian Rhapsody by Queen
        Blinding Lights (feat. Nobody) - The Weeknd
        Daft Punk - One More Time
        The Weeknd\tSave Your Tears\t3:35
        Just A Title
        1999 - Prince
        - Bulleted - Item
        """
        let p = TransferFileImporter.parseText(text, playlistName: "Pasted")
        XCTAssertEqual(p.format, .text)
        let t = try XCTUnwrap(p.playlists.first?.tracks)
        XCTAssertEqual(p.playlists[0].name, "Pasted")
        XCTAssertEqual(p.playlists[0].providerID, .text)
        XCTAssertEqual(t.map(\.title), [
            "One More Time", "Bohemian Rhapsody", "Karma Police", "Bohemian Rhapsody", "Blinding Lights (feat. Nobody)",
            "One More Time", "The Weeknd", "Just A Title", "Prince", "Item",
        ])
        XCTAssertEqual(t.map(\.artists), [
            ["Daft Punk"], ["Queen"], ["Radiohead"], ["Queen"], ["The Weeknd"], ["Daft Punk"], ["Save Your Tears"], [], ["1999"], ["Bulleted"],
        ])
        XCTAssertEqual(t[6].durationMs, 215_000)
        // Duplicates preserved with distinct ids and positions.
        XCTAssertEqual(t.map(\.position), Array(0..<10))
        XCTAssertEqual(Set(t.map(\.id)).count, 10)
        // Uncued dash splits, the title-first guess and tab columns are ambiguous; "by" and plain titles aren't.
        XCTAssertTrue(p.ambiguousTrackIDs.contains(t[0].id))
        XCTAssertTrue(p.ambiguousTrackIDs.contains(t[4].id))
        XCTAssertTrue(p.ambiguousTrackIDs.contains(t[6].id))
        XCTAssertFalse(p.ambiguousTrackIDs.contains(t[3].id))
        XCTAssertFalse(p.ambiguousTrackIDs.contains(t[7].id))
    }

    func testArtistFirstWhenRightSideHasTitleCue() throws {
        let p = TransferFileImporter.parseText("Calvin Harris - Summer (Extended Mix)\n", playlistName: "x")
        let t = try XCTUnwrap(p.playlists.first?.tracks?.first)
        XCTAssertEqual(t.artists, ["Calvin Harris"])
        XCTAssertEqual(t.title, "Summer (Extended Mix)")
        XCTAssertFalse(p.ambiguousTrackIDs.contains(t.id))
    }

    func testTextFileNamesPlaylistFromFilename() throws {
        let p = try TransferFileImporter.parse(data: Data("A - B\n".utf8), filename: "Sunday Morning.txt")
        XCTAssertEqual(p.playlists.first?.name, "Sunday Morning")
        XCTAssertEqual(p.playlists.first?.providerID, .file)
    }

    // MARK: M3U

    func testM3ULocalVersusRemote() throws {
        let m3u = """
        #EXTM3U
        #PLAYLIST:Road Trip
        #EXTINF:215,Daft Punk - One More Time
        /Users/me/Music/one more time.mp3
        #EXTINF:-1 tvg-name="x, y",Queen - Bohemian Rhapsody
        https://music.youtube.com/watch?v=fJ9rUzIMcZQ
        #EXTINF:100,Stream Title
        http://radio.example.com/stream.mp3
        file:///Users/me/Music/Some%20Artist%20-%20Some%20Song.flac
        C:\\Music\\Artist - Song.mp3
        #EXTART:Ext Artist
        #EXTALB:Ext Album
        relative/Untitled.ogg
        """
        let p = try TransferFileImporter.parse(data: Data(m3u.utf8), filename: "x.m3u8")
        XCTAssertEqual(p.format, .m3u)
        XCTAssertEqual(p.playlists.first?.name, "Road Trip")
        let t = try XCTUnwrap(p.playlists.first?.tracks)
        XCTAssertEqual(t.count, 6)
        XCTAssertEqual(t[0].title, "One More Time")
        XCTAssertEqual(t[0].artists, ["Daft Punk"])
        XCTAssertEqual(t[0].durationMs, 215_000)
        XCTAssertEqual(t[0].localFilePath, "/Users/me/Music/one more time.mp3")
        XCTAssertNil(t[0].remoteURL)
        XCTAssertEqual(t[1].title, "Bohemian Rhapsody")
        XCTAssertNil(t[1].durationMs)
        XCTAssertEqual(t[1].remoteURL, "https://music.youtube.com/watch?v=fJ9rUzIMcZQ")
        XCTAssertEqual(t[1].identifiers.providerIds["youtubeMusic"], "fJ9rUzIMcZQ")
        XCTAssertNil(t[1].localFilePath)
        XCTAssertEqual(t[2].remoteURL, "http://radio.example.com/stream.mp3")
        XCTAssertEqual(t[3].localFilePath, "/Users/me/Music/Some Artist - Some Song.flac")
        XCTAssertEqual(t[3].title, "Some Song")
        XCTAssertEqual(t[3].artists, ["Some Artist"])
        XCTAssertEqual(t[4].localFilePath, "C:\\Music\\Artist - Song.mp3")
        XCTAssertEqual(t[5].artists, ["Ext Artist"])
        XCTAssertEqual(t[5].album, "Ext Album")
        XCTAssertEqual(t[5].title, "Untitled")
    }

    // MARK: PLS

    func testPLS() throws {
        let pls = """
        [playlist]
        NumberOfEntries=3
        File2=http://example.com/b.mp3
        Title2=Artist B - Song B
        Length2=-1
        File1=/music/a.mp3
        Title1=Song A
        Length1=180
        File3=c.mp3
        Version=2
        """
        let p = try TransferFileImporter.parse(data: Data(pls.utf8), filename: "radio.pls")
        XCTAssertEqual(p.format, .pls)
        let t = try XCTUnwrap(p.playlists.first?.tracks)
        XCTAssertEqual(t.map(\.title), ["Song A", "Song B", "c"])
        XCTAssertEqual(t[0].durationMs, 180_000)
        XCTAssertEqual(t[0].localFilePath, "/music/a.mp3")
        XCTAssertEqual(t[1].artists, ["Artist B"])
        XCTAssertEqual(t[1].remoteURL, "http://example.com/b.mp3")
        XCTAssertNil(t[1].durationMs)
        XCTAssertEqual(p.playlists.first?.name, "radio")
    }

    // MARK: XSPF

    func testXSPF() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <playlist version="1" xmlns="http://xspf.org/ns/0/">
          <title>Night &amp; Day</title>
          <annotation>For late drives</annotation>
          <trackList>
            <track>
              <location>file:///music/a%20b.mp3</location>
              <identifier>isrc:USRC17607839</identifier>
              <title>First</title><creator>Someone</creator><album>LP</album><duration>201000</duration>
              <extension application="http://example.com"><title>ignored</title></extension>
            </track>
            <track>
              <location>https://music.youtube.com/watch?v=abcdefghijk</location>
              <title><![CDATA[Second <live>]]></title>
              <creator>Other</creator>
            </track>
            <track><title>First</title><creator>Someone</creator></track>
          </trackList>
        </playlist>
        """
        let p = try TransferFileImporter.parse(data: Data(xml.utf8), filename: "x.xspf")
        XCTAssertEqual(p.format, .xspf)
        let pl = try XCTUnwrap(p.playlists.first)
        XCTAssertEqual(pl.name, "Night & Day")
        XCTAssertEqual(pl.description, "For late drives")
        let t = try XCTUnwrap(pl.tracks)
        XCTAssertEqual(t.map(\.title), ["First", "Second <live>", "First"])
        XCTAssertEqual(t[0].artists, ["Someone"])
        XCTAssertEqual(t[0].album, "LP")
        XCTAssertEqual(t[0].durationMs, 201_000)
        XCTAssertEqual(t[0].identifiers.isrc, "USRC17607839")
        XCTAssertEqual(t[0].localFilePath, "/music/a b.mp3")
        XCTAssertEqual(t[1].identifiers.providerIds["youtubeMusic"], "abcdefghijk")
        XCTAssertEqual(t[1].remoteURL, "https://music.youtube.com/watch?v=abcdefghijk")
    }

    func testXSPFExternalEntityIsNotResolved() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ot-xxe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let secret = dir.appendingPathComponent("secret.txt")
        try Data("TOP-SECRET-CONTENT".utf8).write(to: secret)
        let xml = """
        <?xml version="1.0"?>
        <!DOCTYPE playlist [ <!ENTITY xxe SYSTEM "\(secret.absoluteString)"> ]>
        <playlist version="1" xmlns="http://xspf.org/ns/0/">
          <title>&xxe;</title>
          <trackList><track><title>&xxe;</title></track></trackList>
        </playlist>
        """
        do {
            let p = try XSPFTransferParser().parse(Data(xml.utf8), filename: "x.xspf", csvMapping: nil)
            let all = ([p.playlists.first?.name ?? ""] + (p.playlists.first?.tracks?.map(\.title) ?? [])).joined()
            XCTAssertFalse(all.contains("TOP-SECRET"))
        } catch {
            XCTAssertTrue(error is TransferError)
        }
        // A billion-laughs style internal entity is refused as well.
        let laughs = "<?xml version=\"1.0\"?><!DOCTYPE p [<!ENTITY a \"aaaaaaaaaa\"><!ENTITY b \"&a;&a;&a;&a;&a;\">]><playlist xmlns=\"http://xspf.org/ns/0/\"><title>&b;</title></playlist>"
        XCTAssertThrowsError(try XSPFTransferParser().parse(Data(laughs.utf8), filename: nil, csvMapping: nil))
    }

    func testMalformedXSPFThrows() {
        XCTAssertThrowsError(try XSPFTransferParser().parse(Data("<playlist xmlns=\"http://xspf.org/ns/0/\"><title>x</playlist>".utf8), filename: nil, csvMapping: nil))
    }

    // MARK: JSON

    func testJSONArrayOfTracks() throws {
        let json = """
        [{"title":"A","artist":"X","album":"L","duration_ms":200000,"isrc":"USRC17607839","id":"t1"},
         {"name":"B","artists":["Y","Z"],"duration":"3:05"},
         {"song":"C","artists":[{"name":"W"}],"duration":185},
         {"nothing":"here"}]
        """
        let p = try TransferFileImporter.parse(data: Data(json.utf8), filename: "list.json")
        XCTAssertEqual(p.format, .json)
        XCTAssertEqual(p.playlists.first?.name, "list")
        let t = try XCTUnwrap(p.playlists.first?.tracks)
        XCTAssertEqual(t.map(\.title), ["A", "B", "C"])
        XCTAssertEqual(t[0].id, "t1")
        XCTAssertEqual(t[0].durationMs, 200_000)
        XCTAssertEqual(t[0].identifiers.isrc, "USRC17607839")
        XCTAssertEqual(t[1].artists, ["Y", "Z"])
        XCTAssertEqual(t[1].durationMs, 185_000)
        XCTAssertEqual(t[2].artists, ["W"])
        XCTAssertEqual(t[2].durationMs, 185_000)
        XCTAssertTrue(p.warnings.contains { $0.contains("Skipped 1") })
    }

    func testJSONNamedPlaylistAndPlaylists() throws {
        let one = #"{"name":"Focus","description":"deep","tracks":[{"track":"A","artist":"X"},{"title":"B","artist":"Y"}]}"#
        let p1 = try TransferFileImporter.parse(data: Data(one.utf8), filename: "f.json")
        XCTAssertEqual(p1.playlists.map(\.name), ["Focus"])
        XCTAssertEqual(p1.playlists[0].description, "deep")
        XCTAssertEqual(p1.playlists[0].tracks?.map(\.title), ["A", "B"])

        let many = #"{"playlists":[{"name":"One","tracks":[{"title":"a","artist":"b"}]},{"title":"Two","songs":[{"title":"c","artist":"d"}]}]}"#
        let p2 = try TransferFileImporter.parse(data: Data(many.utf8), filename: "f.json")
        XCTAssertEqual(p2.playlists.map(\.name), ["One", "Two"])

        let arrayOfLists = #"[{"name":"P","tracks":[{"title":"a"}]},{"name":"Q","tracks":[]}]"#
        let p3 = try TransferFileImporter.parse(data: Data(arrayOfLists.utf8), filename: "f.json")
        XCTAssertEqual(p3.playlists.map(\.name), ["P", "Q"])

        let api = #"{"name":"API","tracks":{"items":[{"track":{"name":"N","artists":[{"name":"M"}],"album":{"name":"Al","release_date":"2001"},"duration_ms":1000,"external_ids":{"isrc":"GBAYE0601498"},"uri":"spotify:track:3n3Ppam7vgaVa1iaRUc9Lp"}}]}}"#
        let p4 = try TransferFileImporter.parse(data: Data(api.utf8), filename: "f.json")
        let t = try XCTUnwrap(p4.playlists.first?.tracks?.first)
        XCTAssertEqual(t.title, "N")
        XCTAssertEqual(t.artists, ["M"])
        XCTAssertEqual(t.album, "Al")
        XCTAssertEqual(t.releaseDate, "2001")
        XCTAssertEqual(t.identifiers.isrc, "GBAYE0601498")
        XCTAssertEqual(t.identifiers.providerIds["spotify"], "3n3Ppam7vgaVa1iaRUc9Lp")
    }

    func testJSONMalformedThrows() {
        XCTAssertThrowsError(try TransferFileImporter.parse(data: Data("{\"tracks\": [".utf8), filename: "x.json"))
        XCTAssertThrowsError(try TransferFileImporter.parse(data: Data("{\"foo\": 1}".utf8), filename: "x.json"))
    }
}
