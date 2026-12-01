import Foundation
import OpenTuneCore
import os
import UIKit

@MainActor
final class AutomaticDownloadIndex: ObservableObject {
    @Published fileprivate(set) var ids: Set<String> = []
}

struct IntelligentDownloadStatus: Equatable {
    var waitReason: IntelligentDownloadWaitReason?
    var lastRunAt: Date?
    var automaticBytes: Int64 = 0
    var automaticCount = 0
    var isEvaluating = false
}

@MainActor
final class IntelligentDownloadCoordinator: ObservableObject {
    static let shared = IntelligentDownloadCoordinator()
    static let batchTitle = "Intelligent Downloads"
    static let evaluationKey = "intelligent-downloads.evaluate"

    nonisolated static let automaticGate: DownloadManager.AutomaticGate = { job, expectedBytes in
        await IntelligentDownloadCoordinator.shared.gateDecision(for: job, expectedBytes: expectedBytes)
    }

    @Published private(set) var preferences = IntelligentDownloadPreferences()
    @Published private(set) var isLoaded = false
    @Published private(set) var entries: [IntelligentDownloadLedgerEntry] = []
    @Published private(set) var status = IntelligentDownloadStatus()

    let index = AutomaticDownloadIndex()

    private weak var library: Library?
    private let store = IntelligentDownloadLedgerStore.shared
    private var loadTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var networkTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var network = NetworkStatus()
    private var isEvaluating = false
    private var needsReevaluation = false

    private init() {}

