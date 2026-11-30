import XCTest
@testable import OpenTuneCore

enum AppleMusicFixture {
    /** The shape Music.app's File → Library → Export Library… writes (trimmed to a few keys). */
    static let library = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    \t<key>Major Version</key><integer>1</integer>
    \t<key>Minor Version</key><integer>1</integer>
    \t<key>Application Version</key><string>1.4</string>
    \t<key>Tracks</key>
    \t<dict>
    \t\t<key>101</key>
    \t\t<dict>
    \t\t\t<key>Track ID</key><integer>101</integer>
    \t\t\t<key>Name</key><string>Dreams</string>
    \t\t\t<key>Artist</key><string>Fleetwood Mac</string>
    \t\t\t<key>Album</key><string>Rumours</string>
    \t\t\t<key>Total Time</key><integer>257800</integer>
    \t\t\t<key>Year</key><integer>1977</integer>
    \t\t\t<key>Persistent ID</key><string>A1B2C3D4E5F60718</string>
    \t\t\t<key>Location</key><string>file:///Users/me/Music/Fleetwood%20Mac/Dreams.m4a</string>
    \t\t</dict>
    \t\t<key>102</key>
    \t\t<dict>
    \t\t\t<key>Track ID</key><integer>102</integer>
    \t\t\t<key>Name</key><string>Everywhere</string>
    \t\t\t<key>Artist</key><string>Fleetwood Mac</string>
    \t\t\t<key>Total Time</key><integer>228000</integer>
    \t\t\t<key>Persistent ID</key><string>0000000000000102</string>
    \t\t\t<key>Explicit</key><true/>
    \t\t</dict>
    \t\t<key>103</key>
    \t\t<dict>
    \t\t\t<key>Track ID</key><integer>103</integer>
    \t\t\t<key>Name</key><string>Some Podcast Episode</string>
    \t\t\t<key>Podcast</key><true/>
    \t\t</dict>
    \t\t<key>104</key>
    \t\t<dict>
    \t\t\t<key>Track ID</key><integer>104</integer>
    \t\t\t<key>Name</key><string>Landslide</string>
    \t\t\t<key>Artist</key><string>Fleetwood Mac</string>
    \t\t</dict>
    \t</dict>
    \t<key>Playlists</key>
    \t<array>
    \t\t<dict>
    \t\t\t<key>Name</key><string>Library</string>
    \t\t\t<key>Master</key><true/>
    \t\t\t<key>Visible</key><false/>
    \t\t\t<key>All Items</key><true/>
    \t\t\t<key>Playlist Items</key><array><dict><key>Track ID</key><integer>101</integer></dict></array>
    \t\t</dict>
    \t\t<dict>
    \t\t\t<key>Name</key><string>Music</string>
    \t\t\t<key>Distinguished Kind</key><integer>4</integer>
    \t\t\t<key>All Items</key><true/>
    \t\t\t<key>Playlist Items</key><array><dict><key>Track ID</key><integer>101</integer></dict></array>
    \t\t</dict>
    \t\t<dict>
    \t\t\t<key>Name</key><string>My Folder</string>
    \t\t\t<key>Folder</key><true/>
    \t\t\t<key>Playlist Persistent ID</key><string>FOLDER0000000001</string>
    \t\t</dict>
    \t\t<dict>
    \t\t\t<key>Name</key><string>Sunday</string>
    \t\t\t<key>Description</key><string>Slow mornings</string>
    \t\t\t<key>Playlist Persistent ID</key><string>PL00000000000001</string>
    \t\t\t<key>All Items</key><true/>
    \t\t\t<key>Playlist Items</key>
    \t\t\t<array>
    \t\t\t\t<dict><key>Track ID</key><integer>104</integer></dict>
    \t\t\t\t<dict><key>Track ID</key><integer>101</integer></dict>
    \t\t\t\t<dict><key>Track ID</key><integer>103</integer></dict>
    \t\t\t\t<dict><key>Track ID</key><integer>102</integer></dict>
    \t\t\t\t<dict><key>Track ID</key><integer>101</integer></dict>
    \t\t\t\t<dict><key>Track ID</key><integer>999</integer></dict>
    \t\t\t</array>
    \t\t</dict>
    \t</array>
    </dict>
    </plist>
    """
}

final class ParserTransferAppleMusicXMLTests: XCTestCase {
    func testOrderingSystemPlaylistsAndMetadata() throws {
        let p = try TransferFileImporter.parse(data: Data(AppleMusicFixture.library.utf8), filename: "Library.xml")
        XCTAssertEqual(p.format, .appleMusicXML)
        XCTAssertEqual(p.playlists.map(\.name), ["Sunday"])
        let pl = p.playlists[0]
        XCTAssertEqual(pl.id, "am-pl-PL00000000000001")
        XCTAssertEqual(pl.description, "Slow mornings")
        let t = try XCTUnwrap(pl.tracks)
        XCTAssertEqual(t.map(\.title), ["Landslide", "Dreams", "Everywhere", "Dreams"])
        XCTAssertEqual(t.map(\.position), [0, 1, 2, 3])
        XCTAssertEqual(t[1].id, "am-A1B2C3D4E5F60718")
        XCTAssertEqual(t[3].id, "am-A1B2C3D4E5F60718#3")
        XCTAssertEqual(t[1].durationMs, 257_800)
        XCTAssertEqual(t[1].album, "Rumours")
        XCTAssertEqual(t[1].releaseDate, "1977")
        XCTAssertEqual(t[1].artists, ["Fleetwood Mac"])
        XCTAssertEqual(t[1].localFilePath, "/Users/me/Music/Fleetwood Mac/Dreams.m4a")
        XCTAssertEqual(t[1].identifiers.providerIds["appleMusicLibrary"], "A1B2C3D4E5F60718")
        XCTAssertEqual(t[2].isExplicit, true)
        XCTAssertTrue(p.warnings.contains { $0.contains("built-in") })
        XCTAssertTrue(p.warnings.contains { $0.contains("podcast") })
        XCTAssertTrue(p.warnings.contains { $0.contains("missing") })
    }

    func testLibraryWithoutPlaylistsBecomesLibrarySongs() throws {
        let xml = AppleMusicFixture.library.replacingOccurrences(
            of: #"<key>Name</key><string>Sunday</string>"#, with: #"<key>Name</key><string>Sunday</string><key>Visible</key><false/>"#
        )
        let p = try TransferFileImporter.parse(data: Data(xml.utf8), filename: "Library.xml")
        XCTAssertEqual(p.playlists.count, 1)
        XCTAssertEqual(p.playlists[0].kind, .librarySongs)
        XCTAssertEqual(p.playlists[0].tracks?.map(\.title), ["Dreams", "Everywhere", "Landslide"])
    }

    func testNonLibraryPlistIsRejected() {
        let xml = #"<?xml version="1.0"?><plist version="1.0"><dict><key>Foo</key><string>x</string></dict></plist>"#
        XCTAssertThrowsError(try AppleMusicXMLTransferParser().parse(Data(xml.utf8), filename: nil, csvMapping: nil))
    }
}
