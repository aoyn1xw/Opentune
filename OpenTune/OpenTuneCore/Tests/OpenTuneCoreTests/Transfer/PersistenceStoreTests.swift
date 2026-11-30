import XCTest
@testable import OpenTuneCore

final class PersistenceStoreTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ot-persist-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func makeSession(_ title: String, createdAt: Date) -> TransferSession {
        let track = SourceTrack(id: "t1", position: 0, title: "Song", artists: ["Artist"], identifiers: TrackIdentifiers(isrc: "USRC17607839"))
        let playlist = SourcePlaylist(id: "p1", providerID: .file, name: "Mix", tracks: [track])
        var s = TransferSession(providerID: .file, title: title, createdAt: createdAt, playlists: [playlist])
        s.results["p1"] = ["t1": TrackMatchResult(sourceTrackID: "t1", classification: .exact, decision: .autoAccepted,
                                                  chosen: Song(videoId: "v1", title: "Song", artist: "Artist"))]
        return s
    }

    func testSessionRoundTripOrderingAndDelete() async throws {
        let store = TransferSessionStore(directory: dir)
        let older = makeSession("older", createdAt: Date(timeIntervalSince1970: 1_000))
        let newer = makeSession("newer", createdAt: Date(timeIntervalSince1970: 2_000))
        try await store.save(older)
        try await store.save(newer)
        let savedFetched = await store.session(older.id)
        let saved = try XCTUnwrap(savedFetched)
        XCTAssertGreaterThan(saved.updatedAt, older.updatedAt, "save updates updatedAt")

        let reopened = TransferSessionStore(directory: dir)
        let all = await reopened.all()
        XCTAssertEqual(all.map(\.title), ["newer", "older"])
        XCTAssertEqual(all.last, saved)
        let file = try String(contentsOf: dir.appendingPathComponent("session-\(older.id).json"), encoding: .utf8)
        XCTAssertTrue(file.contains("\"schemaVersion\":1"))

        try await reopened.delete(older.id)
        let afterDelete = await reopened.all().map(\.title)
        XCTAssertEqual(afterDelete, ["newer"])
        let third = await TransferSessionStore(directory: dir).all().count
        XCTAssertEqual(third, 1)
    }

    func testCorruptSessionIsMovedAsideAndSkipped() async throws {
        let store = TransferSessionStore(directory: dir)
        let good = makeSession("good", createdAt: Date())
        try await store.save(good)
        let bad = dir.appendingPathComponent("session-bad.json")
        try Data("{ not json".utf8).write(to: bad)
        let future = dir.appendingPathComponent("session-future.json")
        try Data(#"{"schemaVersion": 99, "session": {"shape": "unknown"}}"#.utf8).write(to: future)

        let reopened = TransferSessionStore(directory: dir)
        let ids = await reopened.all().map(\.id)
        XCTAssertEqual(ids, [good.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: bad.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: bad.path + ".corrupt"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: future.path), "newer-schema files are left alone")
    }

    func testUnsafeSessionIDsStayInsideDirectory() async throws {
        let store = TransferSessionStore(directory: dir)
        var s = makeSession("odd", createdAt: Date())
        s.id = "../../escape/ü"
        try await store.save(s)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names.count, 1)
        XCTAssertFalse(names[0].contains("/"))
        let reloaded = await TransferSessionStore(directory: dir).session("../../escape/ü")
        XCTAssertNotNil(reloaded)
    }

    private func item(_ id: String, session: String = "s1", playlist: String = "p1", track: String, title: String = "T") -> UnmatchedTrack {
        UnmatchedTrack(
            id: id, sessionID: session, providerID: .spotify,
            sourceTrack: SourceTrack(id: track, position: 0, title: title, artists: ["A", "B"], album: "Al, bum", durationMs: 1234,
                                     identifiers: TrackIdentifiers(isrc: "USRC17607839", sourceURL: "https://open.spotify.com/track/x")),
            sourcePlaylistID: playlist, sourcePlaylistName: "My \"Mix\"", reason: .unavailable)
    }

    func testUnmatchedAddDedupesRemovesAndPersists() async throws {
        let store = UnmatchedTrackStore(directory: dir)
        try await store.add([item("a", track: "t1"), item("b", track: "t2")])
        try await store.add([item("dup", track: "t1"), item("c", session: "s2", track: "t1")])
        var ids = await store.all().map(\.id)
        XCTAssertEqual(ids, ["a", "b", "c"])

        try await store.remove(ids: ["b"])
        try await store.removeAll(sessionID: "s2")
        ids = await UnmatchedTrackStore(directory: dir).all().map(\.id)
        XCTAssertEqual(ids, ["a"])
    }

    func testUnmatchedCorruptFileStartsEmpty() async throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(UnmatchedTrackStore.fileName)
        try Data("garbage".utf8).write(to: file)
        let store = UnmatchedTrackStore(directory: dir)
        let count = await store.all().count
        XCTAssertEqual(count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path + ".corrupt"))
        try await store.add([item("a", track: "t1")])
        let reloaded = await UnmatchedTrackStore(directory: dir).all().count
        XCTAssertEqual(reloaded, 1)
    }

    func testExportCSVEscapesOriginalMetadata() async throws {
        let store = UnmatchedTrackStore(directory: dir)
        try await store.add([item("a", track: "t1", title: "Hello, \"World\""), item("b", track: "t2", title: "Plain")])
        let all = String(decoding: await store.exportCSV(ids: nil), as: UTF8.self)
        let row = #""My ""Mix""",%@,"A, B","Al, bum",1234,USRC17607839,https://open.spotify.com/track/x"#
        let expected = [
            "playlist,title,artists,album,durationMs,isrc,source url",
            row.replacingOccurrences(of: "%@", with: #""Hello, ""World""""#),
            row.replacingOccurrences(of: "%@", with: "Plain"),
        ].joined(separator: "\r\n") + "\r\n"
        XCTAssertEqual(all, expected)
        let one = String(decoding: await store.exportCSV(ids: ["b"]), as: UTF8.self)
        XCTAssertEqual(one.components(separatedBy: "\r\n").filter { !$0.isEmpty }.count, 2)
        XCTAssertTrue(one.contains("Plain"))
    }
}
