import Foundation

/**
 * Where the SDK keeps its files. Everything lives under one root:
 *
 * ```
 * <root>/
 * ├── Documents/   generated .openshare documents, one per transfer
 * ├── Sessions/    transfer checkpoints, journals and user-picked artwork
 * ├── History/     one small record per finished transfer
 * └── Temporary/   working files; emptied when a client starts
 * ```
 */
public struct OpenShareStorage: Hashable, Sendable {
    public var rootDirectory: URL

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    /** `Application Support/OpenShare` in the user domain (inside the app's sandbox container on iOS). */
    public static var applicationSupport: OpenShareStorage {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return OpenShareStorage(rootDirectory: base.appendingPathComponent("OpenShare", isDirectory: true))
    }

    public var documentsDirectory: URL { rootDirectory.appendingPathComponent("Documents", isDirectory: true) }
    public var sessionsDirectory: URL { rootDirectory.appendingPathComponent("Sessions", isDirectory: true) }
    public var historyDirectory: URL { rootDirectory.appendingPathComponent("History", isDirectory: true) }
    public var temporaryDirectory: URL { rootDirectory.appendingPathComponent("Temporary", isDirectory: true) }

    /** Creates the directories that don't exist yet. */
    public func prepare() throws {
        for directory in [documentsDirectory, sessionsDirectory, historyDirectory, temporaryDirectory] {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                throw OpenShareError.storage("Couldn't create \(directory.lastPathComponent).")
            }
        }
    }

    /** Deletes everything in `Temporary/`. */
    public func removeTemporaryFiles() {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: temporaryDirectory, includingPropertiesForKeys: nil) else { return }
        for file in files { try? manager.removeItem(at: file) }
    }

    /** A file inside [directory] named by an SDK-generated identifier; anything that could escape the directory is refused. */
    package func file(named name: String, in directory: URL) -> URL? {
        guard !name.isEmpty, name == (name as NSString).lastPathComponent, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\") else {
            return nil
        }
        return directory.appendingPathComponent(name, isDirectory: false)
    }

    package func documentURL(fileName: String) -> URL? { file(named: fileName, in: documentsDirectory) }
    package func artworkURL(fileName: String) -> URL? { file(named: fileName, in: sessionsDirectory) }
}

/** A finished transfer as listed in history: small, so a long history loads quickly. */
public struct OpenShareHistoryEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var completedAt: Date
    public var outcome: OpenShareTransferOutcome
    public var sourceProvider: OpenShareProviderID
    public var sourceURL: URL?
    public var playlistName: String?
    public var destinationPlaylistID: String?
    public var totalTracks: Int
    public var transferredTracks: Int
    public var failedTracks: Int
    public var skippedTracks: Int
    /** True while the generated document is still in SDK storage. */
    public var hasDocument: Bool
    public var failureMessage: String?

    package init(result: OpenShareTransferResult) {
        id = result.transferID
        completedAt = result.completedAt
        outcome = result.outcome
        sourceProvider = result.sourceProvider
        sourceURL = result.sourceURL
        playlistName = result.destinationPlaylistName
        destinationPlaylistID = result.destinationPlaylistID
        totalTracks = result.totalTracks
        transferredTracks = result.transferredTracks.count
        failedTracks = result.failedTracks.count
        skippedTracks = result.skippedTrackCount
        hasDocument = result.documentURL != nil
        failureMessage = result.failureMessage
    }
}