    func start(library: Library) {
        guard self.library == nil else { return }
        self.library = library
        OfflineMixStore.shared.attach(library: library)

        eventTask = Task { [weak self] in
            for await event in ListeningEventBus.shared.events() {
                guard let self else { return }
                self.handle(event)
            }
        }
        networkTask = Task { [weak self] in
            for await status in await NetworkMonitor.shared.updates() {
                guard let self else { return }
                self.network = status
                self.conditionsChanged()
            }
        }

        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            .NSProcessInfoPowerStateDidChange,
            ProcessInfo.thermalStateDidChangeNotification,
            UIDevice.batteryStateDidChangeNotification,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { @Sendable _ in
                MainActor.assumeIsolated {
                    IntelligentDownloadCoordinator.shared.conditionsChanged()
                }
            })
        }

        Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !library.downloads.isEmpty || !library.importedTracks.isEmpty {
                OfflineMixStore.shared.activate()
            }
            try? await Task.sleep(for: .seconds(5))
            guard let self else { return }
            await self.loadIfNeeded()
            self.scheduleEvaluation(after: .seconds(4))
        }
    }

    func handleAppBackground() {
        let store = self.store
        Task { await store.flush() }
    }

    func loadIfNeeded() async {
        if isLoaded { return }
        if let loadTask {
            await loadTask.value
            return
        }
        let store = self.store
        let task = Task { [weak self] in
            let preferences = await store.preferences()
            let ledger = await store.ledger()
            guard let self else { return }
            self.preferences = preferences
            self.publish(ledger)
            self.isLoaded = true
            self.updateBatteryMonitoring()
            self.refreshWaitReason()
        }
        loadTask = task
        await task.value
        loadTask = nil
    }

    func update(_ mutate: (inout IntelligentDownloadPreferences) -> Void) {
        guard isLoaded else { return }
        var next = preferences
        mutate(&next)
        next.sourceOrder = IntelligentDownloadPreferences.normalized(next.sourceOrder)
        guard next != preferences else { return }
        let previous = preferences
        preferences = next
        updateBatteryMonitoring()
        let store = self.store
        let manager = library?.downloadManager
        let raisedLimit = next.storageLimitBytes > previous.storageLimitBytes
        let turnedOff = previous.isEnabled && !next.isEnabled
        Task { [weak self] in
            await store.setPreferences(next)
            if turnedOff {
                await manager?.discardPendingAutomatic()
                await DownloadProgressObserver.shared.reload()
            }
            if raisedLimit {
                await manager?.clearSkippedAutomatic(storageOnly: true)
                let ledger = await store.update { $0.forgetRemovals(reason: .overLimit) }
                self?.publish(ledger)
            }
            guard let self else { return }
            self.conditionsChanged()
        }
    }

    func setPaused(_ paused: Bool) {
        guard isLoaded, preferences.isPaused != paused else { return }
        preferences.isPaused = paused
        let next = preferences
        let store = self.store
        let manager = library?.downloadManager
        refreshWaitReason()
        Task { [weak self] in
            await store.setPreferences(next)
            if paused {
                await manager?.pauseAutomatic()
            } else {
                await manager?.resumeAutomatic(includingUserPaused: true)
                self?.scheduleEvaluation(after: .seconds(1))
            }
        }
    }

    func retryFailed() {
        guard let manager = library?.downloadManager else { return }
        Task { await manager.retryFailedAutomatic() }
    }

    func checkNow() {
        scheduleEvaluation(after: .milliseconds(200))
    }

    func keep(_ videoIds: [String]) {
        guard !videoIds.isEmpty else { return }
        noteManualDownloads(videoIds)
    }

    func remove(_ videoIds: [String]) {
        guard let library, !videoIds.isEmpty else { return }
        let store = self.store
        let now = Date()
        Task { [weak self] in
            let owned = await store.ledger().ownedIds
            let targets = videoIds.filter(owned.contains)
            guard !targets.isEmpty else { return }
            let ledger = await store.update { $0.markRemoved(targets, reason: .user, at: now) }
            self?.publish(ledger)
            library.removeAutomaticDownloads(targets)
        }
    }

    func removeAllAutomatic() {
        guard let library else { return }
        let store = self.store
        let manager = library.downloadManager
        let now = Date()
        Task { [weak self] in
            await manager.discardPendingAutomatic()
            let targets = await store.ledger().completedEntries.map(\.videoId)
            let ledger = await store.update { $0.markRemoved(targets, reason: .user, at: now) }
            self?.publish(ledger)
            if !targets.isEmpty { library.removeAutomaticDownloads(targets) }
            await DownloadProgressObserver.shared.reload()
        }
    }

    func noteManualDownloads(_ videoIds: [String]) {
        guard !videoIds.isEmpty else { return }
        let ids = Set(videoIds)
        let store = self.store
        library?.intelligenceStore.keepDownloads(ids)
        let manager = library?.downloadManager
        Task { [weak self] in
            await manager?.promoteToManual(ids)
            let before = await store.ledger()
            guard ids.contains(where: { before.entries[$0] != nil }) else { return }
            let ledger = await store.update { $0.promoteToManual(ids) }
            self?.publish(ledger)
        }
    }

    func noteRemovedDownloads(_ videoIds: [String]) {
        guard !videoIds.isEmpty, !index.ids.isDisjoint(with: videoIds) || !isLoaded else { return }
        let store = self.store
        let now = Date()
        Task { [weak self] in
            let ledger = await store.update { $0.markRemoved(videoIds, reason: .user, at: now) }
            self?.publish(ledger)
        }
    }

    func noteTerminal(_ job: DownloadJob) {
        guard job.isAutomatic || index.ids.contains(job.videoId) else { return }
        let store = self.store
        let now = Date()
        Task { [weak self] in
            if job.state == .completed, job.isAutomatic {
                let ledger = await store.update { $0.markCompleted(job.videoId, bytes: job.bytesWritten, at: now) }
                self?.publish(ledger)
            }
            self?.scheduleEvaluation(after: .seconds(2))
        }
    }

    private func handle(_ event: ListeningEvent) {
        switch event {
        case let .session(session):
            guard session.countsAsPlay else { return }
            let store = self.store
            let videoId = session.song.videoId
            let playedAt = session.endedAt
            Task { [weak self] in
                let before = await store.ledger()
                guard before.entries[videoId] != nil else { return }
                let ledger = await store.update { $0.markPlayed(videoId, at: playedAt) }
                self?.publish(ledger)
            }
            if isLoaded, preferences.isEnabled { scheduleEvaluation(after: .seconds(30)) }
        case .likeChanged:
            if isLoaded, preferences.isEnabled { scheduleEvaluation(after: .seconds(30)) }
        case .historyCleared:
            break
        }
    }

    private func conditionsChanged() {
        guard isLoaded else { return }
        let reason = refreshWaitReason()
        guard preferences.isEnabled else { return }
        if let manager = library?.downloadManager {
            if reason == nil {
                Task { await manager.resumeAutomatic(includingUserPaused: false) }
            } else if !preferences.isPaused {
                Task { await manager.pauseAutomatic(byUser: false) }
            }
        }
        scheduleEvaluation(after: .seconds(3))
    }

    private func updateBatteryMonitoring() {
        let wanted = preferences.isEnabled
        if UIDevice.current.isBatteryMonitoringEnabled != wanted {
            UIDevice.current.isBatteryMonitoringEnabled = wanted
        }
    }

    private func currentConditions() -> IntelligentDownloadConditions {
        let battery = UIDevice.current.batteryState
        let free = (try? OpenTuneCacheLocations.authoritativeRoot
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        return IntelligentDownloadConditions(
            isOnline: network.isConnected,
            isWiFi: network.isWiFi || network.connectionType == .wired,
            isCharging: battery == .charging || battery == .full,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            isThermallyConstrained: ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue,
            freeDiskBytes: free
        )
    }

    @discardableResult
    private func refreshWaitReason(storageLimited: Bool? = nil) -> IntelligentDownloadWaitReason? {
        let gate = IntelligentDownloadPlanner.shouldRunNow(preferences: preferences, conditions: currentConditions())
        let limited = storageLimited ?? (status.waitReason == .storageLimitReached)
        let shown = gate ?? (limited ? .storageLimitReached : nil)
        if status.waitReason != shown { status.waitReason = shown }
        return gate
    }

    private func publish(_ ledger: IntelligentDownloadLedger) {
        let owned = ledger.ownedIds
        if index.ids != owned { index.ids = owned }
        let completed = ledger.completedEntries.sorted {
            ($0.completedAt ?? $0.queuedAt) != ($1.completedAt ?? $1.queuedAt)
                ? ($0.completedAt ?? $0.queuedAt) > ($1.completedAt ?? $1.queuedAt)
                : $0.videoId < $1.videoId
        }
        if entries != completed { entries = completed }
        var next = status
        next.automaticBytes = ledger.ownedBytes
        next.automaticCount = completed.count
        next.lastRunAt = ledger.lastRunAt
        if status != next { status = next }
    }

    private func gateDecision(for job: DownloadJob, expectedBytes: Int64?) async -> DownloadManager.AutomaticGateDecision {
        await loadIfNeeded()
        network = await NetworkMonitor.shared.status
        if let reason = refreshWaitReason() {
            switch reason {
            case .disabled:
                return .skip(reason: "Intelligent Downloads is off.", category: nil)
            case .waitingForWiFi:
                return .wait(reason: reason.title, category: .wifiRequired)
            case .offline:
                return .wait(reason: reason.title, category: .networkUnavailable)
            default:
                return .wait(reason: reason.title, category: nil)
            }
        }
        guard let expectedBytes else { return .proceed }
        guard let library else { return .wait(reason: "Waiting for library.", category: nil) }
        let used = library.intelligenceStore.downloads.reduce(Int64(0)) { total, record in
            total + (record.origin == .automatic ? record.bytes : 0)
        }
        guard IntelligentDownloadPlanner.fitsBudget(
            expectedBytes: expectedBytes,
            usedBytes: used,
            limitBytes: preferences.storageLimitBytes
        ) else {
            refreshWaitReason(storageLimited: true)
            return .skip(reason: IntelligentDownloadWaitReason.storageLimitReached.title, category: .insufficientStorage)
        }
        return .proceed
    }

    private func scheduleEvaluation(after delay: Duration) {
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await BackgroundWorkCoordinator.shared.schedule(
                key: Self.evaluationKey,
                lane: .downloads,
                priority: .backgroundRefresh
            ) {
                await IntelligentDownloadCoordinator.shared.evaluate()
            }
        }
    }

    private func evaluate() async {
        await loadIfNeeded()
        guard let library, preferences.isEnabled else {
            refreshWaitReason(storageLimited: false)
            return
        }
        guard !isEvaluating else {
            needsReevaluation = true
            return
        }
        isEvaluating = true
        status.isEvaluating = true
        defer {
            isEvaluating = false
            status.isEvaluating = false
            if needsReevaluation {
                needsReevaluation = false
                scheduleEvaluation(after: .seconds(5))
            }
        }

        network = await NetworkMonitor.shared.status
        let gate = refreshWaitReason()
        let preferences = self.preferences
        let now = Date()
        let liked = library.liked
        let playlists = library.playlists
        let librarySongs = library.allLibrarySongs
        let mixSongs = preferences.enabledSources.contains(.personalizedMixes)
            ? library.intelligentMixes.flatMap(\.songs)
            : []
        let downloads = library.downloads
        let playCounts = library.playCounts
        let likedIds = library.likedIds
        let libraryStore = library.intelligenceStore
        let ledgerStore = store
        let jobs = await library.downloadManager.jobs()
        var protectedIds = Set<String>()
        if let playing = AppPlaybackBridge.shared.player?.current?.videoId { protectedIds.insert(playing) }
        let protected = protectedIds

        let result = await Task.detached(priority: .utility) { () -> (plan: IntelligentDownloadPlan, ledger: IntelligentDownloadLedger) in
            let memory = await MusicMemoryStore.shared.snapshot()
            var downloadBytes: [String: Int64] = [:]
            downloadBytes.reserveCapacity(downloads.count)
            for item in downloads { downloadBytes[item.song.videoId] = item.bytes }

            var pendingIds = Set<String>()
            var blockedIds = Set<String>()
            var failedAutomatic = Set<String>()
            var manualIds = Set(downloads.filter { $0.origin != .automatic }.map(\.id))
            var pendingAutomatic = 0
            for job in jobs {
                if job.state.isActiveOrQueued || job.state == .paused {
                    pendingIds.insert(job.videoId)
                    if job.isAutomatic { pendingAutomatic += 1 }
                }
                if job.state == .failed {
                    blockedIds.insert(job.videoId)
                    if job.isAutomatic { failedAutomatic.insert(job.videoId) }
                }
                if job.state == .cancelled, job.isAutomatic { blockedIds.insert(job.videoId) }
                if !job.isAutomatic, job.state != .cancelled { manualIds.insert(job.videoId) }
            }
            let pending = pendingIds
            let failed = failedAutomatic
            let manual = manualIds
            let bytes = downloadBytes

            let ledger = await ledgerStore.update { ledger in
                let entries = ledger.entries
                let promoted = manual.filter { entries[$0]?.isOwned == true }
                ledger.promoteToManual(promoted)
                ledger.reconcile(downloads: bytes, pendingIds: pending, failedIds: failed, now: now)
                ledger.pruneTombstones(now: now)
            }

            let candidates = gate == nil
                ? IntelligentDownloadPlanner.candidates(
                    preferences: preferences,
                    library: IntelligentDownloadLibrary(
                        liked: liked,
                        playlists: playlists,
                        history: libraryStore.history,
                        librarySongs: librarySongs,
                        mixSongs: mixSongs
                    ),
                    memory: memory,
                    now: now
                )
                : [:]

            var values: [String: Double] = [:]
            for entry in ledger.completedEntries {
                values[entry.videoId] = IntelligentDownloadPlanner.value(
                    plays: max(playCounts[entry.videoId] ?? 0, memory.isEnabled ? (memory.tracks[entry.videoId]?.plays ?? 0) : 0),
                    isLiked: likedIds.contains(entry.videoId),
                    preference: memory.isEnabled ? memory.preference(for: entry.song, now: now) : 0.5,
                    lastActivity: entry.lastActivityAt,
                    now: now
                )
            }

            let plan = IntelligentDownloadPlanner.plan(
                preferences: preferences,
                candidates: candidates,
                downloadedIds: Set(bytes.keys),
                pendingIds: pending,
                pendingAutomaticCount: pendingAutomatic,
                blockedIds: blockedIds,
                ledger: ledger,
                averageTrackBytes: IntelligentDownloadPlanner.averageTrackBytes(bytes.values),
                values: values,
                protectedIds: protected,
                now: now
            )
            return (plan, ledger)
        }.value

        guard self.preferences == preferences, !preferences.isPaused else { return }
        let plan = result.plan
        let enqueue = gate == nil && !self.preferences.isPaused ? plan.enqueue : []
        let evictions = plan.evictions
        let ledger = await store.update { ledger in
            for eviction in evictions {
                ledger.markRemoved([eviction.videoId], reason: eviction.reason, at: now)
            }
            for item in enqueue {
                ledger.recordQueued(item.song, source: item.source, at: now)
            }
            ledger.lastRunAt = now
        }
        publish(ledger)
        if !evictions.isEmpty {
            library.removeAutomaticDownloads(evictions.map(\.videoId))
            OpenTuneLog.downloads.info("Intelligent Downloads removed \(evictions.count, privacy: .public) unused automatic downloads")
        }
        if !enqueue.isEmpty {
            library.downloadAll(enqueue.map(\.song), batchTitle: Self.batchTitle, origin: .automatic)
        }
        refreshWaitReason(storageLimited: plan.isStorageLimited)
    }
}
