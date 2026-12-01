import Foundation

public struct OpenShareStorage: Hashable, Sendable {
    public var rootDirectory: URL

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    public static var applicationSupport: OpenShareStorage {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return OpenShareStorage(rootDirectory: base.appendingPathComponent("OpenShare", isDirectory: true))
    }

    public var documentsDirectory: URL { rootDirectory.appendingPathComponent("Documents", isDirectory: true) }
    public var sessionsDirectory: URL { rootDirectory.appendingPathComponent("Sessions", isDirectory: true) }
    public var historyDirectory: URL { rootDirectory.appendingPathComponent("History", isDirectory: true) }
    public var temporaryDirectory: URL { rootDirectory.appendingPathComponent("Temporary", isDirectory: true) }
    public var syncDirectory: URL { rootDirectory.appendingPathComponent("Sync", isDirectory: true) }
    public var exportDirectory: URL { temporaryDirectory.appendingPathComponent("Export", isDirectory: true) }

    public func prepare() throws {
        for directory in [documentsDirectory, sessionsDirectory, historyDirectory, temporaryDirectory, syncDirectory] {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                throw OpenShareError.storage("Couldn't create \(directory.lastPathComponent).")
            }
        }
    }

    public func removeTemporaryFiles() {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: temporaryDirectory, includingPropertiesForKeys: nil) else { return }
        for file in files { try? manager.removeItem(at: file) }
    }

    public func temporaryUsage() -> (bytes: Int64, files: Int) {
        guard let enumerator = FileManager.default.enumerator(
            at: temporaryDirectory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]
        ) else { return (0, 0) }
        var bytes: Int64 = 0
        var files = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true else { continue }
            bytes += Int64(values.fileSize ?? 0)
            files += 1
        }
        return (bytes, files)
    }

    package func file(named name: String, in directory: URL) -> URL? {
        guard !name.isEmpty, name == (name as NSString).lastPathComponent, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\") else {
            return nil
        }
        return directory.appendingPathComponent(name, isDirectory: false)
    }

    package func documentURL(fileName: String) -> URL? { file(named: fileName, in: documentsDirectory) }
    package func artworkURL(fileName: String) -> URL? { file(named: fileName, in: sessionsDirectory) }
}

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
