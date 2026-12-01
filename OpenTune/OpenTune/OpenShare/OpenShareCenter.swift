import BackgroundTasks
import Foundation
import OpenShare
import OpenTuneCore
import SwiftUI

enum OpenShareEntry {
    static let title = "Transfer Playlists with Open Share"
    static let symbol = "arrow.left.arrow.right"
}

private final class OpenShareBackgroundTaskBox: @unchecked Sendable {
    private let task: BGTask
    private let lock = NSLock()
    private var finished = false

    init(_ task: BGTask) { self.task = task }

    func complete(_ success: Bool) {
        let first = lock.withLock {
            defer { finished = true }
            return !finished
        }
        if first { task.setTaskCompleted(success: success) }
    }
}

struct OpenShareTemporaryFilesCache: FeatureCacheParticipant {
    let storage: OpenShareStorage
    let cacheID = "openshare.temporary"
    let cacheDisplayName = "Open Share Temporary Files"

    func cacheMetrics() async -> FeatureCacheMetrics {
        let usage = storage.temporaryUsage()
        return FeatureCacheMetrics(id: cacheID, displayName: cacheDisplayName, diskBytes: usage.bytes, diskEntries: usage.files)
    }

    func purgeCacheMemory() async {}

    func clearCache() async {
        storage.removeTemporaryFiles()
    }

    func pruneCache() async {
        FeatureCacheDirectory.prune(storage.temporaryDirectory, maxBytes: 64 * 1024 * 1024, maxAge: 24 * 3600)
    }
}

@MainActor
final class OpenShareCenter: ObservableObject {
    struct Presentation: Identifiable {
        let id = UUID()
        let source: OpenShareTransferSource
    }

    @Published var presentation: Presentation?
    @Published private(set) var interruptedCount = 0

    nonisolated static let backgroundSyncTaskIdentifier = "com.opentune.openshare.sync"
    private nonisolated static let backgroundSyncBudget: TimeInterval = 150

    let configuration: OpenShareConfiguration
    private let library: Library

    init(library: Library) {
        self.library = library
        let providers: [any OpenShareProvider] = [SpotifyEmbedProvider(), AppleMusicPageProvider()]
        configuration = OpenShareConfiguration(
            destination: OpenTuneDestinationAdapter(library: library),
            providers: providers,
            accent: Color(uiColor: UIColor { _ in AppTheme.currentPreset.uiColor }),
            onCompletion: { [weak library] result in
                guard result.destinationPlaylistID != nil, let library else { return }
                SpotlightIndexer.shared.indexLibrary(library)
            },
            onOpenPlaylist: { playlistID in
                NotificationCenter.default.post(name: .openTuneOpenPlaylist, object: nil, userInfo: ["playlistId": playlistID])
            }
        )
        GlobalCacheManager.shared.register(OpenShareTemporaryFilesCache(storage: configuration.storage))
        Self.registerBackgroundSync(configuration)
    }

    private nonisolated static func registerBackgroundSync(_ configuration: OpenShareConfiguration) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: backgroundSyncTaskIdentifier, using: nil) { @Sendable task in
            let box = OpenShareBackgroundTaskBox(task)
            let work = Task.detached(priority: .utility) {
                await Self.submitNextBackgroundSync(configuration)
                let conditions = await BackgroundWorkCoordinator.shared.currentConditions()
                guard !conditions.shouldThrottleBackgroundWork, !conditions.isPlaybackStarting else {
                    box.complete(false)
                    return
                }
                let deadline = Date().addingTimeInterval(backgroundSyncBudget)
                await BackgroundWorkCoordinator.shared.run(lane: .transfers, priority: .backgroundRefresh) {
                    _ = await configuration.client.runBackgroundSync(
                        in: configuration.destination, deadline: deadline, options: configuration.options,
                        isCancelled: {
                            ProcessInfo.processInfo.isLowPowerModeEnabled
                                || ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
                        }
                    )
                }
                box.complete(!Task.isCancelled)
            }
            task.expirationHandler = { @Sendable in
                work.cancel()
                box.complete(false)
            }
        }
    }

    func scheduleBackgroundSync() {
        let configuration = configuration
        Task.detached(priority: .utility) { await Self.submitNextBackgroundSync(configuration) }
    }

    private nonisolated static func submitNextBackgroundSync(_ configuration: OpenShareConfiguration) async {
        guard await configuration.client.hasBackgroundSyncWork(for: configuration.destination) else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: backgroundSyncTaskIdentifier)
            return
        }
        let request = BGProcessingTaskRequest(identifier: backgroundSyncTaskIdentifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    func present(_ source: OpenShareTransferSource = .none) {
        presentation = Presentation(source: source)
    }

    @discardableResult
    func open(file url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let directory = configuration.storage.temporaryDirectory
        let ext = url.pathExtension.isEmpty ? OpenShareDocument.fileExtension : url.pathExtension
        let local = directory.appendingPathComponent("\(UUID().uuidString).\(ext)")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: local)
            present(.file(local))
            return true
        } catch {
            present(.file(url))
            return false
        }
    }

    nonisolated static func handles(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == OpenShareDocument.fileExtension
    }

    func launch() async {
        let identity = configuration.destination.identity
        interruptedCount = await configuration.client.resumableTransfers().filter { $0.destination == identity }.count
    }
}
