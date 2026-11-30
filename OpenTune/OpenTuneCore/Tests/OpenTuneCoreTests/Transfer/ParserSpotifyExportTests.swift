import XCTest
@testable import OpenTuneCore
#if canImport(Compression)
import Compression
#endif

/** Shapes from Spotify's Account data export (see SpotifyExportTransferParser's documentation). */
enum SpotifyFixture {
    static let playlist1 = """
    {
      "playlists" : [ {
        "name" : "RR",
        "lastModifiedDate" : "2025-07-31",
        "collaborators" : [ ],
        "description" : "Road trip",
        "numberOfFollowers" : 3,
        "items" : [ {
          "track" : { "trackName" : "Neon Pill", "artistName" : "Cage The Elephant", "albumName" : "Neon Pill", "trackUri" : "spotify:track:0cgyeBU54kjmI54TflMANg" },
          "episode" : null, "audiobook" : null, "localTrack" : null, "addedDate" : "2024-08-17"
        }, {
          "track" : null,
          "episode" : { "episodeName" : "Ep 1", "showName" : "Show", "episodeUri" : "spotify:episode:xyz" },
          "audiobook" : null, "localTrack" : null, "addedDate" : "2024-08-17"
        }, {
          "track" : null, "episode" : null, "audiobook" : null,
          "localTrack" : { "uri" : "spotify:local:Artist:Album:Title:200" },
          "addedDate" : "2024-08-17"
        }, {
          "track" : { "trackName" : "Kids with Guns", "artistName" : "Gorillaz", "albumName" : "Demon Days", "trackUri" : "spotify:track:0eEgMbSzOHmkOeVuNC3E0k" },
          "episode" : null, "audiobook" : null, "localTrack" : null, "addedDate" : "2024-08-17"
        }, {
          "track" : { "trackName" : "Neon Pill", "artistName" : "Cage The Elephant", "albumName" : "Neon Pill", "trackUri" : "spotify:track:0cgyeBU54kjmI54TflMANg" },
          "episode" : null, "localTrack" : null
        }, {
          "track" : { "trackName" : "No URI", "artistName" : "Old Export" }
        } ]
      }, {
        "name" : "Empty",
        "lastModifiedDate" : "2020-01-01",
        "items" : [ ]
      } ]
    }
    """

    static let playlist2 = """
    {"playlists":[{"name":"Second File","items":[{"track":{"trackName":"Song","artistName":"A","albumName":"B","trackUri":"spotify:track:7ouMYWpwJ422jRcDASZB7P"}}]}]}
    """

    static let library = """
    {
      "tracks" : [ {
        "artist" : "The Cranberries", "album" : "No Need To Argue", "track" : "Zombie", "uri" : "spotify:track:2IZZqH4K02UIYg5HuqwLpq"
      }, {
        "artist" : "Queen", "album" : "A Night at the Opera", "track" : "Bohemian Rhapsody", "uri" : "spotify:track:7tFiyTwD0nx5a1eklYtX2J"
      } ],
      "albums" : [ { "artist" : "The Weather Station", "album" : "The Weather Station", "uri" : "spotify:album:abc" } ],
      "shows" : [ ], "episodes" : [ ], "bannedTracks" : [ ], "artists" : [ ], "bannedArtists" : [ ], "other" : [ ]
    }
    """

    static let streamingHistory = """
    [ { "endTime" : "2024-03-02 21:14", "artistName" : "Fleetwood Mac", "trackName" : "Dreams", "msPlayed" : 213400 } ]
    """
}

/** Builds ZIP archives at test time (stored, and deflated where Compression exists). */
enum TestZip {
    struct Item {
        var name: String
        var data: Data
        var deflate = false
        /** Overrides the declared uncompressed size (for bomb tests). */
        var declaredSize: UInt32?
    }

    static func make(_ files: [(String, Data)], deflate: Bool = false) -> Data {
        build(files.map { Item(name: $0.0, data: $0.1, deflate: deflate) })
    }

