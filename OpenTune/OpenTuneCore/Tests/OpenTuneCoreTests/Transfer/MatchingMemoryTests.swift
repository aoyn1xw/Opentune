import Foundation
import XCTest
@testable import OpenTuneCore

final class MatchingMemoryTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ot-match-memory-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let song = mtSong("bl", "Blinding Lights", "The Weeknd", "3:20")

    func testRoundTripAcrossInstances() async throws {
        let memory = FileTransferMatchMemory(directory: directory)
        let track = mtTrack("Blinding Lights", ["The Weeknd"], isrc: "USUG11904206", providerIds: ["spotify": "0VjIjW4GlUZAMYd2vXMi3b"])
        await memory.remember(song, for: track)
        let hit = await memory.song(forISRC: "usug11904206")
        XCTAssertEqual(hit, song)
        await memory.flush()

        let reopened = FileTransferMatchMemory(directory: directory)
        let byISRC = await reopened.song(forISRC: "USUG11904206")
        let byProvider = await reopened.song(forProvider: "spotify", id: "0VjIjW4GlUZAMYd2vXMi3b")
        let miss = await reopened.song(forProvider: "appleMusic", id: "0VjIjW4GlUZAMYd2vXMi3b")
        XCTAssertEqual(byISRC, song)
        XCTAssertEqual(byProvider, song)
        XCTAssertNil(miss)
        let count = await reopened.count
        XCTAssertEqual(count, 2)
    }

    func testTrackWithoutIdentifiersIsNotStored() async throws {
        let memory = FileTransferMatchMemory(directory: directory)
        await memory.remember(song, for: mtTrack("Blinding Lights", ["The Weeknd"]))
        let count = await memory.count
        XCTAssertEqual(count, 0)
    }

    func testCorruptFileStartsEmptyAndKeepsBackup() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(FileTransferMatchMemory.defaultFileName)
        try Data("{ not json".utf8).write(to: file)

        let memory = FileTransferMatchMemory(directory: directory)
        let miss = await memory.song(forISRC: "USUG11904206")
        XCTAssertNil(miss)
        let backup = file.appendingPathExtension("corrupt")
        XCTAssertEqual(try Data(contentsOf: backup), Data("{ not json".utf8))

        await memory.remember(song, for: mtTrack("Blinding Lights", ["The Weeknd"], isrc: "USUG11904206"))
        await memory.flush()
        let reopened = FileTransferMatchMemory(directory: directory)
        let hit = await reopened.song(forISRC: "USUG11904206")
        XCTAssertEqual(hit, song)
    }

    func testLeastRecentlyUsedEviction() async throws {
        let memory = FileTransferMatchMemory(directory: directory, capacity: 3)
        for index in 0..<3 {
            await memory.remember(mtSong("s\(index)", "Song \(index)", "A"), for: mtTrack("Song \(index)", ["A"], providerIds: ["spotify": "id\(index)"]))
        }
        _ = await memory.song(forProvider: "spotify", id: "id0")
        await memory.remember(mtSong("s3", "Song 3", "A"), for: mtTrack("Song 3", ["A"], providerIds: ["spotify": "id3"]))
        let first = await memory.song(forProvider: "spotify", id: "id0")
        let evicted = await memory.song(forProvider: "spotify", id: "id1")
        let newest = await memory.song(forProvider: "spotify", id: "id3")
        XCTAssertEqual(first?.videoId, "s0")
        XCTAssertNil(evicted)
        XCTAssertEqual(newest?.videoId, "s3")
        let count = await memory.count
        XCTAssertEqual(count, 3)
    }

    func testForgetAndCoalescedSave() async throws {
        let memory = FileTransferMatchMemory(directory: directory, saveDelay: 0.05)
        let track = mtTrack("Blinding Lights", ["The Weeknd"], isrc: "USUG11904206")
        await memory.remember(song, for: track)
        try await Task.sleep(nanoseconds: 300_000_000)
        let file = directory.appendingPathComponent(FileTransferMatchMemory.defaultFileName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        await memory.forget(track: track)
        await memory.flush()
        let reopened = FileTransferMatchMemory(directory: directory)
        let miss = await reopened.song(forISRC: "USUG11904206")
        XCTAssertNil(miss)
    }

    func testEngineUsesFileMemory() async throws {
        let memory = FileTransferMatchMemory(directory: directory)
        let track = mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040, isrc: "USUG11904206")
        await memory.remember(song, for: track)
        struct EmptyCatalog: TransferCatalog {
            func searchSongs(_ query: String) async throws -> [Song] { [] }
        }
        let engine = TrackMatchingEngine(catalog: EmptyCatalog(), memory: memory)
        let result = try await engine.match(track)
        XCTAssertEqual(result.classification, .exact)
        XCTAssertEqual(result.chosen, song)
    }
}
