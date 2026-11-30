import XCTest
@testable import OpenTuneCore

final class ParserTransferCSVTests: XCTestCase {
    func parse(_ s: String, name: String = "Mix.csv", mapping: CSVColumnMapping? = nil) throws -> ParsedImport {
        try CSVTransferParser().parse(Data(s.utf8), filename: name, csvMapping: mapping)
    }

    func testDelimiterDetection() throws {
        for d in [",", ";", "\t", "|"] {
            let csv = ["Title", "Artist", "Album"].joined(separator: d) + "\n"
                + ["One, Two", "Band", "LP"].map { d == "," ? "\"\($0)\"" : $0 }.joined(separator: d) + "\n"
                + ["Three", "Other", "EP"].joined(separator: d) + "\n"
            let p = try parse(csv)
            let tracks = try XCTUnwrap(p.playlists.first?.tracks)
            XCTAssertEqual(tracks.map(\.title), ["One, Two", "Three"], "delimiter \(d)")
            XCTAssertEqual(tracks.map(\.artists), [["Band"], ["Other"]])
            XCTAssertEqual(tracks.map(\.album), ["LP", "EP"])
        }
    }

    func testDelimiterIgnoresQuotedContent() {
        // Semicolons inside quotes must not win over the real comma delimiter.
        let sample = "Title,Artist\n\"a;b;c;d\",x\n\"e;f;g;h\",y\n"
        XCTAssertEqual(CSVTransferParser.detectDelimiter(sample).byte, UInt8(ascii: ","))
    }

    func testQuotingDoubledQuotesAndEmbeddedNewlines() throws {
        let csv = "Title,Artist,Album\n\"He said \"\"hi\"\"\",\"A, B\",\"Line one\nLine two\"\nNext,C,D\n"
        let p = try parse(csv)
        let tracks = try XCTUnwrap(p.playlists.first?.tracks)
        XCTAssertEqual(tracks.count, 2)
        XCTAssertEqual(tracks[0].title, "He said \"hi\"")
        XCTAssertEqual(tracks[0].artists, ["A, B"])
        XCTAssertEqual(tracks[0].album, "Line one\nLine two")
        XCTAssertEqual(tracks[1].title, "Next")
    }

    func testHeaderMappingSynonymsAndDurations() throws {
        let csv = """
        Song,Performer,Album Title,Length,ISRC,Year,Spotify URI
        Halo,Beyoncé,I Am... Sasha Fierce,4:21,us-sm1-08-12345,2008,spotify:track:4JehYebiI9JE8sR8MisGVb
        Long,X,Y,1:02:03,,,
        Ms,X,Y,215000,,,
        Secs,X,Y,215,,,
        """
        let p = try parse(csv)
        XCTAssertEqual(p.csvMapping, CSVColumnMapping(title: 0, artist: 1, album: 2, duration: 3, isrc: 4, releaseDate: 5, sourceIdentifier: 6))
        XCTAssertEqual(p.csvHeader?.count, 7)
        let t = try XCTUnwrap(p.playlists.first?.tracks)
        XCTAssertEqual(t[0].durationMs, 261_000)
        XCTAssertEqual(t[0].identifiers.isrc, "USSM10812345")
        XCTAssertEqual(t[0].releaseDate, "2008")
        XCTAssertEqual(t[0].identifiers.providerIds["spotify"], "4JehYebiI9JE8sR8MisGVb")
        XCTAssertEqual(t[0].id, "spotify:track:4JehYebiI9JE8sR8MisGVb")
        XCTAssertEqual(t[1].durationMs, 3_723_000)
        XCTAssertEqual(t[2].durationMs, 215_000)
        XCTAssertEqual(t[3].durationMs, 215_000)
    }

