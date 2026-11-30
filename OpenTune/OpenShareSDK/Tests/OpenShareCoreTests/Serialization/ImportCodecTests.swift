import Foundation
import XCTest
@testable import OpenShareCore

final class ImportCodecTests: XCTestCase {
    static let appleMusicXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>Major Version</key><integer>1</integer>
      <key>Minor Version</key><integer>1</integer>
      <key>Application Version</key><string>1.3.5</string>
      <key>Music Folder</key><string>file:///Users/me/Music/Media/</string>
      <key>Tracks</key>
      <dict>
        <key>101</key>
        <dict>
          <key>Track ID</key><integer>101</integer>
          <key>Name</key><string>Bohemian Rhapsody</string>
          <key>Artist</key><string>Queen</string>
          <key>Album Artist</key><string>Queen</string>
          <key>Album</key><string>A Night at the Opera</string>
          <key>Total Time</key><integer>354320</integer>
          <key>Disc Number</key><integer>1</integer>
          <key>Track Number</key><integer>11</integer>
          <key>Year</key><integer>1975</integer>
          <key>Persistent ID</key><string>A1B2C3D4E5F60718</string>
          <key>Location</key><string>file:///Users/me/Music/Media/Queen/Bohemian%20Rhapsody.m4a</string>
        </dict>
        <key>102</key>
        <dict>
          <key>Track ID</key><integer>102</integer>
          <key>Name</key><string>Señorita &amp; Friends</string>
          <key>Artist</key><string>Shawn Mendes</string>
          <key>Album Artist</key><string>Various Artists</string>
          <key>Album</key><string>Hits</string>
          <key>Explicit</key><true/>
          <key>Persistent ID</key><string>00FF00FF00FF00FF</string>
          <key>Apple Music</key><true/>
        </dict>
        <key>103</key>
        <dict>
          <key>Track ID</key><integer>103</integer>
          <key>Name</key><string>Episode 12</string>
          <key>Podcast</key><true/>
        </dict>
        <key>104</key>
        <dict>
          <key>Track ID</key><integer>104</integer>
          <key>Name</key><string>Untagged</string>
        </dict>
      </dict>
      <key>Playlists</key>
      <array>
        <dict>
          <key>Name</key><string>Library</string>
          <key>Master</key><true/>
          <key>Playlist Items</key><array><dict><key>Track ID</key><integer>101</integer></dict></array>
        </dict>
        <dict>
          <key>Name</key><string>Music</string>
          <key>Distinguished Kind</key><integer>4</integer>
          <key>Playlist Items</key><array><dict><key>Track ID</key><integer>101</integer></dict></array>
        </dict>
        <dict>
          <key>Name</key><string>Road Trip</string>
          <key>Description</key><string>For the drive</string>
          <key>Playlist Persistent ID</key><string>PL0000000000000A</string>
          <key>Playlist Items</key>
          <array>
            <dict><key>Track ID</key><integer>102</integer></dict>
            <dict><key>Track ID</key><integer>104</integer></dict>
            <dict><key>Track ID</key><integer>103</integer></dict>
            <dict><key>Track ID</key><integer>101</integer></dict>
            <dict><key>Track ID</key><integer>102</integer></dict>
            <dict><key>Track ID</key><integer>999</integer></dict>
          </array>
        </dict>
      </array>
    </dict>
    </plist>
    """

    func testAppleMusicLibraryXML() throws {
        let decoded = try OpenShareSerialization.decode(Data(Self.appleMusicXML.utf8), filename: "Road Trip.xml")
        XCTAssertEqual(decoded.format, .appleMusicXML)
        XCTAssertEqual(decoded.documents.count, 1)
        let playlist = try XCTUnwrap(decoded.documents.first).playlist
        XCTAssertEqual(playlist.title, "Road Trip")
        XCTAssertEqual(playlist.description, "For the drive")
        XCTAssertEqual(playlist.source, OpenShareSource(provider: .appleMusic, playlistID: "PL0000000000000A"))
        XCTAssertEqual(playlist.tracks.map(\.title), ["Señorita & Friends", "Untagged", "Bohemian Rhapsody", "Señorita & Friends"], "playlist order, with the repeated entry")
        XCTAssertEqual(playlist.tracks.map(\.position), [0, 1, 2, 3])
        XCTAssertEqual(Set(playlist.tracks.map(\.id)).count, 4)

        let queen = playlist.tracks[2]
        XCTAssertEqual(queen.artists.map(\.name), ["Queen"])
        XCTAssertEqual(queen.album, OpenShareAlbum(title: "A Night at the Opera"))
        XCTAssertEqual(queen.durationMs, 354_320)
        XCTAssertEqual(queen.discNumber, 1)
        XCTAssertEqual(queen.trackNumber, 11)
        XCTAssertEqual(queen.releaseDate, "1975")
        XCTAssertEqual(queen.sourceID, "A1B2C3D4E5F60718")
        XCTAssertNil(queen.sourceURL, "the local file location is not kept")
        XCTAssertNil(queen.isExplicit)

        let mendes = playlist.tracks[0]
        XCTAssertEqual(mendes.isExplicit, true)
        XCTAssertEqual(mendes.album?.artists?.map(\.name), ["Various Artists"])
        XCTAssertNil(mendes.durationMs)

        let untagged = playlist.tracks[1]
        XCTAssertTrue(untagged.artists.isEmpty)
        XCTAssertNil(untagged.album)
        XCTAssertNil(untagged.sourceID)

        XCTAssertTrue(decoded.warnings.contains { $0.contains("2 built-in") })
        XCTAssertTrue(decoded.warnings.contains { $0.contains("1 podcast") })
        XCTAssertTrue(decoded.warnings.contains { $0.contains("1 playlist entry refers") })
    }

    func testAppleMusicXMLIsReadOnly() {
        XCTAssertEqual(OpenShareSerialization.codec(for: .appleMusicXML)?.canEncode, false)
        XCTAssertFalse(OpenShareSerialization.encodableFormats.contains(.appleMusicXML))
        XCTAssertTrue(OpenShareSerialization.decodableFormats.contains(.appleMusicXML))
        assertThrowsOpenShareError(try OpenShareSerialization.encode(SerializationFixtures.richDocument(), format: .appleMusicXML), isUnsupported)
        assertThrowsOpenShareError(try OpenShareSerialization.encode(SerializationFixtures.richDocument(), format: .spotifyExport), isUnsupported)
        assertThrowsOpenShareError(try OpenShareAppleMusicXMLCodec().encode(SerializationFixtures.richDocument(), options: .default), isUnsupported)
    }

    func testSpotifyPlaylistExport() throws {
        let json = """
        {"playlists":[
          {"name":"Chill","lastModifiedDate":"2023-08-14","description":"Evening music","numberOfFollowers":0,"items":[
            {"track":{"trackName":"Blinding Lights","artistName":"The Weeknd","albumName":"After Hours","trackUri":"spotify:track:0VjIjW4GlUZAMYd2vXMi3b"},"episode":null,"localTrack":null,"addedDate":"2023-01-01"},
            {"track":null,"episode":{"episodeName":"Ep 1","showName":"Show","episodeUri":"spotify:episode:abc"},"localTrack":null,"addedDate":"2023-01-02"},
            {"track":null,"episode":null,"localTrack":{"uri":"spotify:local:a:b:c:1"},"addedDate":"2023-01-03"},
            {"track":{"trackName":"Blinding Lights","artistName":"The Weeknd","albumName":"After Hours","trackUri":"spotify:track:0VjIjW4GlUZAMYd2vXMi3b"},"episode":null,"localTrack":null,"addedDate":"2023-01-04"},
            {"track":{"trackName":"No URI","artistName":null,"albumName":null,"trackUri":null},"episode":null,"localTrack":null}
          ]},
          {"name":"Empty","lastModifiedDate":"2022-01-01","description":null,"items":[]}
        ]}
        """
        let decoded = try OpenShareSerialization.decode(Data(json.utf8), filename: "Playlist1.json")
        XCTAssertEqual(decoded.format, .spotifyExport)
        XCTAssertEqual(decoded.documents.map(\.playlist.title), ["Chill", "Empty"])
        let chill = decoded.documents[0].playlist
        XCTAssertEqual(chill.source.provider, .spotify)
        XCTAssertEqual(chill.description, "Evening music")
        XCTAssertEqual(chill.modifiedAt, Date(timeIntervalSince1970: 1_691_971_200))
        XCTAssertEqual(chill.tracks.map(\.title), ["Blinding Lights", "Blinding Lights", "No URI"])
        XCTAssertEqual(chill.tracks[0].sourceID, "0VjIjW4GlUZAMYd2vXMi3b")
        XCTAssertEqual(chill.tracks[0].sourceURL?.absoluteString, "https://open.spotify.com/track/0VjIjW4GlUZAMYd2vXMi3b")
        XCTAssertEqual(chill.tracks[0].artists.map(\.name), ["The Weeknd"])
        XCTAssertEqual(chill.tracks[0].album?.title, "After Hours")
        XCTAssertNil(chill.tracks[0].durationMs)
        XCTAssertNil(chill.tracks[2].sourceID)
        XCTAssertNil(chill.tracks[2].sourceURL)
        XCTAssertTrue(chill.tracks[2].artists.isEmpty)
        XCTAssertNil(decoded.documents[1].playlist.description)
        XCTAssertTrue(decoded.warnings.contains { $0.contains("1 podcast episode") })
        XCTAssertTrue(decoded.warnings.contains { $0.contains("1 local file") })

        // Recognized by content alone.
        XCTAssertEqual(OpenShareSerialization.detectFormat(data: Data(json.utf8), filename: "renamed.json"), .spotifyExport)
    }

    func testSpotifyLibraryExportAndStreamingHistory() throws {
        let library = """
        {"tracks":[{"artist":"Queen","album":"Jazz","track":"Don't Stop Me Now","uri":"spotify:track:5T8EDUDqKcs6OSOwEsfqG7"},
                   {"artist":"X","album":"Y","track":"","uri":"spotify:track:1111111111111111111111"}],
         "albums":[{"artist":"Queen","album":"Jazz","uri":"spotify:album:abc"}],"shows":[],"episodes":[],"bannedTracks":[]}
        """
        let decoded = try OpenShareSerialization.decode(Data(library.utf8), filename: "YourLibrary.json")
        XCTAssertEqual(decoded.format, .spotifyExport)
        XCTAssertEqual(decoded.documents.map(\.playlist.title), ["Liked Songs"])
        XCTAssertEqual(decoded.documents[0].playlist.tracks.map(\.title), ["Don't Stop Me Now"])
        XCTAssertEqual(decoded.documents[0].playlist.tracks[0].sourceID, "5T8EDUDqKcs6OSOwEsfqG7")
        XCTAssertTrue(decoded.warnings.contains { $0.contains("1 saved song") })
        XCTAssertTrue(decoded.warnings.contains { $0.contains("1 saved album") })

        let history = "[{\"endTime\":\"2023-01-01 10:00\",\"artistName\":\"A\",\"trackName\":\"T\",\"msPlayed\":1000}]"
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data(history.utf8), filename: "StreamingHistory0.json"), isUnsupported)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data("{\"playlists\": [".utf8), filename: "Playlist1.json", format: .spotifyExport), isMalformed)
    }

    func testStandardJSONRoundTrip() throws {
        let document = SerializationFixtures.richDocument()
        let encoded = try SerializationFixtures.encode(document, .json)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded.data) as? [String: Any])
        XCTAssertEqual(object["name"] as? String, "Road Trip 🚗 — 夏の歌")
        XCTAssertEqual(object["source"] as? String, "spotify")
        let first = try XCTUnwrap((object["tracks"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(first.keys), ["title", "artists", "album", "durationMs", "isrc", "explicit", "releaseDate", "trackNumber", "discNumber", "url", "id"])
        XCTAssertEqual(first["artists"] as? [String], ["The Weeknd"])
        let last = try XCTUnwrap((object["tracks"] as? [[String: Any]])?.last)
        XCTAssertEqual(Set(last.keys), ["title", "artists"], "absent values are omitted")
        XCTAssertTrue(encoded.lossReport.notes.contains { $0.contains("provider name") })

        let playlist = try SerializationFixtures.roundTrip(document, .json)
        XCTAssertEqual(playlist.title, document.playlist.title)
        XCTAssertEqual(playlist.description, document.playlist.description)
        XCTAssertEqual(playlist.source, OpenShareSource(provider: .spotify))
        XCTAssertEqual(playlist.tracks.count, 5)
        for (original, read) in zip(document.playlist.tracks, playlist.tracks) {
            XCTAssertEqual(read.title, original.title)
            XCTAssertEqual(read.artists.map(\.name), original.artists.map(\.name))
            XCTAssertEqual(read.album?.title, original.album?.title)
            XCTAssertEqual(read.durationMs, original.durationMs)
            XCTAssertEqual(read.isrc, original.isrc)
            XCTAssertEqual(read.isExplicit, original.isExplicit)
            XCTAssertEqual(read.releaseDate, original.releaseDate)
            XCTAssertEqual(read.trackNumber, original.trackNumber)
            XCTAssertEqual(read.discNumber, original.discNumber)
            XCTAssertEqual(read.sourceURL, original.sourceURL)
            XCTAssertEqual(read.sourceID, original.sourceID)
            XCTAssertNotEqual(read.id, original.id, "ids are fresh: the format doesn't carry them")
        }
    }

    func testTolerantJSONReading() throws {
        let bare = """
        [ {"trackName":"One","artistName":"A","albumName":"LP","duration_ms":181000,"isrc":"gb-ayE-06-01498"},
          {"track_name":"Two","artist_name":"B","duration":185,"explicit":true},
          {"name":"Three","artists":[{"name":"C"},{"name":"D"}],"album":{"name":"Nested"},"external_ids":{"isrc":"USRC17607839"},"duration":"3:01"},
          {"title":"Four","artist":["E","F"],"durationMs":1000.4,"url":"ftp://example.com/x","id":12345},
          {"track":{"name":"Five","artists":[{"name":"G"}],"uri":"spotify:track:0VjIjW4GlUZAMYd2vXMi3b"}},
          {"album":"No title"},
          "Artist H - Six" ]
        """
        let decoded = try OpenShareSerialization.decode(Data(bare.utf8), filename: "Export.json")
        XCTAssertEqual(decoded.format, .json)
        let playlist = try XCTUnwrap(decoded.documents.first).playlist
        XCTAssertEqual(playlist.title, "Export")
        XCTAssertEqual(playlist.source.provider, .file)
        XCTAssertEqual(playlist.tracks.map(\.title), ["One", "Two", "Three", "Four", "Five", "Six"])
        XCTAssertEqual(playlist.tracks.map { $0.artists.map(\.name) }, [["A"], ["B"], ["C", "D"], ["E", "F"], ["G"], ["Artist H"]])
        XCTAssertEqual(playlist.tracks.map(\.durationMs), [181_000, 185_000, 181_000, 1000, nil, nil])
        XCTAssertEqual(playlist.tracks.map(\.isrc), ["GBAYE0601498", nil, "USRC17607839", nil, nil, nil])
        XCTAssertEqual(playlist.tracks[0].album?.title, "LP")
        XCTAssertEqual(playlist.tracks[2].album?.title, "Nested")
        XCTAssertEqual(playlist.tracks[1].isExplicit, true)
        XCTAssertNil(playlist.tracks[0].isExplicit)
        XCTAssertNil(playlist.tracks[3].sourceURL, "only http(s) links are kept")
        XCTAssertEqual(playlist.tracks[3].sourceID, "12345")
        XCTAssertEqual(playlist.tracks[4].sourceID, "spotify:track:0VjIjW4GlUZAMYd2vXMi3b")
        XCTAssertEqual(playlist.tracks[4].sourceURL?.absoluteString, "https://open.spotify.com/track/0VjIjW4GlUZAMYd2vXMi3b")
        XCTAssertTrue(decoded.warnings.contains { $0.contains("1 entry without a track title") })

        let multi = "{\"playlists\":[{\"name\":\"A\",\"tracks\":[{\"title\":\"x\"}]},{\"title\":\"B\",\"source\":\"appleMusic\",\"items\":[{\"title\":\"y\"},{\"title\":\"y\"}]}]}"
        let lists = try OpenShareSerialization.decode(Data(multi.utf8), filename: "all.json")
        XCTAssertEqual(lists.documents.map(\.playlist.title), ["A", "B"])
        XCTAssertEqual(lists.documents[1].playlist.source.provider, .appleMusic)
        XCTAssertEqual(lists.documents[1].playlist.tracks.map(\.title), ["y", "y"])

        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data("{\"hello\":\"world\"}".utf8), filename: "a.json"), isMalformed)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data("{\"name\":\"x\",\"tracks\":[{\"title\":".utf8), filename: "a.json"), isMalformed)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data("42".utf8), filename: "a.json"), isMalformed)
    }

    func testJSONFileThatIsAnOpenShareDocumentDefersToIt() throws {
        let document = SerializationFixtures.richDocument()
        let encoded = try SerializationFixtures.encode(document, .openShare)
        let viaDetection = try OpenShareSerialization.decode(encoded.data, filename: "playlist.json")
        XCTAssertEqual(viaDetection.format, .openShare)
        XCTAssertEqual(viaDetection.documents.first?.playlist, document.playlist)
        let forced = try OpenShareSerialization.decode(encoded.data, filename: "playlist.json", format: .json)
        XCTAssertEqual(forced.format, .openShare)
        XCTAssertEqual(forced.documents.first?.playlist, document.playlist)
    }
}
