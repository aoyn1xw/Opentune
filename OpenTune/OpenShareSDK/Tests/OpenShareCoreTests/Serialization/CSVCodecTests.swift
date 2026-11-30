import Foundation
import XCTest
@testable import OpenShareCore

final class CSVCodecTests: XCTestCase {
    private func decode(_ text: String, filename: String? = "list.csv", options: OpenShareDecodingOptions = .default) throws -> OpenShareDecodedFile {
        try OpenShareSerialization.decode(Data(text.utf8), filename: filename, format: .csv, options: options)
    }

    func testRoundTripKeepsSupportedFieldsOrderAndDuplicates() throws {
        let document = SerializationFixtures.richDocument()
        let encoded = try SerializationFixtures.encode(document, .csv)
        let text = SerializationFixtures.text(encoded)
        XCTAssertTrue(text.hasPrefix("Position,Title,Artists,Album,Duration (ms),ISRC,Explicit,Release Date,Disc,Track,Source ID,Source URL\r\n"))
        XCTAssertTrue(text.contains("\"שלום \"\"quoted\"\", comma\",\"Earth, Wind & Fire; Beyoncé\""))

        let playlist = try SerializationFixtures.roundTrip(document, .csv)
        XCTAssertEqual(playlist.source.provider, .file)
        XCTAssertEqual(playlist.title, "Road Trip 🚗 — 夏の歌", "taken from the file name")
        XCTAssertEqual(playlist.tracks.count, 5)
        for (original, read) in zip(document.playlist.tracks, playlist.tracks) {
            XCTAssertEqual(read.title, original.title)
            XCTAssertEqual(read.artists.map(\.name), original.artists.map(\.name))
            XCTAssertEqual(read.album?.title, original.album?.title)
            XCTAssertEqual(read.durationMs, original.durationMs)
            XCTAssertEqual(read.isrc, original.isrc)
            XCTAssertEqual(read.isExplicit, original.isExplicit)
            XCTAssertEqual(read.releaseDate, original.releaseDate)
            XCTAssertEqual(read.discNumber, original.discNumber)
            XCTAssertEqual(read.trackNumber, original.trackNumber)
            XCTAssertEqual(read.sourceID, original.sourceID)
            XCTAssertEqual(read.sourceURL, original.sourceURL)
        }
        XCTAssertEqual(playlist.tracks.map(\.position), [0, 1, 2, 3, 4])
        XCTAssertEqual(Set(playlist.tracks.map(\.id)).count, 5, "fresh, unique ids")
        XCTAssertEqual(playlist.tracks[0].title, playlist.tracks[3].title, "the duplicate entry is kept")
        // Nothing the format doesn't carry is invented.
        XCTAssertNil(playlist.tracks[4].album)
        XCTAssertNil(playlist.tracks[4].durationMs)
        XCTAssertNil(playlist.tracks[4].isExplicit)
        XCTAssertTrue(playlist.tracks[4].artists.isEmpty)
        XCTAssertNil(playlist.tracks[0].recordingVersion)
        XCTAssertNil(playlist.description)
    }

    func testQuotedCommasEscapedQuotesAndMultilineCells() throws {
        let csv = "Title,Artist,Album\r\n\"Hello, World\",\"The \"\"Quoted\"\" Band\",\"Line one\r\nLine two\"\r\nPlain,Artist B,\r\n"
        let decoded = try decode(csv)
        let tracks = try XCTUnwrap(decoded.documents.first).playlist.tracks
        XCTAssertEqual(tracks.count, 2)
        XCTAssertEqual(tracks[0].title, "Hello, World")
        XCTAssertEqual(tracks[0].artists.map(\.name), ["The \"Quoted\" Band"])
        XCTAssertEqual(tracks[0].album?.title, "Line one\nLine two")
        XCTAssertEqual(tracks[1].title, "Plain")
        XCTAssertNil(tracks[1].album)
        XCTAssertEqual(decoded.warnings, [])
    }