    func testExportifyHeaderAutoMaps() throws {
        // Exportify's header (https://github.com/watsonbox/exportify), current and older duration label.
        let header = ["Track URI", "Track Name", "Artist URI(s)", "Artist Name(s)", "Album URI", "Album Name",
                      "Album Artist URI(s)", "Album Artist Name(s)", "Album Release Date", "Album Image URL", "Disc Number",
                      "Track Number", "Track Duration (ms)", "Track Preview URL", "Explicit", "Popularity", "ISRC",
                      "Added By", "Added At"]
        let m = CSVTransferParser.suggestedMapping(header: header)
        XCTAssertEqual(m.sourceIdentifier, 0)
        XCTAssertEqual(m.title, 1)
        XCTAssertEqual(m.artist, 3)
        XCTAssertEqual(m.album, 5)
        XCTAssertEqual(m.releaseDate, 8)
        XCTAssertEqual(m.duration, 12)
        XCTAssertEqual(m.isrc, 16)
        let old = CSVTransferParser.suggestedMapping(header: ["Spotify ID", "Artist IDs", "Track Name", "Album Name", "Artist Name(s)", "Release Date", "Duration (ms)"])
        XCTAssertEqual(old.title, 2)
        XCTAssertEqual(old.artist, 4)
        XCTAssertEqual(old.duration, 6)
        XCTAssertEqual(old.sourceIdentifier, 0)

        let row = "\"spotify:track:0eGsygTp906u18L0Oimnem\",\"Mr. Brightside\",\"spotify:artist:0C0XlULifJtAgn6ZNCW2eu\",\"The Killers\",\"spotify:album:6TJmQnO44YE5BtTxH8pop1\",\"Hot Fuss\",\"spotify:artist:0C0XlULifJtAgn6ZNCW2eu\",\"The Killers\",\"2004-06-15\",\"https://i.scdn.co/image/x\",\"1\",\"2\",\"222973\",\"\",\"false\",\"80\",\"USIR20400274\",\"user\",\"2020-01-01T00:00:00Z\""
        let row2 = "\"spotify:track:7ouMYWpwJ422jRcDASZB7P\",\"Collab\",\"a, b\",\"Earth\\, Wind & Fire, Someone\",\"\",\"Album\",\"\",\"\",\"2000\",\"\",\"1\",\"1\",\"1000\",\"\",\"true\",\"1\",\"\",\"\",\"\""
        let csv = header.map { "\"\($0)\"" }.joined(separator: ",") + "\n" + row + "\n" + row2 + "\n"
        let p = try parse(csv, name: "my_playlist.csv")
        let t = try XCTUnwrap(p.playlists.first?.tracks)
        XCTAssertEqual(p.playlists.first?.name, "my_playlist")
        XCTAssertEqual(t[0].title, "Mr. Brightside")
        XCTAssertEqual(t[0].artists, ["The Killers"])
        XCTAssertEqual(t[0].durationMs, 222_973)
        XCTAssertEqual(t[0].identifiers.isrc, "USIR20400274")
        XCTAssertEqual(t[0].identifiers.providerIds["spotify"], "0eGsygTp906u18L0Oimnem")
        XCTAssertEqual(t[1].artists, ["Earth, Wind & Fire", "Someone"])
    }

    func testProvidedMappingIsHonored() throws {
        let csv = "a,b,c\nTitle1,Artist1,x\n"
        let p = try parse(csv, mapping: CSVColumnMapping(title: 1, artist: 0))
        let t = try XCTUnwrap(p.playlists.first?.tracks)
        // "a,b,c" isn't a recognized header, so it's a data row too.
        XCTAssertEqual(t.map(\.title), ["b", "Artist1"])
        XCTAssertEqual(t.map(\.artists), [["a"], ["Title1"]])
        XCTAssertEqual(p.csvHeader, ["Column 1", "Column 2", "Column 3"])
        XCTAssertEqual(CSVTransferParser.header(of: Data(csv.utf8)), ["Column 1", "Column 2", "Column 3"])
        XCTAssertEqual(CSVTransferParser.header(of: Data("Name;Artist\nx;y\n".utf8)), ["Name", "Artist"])
    }

    func testUnrecognizedHeaderAsksForMapping() throws {
        let p = try parse("Foo,Artist\nx,y\n")
        XCTAssertNil(p.csvMapping?.title)
        XCTAssertTrue(p.playlists.isEmpty)
        XCTAssertEqual(p.csvHeader, ["Foo", "Artist"])
        XCTAssertFalse(p.warnings.isEmpty)
    }

    func testHeaderlessGuessesAndWarns() throws {
        let p = try parse("Song A,Artist A,3:10\nSong B,Artist B,2:00\n")
        let t = try XCTUnwrap(p.playlists.first?.tracks)
        XCTAssertEqual(t.map(\.title), ["Song A", "Song B"])
        XCTAssertEqual(t[0].artists, ["Artist A"])
        XCTAssertEqual(t[0].durationMs, 190_000)
        XCTAssertTrue(p.warnings.contains { $0.contains("no header") })
    }

    func testGroupingByPlaylistColumnPreservesFirstAppearanceOrderAndDuplicates() throws {
        let csv = "Playlist Name,Track Name,Artist Name\nRoad,a,1\nGym,b,2\nRoad,c,3\nRoad,a,1\nGym,b,2\n"
        let p = try parse(csv)
        XCTAssertEqual(p.playlists.map(\.name), ["Road", "Gym"])
        XCTAssertEqual(p.playlists[0].tracks?.map(\.title), ["a", "c", "a"])
        XCTAssertEqual(p.playlists[0].tracks?.map(\.position), [0, 1, 2])
        XCTAssertEqual(Set(p.playlists[0].tracks!.map(\.id)).count, 3)
        XCTAssertEqual(p.playlists[1].tracks?.map(\.title), ["b", "b"])
        XCTAssertNotEqual(p.playlists[0].id, p.playlists[1].id)
    }

