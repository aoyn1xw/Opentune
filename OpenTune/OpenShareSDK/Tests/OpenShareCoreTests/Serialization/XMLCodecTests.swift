import Foundation
import XCTest
@testable import OpenShareCore

final class XMLCodecTests: XCTestCase {
    func testOpenShareXMLRoundTrip() throws {
        let document = SerializationFixtures.richDocument()
        let encoded = try SerializationFixtures.encode(document, .xml)
        XCTAssertEqual(encoded.lossReport.lostFields, [.playlistMetadata, .trackMetadata])
        XCTAssertEqual(encoded.suggestedFilename, "Road Trip 🚗 — 夏の歌.xml")
        let decoded = try OpenShareSerialization.decode(encoded.data, filename: "a.xml")
        XCTAssertEqual(decoded.format, .xml)
        XCTAssertEqual(decoded.warnings, [])
        let result = try XCTUnwrap(decoded.documents.first)
        XCTAssertEqual(result.exportedAt, document.exportedAt)
        XCTAssertEqual(result.generator, document.generator)

        // Everything survives except free-form metadata and artist / album identifiers.
        var expected = document.playlist
        expected.metadata = nil
        for i in expected.tracks.indices {
            expected.tracks[i].metadata = nil
            expected.tracks[i].artists = expected.tracks[i].artists.map { OpenShareArtist(name: $0.name) }
            expected.tracks[i].album?.artists = nil
        }
        XCTAssertEqual(result.playlist, expected)
        XCTAssertEqual(result.playlist.tracks.map(\.id), ["t-1", "t-2", "t-3", "t-4", "t-5"], "the format carries ids")

        let compact = try SerializationFixtures.encode(document, .xml, options: OpenShareEncodingOptions(prettyPrinted: false))
        XCTAssertEqual(try OpenShareSerialization.decode(compact.data, filename: "a.xml").documents.first?.playlist, expected)
    }

    func testEscapingOfMarkupAndControlCharacters() throws {
        let nasty = "a & b < c > d \"e\" 'f' ]]> </title><script>x</script> \u{1}\u{8}tab\tcr\rlf\nend"
        let track = OpenShareTrack(id: "id\"&<>'", title: nasty, artists: [OpenShareArtist(name: "<artist/>")], album: OpenShareAlbum(title: "&amp;", upc: "\"1\""))
        let document = OpenShareDocument(playlist: OpenSharePlaylist(
            id: "p", title: "T \"q\" <x> & 'y'\nnew", description: nasty, source: OpenShareSource(provider: "cu\"stom"), tracks: [track]
        ))
        let encoded = try SerializationFixtures.encode(document, .xml)
        let text = SerializationFixtures.text(encoded)
        XCTAssertFalse(text.contains("<script>"))
        XCTAssertTrue(text.contains("&lt;script&gt;"))
        XCTAssertTrue(text.contains("title=\"T &quot;q&quot; &lt;x&gt; &amp; &apos;y&apos;&#10;new\""))
        XCTAssertFalse(text.unicodeScalars.contains { $0.value == 1 || $0.value == 8 }, "characters XML can't carry are dropped")

        let playlist = try XCTUnwrap(try OpenShareSerialization.decode(encoded.data, filename: "a.xml").documents.first).playlist
        let expected = nasty.replacingOccurrences(of: "\u{1}", with: "").replacingOccurrences(of: "\u{8}", with: "")
        XCTAssertEqual(playlist.title, "T \"q\" <x> & 'y'\nnew")
        XCTAssertEqual(SerializationFixtures.scalars(playlist.tracks[0].title), SerializationFixtures.scalars(expected))
        XCTAssertEqual(playlist.description, expected)
        XCTAssertEqual(playlist.tracks[0].id, "id\"&<>'")
        XCTAssertEqual(playlist.tracks[0].artists.first?.name, "<artist/>")
        XCTAssertEqual(playlist.tracks[0].album, OpenShareAlbum(title: "&amp;", upc: "\"1\""))
        XCTAssertEqual(playlist.source.provider, "cu\"stom")
    }

