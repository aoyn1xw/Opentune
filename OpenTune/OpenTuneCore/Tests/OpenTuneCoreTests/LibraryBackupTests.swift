import Foundation
import Testing
@testable import OpenTuneCore

@Suite struct LibraryBackupTests {
    @Test func failedRestorePreservesMemoryAndDiskAndCanBeRetried() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("Library", isDirectory: true)
        let store = LibraryStore(directory: directory)
        let originalID = store.createPlaylist("Existing library")
        try store.saveNow()
        let original = try store.exportBackup()
        let originalFile = try Data(contentsOf: directory.appendingPathComponent("library.json"))
        let backup = try replacementBackup()

        try withBlockedDirectory(directory) { preservedDirectory in
            #expect(throws: (any Error).self) { try store.importBackup(backup) }
            #expect(store.playlists.map(\.id) == [originalID])
            #expect(try store.exportBackup() == original)
            #expect(store.lastSaveError != nil)
            #expect(try Data(contentsOf: preservedDirectory.appendingPathComponent("library.json")) == originalFile)
        }

        store.flushSync()
        #expect(try Data(contentsOf: directory.appendingPathComponent("library.json")) == originalFile)
        #expect(LibraryStore(directory: directory).playlists.map(\.id) == [originalID])

        try store.importBackup(backup)
        #expect(store.lastSaveError == nil)
        #expect(store.playlists.map(\.id) == ["restored-playlist"])
        #expect(LibraryStore(directory: directory).playlists.map(\.id) == ["restored-playlist"])
    }

    @Test func failedRestoreKeepsUnsavedChangesAvailableForPersistence() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("Library", isDirectory: true)
        let store = LibraryStore(directory: directory)
        store.createPlaylist("Existing library")
        try store.saveNow()
        let song = Song(videoId: "pending-like", title: "Pending", artist: "Artist")
        let backup = try replacementBackup()

        try withBlockedDirectory(directory) { _ in
            store.toggleLike(song)
            #expect(throws: (any Error).self) { try store.importBackup(backup) }
            #expect(store.liked == [song])
        }

        store.flushSync()
        #expect(store.lastSaveError == nil)
        let reopened = LibraryStore(directory: directory)
        #expect(reopened.liked == [song])
        #expect(reopened.playlists.map(\.name) == ["Existing library"])
    }

    @Test(arguments: ["{broken", "{\"liked\":\"invalid\"}", "{\"playlists\":[{\"id\":\"incomplete\"}]}"])
    func corruptBackupLeavesExistingLibraryUntouched(json: String) throws {
        let directory = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        store.createPlaylist("Keep this playlist")
        try store.saveNow()
        let original = try store.exportBackup()
        let file = directory.appendingPathComponent("library.json")
        let originalFile = try Data(contentsOf: file)

        #expect(throws: DecodingError.self) { try store.importBackup(Data(json.utf8)) }

        store.flushSync()
        #expect(try store.exportBackup() == original)
        #expect(try Data(contentsOf: file) == originalFile)
        #expect(try LibraryStore(directory: directory).exportBackup() == original)
    }

    @Test func successfulRestoreIsDurableBeforeReturningAndReplacesPendingState() throws {
        let directory = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        store.createPlaylist("Replaced playlist")
        store.toggleLike(Song(videoId: "old-like", title: "Old", artist: "Artist"))
        let backup = try replacementBackup()

        try store.importBackup(backup)

        // Reopening before a flush proves restoration persisted synchronously.
        let reopened = LibraryStore(directory: directory)
        #expect(reopened.playlists.map(\.id) == ["restored-playlist"])
        #expect(reopened.playlists.first?.songs.map(\.videoId) == ["restored-song"])
        #expect(reopened.liked.map(\.videoId) == ["restored-song"])
        #expect(try reopened.exportBackup() == store.exportBackup())
        #expect(store.lastSaveError == nil)

        store.flushSync()
        #expect(try LibraryStore(directory: directory).exportBackup() == reopened.exportBackup())
    }

    @Test func exportReportsEncodingFailureInsteadOfReturningEmptyData() throws {
        let directory = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        store.saveEqualizerPreset(EqualizerPreset(id: "invalid", name: "Invalid", preampDb: .nan, bands: []))

        #expect(throws: EncodingError.self) { try store.exportBackup() }

        store.deleteEqualizerPreset("invalid")
        let data = try store.exportBackup()
        #expect(!data.isEmpty)
        _ = try JSONDecoder().decode(LibraryStore.Document.self, from: data)
    }

    @Test func failedSynchronousSaveRemainsDirtyAndFlushesLater() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("Library", isDirectory: true)
        let store = LibraryStore(directory: directory)
        store.createPlaylist("Initial playlist")
        try store.saveNow()

        try withBlockedDirectory(directory) { _ in
            store.createPlaylist("Pending sync save")
            #expect(store.lastSaveError != nil)
        }

        store.flushSync()
        #expect(store.lastSaveError == nil)
        let reopened = LibraryStore(directory: directory)
        #expect(reopened.playlists.map(\.name) == ["Initial playlist", "Pending sync save"])
    }

    @Test func deinitDoesNotDeadlockWithPendingSessionSave() throws {
        let directory = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let song = Song(videoId: "session-song", title: "Session", artist: "Artist")
        do {
            let store = LibraryStore(directory: directory)
            store.saveSession(PlaybackSessionState(
                queue: [song],
                index: 0,
                position: 12,
                shuffled: false,
                repeatMode: "off"
            ))
            store.recordSearch("pending")
        }
        let reopened = LibraryStore(directory: directory)
        #expect(reopened.snapshot().searches == ["pending"])
    }

    private func temporaryFolder() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func replacementBackup() throws -> Data {
        let song = Song(videoId: "restored-song", title: "Restored", artist: "Artist")
        var document = LibraryStore.Document()
        document.liked = [song]
        document.playlists = [LocalPlaylist(
            id: "restored-playlist", name: "Restored playlist", songs: [song], createdAt: Date(timeIntervalSince1970: 0)
        )]
        return try JSONEncoder().encode(document)
    }

    private func withBlockedDirectory(_ directory: URL, body: (URL) throws -> Void) throws {
        let manager = FileManager.default
        let preserved = directory.appendingPathExtension("preserved")
        try manager.moveItem(at: directory, to: preserved)
        defer {
            try? manager.removeItem(at: directory)
            try? manager.moveItem(at: preserved, to: directory)
        }
        // A regular file in place of the parent forces writes to fail even as root.
        let blocker = URL(fileURLWithPath: directory.path, isDirectory: false)
        try Data([0]).write(to: blocker)
        try body(preserved)
    }
}
