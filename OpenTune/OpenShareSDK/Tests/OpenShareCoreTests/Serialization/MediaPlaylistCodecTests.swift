import Foundation
import XCTest
@testable import OpenShareCore

final class MediaPlaylistCodecTests: XCTestCase {
    func testM3UWritesOnlyRealLocationsAndReportsOmissions() throws {
        let document = SerializationFixtures.richDocument()
        for format in [OpenShareFileFormat.m3u, .m3u8] {
            let encoded = try SerializationFixtures.encode(document, format)
            let text = SerializationFixtures.text(encoded)
            XCTAssertTrue(text.hasPrefix("#EXTM3U\n#PLAYLIST:Road Trip 🚗 — 夏の歌\n"))
            XCTAssertTrue(text.contains("#EXTINF:200,The Weeknd - Blinding Lights\n#EXTALB:After Hours\nhttps://open.spotify.com/track/0VjIjW4GlUZAMYd2vXMi3b\n"))
            XCTAssertTrue(text.contains("#EXTINF:-1,YOASOBI - 夜に駆ける\n"))
            XCTAssertFalse(text.contains("[Live]"), "a track without a source URL is left out, not given a made-up location")
            let locations = text.split(separator: "\n").filter { !$0.hasPrefix("#") }
            XCTAssertEqual(locations.count, 4)
            XCTAssertTrue(locations.allSatisfy { $0.hasPrefix("https://") })

            XCTAssertEqual(encoded.lossReport.omittedTrackCount, 1)
            XCTAssertFalse(encoded.lossReport.isLossless)
            XCTAssertTrue(encoded.lossReport.notes.contains { $0.contains("1 track has no source URL") })
            XCTAssertTrue(encoded.lossReport.lostFields.contains(.trackISRC))
            XCTAssertEqual(OpenShareSerialization.lossReport(for: document, format: format), encoded.lossReport)

            let decoded = try OpenShareSerialization.decode(encoded.data, filename: encoded.suggestedFilename)
            XCTAssertEqual(decoded.format, format)
            let playlist = try XCTUnwrap(decoded.documents.first).playlist
            XCTAssertEqual(playlist.title, document.playlist.title)
            let expected = document.playlist.tracks.filter { $0.sourceURL != nil }
            XCTAssertEqual(playlist.tracks.count, 4)
            for (original, read) in zip(expected, playlist.tracks) {
                XCTAssertEqual(read.title, original.title)
                XCTAssertEqual(read.artists.map(\.name), [original.artistText])
                XCTAssertEqual(read.album?.title, original.album?.title)
                XCTAssertEqual(read.durationMs, original.durationMs.map { ($0 + 500) / 1000 * 1000 })
                XCTAssertEqual(read.sourceURL, original.sourceURL)
                XCTAssertNil(read.isrc)
            }
            XCTAssertEqual(playlist.tracks.map(\.position), [0, 1, 2, 3])
        }
    }