    func testExternalAndExpandingEntitiesAreRejected() {
        let xxe = """
        <?xml version="1.0"?>
        <!DOCTYPE openshare [ <!ENTITY xxe SYSTEM "file:///etc/passwd"> ]>
        <openshare schemaVersion="1"><playlist id="p" title="&xxe;"><tracks><track id="a"><title>&xxe;</title></track></tracks></playlist></openshare>
        """
        let laughs = """
        <?xml version="1.0"?>
        <!DOCTYPE lolz [ <!ENTITY lol "lol"> <!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;"> <!ENTITY lol3 "&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;"> ]>
        <openshare schemaVersion="1"><playlist id="p" title="x"><tracks><track id="a"><title>&lol3;</title></track></tracks></playlist></openshare>
        """
        let xspf = """
        <?xml version="1.0"?>
        <!DOCTYPE playlist [ <!ENTITY xxe SYSTEM "http://127.0.0.1:9/secret"> ]>
        <playlist version="1" xmlns="http://xspf.org/ns/0/"><trackList><track><title>&xxe;</title></track></trackList></playlist>
        """
        for (text, format) in [(xxe, OpenShareFileFormat.xml), (laughs, .xml), (xspf, .xspf)] {
            assertThrowsOpenShareError(try OpenShareSerialization.decode(Data(text.utf8), filename: nil, format: format)) { error in
                guard case let .malformedFile(detail) = error else { return false }
                return detail.contains("entities")
            }
        }
        let utf16 = xxe.replacingOccurrences(of: "<?xml version=\"1.0\"?>", with: "<?xml version=\"1.0\" encoding=\"UTF-16\"?>").data(using: .utf16)!
        assertThrowsOpenShareError(try OpenShareSerialization.decode(utf16, filename: "a.xml", format: .xml), isMalformed)
        let plist = """
        <?xml version="1.0"?>
        <!DOCTYPE plist [ <!ENTITY xxe SYSTEM "file:///etc/passwd"> ]>
        <plist version="1.0"><dict><key>Tracks</key><dict/><key>Playlists</key><array/></dict></plist>
        """
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data(plist.utf8), format: .appleMusicXML), isMalformed)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data(plist.utf8), format: .propertyListXML), isMalformed)
    }

    func testHandWrittenXMLSeveralPlaylistsAndUnsafeLinks() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <openshare schemaVersion="3">
          <playlist>
            <title>First</title>
            <future>ignored</future>
            <tracks>
              <track><title>One</title><artists><artist>A</artist><artist>B</artist></artists><sourceURL>file:///etc/passwd</sourceURL></track>
              <track><artists><artist>No title</artist></artists></track>
              <track><title><![CDATA[Two <b>]]></title><explicit>yes</explicit><durationMs>1500</durationMs><recordingVersion>live, karaoke</recordingVersion></track>
            </tracks>
          </playlist>
          <playlist title="Second"><source provider="appleMusic" url="javascript:alert(1)"/><tracks/></playlist>
        </openshare>
        """
        let decoded = try OpenShareSerialization.decode(Data(xml.utf8), filename: "lists.xml")
        XCTAssertEqual(decoded.format, .xml)
        XCTAssertEqual(decoded.documents.map(\.playlist.title), ["First", "Second"])
        let first = decoded.documents[0].playlist
        XCTAssertEqual(first.tracks.map(\.title), ["One", "Two <b>"])
        XCTAssertEqual(first.tracks[0].artists.map(\.name), ["A", "B"])
        XCTAssertNil(first.tracks[0].sourceURL, "file: links are never kept")
        XCTAssertEqual(first.tracks[1].isExplicit, true)
        XCTAssertEqual(first.tracks[1].durationMs, 1500)
        XCTAssertEqual(first.tracks[1].recordingVersion, [.live, .karaoke])
        XCTAssertEqual(first.tracks.map(\.position), [0, 1])
        XCTAssertFalse(first.tracks[0].id.isEmpty)
        XCTAssertEqual(decoded.documents[1].playlist.source, OpenShareSource(provider: .appleMusic))
        XCTAssertTrue(decoded.warnings.contains { $0.contains("schema version 3") })
        XCTAssertTrue(decoded.warnings.contains { $0.contains("1 track without a title") })
        XCTAssertTrue(decoded.warnings.contains { $0.contains("2 links") })
    }

    func testMalformedXMLThrows() {
        let truncated = "<?xml version=\"1.0\"?><openshare schemaVersion=\"1\"><playlist title=\"x\"><tracks><track><title>One</tit"
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data(truncated.utf8), filename: "a.xml", format: .xml), isMalformed)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data("<html><body/></html>".utf8), format: .xml)) { error in
            guard case let .malformedFile(detail) = error else { return false }
            return detail.contains("<openshare>")
        }
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data("<openshare schemaVersion=\"1\"/>".utf8), format: .xml), isMalformed)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data("<rss/>".utf8), format: .xspf), isMalformed)
    }

    func testXSPFRoundTripKeepsTracksWithoutLocation() throws {
        let document = SerializationFixtures.richDocument()
        let encoded = try SerializationFixtures.encode(document, .xspf)
        XCTAssertEqual(encoded.lossReport.omittedTrackCount, 0)
        let text = SerializationFixtures.text(encoded)
        XCTAssertTrue(text.contains("<playlist version=\"1\" xmlns=\"http://xspf.org/ns/0/\">"))
        XCTAssertEqual(text.components(separatedBy: "<location>").count - 1, 4, "only tracks with a source URL get a location")
        XCTAssertTrue(text.contains("<identifier>isrc:USUG11904206</identifier>"))
        XCTAssertTrue(text.contains("<location>https://example.com/t/3?a=1&amp;b=2</location>"))

        let decoded = try OpenShareSerialization.decode(encoded.data, filename: "anything.bin")
        XCTAssertEqual(decoded.format, .xspf)
        let playlist = try XCTUnwrap(decoded.documents.first).playlist
        XCTAssertEqual(playlist.title, document.playlist.title)
        XCTAssertEqual(playlist.description, document.playlist.description)
        XCTAssertEqual(playlist.artwork?.url, document.playlist.artwork?.url)
        XCTAssertEqual(playlist.source.provider, .file)
        XCTAssertEqual(playlist.tracks.count, 5)
        for (original, read) in zip(document.playlist.tracks, playlist.tracks) {
            XCTAssertEqual(read.title, original.title)
            XCTAssertEqual(read.artists.map(\.name), original.artists.isEmpty ? [] : [original.artistText])
            XCTAssertEqual(read.album?.title, original.album?.title)
            XCTAssertEqual(read.durationMs, original.durationMs)
            XCTAssertEqual(read.isrc, original.isrc)
            XCTAssertEqual(read.sourceURL, original.sourceURL)
            XCTAssertEqual(read.trackNumber, original.trackNumber)
            XCTAssertEqual(read.artwork?.url, original.artwork?.url)
        }
        XCTAssertNil(playlist.tracks[4].sourceURL)
    }

    func testXSPFFromOtherToolsNeverKeepsLocalPaths() throws {
        let xspf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <playlist version="1" xmlns="http://xspf.org/ns/0/" xmlns:vlc="http://www.videolan.org/vlc/playlist/ns/0/">
          <title>VLC list</title>
          <trackList>
            <track><location>file:///Users/me/Music/Daft%20Punk%20-%20One%20More%20Time.mp3</location><duration>320357</duration>
              <extension application="http://www.videolan.org/vlc/playlist/0"><vlc:id>0</vlc:id><title>hidden</title></extension></track>
            <track><location>https://example.com/stream/song.mp3</location><title>Named</title><creator>Someone</creator><identifier>GBAYE0601498</identifier></track>
            <track><location>javascript:alert(1)</location></track>
          </trackList>
        </playlist>
        """
        let decoded = try OpenShareSerialization.decode(Data(xspf.utf8), filename: "vlc.xspf")
        let tracks = try XCTUnwrap(decoded.documents.first).playlist.tracks
        XCTAssertEqual(decoded.documents.first?.playlist.title, "VLC list")
        XCTAssertEqual(tracks.map(\.title), ["Daft Punk - One More Time", "Named"])
        XCTAssertNil(tracks[0].sourceURL)
        XCTAssertEqual(tracks[0].durationMs, 320_357)
        XCTAssertEqual(tracks[1].sourceURL?.absoluteString, "https://example.com/stream/song.mp3")
        XCTAssertEqual(tracks[1].isrc, "GBAYE0601498")
        XCTAssertTrue(decoded.warnings.contains { $0.contains("without a title") })
    }
}
