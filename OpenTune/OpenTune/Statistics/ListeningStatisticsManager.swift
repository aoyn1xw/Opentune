import OpenTuneCore
import SwiftUI
import UIKit

@MainActor
final class ListeningStatisticsManager: ObservableObject {
    static let shared = ListeningStatisticsManager()
    nonisolated static let trackingStartKey = "statistics.liveTrackingStartedAt"

    @Published private(set) var revision = 0

    nonisolated let store = ListeningStatisticsStore.shared

    private weak var library: Library?
    private var listener: Task<Void, Never>?
    private var publishTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    private var migrationTask: Task<Void, Never>?
    private var memoryObserver: NSObjectProtocol?
    private var started = false

    private init() {}

    var isRecordingHistory: Bool { library?.isRecordingHistory ?? true }

    func start(library: Library) {
        guard !started else { return }
        started = true
        self.library = library
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.trackingStartKey) == nil {
            defaults.set(Date().timeIntervalSince1970, forKey: Self.trackingStartKey)
        }
        GlobalCacheManager.shared.register(ListeningStatisticsCache.shared)
        let events = ListeningEventBus.shared.events()
        let store = store
        listener = Task.detached(priority: .utility) { [weak self] in
            for await event in events {
                switch event {
                case let .session(session):
                    let outcome = await store.record(session)
                    if outcome == .recorded || outcome == .merged { await self?.noteChange() }
                case .historyCleared:
                    await store.clear()
                    await self?.noteChange()
                case .likeChanged:
                    break
                }
            }
        }
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { @Sendable _ in
            Task.detached(priority: .utility) { await store.purgeMemory() }
        }
        let legacy = library.intelligenceStore
        Task(priority: .background) { [weak self] in
            await BackgroundWorkCoordinator.shared.schedule(
                key: "statistics.prepare", lane: .maintenance, priority: .maintenance
            ) { [weak self] in
                await Self.migrate(from: legacy, into: store)
                await self?.noteChange()
            }
        }
    }

    private nonisolated static func migrate(from legacy: LibraryStore, into store: ListeningStatisticsStore) async {
        guard !(await store.hasCompletedMigration()) else { return }
        let stamp = UserDefaults.standard.double(forKey: trackingStartKey)
        let cutoff = stamp > 0 ? Date(timeIntervalSince1970: stamp) : Date()
        _ = await store.importLegacyHistory(legacy.history, before: cutoff)
    }

    func prepareForDisplay() async {
        guard let legacy = library?.intelligenceStore else { return }
        if let migrationTask {
            await migrationTask.value
            return
        }
        let store = store
        let task = Task.detached(priority: .userInitiated) { await Self.migrate(from: legacy, into: store) }
        migrationTask = task
        await task.value
    }

    private func noteChange() {
        scheduleFlush()
        guard publishTask == nil else { return }
        publishTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self else { return }
            self.publishTask = nil
            self.revision &+= 1
        }
    }

    private func scheduleFlush() {
        flushTask?.cancel()
        let store = store
        flushTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            await store.flush()
        }
    }

    func flush() {
        flushTask?.cancel()
        flushTask = nil
        let store = store
        let application = UIApplication.shared
        let token = BackgroundTaskToken()
        token.identifier = application.beginBackgroundTask(withName: "statistics.flush") {
            MainActor.assumeIsolated { token.end(application) }
        }
        Task.detached(priority: .utility) {
            await store.flush()
            await MainActor.run { token.end(application) }
        }
    }
}

@MainActor
private final class BackgroundTaskToken {
    var identifier = UIBackgroundTaskIdentifier.invalid

    func end(_ application: UIApplication) {
        guard identifier != .invalid else { return }
        application.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