    func testM3UParsingWithAndWithoutExtInf() throws {
        let m3u = """
        #EXTM3U
        #EXTINF:215 tvg-id="a,b",Daft Punk – One More Time
        #EXTALB:Discovery
        C:\\Music\\ignored name.mp3
        #EXTINF:-1,Just A Title
        https://example.com/stream/1.mp3

        /Users/me/Music/Queen - Bohemian Rhapsody.flac
        file:///Users/me/Music/Solo%20Title.mp3
        https://cdn.example.com/audio/Artist%20-%20Remote%20Song.mp3?token=1
        spotify:track:0VjIjW4GlUZAMYd2vXMi3b
        javascript:alert(1)
        #EXTART:Tagged Artist
        #EXTINF:61.5,Only Title
        relative/path.ogg
        """
        let decoded = try OpenShareSerialization.decode(Data(m3u.utf8), filename: "My Mix.m3u")
        XCTAssertEqual(decoded.format, .m3u)
        let playlist = try XCTUnwrap(decoded.documents.first).playlist
        XCTAssertEqual(playlist.title, "My Mix")
        XCTAssertEqual(playlist.source.provider, .file)
        XCTAssertEqual(playlist.tracks.map(\.title), ["One More Time", "Just A Title", "Bohemian Rhapsody", "Solo Title", "Remote Song", "Only Title"])
        XCTAssertEqual(playlist.tracks.map { $0.artists.map(\.name) }, [["Daft Punk"], [], ["Queen"], [], ["Artist"], ["Tagged Artist"]])
        XCTAssertEqual(playlist.tracks[0].durationMs, 215_000)
        XCTAssertEqual(playlist.tracks[0].album?.title, "Discovery")
        XCTAssertNil(playlist.tracks[0].sourceURL, "local paths are never kept as URLs")
        XCTAssertNil(playlist.tracks[1].durationMs)
        XCTAssertEqual(playlist.tracks[1].sourceURL?.absoluteString, "https://example.com/stream/1.mp3")
        XCTAssertNil(playlist.tracks[2].sourceURL)
        XCTAssertNil(playlist.tracks[3].sourceURL)
        XCTAssertEqual(playlist.tracks[4].sourceURL?.host, "cdn.example.com")
        XCTAssertEqual(playlist.tracks[5].durationMs, 61_500)
        XCTAssertTrue(decoded.warnings.contains { $0.contains("2 entries without a title") }, "\(decoded.warnings)")
    }

    func testM3USeveralPlaylistsAndInjectionSafeWriting() throws {
        let m3u = "#EXTM3U\n#PLAYLIST:One\n#EXTINF:1,A - a\nhttps://example.com/a\n#PLAYLIST:Two\n#EXTINF:2,B - b\nhttps://example.com/b\n"
        let decoded = try OpenShareSerialization.decode(Data(m3u.utf8), filename: "x.m3u8")
        XCTAssertEqual(decoded.format, .m3u8)
        XCTAssertEqual(decoded.documents.map(\.playlist.title), ["One", "Two"])
        XCTAssertEqual(decoded.documents[1].playlist.tracks.first?.title, "b")

        let track = OpenShareTrack(title: "Line\n#EXTINF:1,Injected\nhttps://evil.example/x", artists: [OpenShareArtist(name: "A\r\nB")], sourceURL: URL(string: "https://example.com/ok"))
        let document = OpenShareDocument(playlist: OpenSharePlaylist(title: "T\n#PLAYLIST:Other", source: OpenShareSource(provider: .file), tracks: [track]))
        for format in [OpenShareFileFormat.m3u, .pls] {
            let text = SerializationFixtures.text(try SerializationFixtures.encode(document, format))
            XCTAssertFalse(text.split(separator: "\n").contains { $0.hasPrefix("https://evil") || $0.hasPrefix("#EXTINF:1,Injected") || $0.hasPrefix("#PLAYLIST:Other") }, text)
            XCTAssertEqual(try SerializationFixtures.roundTrip(document, format).tracks.count, 1)
        }
    }

    func testPLSRoundTripAndOmission() throws {
        let document = SerializationFixtures.richDocument()
        let encoded = try SerializationFixtures.encode(document, .pls)
        let text = SerializationFixtures.text(encoded)
        XCTAssertTrue(text.hasPrefix("[playlist]\nX-PlaylistName=Road Trip 🚗 — 夏の歌\nFile1=https://open.spotify.com/track/0VjIjW4GlUZAMYd2vXMi3b\nTitle1=The Weeknd - Blinding Lights\nLength1=200\n"))
        XCTAssertTrue(text.hasSuffix("NumberOfEntries=4\nVersion=2\n"))
        XCTAssertEqual(encoded.lossReport.omittedTrackCount, 1)
        XCTAssertTrue(encoded.lossReport.lostFields.contains(.trackAlbum))

        let playlist = try SerializationFixtures.roundTrip(document, .pls)
        XCTAssertEqual(playlist.title, document.playlist.title)
        let expected = document.playlist.tracks.filter { $0.sourceURL != nil }
        XCTAssertEqual(playlist.tracks.map(\.title), expected.map(\.title))
        XCTAssertEqual(playlist.tracks.map(\.sourceURL), expected.map(\.sourceURL))
        XCTAssertEqual(playlist.tracks.map { $0.artists.map(\.name) }, expected.map { [$0.artistText] })
        XCTAssertEqual(playlist.tracks[0].durationMs, 200_000)
        XCTAssertNil(playlist.tracks[1].durationMs)
    }

