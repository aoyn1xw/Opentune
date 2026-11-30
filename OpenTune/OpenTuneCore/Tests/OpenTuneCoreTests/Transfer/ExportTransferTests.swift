import XCTest
@testable import OpenTuneCore

final class ExportTransferTests: XCTestCase {
    let playlist = LocalPlaylist(
        id: "p1", name: "Mix, \"Vol. 1\" <&>",
        songs: [
            Song(videoId: "dQw4w9WgXcQ", title: "Never Gonna Give You Up", artist: "Rick Astley", durationText: "3:33", albumName: "Whenever You Need Somebody"),
            Song(videoId: "fJ9rUzIMcZQ", title: "Bohemian Rhapsody", artist: "Queen", durationText: "5:55", albumName: "A Night at the Opera"),
            Song(videoId: "kXYiU_JCYtU", title: "Numb, \"Live\" & <Loud>", artist: "Linkin Park", durationText: "3:07"),
            Song(videoId: "dQw4w9WgXcQ", title: "Never Gonna Give You Up", artist: "Rick Astley", durationText: "3:33", albumName: "Whenever You Need Somebody"),
        ],
        createdAt: Date(timeIntervalSince1970: 0), description: "Best of"
    )
    let local = Song(videoId: "local-123", title: "Home Demo", artist: "Me", durationText: "1:00", localFileName: "secret-container-file.m4a")

    func reimport(_ format: TransferExportFormat, _ playlists: [LocalPlaylist]) throws -> ParsedImport {
        let data = TransferExporter.export(playlists, format: format)
        let name = "export." + TransferExporter.fileExtension(for: format)
        XCTAssertNotNil(TransferFileImporter.detectFormat(data: data, filename: name))
        return try TransferFileImporter.parse(data: data, filename: name)
    }

    func assertSameTracks(_ parsed: ParsedImport, file: StaticString = #filePath, line: UInt = #line) {
        let t = parsed.playlists.first?.tracks ?? []
        XCTAssertEqual(t.map(\.title), playlist.songs.map(\.title), file: file, line: line)
        XCTAssertEqual(t.map { $0.artists.first ?? "" }, playlist.songs.map(\.artist), file: file, line: line)
        XCTAssertEqual(t.map(\.position), Array(0..<playlist.songs.count), file: file, line: line)
    }

    func testCSVRoundTrip() throws {
        let csv = String(decoding: TransferExporter.export([playlist], format: .csv), as: UTF8.self)
        XCTAssertTrue(csv.hasPrefix("Playlist,Title,Artist,Album,Duration,Source ID\r\n"))
        let p = try reimport(.csv, [playlist])
        XCTAssertEqual(p.playlists.first?.name, playlist.name)
        assertSameTracks(p)
        let t = try XCTUnwrap(p.playlists.first?.tracks)
        XCTAssertEqual(t[0].durationMs, 213_000)
        XCTAssertEqual(t[0].album, "Whenever You Need Somebody")
        XCTAssertEqual(t[0].identifiers.providerIds["youtubeMusic"], "dQw4w9WgXcQ")
        XCTAssertNotEqual(t[0].id, t[3].id)
    }