    func testMultilineAndQuotedValuesRoundTrip() throws {
        let track = OpenShareTrack(title: "Two\nLines, \"quoted\"", artists: [OpenShareArtist(name: "A;B")], album: OpenShareAlbum(title: " padded "))
        let document = OpenShareDocument(playlist: OpenSharePlaylist(title: "P", source: OpenShareSource(provider: .file), tracks: [track]))
        let encoded = try SerializationFixtures.encode(document, .csv)
        XCTAssertTrue(encoded.lossReport.notes.contains { $0.contains(";") })
        let playlist = try SerializationFixtures.roundTrip(document, .csv)
        XCTAssertEqual(playlist.tracks.first?.title, "Two\nLines, \"quoted\"")
        XCTAssertEqual(playlist.tracks.first?.album?.title, "padded")
    }

    func testSemicolonAndTabDelimitersAreDetected() throws {
        let semicolon = "Titel;Artist;Album\nSong, with comma;Band;LP\nOther;Band 2;LP 2\n".replacingOccurrences(of: "Titel", with: "Title")
        let a = try XCTUnwrap(try decode(semicolon).documents.first).playlist.tracks
        XCTAssertEqual(a.map(\.title), ["Song, with comma", "Other"])
        XCTAssertEqual(a[0].artists.map(\.name), ["Band"])

        let tab = "Track Name\tArtist Name(s)\tAlbum Name\tTrack Duration (ms)\nSong\tA, B\\, Jr.\tLP\t201000\n"
        let b = try XCTUnwrap(try decode(tab, filename: "export.tsv").documents.first).playlist.tracks
        XCTAssertEqual(b.first?.title, "Song")
        XCTAssertEqual(b.first?.artists.map(\.name), ["A", "B, Jr."], "Exportify's escaped comma list")
        XCTAssertEqual(b.first?.durationMs, 201_000)

        let pipe = "title|artist\nOne|X\nTwo|Y\n"
        XCTAssertEqual(try XCTUnwrap(try decode(pipe).documents.first).playlist.tracks.map(\.title), ["One", "Two"])
    }

    func testExplicitDelimiterOptionForReadingAndWriting() throws {
        let document = SerializationFixtures.richDocument()
        let encoded = try SerializationFixtures.encode(document, .csv, options: OpenShareEncodingOptions(csvDelimiter: ";"))
        XCTAssertTrue(SerializationFixtures.text(encoded).hasPrefix("Position;Title;Artists;"))
        XCTAssertTrue(SerializationFixtures.text(encoded).contains("\"Earth, Wind & Fire; Beyoncé\""), "cells holding the delimiter are quoted")
        let decoded = try OpenShareSerialization.decode(encoded.data, filename: "a.csv", options: OpenShareDecodingOptions(csvDelimiter: ";"))
        XCTAssertEqual(decoded.documents.first?.playlist.tracks.map(\.title), document.playlist.tracks.map(\.title))
        XCTAssertEqual(decoded.documents.first?.playlist.tracks[2].artists.map(\.name), ["Earth, Wind & Fire", "Beyoncé"])
        // Detection gets it right without the option, too.
        XCTAssertEqual(try OpenShareSerialization.decode(encoded.data, filename: "a.csv").documents.first?.playlist.tracks.count, 5)

        assertThrowsOpenShareError(try SerializationFixtures.encode(document, .csv, options: OpenShareEncodingOptions(csvDelimiter: "\"")), isUnsupported)
        assertThrowsOpenShareError(try SerializationFixtures.encode(document, .csv, options: OpenShareEncodingOptions(csvDelimiter: "é")), isUnsupported)
    }