    func testPLSParsingOrdersByNumberAndIgnoresLocalPaths() throws {
        let pls = """
        ; a comment
        [playlist]
        File2=http://stream.example.com:8000/live
        Title2=Radio One
        Length2=-1
        File1=C:\\Music\\Nina Simone - Feeling Good.mp3
        Length1=174
        File3=/music/untagged.mp3
        NumberOfEntries=3
        Version=2
        [other]
        File9=ignored
        """
        let decoded = try OpenShareSerialization.decode(Data(pls.utf8), filename: "Stations.pls")
        XCTAssertEqual(decoded.format, .pls)
        let playlist = try XCTUnwrap(decoded.documents.first).playlist
        XCTAssertEqual(playlist.title, "Stations")
        XCTAssertEqual(playlist.tracks.map(\.title), ["Feeling Good", "Radio One", "untagged"])
        XCTAssertEqual(playlist.tracks[0].artists.map(\.name), ["Nina Simone"])
        XCTAssertEqual(playlist.tracks[0].durationMs, 174_000)
        XCTAssertNil(playlist.tracks[0].sourceURL)
        XCTAssertEqual(playlist.tracks[1].sourceURL?.absoluteString, "http://stream.example.com:8000/live")
        XCTAssertNil(playlist.tracks[1].durationMs)

        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data("File1=a.mp3\n".utf8), filename: "x.pls"), isMalformed)
    }

    func testPlainTextRoundTripAndHeuristics() throws {
        let document = SerializationFixtures.richDocument()
        let encoded = try SerializationFixtures.encode(document, .plainText)
        XCTAssertEqual(SerializationFixtures.text(encoded).split(separator: "\n").count, 5)
        XCTAssertEqual(encoded.lossReport.omittedTrackCount, 0)
        let playlist = try SerializationFixtures.roundTrip(document, .plainText)
        XCTAssertEqual(playlist.tracks.map(\.title), document.playlist.tracks.map(\.title))
        XCTAssertEqual(playlist.tracks.map { $0.artists.map(\.name) }, document.playlist.tracks.map { $0.artists.isEmpty ? [] : [$0.artistText] })

        let text = """
        # My favourites

        1. Daft Punk - One More Time
        02) Queen – Bohemian Rhapsody (5:55)
        • Hallelujah by Jeff Buckley
        - Song (feat. Guest) - Main Artist
        * Just A Title
        // a comment
        1999 - Prince
        Stand by Me
        Title\tArtist\tAlbum\t3:05
        """
        let decoded = try OpenShareSerialization.decode(Data(text.utf8), filename: "Favourites.txt")
        XCTAssertEqual(decoded.format, .plainText)
        let tracks = try XCTUnwrap(decoded.documents.first).playlist.tracks
        XCTAssertEqual(decoded.documents.first?.playlist.title, "Favourites")
        XCTAssertEqual(tracks.map(\.title), ["One More Time", "Bohemian Rhapsody", "Hallelujah", "Song (feat. Guest)", "Just A Title", "Prince", "Stand", "Title"])
        XCTAssertEqual(tracks.map { $0.artists.map(\.name) }, [["Daft Punk"], ["Queen"], ["Jeff Buckley"], ["Main Artist"], [], ["1999"], ["Me"], ["Artist"]])
        XCTAssertEqual(tracks[1].durationMs, 355_000)
        XCTAssertEqual(tracks[7].album?.title, "Album")
        XCTAssertEqual(tracks[7].durationMs, 185_000)
        XCTAssertNil(tracks[0].durationMs)
        XCTAssertTrue(decoded.warnings.contains { $0.contains("Artist - Title") })
    }
}
