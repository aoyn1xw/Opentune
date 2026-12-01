import Foundation
import OpenTuneCore
import UIKit

#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

@MainActor
enum IntelligenceBootstrap {
    nonisolated static let refreshTaskIdentifier = "com.opentune.intelligence.refresh"

    private static var started = false

    static func start(library: Library, player: Player) {
        guard !started else { return }
        started = true
        MusicMemoryManager.shared.start()
        IntelligentShuffleController.shared.attach(player: player)
        RediscoverStore.shared.attach(library: library)
        MoodStationManager.shared.attach(library: library, player: player)
        DJSession.shared.attach(library: library, player: player)
        GlobalCacheManager.shared.register(IntelligenceFeatureCache.shared)
        registerBackgroundRefresh()
        let store = library.intelligenceStore
        Task(priority: .background) {
            try? await Task.sleep(for: .seconds(6))
            await BackgroundWorkCoordinator.shared.run(lane: .intelligence, priority: .maintenance) {
                guard !Task.isCancelled else { return }
                await MusicMemoryStore.shared.migrateIfNeeded(from: store)
            }
            guard !Task.isCancelled else { return }
            await RediscoverStore.shared.refreshAndWait()
        }
    }

    static func handleAppBackground() {
        let background = UIApplication.shared.beginBackgroundTask(withName: "intelligence.flush")
        Task {
            await MusicMemoryStore.shared.flush()
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        }
        scheduleBackgroundRefresh()
    }

    static func refreshCaches() async {
        await RediscoverStore.shared.refreshAndWait()
        await MoodStationManager.shared.refreshPools()
        await IntelligenceFeatureCache.shared.pruneCache()
        await MusicMemoryStore.shared.flush()
    }

    private nonisolated static func registerBackgroundRefresh() {
        #if canImport(BackgroundTasks)
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshTaskIdentifier, using: nil) { task in
            let box = RefreshTaskBox(task)
            let work = Task { @MainActor in
                await refreshCaches()
                box.complete(!Task.isCancelled)
                scheduleBackgroundRefresh()
            }
            task.expirationHandler = {
                work.cancel()
                box.complete(false)
            }
        }
        #endif
    }

    nonisolated static func scheduleBackgroundRefresh() {
        #if canImport(BackgroundTasks)
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let request = BGProcessingTaskRequest(identifier: refreshTaskIdentifier)
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3_600)
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }
}

#if canImport(BackgroundTasks)
private final class RefreshTaskBox: @unchecked Sendable {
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
#endif
