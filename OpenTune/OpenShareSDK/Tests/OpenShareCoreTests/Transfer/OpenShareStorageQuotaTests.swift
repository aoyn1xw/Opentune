import XCTest
@testable import OpenShareCore
import OpenShareTestSupport

/** Storage quotas: history and finished sessions are capped, and orphaned files are swept. */
final class OpenShareStorageQuotaTests: XCTestCase {
    private var storage: OpenShareStorage!

    override func setUp() {
        storage = TestMusic.temporaryStorage()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: storage.rootDirectory)
    }

    private func result(id: String, completedAt: Date) -> OpenShareTransferResult {
        OpenShareTransferResult(
            transferID: id, outcome: .completed, destinationPlaylistID: nil, destinationPlaylistName: "T",
            sourceProvider: .spotify, sourceURL: nil, totalTracks: 0, transferredTracks: [], failedTracks: [],
            skippedTrackCount: 0, documentURL: nil, duration: 0, completedAt: completedAt,
            failureMessage: nil, revision: 0
        )
    }

    private func session(id: String, status: OpenShareTransferStatus, createdAt: Date) -> OpenShareTransferSession {
        var session = OpenShareTransferSession(
            id: id, createdAt: createdAt, sourceURL: nil, reference: nil, provider: TestProvider.providerID,
            destination: OpenShareDestinationIdentity(id: "d", displayName: "D"), options: .automatic,
            customName: nil, artworkSelection: .none
        )
        session.status = status
        return session
    }

    func testHistoryIsCappedAtTheLimit() async {
        let store = TransferSessionStore(storage: storage)
        for index in 0...OpenShareLimits.maxHistoryEntries {
            await store.saveHistory(OpenShareHistoryEntry(result: result(
                id: "h\(index)", completedAt: Date().addingTimeInterval(TimeInterval(-index * 60))
            )))
        }
        let kept = await store.history()
        XCTAssertEqual(kept.count, OpenShareLimits.maxHistoryEntries)
        XCTAssertFalse(kept.contains { $0.id == "h\(OpenShareLimits.maxHistoryEntries)" }, "the oldest entry is pruned")
        XCTAssertTrue(kept.contains { $0.id == "h0" }, "the newest entry is kept")
    }

    func testOnlyTheOldestTerminalSessionsArePruned() async throws {
        let store = TransferSessionStore(storage: storage)
        let now = Date()
        for index in 0..<OpenShareLimits.maxStoredTerminalSessions + 2 {
            try await store.save(session(id: "t\(index)", status: .completed, createdAt: now.addingTimeInterval(TimeInterval(-index * 60))))
        }
        for index in 0..<3 {
            try await store.save(session(id: "r\(index)", status: .interrupted, createdAt: now.addingTimeInterval(TimeInterval(-10000 - index * 60))))
        }
        await store.pruneStorage()

        let remaining = await store.allSessions()
        XCTAssertEqual(remaining.filter(\.status.isTerminal).count, OpenShareLimits.maxStoredTerminalSessions)
        XCTAssertEqual(remaining.filter { !$0.status.isTerminal }.count, 3, "sessions that can resume are never pruned")
        XCTAssertTrue(remaining.contains { $0.id == "t0" }, "the newest finished session is kept")
        XCTAssertFalse(remaining.contains { $0.id == "t\(OpenShareLimits.maxStoredTerminalSessions + 1)" }, "the oldest finished session is pruned")
    }

    func testOrphanedDocumentsAreRemovedButLiveOnesAreKept() async throws {
        let store = TransferSessionStore(storage: storage)
        try storage.prepare()
        let live = session(id: "live", status: .completed, createdAt: Date())
        try await store.save(live)
        let liveURL = try XCTUnwrap(storage.documentURL(fileName: "live.openshare"))
        try Data("doc".utf8).write(to: liveURL)
        let orphanURL = try XCTUnwrap(storage.documentURL(fileName: "orphan.openshare"))
        try Data("doc".utf8).write(to: orphanURL)

        await store.pruneStorage()

        XCTAssertTrue(FileManager.default.fileExists(atPath: liveURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
    }

    func testOrphanedArtworkIsRemovedOnlyWhenOld() async throws {
        let store = TransferSessionStore(storage: storage)
        try storage.prepare()
        let oldURL = storage.sessionsDirectory.appendingPathComponent("old-artwork")
        let freshURL = storage.sessionsDirectory.appendingPathComponent("fresh-artwork")
        try Data("img".utf8).write(to: oldURL)
        try Data("img".utf8).write(to: freshURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: oldURL.path
        )

        await store.pruneStorage()

        XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshURL.path), "a fresh cover may belong to a session being created")
    }
}