    static func build(_ items: [Item]) -> Data {
        var out = Data()
        var central = Data()
        func u16(_ v: UInt16, _ d: inout Data) { d.append(UInt8(v & 0xFF)); d.append(UInt8(v >> 8)) }
        func u32(_ v: UInt32, _ d: inout Data) { for s in [0, 8, 16, 24] { d.append(UInt8((v >> UInt32(s)) & 0xFF)) } }
        for item in items {
            let name = Data(item.name.utf8)
            var payload = item.data
            var method: UInt16 = 0
            #if canImport(Compression)
            if item.deflate {
                payload = deflateRaw(item.data)
                method = 8
            }
            #endif
            let crc = TransferZipArchive.crc32(item.data)
            let offset = UInt32(out.count)
            let size = item.declaredSize ?? UInt32(item.data.count)
            u32(0x0403_4B50, &out); u16(20, &out); u16(0x0800, &out); u16(method, &out); u16(0, &out); u16(0, &out)
            u32(crc, &out); u32(UInt32(payload.count), &out); u32(size, &out); u16(UInt16(name.count), &out); u16(0, &out)
            out.append(name)
            out.append(payload)
            u32(0x0201_4B50, &central); u16(20, &central); u16(20, &central); u16(0x0800, &central); u16(method, &central)
            u16(0, &central); u16(0, &central); u32(crc, &central); u32(UInt32(payload.count), &central); u32(size, &central)
            u16(UInt16(name.count), &central); u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central)
            u32(0, &central); u32(offset, &central)
            central.append(name)
        }
        let cdOffset = UInt32(out.count)
        out.append(central)
        u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(UInt16(items.count), &out); u16(UInt16(items.count), &out)
        u32(UInt32(central.count), &out); u32(cdOffset, &out); u16(0, &out)
        return out
    }

    #if canImport(Compression)
    static func deflateRaw(_ data: Data) -> Data {
        let capacity = data.count + 1024
        var out = Data(count: capacity)
        let n = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(
                    dst.bindMemory(to: UInt8.self).baseAddress!, capacity, src.bindMemory(to: UInt8.self).baseAddress!, data.count,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        return out.prefix(n)
    }
    #endif
}

final class ParserTransferSpotifyExportTests: XCTestCase {
    func testPlaylistJSON() throws {
        let p = try TransferFileImporter.parse(data: Data(SpotifyFixture.playlist1.utf8), filename: "Playlist1.json")
        XCTAssertEqual(p.format, .spotifyExport)
        XCTAssertEqual(p.playlists.map(\.name), ["RR", "Empty"])
        let pl = p.playlists[0]
        XCTAssertEqual(pl.providerID, .spotifyExport)
        XCTAssertEqual(pl.description, "Road trip")
        let t = try XCTUnwrap(pl.tracks)
        XCTAssertEqual(t.map(\.title), ["Neon Pill", "Kids with Guns", "Neon Pill", "No URI"])
        XCTAssertEqual(t.map(\.position), [0, 1, 2, 3])
        XCTAssertEqual(t[0].artists, ["Cage The Elephant"])
        XCTAssertEqual(t[0].album, "Neon Pill")
        XCTAssertEqual(t[0].identifiers.providerIds["spotify"], "0cgyeBU54kjmI54TflMANg")
        XCTAssertEqual(t[0].identifiers.sourceURL, "https://open.spotify.com/track/0cgyeBU54kjmI54TflMANg")
        XCTAssertEqual(t[0].id, "spotify:track:0cgyeBU54kjmI54TflMANg")
        XCTAssertEqual(t[2].id, "spotify:track:0cgyeBU54kjmI54TflMANg#2")
        XCTAssertEqual(t[3].id, "f-0-3")
        XCTAssertTrue(p.warnings.contains { $0.contains("podcast episode") })
        XCTAssertTrue(p.warnings.contains { $0.contains("local file") })
    }

    func testYourLibraryJSON() throws {
        let p = try TransferFileImporter.parse(data: Data(SpotifyFixture.library.utf8), filename: "YourLibrary.json")
        XCTAssertEqual(p.format, .spotifyExport)
        XCTAssertEqual(p.playlists.count, 1)
        XCTAssertEqual(p.playlists[0].name, "Liked Songs")
        XCTAssertEqual(p.playlists[0].kind, .likedSongs)
        XCTAssertEqual(p.playlists[0].tracks?.map(\.title), ["Zombie", "Bohemian Rhapsody"])
        XCTAssertEqual(p.playlists[0].tracks?[1].identifiers.providerIds["spotify"], "7tFiyTwD0nx5a1eklYtX2J")
        XCTAssertTrue(p.warnings.contains { $0.contains("saved album") })
    }