    func testByteOrderMarkUTF16AndLatin1() throws {
        var bom = Data([0xEF, 0xBB, 0xBF])
        bom.append(Data("Title,Artist\nSång,Björk\n".utf8))
        let a = try OpenShareSerialization.decode(bom, filename: "a.csv")
        XCTAssertEqual(a.documents.first?.playlist.tracks.first?.title, "Sång")
        XCTAssertEqual(a.documents.first?.playlist.tracks.first?.artists.first?.name, "Björk")

        let utf16 = try XCTUnwrap("Title,Artist\n夜に駆ける,YOASOBI\n".data(using: .utf16))
        XCTAssertEqual(try OpenShareSerialization.decode(utf16, filename: "a.csv").documents.first?.playlist.tracks.first?.title, "夜に駆ける")

        let latin1 = try XCTUnwrap("Title,Artist\nDéjà vu,Beyoncé\n".data(using: .isoLatin1))
        XCTAssertEqual(try OpenShareSerialization.decode(latin1, filename: "a.csv").documents.first?.playlist.tracks.first?.artists.first?.name, "Beyoncé")
    }

    func testMissingColumnsStayNilAndHeaderAliasesAreUnderstood() throws {
        let titleOnly = try XCTUnwrap(try decode("Song\nOne\nTwo\n").documents.first).playlist.tracks
        XCTAssertEqual(titleOnly.map(\.title), ["One", "Two"])
        XCTAssertTrue(titleOnly.allSatisfy { $0.artists.isEmpty && $0.album == nil && $0.durationMs == nil && $0.isrc == nil && $0.sourceURL == nil })

        let exportify = """
        Track URI,Track Name,Artist Name(s),Album Name,Album Release Date,Disc Number,Track Number,Track Duration (ms),Explicit,ISRC
        spotify:track:0VjIjW4GlUZAMYd2vXMi3b,Blinding Lights,The Weeknd,After Hours,2020-03-20,1,9,200040,false,us-ug1-19-04206
        """
        let track = try XCTUnwrap(try decode(exportify).documents.first?.playlist.tracks.first)
        XCTAssertEqual(track.title, "Blinding Lights")
        XCTAssertEqual(track.sourceID, "spotify:track:0VjIjW4GlUZAMYd2vXMi3b")
        XCTAssertEqual(track.sourceURL?.absoluteString, "https://open.spotify.com/track/0VjIjW4GlUZAMYd2vXMi3b")
        XCTAssertEqual(track.releaseDate, "2020-03-20")
        XCTAssertEqual(track.discNumber, 1)
        XCTAssertEqual(track.trackNumber, 9)
        XCTAssertEqual(track.durationMs, 200_040)
        XCTAssertEqual(track.isExplicit, false)
        XCTAssertEqual(track.isrc, "USUG11904206")

        // "Track" is a title when nothing else is; a clock-time duration is understood.
        let short = try XCTUnwrap(try decode("Track,Artist,Time\nSong,Band,3:25\n").documents.first?.playlist.tracks.first)
        XCTAssertEqual(short.title, "Song")
        XCTAssertNil(short.trackNumber)
        XCTAssertEqual(short.durationMs, 205_000)
    }

    func testHeaderlessFileAndRowsWithoutTitle() throws {
        let headerless = try decode("Song A,Band A,LP A\nSong B,Band B,LP B\n")
        XCTAssertEqual(headerless.documents.first?.playlist.tracks.map(\.title), ["Song A", "Song B"])
        XCTAssertEqual(headerless.documents.first?.playlist.tracks.first?.album?.title, "LP A")
        XCTAssertTrue(headerless.warnings.contains { $0.contains("no header") })

        let gaps = try decode("Title,Artist\nOne,A\n,B\nThree,C\n\"broken,row\n")
        XCTAssertEqual(gaps.documents.first?.playlist.tracks.map(\.title), ["One", "Three"])
        XCTAssertTrue(gaps.warnings.contains { $0.contains("without a title") && $0.contains("line 3") }, "\(gaps.warnings)")
        XCTAssertTrue(gaps.warnings.contains { $0.contains("unclosed quote") && $0.contains("line 5") }, "\(gaps.warnings)")

        assertThrowsOpenShareError(try decode("Album,Year\nLP,1999\n"), isMalformed)
        XCTAssertEqual(try decode("Title,Artist\n").documents.first?.playlist.tracks.count, 0, "a header alone is an empty playlist")
    }