    func testJSONRoundTripAndShape() throws {
        let data = TransferExporter.export([playlist], format: .json)
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["exportedBy"] as? String, "OpenTune")
        XCTAssertEqual(obj["version"] as? Int, 1)
        let lists = try XCTUnwrap(obj["playlists"] as? [[String: Any]])
        XCTAssertEqual(lists.first?["description"] as? String, "Best of")
        let first = try XCTUnwrap((lists.first?["tracks"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["durationMs"] as? Int, 213_000)
        XCTAssertEqual(first["youtubeMusicVideoId"] as? String, "dQw4w9WgXcQ")
        XCTAssertEqual(first["isLocal"] as? Bool, false)
        let p = try reimport(.json, [playlist])
        XCTAssertEqual(p.playlists.first?.name, playlist.name)
        XCTAssertEqual(p.playlists.first?.description, "Best of")
        assertSameTracks(p)
        XCTAssertEqual(p.playlists.first?.tracks?.first?.identifiers.providerIds["youtubeMusic"], "dQw4w9WgXcQ")
    }

    func testM3URoundTrip() throws {
        let text = String(decoding: TransferExporter.export([playlist], format: .m3u), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("#EXTM3U\n"))
        XCTAssertTrue(text.contains("#EXTINF:213,Rick Astley - Never Gonna Give You Up\nhttps://music.youtube.com/watch?v=dQw4w9WgXcQ\n") || text.contains("https://music.youtube.com/watch?v=dQw4w9WgXcQ"))
        let p = try reimport(.m3u, [playlist])
        XCTAssertEqual(p.playlists.first?.name, playlist.name)
        assertSameTracks(p)
        XCTAssertEqual(p.playlists.first?.tracks?.first?.durationMs, 213_000)
    }

    func testXSPFRoundTripWithEscaping() throws {
        let xml = String(decoding: TransferExporter.export([playlist], format: .xspf), as: UTF8.self)
        XCTAssertTrue(xml.contains("&lt;Loud&gt;"))
        XCTAssertTrue(xml.contains("&amp;"))
        let p = try reimport(.xspf, [playlist])
        XCTAssertEqual(p.playlists.first?.name, playlist.name)
        XCTAssertEqual(p.playlists.first?.description, "Best of")
        assertSameTracks(p)
        XCTAssertEqual(p.playlists.first?.tracks?.first?.durationMs, 213_000)
    }

    func testTextExport() throws {
        let text = String(decoding: TransferExporter.export([playlist], format: .text), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("Rick Astley - Never Gonna Give You Up\n"))
        let p = TransferFileImporter.parseText(text, playlistName: "x")
        assertSameTracks(p)
    }

    func testMultiplePlaylistsCSVAndJSON() throws {
        var second = playlist
        second.id = "p2"
        second.name = "Second"
        second.songs = [playlist.songs[1]]
        for format in [TransferExportFormat.csv, .json, .m3u] {
            let p = try reimport(format, [playlist, second])
            XCTAssertEqual(p.playlists.map(\.name), [playlist.name, "Second"], "\(format)")
            XCTAssertEqual(p.playlists[1].tracks?.map(\.title), ["Bohemian Rhapsody"])
        }
        XCTAssertTrue(TransferExporter.supportsMultiplePlaylists(.csv))
        XCTAssertFalse(TransferExporter.supportsMultiplePlaylists(.xspf))
    }

    func testLocalSongsNeverLeakPaths() throws {
        var withLocal = playlist
        withLocal.songs.append(local)
        for format in TransferExportFormat.allCases {
            let s = String(decoding: TransferExporter.export([withLocal], format: format), as: UTF8.self)
            XCTAssertFalse(s.contains("secret-container-file"), "\(format)")
            XCTAssertFalse(s.contains("local-123"), "\(format)")
        }
        let m3u = String(decoding: TransferExporter.export([withLocal], format: .m3u), as: UTF8.self)
        XCTAssertTrue(m3u.contains("# Local file in OpenTune (not included): Me - Home Demo"))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: TransferExporter.export([withLocal], format: .json)) as? [String: Any])
        let last = try XCTUnwrap(((json["playlists"] as? [[String: Any]])?.first?["tracks"] as? [[String: Any]])?.last)
        XCTAssertEqual(last["isLocal"] as? Bool, true)
        XCTAssertTrue(last["youtubeMusicVideoId"] is NSNull)
    }

    func testMetadata() {
        XCTAssertEqual(TransferExporter.fileExtension(for: .m3u), "m3u8")
        XCTAssertEqual(TransferExporter.utTypeIdentifier(for: .csv), "public.comma-separated-values-text")
        XCTAssertEqual(TransferExporter.utTypeIdentifier(for: .json), "public.json")
        XCTAssertEqual(TransferExporter.suggestedFilename(for: [playlist], format: .csv), "Mix, -Vol. 1- -&-.csv")
        XCTAssertEqual(TransferExportFormat.allCases.count, 5)
    }
}