    func testDuplicateSourceIDsGetDistinctTrackIDs() throws {
        let csv = "Title,Track URI\nx,spotify:track:abc\nx,spotify:track:abc\n"
        let t = try XCTUnwrap(try parse(csv).playlists.first?.tracks)
        XCTAssertEqual(t.map(\.id), ["spotify:track:abc", "spotify:track:abc#1"])
    }

    func testMalformedRowsAreSkippedWithLineNumbers() throws {
        let csv = "Title,Artist\nGood,A\n,NoTitle\nAlso good,B\nToo,many,fields\n\"Unterminated,C\nLast,D\n"
        let p = try parse(csv)
        let t = try XCTUnwrap(p.playlists.first?.tracks)
        XCTAssertEqual(t.map(\.title), ["Good", "Also good", "Last"])
        let warning = try XCTUnwrap(p.warnings.first { $0.contains("malformed") })
        XCTAssertTrue(warning.contains("3"), warning)
        XCTAssertTrue(warning.contains("lines 3, 5, 6"), warning)
    }

    func testMalformedWarningCapsLineList() throws {
        var csv = "Title,Artist\n"
        for i in 0..<30 { csv += i % 2 == 0 ? ",x\n" : "t\(i),y\n" }
        let p = try parse(csv)
        let w = try XCTUnwrap(p.warnings.first { $0.contains("malformed") })
        XCTAssertTrue(w.contains("15 malformed rows"), w)
        XCTAssertTrue(w.contains("…"), w)
    }

    func testFormulaNeutralizingIsUndone() throws {
        let p = try parse("Title,Artist\n'=Equals,x\n")
        XCTAssertEqual(p.playlists.first?.tracks?.first?.title, "=Equals")
    }

    func testLargePlaylistParsesQuickly() throws {
        var csv = "Title,Artist,Album,Duration\n"
        csv.reserveCapacity(20_001 * 40)
        for i in 0..<20_000 { csv += "Song \(i),\"Artist, \(i % 97)\",Album \(i % 13),3:\(String(format: "%02d", i % 60))\n" }
        let start = Date()
        let p = try parse(csv)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(p.playlists.first?.tracks?.count, 20_000)
        XCTAssertEqual(p.playlists.first?.tracks?.last?.title, "Song 19999")
        XCTAssertLessThan(elapsed, 10, "20k rows took \(elapsed)s")
    }

    func testTrackLimitTruncatesWithWarning() throws {
        var csv = "Title\n"
        for i in 0..<(TransferLimits.maxTracksPerPlaylist + 5) { csv += "t\(i)\n" }
        let p = try parse(csv)
        XCTAssertEqual(p.playlists.first?.tracks?.count, TransferLimits.maxTracksPerPlaylist)
        XCTAssertTrue(p.warnings.contains { $0.contains("only the first") })
    }
}

final class ParserTransferThirdPartyCSVTests: XCTestCase {
    func testTuneMyMusicAndSoundiizExportsAutoMap() throws {
        let tmm = "Track name,Artist name,Album,Playlist name,Type,ISRC\nBlinding Lights,The Weeknd,After Hours,Drive,Playlist,USUG11904206\n"
        let parsed = try TransferFileImporter.parse(data: Data(tmm.utf8), filename: "My Spotify Library.csv")
        let track = try XCTUnwrap(parsed.playlists.first?.tracks?.first)
        XCTAssertEqual(parsed.playlists.first?.name, "Drive")
        XCTAssertEqual(track.title, "Blinding Lights")
        XCTAssertEqual(track.artists, ["The Weeknd"])
        XCTAssertEqual(track.identifiers.isrc, "USUG11904206")

        let soundiiz = "title,artist,album,isrc\n\"Levitating (feat. DaBaby)\",Dua Lipa,Future Nostalgia,GBAHT2000942\n"
        let s = try TransferFileImporter.parse(data: Data(soundiiz.utf8), filename: "Road Trip.csv")
        XCTAssertEqual(s.playlists.first?.tracks?.first?.title, "Levitating (feat. DaBaby)")
        XCTAssertEqual(s.playlists.first?.tracks?.first?.identifiers.isrc, "GBAHT2000942")
    }
}