    func testPlaylistColumnSplitsIntoSeveralPlaylists() throws {
        let csv = """
        Playlist,Title,Artist
        Morning,One,A
        Evening,Two,B
        Morning,Three,C
        Evening,Two,B
        """
        let decoded = try decode(csv)
        XCTAssertEqual(decoded.documents.map(\.playlist.title), ["Morning", "Evening"])
        XCTAssertEqual(decoded.documents[0].playlist.tracks.map(\.title), ["One", "Three"])
        XCTAssertEqual(decoded.documents[1].playlist.tracks.map(\.title), ["Two", "Two"])
        XCTAssertEqual(decoded.documents[1].playlist.tracks.map(\.position), [0, 1])
        XCTAssertNotEqual(decoded.documents[0].playlist.id, decoded.documents[1].playlist.id)
    }

    func testFormulaInjectionGuard() throws {
        let titles = ["=HYPERLINK(\"http://evil\",\"x\")", "+1+1", "-2+3", "@SUM(A1)", "'=already quoted", "'plain apostrophe", "It's fine", "\tTabbed"]
        let tracks = titles.map { OpenShareTrack(title: $0, artists: [OpenShareArtist(name: "=cmd|' /C calc'!A0")]) }
        let document = OpenShareDocument(playlist: OpenSharePlaylist(title: "=Evil", source: OpenShareSource(provider: .file), tracks: tracks))
        let text = SerializationFixtures.text(try SerializationFixtures.encode(document, .csv))
        for line in text.components(separatedBy: "\r\n").dropFirst() where !line.isEmpty {
            for cell in OpenShareCSVCodec.tokenize(line, delimiter: UInt8(ascii: ",")).records[0].fields {
                XCTAssertFalse(["=", "+", "-", "@", "\t"].contains { cell.hasPrefix($0) }, "unguarded cell: \(cell)")
            }
        }
        XCTAssertTrue(text.contains("\"'=HYPERLINK("))
        XCTAssertTrue(text.contains(",'+1+1,"))
        XCTAssertTrue(text.contains(",''=already quoted,"))
        XCTAssertTrue(text.contains(",'plain apostrophe,"))

        let read = try SerializationFixtures.roundTrip(document, .csv)
        XCTAssertEqual(read.tracks.map(\.title), ["=HYPERLINK(\"http://evil\",\"x\")", "+1+1", "-2+3", "@SUM(A1)", "'=already quoted", "'plain apostrophe", "It's fine", "Tabbed"])
        XCTAssertEqual(read.tracks.first?.artists.first?.name, "=cmd|' /C calc'!A0")
    }

    func testTokenizerEdgeCases() {
        let comma = UInt8(ascii: ",")
        XCTAssertEqual(OpenShareCSVCodec.tokenize("a,b,,\n", delimiter: comma).records.map(\.fields), [["a", "b", "", ""]])
        XCTAssertEqual(OpenShareCSVCodec.tokenize("\"\",x", delimiter: comma).records.map(\.fields), [["", "x"]])
        XCTAssertEqual(OpenShareCSVCodec.tokenize("a,\"b\nc\",d\ne", delimiter: comma).records.map(\.line), [1, 3])
        XCTAssertEqual(OpenShareCSVCodec.tokenize("  \"q, r\" ,s", delimiter: comma).records.first?.fields.first, "q, r ")
        XCTAssertEqual(OpenShareCSVCodec.tokenize("5\" vinyl,x", delimiter: comma).records.map(\.fields), [["5\" vinyl", "x"]])
        XCTAssertEqual(OpenShareCSVCodec.detectDelimiter("a;b;c\n1;2;3\n").byte, UInt8(ascii: ";"))
        XCTAssertEqual(OpenShareCSVCodec.detectDelimiter("a\tb\n1\t2\n").byte, 0x09)
    }
}