    func testAlbumsWithListedTracksBecomeAlbumPlaylists() throws {
        let json = #"{"tracks":[],"albums":[{"artist":"A","album":"B","tracks":[{"track":"One"},"Two"]}]}"#
        let p = try TransferFileImporter.parse(data: Data(json.utf8), filename: "YourLibrary.json")
        XCTAssertEqual(p.playlists.map(\.kind), [.album])
        XCTAssertEqual(p.playlists[0].tracks?.map(\.title), ["One", "Two"])
        XCTAssertEqual(p.playlists[0].tracks?[0].artists, ["A"])
    }

    func testStreamingHistoryIsNotAPlaylist() {
        XCTAssertThrowsError(try TransferFileImporter.parse(data: Data(SpotifyFixture.streamingHistory.utf8), filename: "StreamingHistory_music_0.json")) { error in
            guard case .unsupportedFormat = error as? TransferError else { return XCTFail("\(error)") }
        }
    }

    func testStoredZipArchive() throws {
        let zip = TestZip.make([
            ("Spotify Account Data/", Data()),
            ("Spotify Account Data/Playlist2.json", Data(SpotifyFixture.playlist2.utf8)),
            ("Spotify Account Data/YourLibrary.json", Data(SpotifyFixture.library.utf8)),
            ("Spotify Account Data/Playlist1.json", Data(SpotifyFixture.playlist1.utf8)),
            ("Spotify Account Data/StreamingHistory_music_0.json", Data(SpotifyFixture.streamingHistory.utf8)),
            ("Spotify Account Data/Userdata.json", Data(#"{"username":"secret"}"#.utf8)),
            ("__MACOSX/Spotify Account Data/._Playlist1.json", Data([0, 1, 2])),
        ])
        let p = try TransferFileImporter.parse(data: zip, filename: "my_spotify_data.zip")
        XCTAssertEqual(p.format, .spotifyExport)
        XCTAssertEqual(p.playlists.map(\.name), ["Liked Songs", "RR", "Empty", "Second File"])
        XCTAssertTrue(p.warnings.contains { $0.contains("streaming-history") })
        // Re-parsing gives identical ids (resume depends on it).
        let again = try TransferFileImporter.parse(data: zip, filename: "my_spotify_data.zip")
        XCTAssertEqual(p.playlists.map(\.id), again.playlists.map(\.id))
    }

    func testDeflatedZipArchive() throws {
        #if canImport(Compression)
        let zip = TestZip.make([
            ("MyData/Playlist1.json", Data(SpotifyFixture.playlist1.utf8)),
            ("MyData/YourLibrary.json", Data(SpotifyFixture.library.utf8)),
        ], deflate: true)
        let archive = try TransferZipArchive(data: zip)
        XCTAssertEqual(archive.entries.map(\.method), [8, 8])
        let p = try TransferFileImporter.parse(data: zip, filename: "my_spotify_data.zip")
        XCTAssertEqual(p.playlists.map(\.name), ["Liked Songs", "RR", "Empty"])
        #else
        throw XCTSkip("Deflate needs Apple's Compression framework.")
        #endif
    }

    func testZipMadeByZipTool() throws {
        #if os(macOS)
        let zipTool = URL(fileURLWithPath: "/usr/bin/zip")
        guard FileManager.default.isExecutableFile(atPath: zipTool.path) else { throw XCTSkip("no /usr/bin/zip") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ot-zip-\(UUID().uuidString)")
        let inner = dir.appendingPathComponent("Spotify Account Data")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(SpotifyFixture.playlist1.utf8).write(to: inner.appendingPathComponent("Playlist1.json"))
        try Data(SpotifyFixture.library.utf8).write(to: inner.appendingPathComponent("YourLibrary.json"))
        let process = Process()
        process.executableURL = zipTool
        process.currentDirectoryURL = dir
        process.arguments = ["-q", "-r", "-9", "my_spotify_data.zip", "Spotify Account Data"]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let zipURL = dir.appendingPathComponent("my_spotify_data.zip")
        let p = try TransferFileImporter.parse(fileAt: zipURL)
        XCTAssertEqual(p.playlists.map(\.name), ["Liked Songs", "RR", "Empty"])
        XCTAssertEqual(p.playlists[1].tracks?.count, 4)
        #else
        throw XCTSkip("macOS only")
        #endif
    }

    func testZipWithoutSpotifyFiles() {
        let zip = TestZip.make([("notes.txt", Data("x".utf8))])
        XCTAssertThrowsError(try TransferFileImporter.parse(data: zip, filename: "x.zip")) { error in
            guard case .unsupportedFormat = error as? TransferError else { return XCTFail("\(error)") }
        }
    }

    func testZipPathTraversalIsRejected() {
        for bad in ["../Playlist1.json", "/etc/Playlist1.json", "a/../../Playlist1.json", "C:\\x\\Playlist1.json", "..\\Playlist1.json"] {
            let zip = TestZip.make([(bad, Data(SpotifyFixture.playlist2.utf8))])
            XCTAssertThrowsError(try TransferZipArchive(data: zip), bad) { error in
                guard case .malformedFile = error as? TransferError else { return XCTFail("\(bad): \(error)") }
            }
        }
    }

    func testZipBombGuards() throws {
        // A deflated entry claiming a huge size from a tiny payload is refused before decompressing.
        var bomb = TestZip.Item(name: "Playlist1.json", data: Data(repeating: 0x20, count: 100), deflate: true)
        bomb.declaredSize = 40 * 1024 * 1024
        #if canImport(Compression)
        XCTAssertThrowsError(try TransferFileImporter.parse(data: TestZip.build([bomb]), filename: "x.zip"))
        #endif
        // Over the single-file limit.
        var big = TestZip.Item(name: "Playlist1.json", data: Data("{}".utf8))
        big.declaredSize = UInt32(TransferLimits.maxFileBytes + 1)
        XCTAssertThrowsError(try TransferFileImporter.parse(data: TestZip.build([big]), filename: "x.zip")) { error in
            guard case .fileTooLarge = error as? TransferError else { return XCTFail("\(error)") }
        }
        // Total of matched entries over the archive budget.
        let perEntry = UInt32(TransferLimits.maxFileBytes - 1)
        let count = Int(TransferLimits.maxUncompressedArchiveBytes / Int64(perEntry)) + 1
        let many = (0..<count).map { i -> TestZip.Item in
            var item = TestZip.Item(name: "Playlist\(i + 1).json", data: Data("{}".utf8))
            item.declaredSize = perEntry
            return item
        }
        XCTAssertThrowsError(try TransferFileImporter.parse(data: TestZip.build(many), filename: "x.zip")) { error in
            guard case .fileTooLarge = error as? TransferError else { return XCTFail("\(error)") }
        }
        // A stored entry whose size doesn't match its payload is damaged.
        var lying = TestZip.Item(name: "Playlist1.json", data: Data("{}".utf8))
        lying.declaredSize = 10
        XCTAssertThrowsError(try TransferFileImporter.parse(data: TestZip.build([lying]), filename: "x.zip"))
    }

    func testZipChecksumMismatchAndZip64() throws {
        var zip = TestZip.make([("Playlist1.json", Data(SpotifyFixture.playlist2.utf8))])
        // Flip a payload byte (after the 30-byte header and the 14-byte name).
        zip[30 + 14 + 5] ^= 0xFF
        XCTAssertThrowsError(try TransferFileImporter.parse(data: zip, filename: "x.zip"))

        var z64 = TestZip.make([("Playlist1.json", Data("{}".utf8))])
        // Mark the EOCD's central directory offset as ZIP64 (0xFFFFFFFF).
        let eocd = z64.count - 22
        for i in 16..<20 { z64[eocd + i] = 0xFF }
        XCTAssertThrowsError(try TransferZipArchive(data: z64)) { error in
            guard case .unsupportedFormat = error as? TransferError else { return XCTFail("\(error)") }
        }
    }

    func testCRC32KnownValue() {
        XCTAssertEqual(TransferZipArchive.crc32(Data("123456789".utf8)), 0xCBF4_3926)
    }
}
