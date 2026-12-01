import Foundation
#if canImport(BackgroundTasks) && !os(macOS)
@preconcurrency import BackgroundTasks
#endif
#if canImport(UIKit)
import UIKit
#endif

public struct DownloadScheduler: Sendable {
    public static func selectNextQueuedJob(from jobs: [DownloadJob], excluding runningIDs: Set<String>) -> DownloadJob? {
        jobs
            .filter { $0.state == .queued && !runningIDs.contains($0.videoId) }
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                return lhs.createdAt < rhs.createdAt
            }
            .first
    }

    public static func effectiveConcurrency(base: Int, conditions: BackgroundSystemConditions) -> Int {
        if conditions.isMemoryPressured { return 0 }
        if conditions.shouldThrottleBackgroundWork || conditions.isPlaybackStarting {
            return 1
        }
        return max(1, base)
    }
}

public actor DownloadManager {
    public static let backgroundTaskIdentifier = "com.opentune.downloads.refresh"
    public static let defaultMaxConcurrentJobs = 2
    public static let maxAttemptsPerJob = 3
    public static let diskSpaceReserveBytes: Int64 = 16 << 20
    public static let minimumFreeSpaceBytes: Int64 = 50 << 20
    public static let finishedJobRetention: TimeInterval = 30 * 24 * 3600
    public static let finishedJobLimit = 200

    public struct Counts: Sendable, Equatable {
        public var queued = 0
        public var active = 0
        public var completed = 0
        public var failed = 0
        public var cancelled = 0
        public var paused = 0
        public var total: Int { queued + active + completed + failed + cancelled + paused }

        public init(
            queued: Int = 0,
            active: Int = 0,
            completed: Int = 0,
            failed: Int = 0,
            cancelled: Int = 0,
            paused: Int = 0
        ) {
            self.queued = queued
            self.active = active
            self.completed = completed
            self.failed = failed
            self.cancelled = cancelled
            self.paused = paused
        }
    }

    public static let automaticBatchId = "intelligent-downloads"

    public enum AutomaticGateDecision: Sendable, Equatable {
        case proceed
        case wait(reason: String, category: DownloadFailureCategory?)
        case skip(reason: String, category: DownloadFailureCategory?)
    }

    public typealias AutomaticGate = @Sendable (_ job: DownloadJob, _ expectedBytes: Int64?) async -> AutomaticGateDecision

    public nonisolated var events: AsyncStream<DownloadJob> {
        eventStream()
    }

    private let store: LibraryStore
    private let jobStore: DownloadStore
    private let session: URLSession
    private var subscribers: [UUID: AsyncStream<DownloadJob>.Continuation] = [:]
    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var cancellationBoxes: [String: SongDownloader.Cancellation] = [:]
    private var networkWatchTask: Task<Void, Never>?
    private var resumed = false
    private var backgroundRefreshScheduled = false
    private var automaticGate: AutomaticGate?
    public var maxConcurrentJobs = defaultMaxConcurrentJobs

    #if canImport(UIKit)
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif

    private static let instancesQueue = DispatchQueue(label: "opentune.downloadmanager.instances")
    private nonisolated(unsafe) static var instances: [String: DownloadManager] = [:]
    private nonisolated(unsafe) static weak var primaryStore: LibraryStore?

    public static func registerPrimaryStore(_ store: LibraryStore) {
        instancesQueue.sync {
            primaryStore = store
        }
    }

    public static func instance(for store: LibraryStore, session: URLSession = OpenTuneNetwork.mediaSession) -> DownloadManager {
        instancesQueue.sync {
            if primaryStore == nil {
                primaryStore = store
            }
            let key = store.directory.standardizedFileURL.path
            if let existing = instances[key] { return existing }
            let manager = DownloadManager(store: store, session: session)
            instances[key] = manager
            return manager
        }
    }

    public static func primaryInstance() -> DownloadManager? {
        instancesQueue.sync {
            guard let store = primaryStore else { return nil }
            let key = store.directory.standardizedFileURL.path
            if let existing = instances[key] { return existing }
            let manager = DownloadManager(store: store)
            instances[key] = manager
            return manager
        }
    }

    public static func defaultDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune", isDirectory: true)
    }

    public init(store: LibraryStore, session: URLSession = OpenTuneNetwork.mediaSession) {
        self.store = store
        self.session = session
        self.jobStore = DownloadStore(directory: store.directory)
    }

    public nonisolated func eventStream() -> AsyncStream<DownloadJob> {
        let id = UUID()
        return AsyncStream { continuation in
            Task { await self.addSubscriber(id: id, continuation: continuation) }
            continuation.onTermination = { _ in
                Task { await self.removeSubscriber(id: id) }
            }
        }
    }

    private func addSubscriber(id: UUID, continuation: AsyncStream<DownloadJob>.Continuation) {
        subscribers[id] = continuation
    }

    private func removeSubscriber(id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    public func start() async {
        startNetworkObserverIfNeeded()
        await resumeOnLaunch()
        await pump()
    }

    private func startNetworkObserverIfNeeded() {
        guard networkWatchTask == nil else { return }
        networkWatchTask = Task { [weak self] in
            for await status in await NetworkMonitor.shared.updates() {
                guard !Task.isCancelled, let self else { return }
                if status.isConnected {
                    await self.wakeConnectivityPausedJobs(isWiFi: status.isWiFi)
                }
            }
        }
    }

    private func wakeConnectivityPausedJobs(isWiFi: Bool) async {
        let wifiOnly = UserDefaults.standard.bool(forKey: "downloads.wifiOnly")
        if wifiOnly && !isWiFi { return }
        let waiting = await jobStore.all().filter { $0.state == .paused && !$0.pausedByUser }
        guard !waiting.isEmpty else { return }
        var updated: [DownloadJob] = []
        let now = Date()
        for var job in waiting {
            job.state = .queued
            job.lastError = nil
            job.failureCategory = nil
            job.updatedAt = now
            updated.append(job)
        }
        await jobStore.upsertAll(updated)
        for job in updated { emit(job) }
        await pump()
    }

    public func resumeOnLaunch() async {
        guard !resumed else { return }
        resumed = true
        let initialJobs = await jobStore.all()
        let cutoff = Date().addingTimeInterval(-Self.finishedJobRetention)
        await jobStore.removeAll { ($0.state == .completed || $0.state == .cancelled) && $0.updatedAt < cutoff }

        let finished = await jobStore.all()
            .filter { $0.state == .completed || $0.state == .cancelled }
            .sorted { $0.updatedAt > $1.updatedAt }
        if finished.count > Self.finishedJobLimit {
            let overflowIDs = Set(finished.dropFirst(Self.finishedJobLimit).map(\.videoId))
            await jobStore.remove(ids: overflowIDs)
        }

        var reconciled: [DownloadJob] = []
        let now = Date()
        for var job in initialJobs {
            if job.state == .completed && store.downloadedFile(job.videoId) == nil {
                continue
            }
            if [.resolving, .downloading, .verifying].contains(job.state), activeTasks[job.videoId] == nil {
                job.state = .queued
                job.lastError = "Interrupted — resuming."
                job.updatedAt = now
                reconciled.append(job)
            } else if job.state == .paused && !job.pausedByUser {
                job.state = .queued
                job.lastError = nil
                job.failureCategory = nil
                job.updatedAt = now
                reconciled.append(job)
            }
        }
        if !reconciled.isEmpty {
            await jobStore.upsertAll(reconciled)
            for job in reconciled { emit(job) }
        }
        await removeOrphanPartials()
        await pump()
    }

    @discardableResult
    public func enqueue(
        _ song: Song,
        priority: DownloadPriority = .normal,
        batchId: String? = nil,
        batchTitle: String? = nil,
        origin: DownloadOrigin = .manual
    ) async -> DownloadJob? {
        guard let prepared = await prepareEnqueue(song, priority: priority, batchId: batchId, batchTitle: batchTitle, origin: origin) else {
            return nil
        }
        await jobStore.upsert(prepared, immediate: true)
        emit(prepared)
        await start()
        return prepared
    }

    @discardableResult
    public func enqueueAll(
        _ songs: [Song],
        batchTitle: String? = nil,
        priority: DownloadPriority = .normal,
        origin: DownloadOrigin = .manual
    ) async -> Int {
        guard !songs.isEmpty else { return 0 }
        let automatic = origin == .automatic
        let assignedBatchId = automatic
            ? Self.automaticBatchId
            : (songs.count > 1 ? "batch-\(UUID().uuidString.prefix(8).lowercased())" : nil)
        let assignedTitle = (automatic || songs.count > 1) ? (batchTitle ?? "Batch Download") : nil
        var seen = Set<String>()
        var toPersist: [DownloadJob] = []
        toPersist.reserveCapacity(songs.count)

        for song in songs {
            guard !song.videoId.isEmpty, seen.insert(song.videoId).inserted else { continue }
            if let job = await prepareEnqueue(song, priority: priority, batchId: assignedBatchId, batchTitle: assignedTitle, origin: origin) {
                toPersist.append(job)
            }
        }
        guard !toPersist.isEmpty else { return 0 }
        await jobStore.upsertAll(toPersist)
        for job in toPersist {
            emit(job)
        }
        await start()
        return toPersist.count
    }

    private func prepareEnqueue(
        _ song: Song,
        priority: DownloadPriority,
        batchId: String?,
        batchTitle: String?,
        origin: DownloadOrigin
    ) async -> DownloadJob? {
        guard !song.isLocalTrack, !song.videoId.isEmpty else { return nil }
        if store.downloadedFile(song.videoId) != nil {
            return nil
        }
        let now = Date()
        let manual = origin == .manual
        if var existing = await jobStore.job(id: song.videoId) {
            switch existing.state {
            case .queued, .resolving, .downloading, .verifying:
                guard manual else { return nil }
                let promoted = existing.origin != .manual
                guard priority > existing.priority || promoted else { return existing }
                existing.priority = max(existing.priority, priority)
                if promoted {
                    existing.origin = .manual
                    existing.batchId = batchId
                    existing.batchTitle = batchTitle
                }
                existing.updatedAt = now
                return existing
            case .paused:
                guard manual else { return nil }
                let promoted = existing.origin != .manual
                existing.state = .queued
                existing.pausedByUser = false
                existing.lastError = nil
                existing.failureCategory = nil
                existing.priority = max(existing.priority, priority)
                existing.origin = .manual
                if promoted {
                    existing.batchId = batchId
                    existing.batchTitle = batchTitle
                } else {
                    if let batchId { existing.batchId = batchId }
                    if let batchTitle { existing.batchTitle = batchTitle }
                }
                existing.updatedAt = now
                return existing
            case .failed, .cancelled, .completed:
                if !manual, existing.state == .failed { return nil }
                existing.song = song
                existing.state = .queued
                existing.attempts = 0
                existing.progress = 0
                existing.bytesWritten = 0
                existing.lastError = nil
                existing.failureCategory = nil
                existing.pausedByUser = false
                existing.priority = priority
                existing.batchId = batchId
                existing.batchTitle = batchTitle
                existing.origin = origin
                existing.updatedAt = now
                return existing
            }
        }
        return DownloadJob(song: song, priority: priority, batchId: batchId, batchTitle: batchTitle, origin: origin)
    }

    public func setAutomaticGate(_ gate: AutomaticGate?) async {
        automaticGate = gate
        await pump()
    }

    public func automaticJobs() async -> [DownloadJob] {
        await jobStore.all().filter(\.isAutomatic)
    }

    public func promoteToManual(_ videoIds: Set<String>) async {
        guard !videoIds.isEmpty else { return }
        var updated: [DownloadJob] = []
        let now = Date()
        for id in videoIds {
            guard var job = await jobStore.job(id: id), job.isAutomatic else { continue }
            job.origin = .manual
            job.batchId = nil
            job.batchTitle = nil
            if job.state.isActiveOrQueued { job.priority = max(job.priority, .normal) }
            job.updatedAt = now
            updated.append(job)
        }
        guard !updated.isEmpty else { return }
        await jobStore.upsertAll(updated)
        for job in updated { emit(job) }
    }

    public func pauseAutomatic(byUser: Bool = true) async {
        let targets = await jobStore.all().filter { $0.isAutomatic && ($0.state.isActiveOrQueued || (byUser && $0.state == .paused && !$0.pausedByUser)) }
        for job in targets {
            if job.state == .paused {
                var held = job
                held.pausedByUser = true
                held.lastError = nil
                held.failureCategory = nil
                await updateJob(held, immediate: true)
            } else {
                await pause(job.videoId, byUser: byUser, automaticOnly: true)
            }
        }
    }

    public func resumeAutomatic(includingUserPaused: Bool) async {
        let paused = await jobStore.all().filter { $0.isAutomatic && $0.state == .paused && (includingUserPaused || !$0.pausedByUser) }
        guard !paused.isEmpty else { return }
        let now = Date()
        var updated: [DownloadJob] = []
        for var job in paused {
            job.state = .queued
            job.pausedByUser = false
            job.lastError = nil
            job.failureCategory = nil
            job.updatedAt = now
            updated.append(job)
        }
        await jobStore.upsertAll(updated)
        for job in updated { emit(job) }
        await start()
    }

    public func retryFailedAutomatic() async {
        let failed = await jobStore.all().filter { $0.isAutomatic && $0.state == .failed }
        guard !failed.isEmpty else { return }
        let now = Date()
        var updated: [DownloadJob] = []
        for var job in failed {
            job.state = .queued
            job.attempts = 0
            job.lastError = nil
            job.failureCategory = nil
            job.pausedByUser = false
            job.updatedAt = now
            updated.append(job)
        }
        await jobStore.upsertAll(updated)
        for job in updated { emit(job) }
        await start()
    }

    public func cancelAutomatic() async {
        let targets = await jobStore.all().filter { $0.isAutomatic && ($0.state.isActiveOrQueued || $0.state == .paused) }
        for job in targets {
            await cancel(job.videoId)
        }
    }

    public func discardPendingAutomatic() async {
        let targets = await jobStore.all().filter { $0.isAutomatic && ($0.state.isActiveOrQueued || $0.state == .paused) }
        guard !targets.isEmpty else { return }
        for job in targets {
            cancellationBoxes[job.videoId]?.deletePartialOnCancel = true
            activeTasks[job.videoId]?.cancel()
            activeTasks[job.videoId] = nil
            cancellationBoxes[job.videoId] = nil
            if let partial = partialURL(for: job) {
                try? FileManager.default.removeItem(at: partial)
            }
        }
        await jobStore.remove(ids: Set(targets.map(\.videoId)))
        await pump()
    }

    public func clearSkippedAutomatic(storageOnly: Bool) async {
        await jobStore.removeAll {
            $0.isAutomatic && $0.state == .cancelled && (!storageOnly || $0.failureCategory == .insufficientStorage)
        }
    }

    private func applyAutomaticGate(to job: inout DownloadJob, expectedBytes: Int64?) async -> Bool {
        guard job.isAutomatic else { return true }
        guard let automaticGate else { return false }
        switch await automaticGate(job, expectedBytes) {
        case .proceed:
            guard !Task.isCancelled, let latest = await jobStore.job(id: job.videoId),
                  latest.state != .paused, latest.state != .cancelled else { return false }
            job.origin = latest.origin
            return true
        case let .wait(reason, category):
            guard let latest = await jobStore.job(id: job.videoId),
                  latest.state != .paused && latest.state != .cancelled else { return false }
            if !latest.isAutomatic {
                job.origin = .manual
                return true
            }
            job = latest
            job.state = .paused
            job.pausedByUser = false
            job.failureCategory = category
            job.lastError = reason
            await updateJob(job, immediate: true)
            return false
        case let .skip(reason, category):
            guard let latest = await jobStore.job(id: job.videoId),
                  latest.state != .paused && latest.state != .cancelled else { return false }
            if !latest.isAutomatic {
                job.origin = .manual
                return true
            }
            job = latest
            job.state = .cancelled
            job.failureCategory = category
            job.lastError = reason
            await updateJob(job, immediate: true)
            return false
        }
    }

    public func jobs() async -> [DownloadJob] {
        await jobStore.all()
    }

    public func job(id: String) async -> DownloadJob? {
        await jobStore.job(id: id)
    }

    public func failedJobs() async -> [DownloadJob] {
        await jobStore.all().filter { $0.state == .failed }
    }

    public func batchSummaries() async -> [DownloadBatchSummary] {
        let allJobs = await jobStore.all()
        let grouped = Dictionary(grouping: allJobs.filter { $0.batchId != nil }) { $0.batchId! }
        return grouped.compactMap { batchId, items -> DownloadBatchSummary? in
            guard !items.isEmpty else { return nil }
            let title = items.compactMap(\.batchTitle).first ?? "Downloads"
            var completed = 0
            var active = 0
            var queued = 0
            var paused = 0
            var failed = 0
            var written: Int64 = 0
            var expectedTotal: Int64 = 0
            var allHaveExpected = true

            for item in items {
                switch item.state {
                case .completed: completed += 1
                case .resolving, .downloading, .verifying: active += 1
                case .queued: queued += 1
                case .paused: paused += 1
                case .failed: failed += 1
                case .cancelled: continue
                }
                written += item.bytesWritten
                if let exp = item.expectedBytes, exp > 0 {
                    expectedTotal += exp
                } else if item.state != .completed {
                    allHaveExpected = false
                } else {
                    expectedTotal += item.bytesWritten
                }
            }

            let effectiveTotal = completed + active + queued + paused + failed
            guard effectiveTotal > 0 else { return nil }
            return DownloadBatchSummary(
                id: batchId,
                title: title,
                totalTracks: effectiveTotal,
                completedTracks: completed,
                activeTracks: active,
                queuedTracks: queued,
                pausedTracks: paused,
                failedTracks: failed,
                bytesWritten: written,
                knownExpectedBytes: (allHaveExpected && expectedTotal > 0) ? expectedTotal : nil
            )
        }
        .sorted { $0.id < $1.id }
    }

    public func counts() async -> Counts {
        var counts = Counts()
        for job in await jobStore.all() {
            switch job.state {
            case .queued: counts.queued += 1
            case .resolving, .downloading, .verifying: counts.active += 1
            case .completed: counts.completed += 1
            case .failed: counts.failed += 1
            case .cancelled: counts.cancelled += 1
            case .paused: counts.paused += 1
            }
        }
        return counts
    }

    public func prioritize(_ videoId: String) async {
        guard var job = await jobStore.job(id: videoId), job.state == .queued else { return }
        job.priority = .high
        await updateJob(job, immediate: true)
        await pump()
    }

    public func cancel(_ videoId: String) async {
        guard var job = await jobStore.job(id: videoId) else { return }
        switch job.state {
        case .completed, .failed, .cancelled:
            return
        case .queued, .paused:
            job.state = .cancelled
            job.lastError = nil
            job.failureCategory = nil
            await updateJob(job, immediate: true)
            if let partial = partialURL(for: job) {
                try? FileManager.default.removeItem(at: partial)
            }
        case .resolving, .downloading, .verifying:
            cancellationBoxes[videoId]?.deletePartialOnCancel = true
            job.state = .cancelled
            job.lastError = nil
            job.failureCategory = nil
            await updateJob(job, immediate: true)
            activeTasks[videoId]?.cancel()
        }
    }

    public func cancelAll() async {
        let targets = await jobStore.all().filter { [.queued, .resolving, .downloading, .verifying, .paused].contains($0.state) }
        for job in targets {
            await cancel(job.videoId)
        }
    }

    public func cancelAndRemove(_ videoIds: [String]) async {
        let idSet = Set(videoIds)
        guard !idSet.isEmpty else { return }
        for id in idSet {
            cancellationBoxes[id]?.deletePartialOnCancel = true
            activeTasks[id]?.cancel()
            activeTasks[id] = nil
            cancellationBoxes[id] = nil
            if let existing = await jobStore.job(id: id), let partial = partialURL(for: existing) {
                try? FileManager.default.removeItem(at: partial)
            }
        }
        await jobStore.remove(ids: idSet)
        store.removeDownloads(videoIds: idSet)
        await pump()
    }

    public func pause(_ videoId: String, byUser: Bool = true, automaticOnly: Bool = false) async {
        guard var job = await jobStore.job(id: videoId), !automaticOnly || job.isAutomatic else { return }
        switch job.state {
        case .queued:
            job.state = .paused
            job.pausedByUser = byUser
            job.lastError = nil
            await updateJob(job, immediate: true)
        case .resolving, .downloading, .verifying:
            cancellationBoxes[videoId]?.deletePartialOnCancel = false
            job.state = .paused
            job.pausedByUser = byUser
            job.lastError = nil
            await updateJob(job, immediate: true)
            activeTasks[videoId]?.cancel()
        default:
            return
        }
    }

    public func pauseAll() async {
        let targets = await jobStore.all().filter { [.queued, .resolving, .downloading, .verifying].contains($0.state) }
        for job in targets {
            await pause(job.videoId)
        }
    }

    public func resume(_ videoId: String) async {
        guard var job = await jobStore.job(id: videoId), job.state == .paused else { return }
        job.state = .queued
        job.pausedByUser = false
        job.lastError = nil
        job.failureCategory = nil
        await updateJob(job, immediate: true)
        await start()
    }

    public func resumeAll() async {
        let paused = await jobStore.all().filter { $0.state == .paused }
        guard !paused.isEmpty else { return }
        let now = Date()
        var updated: [DownloadJob] = []
        for var job in paused {
            job.state = .queued
            job.pausedByUser = false
            job.lastError = nil
            job.failureCategory = nil
            job.updatedAt = now
            updated.append(job)
        }
        await jobStore.upsertAll(updated)
        for job in updated { emit(job) }
        await start()
    }

    public func retry(_ videoId: String) async {
        guard var job = await jobStore.job(id: videoId), job.state == .failed || job.state == .cancelled else { return }
        job.state = .queued
        job.attempts = 0
        job.lastError = nil
        job.failureCategory = nil
        job.pausedByUser = false
        await updateJob(job, immediate: true)
        await start()
    }

    public func retryFailed() async {
        let failed = await jobStore.all().filter { $0.state == .failed }
        guard !failed.isEmpty else { return }
        let now = Date()
        var updated: [DownloadJob] = []
        for var job in failed {
            job.state = .queued
            job.attempts = 0
            job.lastError = nil
            job.failureCategory = nil
            job.pausedByUser = false
            job.updatedAt = now
            updated.append(job)
        }
        await jobStore.upsertAll(updated)
        for job in updated { emit(job) }
        await start()
    }

    public func removeJobRecord(_ videoId: String) async {
        cancellationBoxes[videoId]?.deletePartialOnCancel = true
        activeTasks[videoId]?.cancel()
        if let existing = await jobStore.job(id: videoId), let partial = partialURL(for: existing) {
            try? FileManager.default.removeItem(at: partial)
        }
        await jobStore.remove(id: videoId)
    }

    public func clearFinished() async {
        await jobStore.removeAll { $0.state == .completed || $0.state == .cancelled }
    }

    public func liveFileNames() async -> Set<String> {
        let liveStates: Set<DownloadJobState> = [.queued, .resolving, .downloading, .verifying, .paused, .failed]
        let jobs = await jobStore.all()
        var names = Set<String>()
        for job in jobs where liveStates.contains(job.state) {
            if let fileName = job.fileName {
                names.insert(fileName)
                names.insert(fileName + ".part")
            }
        }
        return names
    }

    private func pump() async {
        guard resumed else { return }
        let conditions = await BackgroundWorkCoordinator.shared.currentConditions()
        let allowed = DownloadScheduler.effectiveConcurrency(base: maxConcurrentJobs, conditions: conditions)
        if allowed > 0 {
            while activeTasks.count < allowed {
                let allJobs = await jobStore.all()
                let automaticRunning = allJobs.contains { $0.isAutomatic && activeTasks[$0.videoId] != nil }
                let eligible = (automaticGate == nil || automaticRunning) ? allJobs.filter { !$0.isAutomatic } : allJobs
                guard let next = DownloadScheduler.selectNextQueuedJob(from: eligible, excluding: Set(activeTasks.keys)) else {
                    break
                }
                guard activeTasks[next.videoId] == nil else { continue }
                let jobID = next.videoId
                let workPriority: BackgroundWorkPriority = next.isAutomatic ? .backgroundRefresh : .userRequested
                let task = Task(priority: next.isAutomatic ? .utility : nil) { [weak self] in
                    guard let self else { return }
                    await BackgroundWorkCoordinator.shared.run(lane: .downloads, priority: workPriority) {
                        await self.run(jobID: jobID)
                    }
                    await self.taskFinished(id: jobID)
                }
                activeTasks[jobID] = task
                #if canImport(UIKit)
                await beginBackgroundTaskIfNeeded()
                #endif
            }
        }
        if activeTasks.isEmpty {
            await jobStore.flushNow()
            #if canImport(UIKit)
            await endBackgroundTaskIfNeeded()
            #endif
        }
        let hasPendingWork = await jobStore.all().contains {
            [.queued, .resolving, .downloading, .verifying].contains($0.state)
        }
        if hasPendingWork {
            scheduleBackgroundRefreshIfNeeded()
        }
    }

    private func taskFinished(id: String) async {
        activeTasks.removeValue(forKey: id)
        cancellationBoxes.removeValue(forKey: id)
        await pump()
    }

    private func run(jobID: String) async {
        guard var job = await jobStore.job(id: jobID), job.state == .queued else { return }
        if let existingURL = store.downloadedFile(job.videoId), let size = fileSize(at: existingURL), size > 0 {
            job.state = .completed
            job.progress = 1
            job.bytesWritten = size
            job.expectedBytes = size
            job.lastError = nil
            job.failureCategory = nil
            await updateJob(job, immediate: true)
            return
        }

        while job.attempts < Self.maxAttemptsPerJob {
            guard !Task.isCancelled else { return }
            if UserDefaults.standard.bool(forKey: "downloads.wifiOnly"), !(await NetworkMonitor.shared.isWiFi) {
                job.state = .paused
                job.pausedByUser = false
                job.failureCategory = .wifiRequired
                job.lastError = "Waiting for Wi-Fi."
                await updateJob(job, immediate: true)
                return
            }
            if !(await NetworkMonitor.shared.isOnline) {
                job.state = .paused
                job.pausedByUser = false
                job.failureCategory = .networkUnavailable
                job.lastError = "Waiting for an internet connection."
                await updateJob(job, immediate: true)
                return
            }

            guard await applyAutomaticGate(to: &job, expectedBytes: nil) else { return }

            job.state = .resolving
            job.lastError = nil
            await updateJob(job)

            let stream: Innertube.Stream
            do {
                stream = try await Innertube.shared.stream(job.videoId, preferDirectFile: true)
            } catch is CancellationError {
                return
            } catch {
                guard let latest = await jobStore.job(id: jobID),
                      latest.state != .paused && latest.state != .cancelled else { return }
                let info = DownloadRecoveryManager.classify(error)
                if info.shouldPauseForConnectivity {
                    job.state = .paused
                    job.pausedByUser = false
                    job.failureCategory = info.category
                    job.lastError = info.message
                    await updateJob(job, immediate: true)
                    return
                }
                job.attempts += 1
                job.failureCategory = info.category
                job.lastError = info.message
                if info.isRetryable, job.attempts < Self.maxAttemptsPerJob {
                    await updateJob(job)
                    await backoff(forAttempt: job.attempts, retryAfter: info.retryAfter)
                    continue
                }
                job.state = .failed
                await updateJob(job, immediate: true)
                return
            }

            let resolvedTotal = SongDownloader.resolvedContentLength(for: stream)
            if job.isAutomatic {
                if let latest = await jobStore.job(id: jobID), !latest.isAutomatic { job.origin = .manual }
                guard await applyAutomaticGate(to: &job, expectedBytes: resolvedTotal ?? 0) else { return }
            }
            if let free = freeDiskSpace() {
                let required = (resolvedTotal.map { $0 + Self.diskSpaceReserveBytes }) ?? Self.minimumFreeSpaceBytes
                if free < required {
                    job.state = .failed
                    job.failureCategory = .insufficientStorage
                    job.lastError = "Not enough storage space to save “\(job.song.title)”."
                    await updateJob(job, immediate: true)
                    return
                }
            }

            job.state = .downloading
            job.expectedBytes = resolvedTotal
            if job.fileName == nil {
                job.fileName = job.videoId + "." + SongDownloader.fileExtension(for: stream.mimeType)
            }
            let currentPartialBytes = partialURL(for: job).flatMap(fileSize(at:)) ?? 0
            job.bytesWritten = currentPartialBytes
            if let resolvedTotal, resolvedTotal > 0 {
                job.progress = min(1, max(0, Double(currentPartialBytes) / Double(resolvedTotal)))
            } else {
                job.progress = 0
            }
            await updateJob(job)

            guard let fileName = job.fileName else { return }
            let destination = store.downloadsFolder.appendingPathComponent(fileName)
            let videoId = job.videoId
            let cancellation = SongDownloader.Cancellation()
            cancellationBoxes[videoId] = cancellation

            do {
                let verifiedBytes = try await SongDownloader.fetch(
                    stream,
                    to: destination,
                    session: session,
                    transferProgress: { [weak self] transfer in
                        Task { await self?.noteTransferProgress(id: videoId, transfer: transfer) }
                    },
                    resolveFreshStream: {
                        await Innertube.shared.reportStreamBlocked(videoId)
                        return try await Innertube.shared.stream(videoId, forceRefresh: true, preferDirectFile: true)
                    },
                    cancellation: cancellation
                )

                guard let currentJob = await jobStore.job(id: videoId),
                      currentJob.state != .cancelled && currentJob.state != .paused else {
                    try? FileManager.default.removeItem(at: destination)
                    return
                }

                job = currentJob
                job.state = .verifying
                job.bytesWritten = verifiedBytes
                job.expectedBytes = verifiedBytes
                job.progress = 1
                await updateJob(job)

                guard let diskBytes = fileSize(at: destination), diskBytes == verifiedBytes, diskBytes > 0 else {
                    try? FileManager.default.removeItem(at: destination)
                    job.attempts += 1
                    job.state = .failed
                    job.failureCategory = .corruptedAudio
                    job.lastError = "The downloaded audio file could not be verified."
                    await updateJob(job, immediate: true)
                    return
                }

                guard await applyAutomaticGate(to: &job, expectedBytes: verifiedBytes) else {
                    try? FileManager.default.removeItem(at: destination)
                    return
                }
                guard let latest = await jobStore.job(id: videoId), latest.state == .verifying else {
                    try? FileManager.default.removeItem(at: destination)
                    return
                }
                job = latest
                let recorded = store.addDownload(
                    DownloadedSong(song: job.song, fileName: fileName, bytes: verifiedBytes, loudnessDb: stream.loudnessDb, origin: job.origin)
                )
                guard recorded else {
                    try? FileManager.default.removeItem(at: destination)
                    job.state = .failed
                    job.failureCategory = .persistenceFailed
                    job.lastError = "The download finished, but your library could not be updated."
                    await updateJob(job, immediate: true)
                    return
                }

                job.state = .completed
                job.progress = 1
                job.bytesWritten = verifiedBytes
                job.expectedBytes = verifiedBytes
                job.lastError = nil
                job.failureCategory = nil
                await updateJob(job, immediate: true)
                OpenTuneLog.downloads.info("Completed download (\(verifiedBytes, privacy: .public) bytes)")
                return
            } catch is CancellationError {
                return
            } catch {
                guard let latest = await jobStore.job(id: jobID),
                      latest.state != .paused && latest.state != .cancelled else { return }
                job = latest
                let info = DownloadRecoveryManager.classify(error)
                if info.shouldPauseForConnectivity {
                    job.state = .paused
                    job.pausedByUser = false
                    job.failureCategory = info.category
                    job.lastError = info.message
                    await updateJob(job, immediate: true)
                    return
                }
                job.attempts += 1
                job.failureCategory = info.category
                job.lastError = info.message
                if info.category == .expiredStream {
                    await Innertube.shared.reportStreamBlocked(videoId)
                }
                if info.isRetryable, job.attempts < Self.maxAttemptsPerJob {
                    await updateJob(job)
                    await backoff(forAttempt: job.attempts, retryAfter: info.retryAfter)
                    continue
                }
                job.state = .failed
                await updateJob(job, immediate: true)
                return
            }
        }

        if let current = await jobStore.job(id: job.videoId),
           [.queued, .resolving, .downloading, .verifying].contains(current.state) {
            var failed = current
            failed.state = .failed
            failed.lastError = failed.lastError ?? "The download didn't finish after \(Self.maxAttemptsPerJob) attempts."
            await updateJob(failed, immediate: true)
        }
    }

    private func noteTransferProgress(id: String, transfer: SongDownloader.TransferProgress) async {
        guard var job = await jobStore.job(id: id), job.state == .downloading else { return }
        job.bytesWritten = transfer.bytesWritten
        if let expected = transfer.expectedBytes, expected > 0 {
            job.expectedBytes = expected
            job.progress = min(1, max(0, Double(transfer.bytesWritten) / Double(expected)))
        } else {
            job.expectedBytes = nil
            job.progress = 0
        }
        job.updatedAt = Date()
        await jobStore.updateProgress(job)
        emit(job)
    }

    private func updateJob(_ job: DownloadJob, immediate: Bool = false) async {
        var copy = job
        copy.updatedAt = Date()
        if copy.isAutomatic, let stored = await jobStore.job(id: copy.videoId), !stored.isAutomatic {
            copy.origin = .manual
            copy.batchId = stored.batchId
            copy.batchTitle = stored.batchTitle
        }
        await jobStore.upsert(copy, immediate: immediate)
        emit(copy)
    }

    private func emit(_ job: DownloadJob) {
        for continuation in subscribers.values {
            continuation.yield(job)
        }
    }

    private func backoff(forAttempt attempt: Int, retryAfter: TimeInterval? = nil) async {
        guard let wait = DownloadRecoveryManager.backoffDelay(forAttempt: attempt, retryAfter: retryAfter), wait > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
    }

    private func freeDiskSpace() -> Int64? {
        guard let values = try? store.downloadsFolder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let free = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return free
    }

    private func fileSize(at url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    private func partialURL(for job: DownloadJob) -> URL? {
        guard let fileName = job.fileName else { return nil }
        return partialURL(fileName: fileName)
    }

    private func partialURL(fileName: String) -> URL {
        store.downloadsFolder.appendingPathComponent(fileName).appendingPathExtension("part")
    }

    public func removeOrphanPartials() async {
        let live = await liveFileNames()
        guard let items = try? FileManager.default.contentsOfDirectory(at: store.downloadsFolder, includingPropertiesForKeys: nil) else { return }
        for item in items where item.pathExtension == "part" && !live.contains(item.lastPathComponent) {
            try? FileManager.default.removeItem(at: item)
        }
    }

    #if canImport(UIKit)
    private func beginBackgroundTaskIfNeeded() async {
        guard backgroundTaskID == .invalid else { return }
        let id = await MainActor.run {
            UIApplication.shared.beginBackgroundTask(withName: "OpenTune downloads") {
                Task { await self.handleBackgroundExpiration() }
            }
        }
        backgroundTaskID = id
    }

    private func endBackgroundTaskIfNeeded() async {
        guard backgroundTaskID != .invalid else { return }
        let id = backgroundTaskID
        backgroundTaskID = .invalid
        await MainActor.run { UIApplication.shared.endBackgroundTask(id) }
    }

    private func handleBackgroundExpiration() async {
        let runningIDs = Array(activeTasks.keys)
        for id in runningIDs {
            cancellationBoxes[id]?.deletePartialOnCancel = false
            activeTasks[id]?.cancel()
            activeTasks.removeValue(forKey: id)
            cancellationBoxes.removeValue(forKey: id)
            if var job = await jobStore.job(id: id), [.resolving, .downloading, .verifying].contains(job.state) {
                job.state = .queued
                job.lastError = "Paused in background — will resume."
                await updateJob(job, immediate: true)
            }
        }
        await jobStore.flushNow()
        await endBackgroundTaskIfNeeded()
    }
    #endif

    public static func registerBackgroundTasks() {
        #if canImport(BackgroundTasks) && !os(macOS)
        BGTaskScheduler.shared.register(forTaskWithIdentifier: backgroundTaskIdentifier, using: nil) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task {
                if let manager = DownloadManager.primaryInstance() {
                    await manager.runBackgroundProcessingTask(processingTask)
                } else {
                    processingTask.setTaskCompleted(success: true)
                }
            }
        }
        #endif
    }

    public static func scheduleBackgroundRefresh() {
        #if canImport(BackgroundTasks) && !os(macOS)
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let request = BGProcessingTaskRequest(identifier: backgroundTaskIdentifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60)
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    private func scheduleBackgroundRefreshIfNeeded() {
        guard !backgroundRefreshScheduled else { return }
        backgroundRefreshScheduled = true
        Self.scheduleBackgroundRefresh()
    }

    #if canImport(BackgroundTasks) && !os(macOS)
    public func runBackgroundProcessingTask(_ task: BGProcessingTask) async {
        task.expirationHandler = {
            Task { await self.cancelActiveJobsForBackgroundExpiration() }
        }
        await resumeOnLaunch()
        await waitForDrain(timeout: 540)
        let remaining = await jobStore.all().filter {
            [.queued, .resolving, .downloading, .verifying].contains($0.state)
        }.count
        backgroundRefreshScheduled = false
        if remaining > 0 { Self.scheduleBackgroundRefresh() }
        task.setTaskCompleted(success: remaining == 0)
    }

    private func cancelActiveJobsForBackgroundExpiration() async {
        let runningIDs = Array(activeTasks.keys)
        for id in runningIDs {
            cancellationBoxes[id]?.deletePartialOnCancel = false
            activeTasks[id]?.cancel()
            activeTasks.removeValue(forKey: id)
            cancellationBoxes.removeValue(forKey: id)
            if var job = await jobStore.job(id: id), [.resolving, .downloading, .verifying].contains(job.state) {
                job.state = .queued
                job.lastError = "Interrupted — will resume."
                await updateJob(job, immediate: true)
            }
        }
        await jobStore.flushNow()
    }

    private func waitForDrain(timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !activeTasks.isEmpty, Date() < deadline {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }
    #endif
}
