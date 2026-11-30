import Foundation
#if canImport(BackgroundTasks) && !os(macOS)
@preconcurrency import BackgroundTasks
#endif
#if canImport(UIKit)
import UIKit
#endif

/**
 * The download queue. Jobs live in `DownloadJobStore` on disk, so a batch
 * survives relaunch and termination; the in-memory state is only which jobs
 * have a task running right now.
 *
 * Each job gets up to `maxAttemptsPerJob` whole attempts (resolve a stream,
 * then fetch it). Recoverable failures back off and try again; a 403
 * mid-fetch resolves a fresh stream URL and resumes from the bytes already
 * written; a failure at 90% never restarts from zero. A job is only marked
 * downloaded after its file is written, checked and recorded in the library.
 *
 * Backgrounding: in-flight work holds a `beginBackgroundTask` while the
 * app is alive, and a `BGProcessingTask` (`registerBackgroundTasks`, called
 * from the app launch) lets the system resume the queue later. Neither is
 * the guarantee — the persisted queue plus resume-on-launch is.
 *
 * One manager per store directory per process (`instance(for:)`), so the
 * app's manager and a background-task manager never work the same queue
 * twice.
 */
public actor DownloadManager {
    /** The `BGProcessingTask` identifier, for the app's Info.plist. */
    public static let backgroundTaskIdentifier = "com.opentune.downloads.refresh"
    /** Songs downloading at once. Two bounds the concurrent `/player` walks, so a burst of resolutions can't amplify a 429. */
    public static let defaultMaxConcurrentJobs = 2
    /** Whole attempts (resolve + fetch) a job gets before it fails. */
    public static let maxAttemptsPerJob = 3
    /** Free space that must remain after a download, on top of its size. */
    public static let diskSpaceReserveBytes: Int64 = 16 << 20
    /** Free space required when the size isn't known yet. */
    public static let minimumFreeSpaceBytes: Int64 = 50 << 20
    /** Finished job records older than this are pruned on launch. */
    public static let finishedJobRetention: TimeInterval = 30 * 24 * 3600
    /** At most this many finished records are kept. */
    public static let finishedJobLimit = 200

    /** Queue totals, for the Library UI. */
    public struct Counts: Sendable, Equatable {
        public var queued = 0
        public var active = 0
        public var completed = 0
        public var failed = 0
        public var cancelled = 0
        public var paused = 0
        public var total: Int { queued + active + completed + failed + cancelled + paused }
    }

    /** Job snapshots, for the Library to keep its published state in sync. */
    public let events: AsyncStream<DownloadJob>

    private let store: LibraryStore
    private let jobStore: DownloadJobStore
    private let session: URLSession
    private var eventContinuation: AsyncStream<DownloadJob>.Continuation!
    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var cancellationBoxes: [String: SongDownloader.Cancellation] = [:]
    private var resumed = false
    private var backgroundRefreshScheduled = false
    /** Songs downloading at once; the provider-aware concurrency limit. */
    public var maxConcurrentJobs = defaultMaxConcurrentJobs

    #if canImport(UIKit)
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif

    private static let instancesQueue = DispatchQueue(label: "opentune.downloadmanager.instances")
    private nonisolated(unsafe) static var instances: [String: DownloadManager] = [:]

    /** The one manager for [store]'s directory in this process. */
    public static func instance(for store: LibraryStore, session: URLSession = .shared) -> DownloadManager {
        instancesQueue.sync {
            let key = store.directory.path
            if let existing = instances[key] { return existing }
            let manager = DownloadManager(store: store, session: session)
            instances[key] = manager
            return manager
        }
    }

    /** The directory the app keeps its library in. */
    public static func defaultDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune", isDirectory: true)
    }

    public init(store: LibraryStore, session: URLSession = .shared) {
        self.store = store
        self.session = session
        self.jobStore = DownloadJobStore(directory: store.directory)
        var continuation: AsyncStream<DownloadJob>.Continuation!
        self.events = AsyncStream { continuation = $0 }
        self.eventContinuation = continuation
    }

    // MARK: - Queue

    /** Reconciles persisted jobs after a launch, then starts the queue. */
    public func start() async {
        await resumeOnLaunch()
        await pump()
    }

    /**
     * Reconciles the persisted queue with the world: jobs that were running
     * when the app died go back to queued, user-paused jobs stay paused,
     * system-paused jobs re-enter the queue (the gates re-pause them if the
     * network still blocks them), old finished records are pruned, and
     * partial files with no live job are deleted.
     */
    public func resumeOnLaunch() async {
        guard !resumed else { return }
        resumed = true
        let jobs = await jobStore.all()
        let cutoff = Date().addingTimeInterval(-Self.finishedJobRetention)
        for job in jobs where (job.state == .completed || job.state == .cancelled) && job.updatedAt < cutoff {
            await jobStore.remove(id: job.videoId)
        }
        let finished = await jobStore.all()
            .filter { $0.state == .completed || $0.state == .cancelled }
            .sorted { $0.updatedAt > $1.updatedAt }
        if finished.count > Self.finishedJobLimit {
            for job in finished.dropFirst(Self.finishedJobLimit) {
                await jobStore.remove(id: job.videoId)
            }
        }
        for job in jobs where [.resolving, .downloading, .verifying].contains(job.state) {
            guard activeTasks[job.videoId] == nil else { continue }
            var job = job
            job.state = .queued
            job.lastError = "Interrupted — will resume."
            await updateJob(job)
        }
        for job in jobs where job.state == .paused && !job.pausedByUser {
            var job = job
            job.state = .queued
            job.lastError = nil
            await updateJob(job)
        }
        await removeOrphanPartials()
        await pump()
    }

    /** Queues [song] unless it's already saved or already in the queue. */
    @discardableResult
    public func enqueue(_ song: Song) async -> DownloadJob? {
        let job = await enqueueOne(song)
        if job != nil { await start() }
        return job
    }

    /** Queues every song in [songs] not saved yet; returns how many were queued. */
    public func enqueueAll(_ songs: [Song]) async -> Int {
        var count = 0
        for song in songs where await enqueueOne(song) != nil { count += 1 }
        if count > 0 { await start() }
        return count
    }

    private func enqueueOne(_ song: Song) async -> DownloadJob? {
        guard !song.isLocalTrack else { return nil }
        guard store.download(song.videoId) == nil else { return nil }
        if let existing = await jobStore.job(id: song.videoId) {
            switch existing.state {
            case .queued, .resolving, .downloading, .verifying, .paused:
                return existing
            case .failed, .cancelled:
                // Re-queueing a failed or cancelled job is a fresh attempt.
                var job = existing
                job.state = .queued
                job.attempts = 0
                job.progress = 0
                job.bytesWritten = 0
                job.lastError = nil
                job.pausedByUser = false
                await updateJob(job)
                return job
            case .completed:
                // A completed record whose file is gone (deleted outside the
                // app, or dropped by orphan cleanup) is a download again.
                if store.downloadedFile(existing.videoId) == nil {
                    var job = existing
                    job.state = .queued
                    job.attempts = 0
                    job.progress = 0
                    job.bytesWritten = 0
                    job.lastError = nil
                    job.pausedByUser = false
                    await updateJob(job)
                    return job
                }
                return nil
            }
        }
        let job = DownloadJob(song: song)
        await updateJob(job)
        return job
    }

    public func jobs() async -> [DownloadJob] { await jobStore.all() }

    public func job(id: String) async -> DownloadJob? { await jobStore.job(id: id) }

    public func failedJobs() async -> [DownloadJob] {
        await jobStore.all().filter { $0.state == .failed }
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

    /** Cancels [videoId]: the job never resumes itself, and its partial file is deleted. */
    public func cancel(_ videoId: String) async {
        guard var job = await jobStore.job(id: videoId) else { return }
        switch job.state {
        case .completed, .failed, .cancelled:
            return
        case .queued, .paused:
            job.state = .cancelled
            job.lastError = nil
            await updateJob(job)
            if let partial = partialURL(for: job) {
                try? FileManager.default.removeItem(at: partial)
            }
        case .resolving, .downloading, .verifying:
            job.state = .cancelled
            job.lastError = nil
            await updateJob(job)
            // The fetch deletes the partial when its task is cancelled.
            activeTasks[videoId]?.cancel()
        }
    }

    /** Cancels every queued, paused and running job. */
    public func cancelAll() async {
        for job in await jobStore.all() where [.queued, .resolving, .downloading, .verifying, .paused].contains(job.state) {
            await cancel(job.videoId)
        }
    }

    /** Pauses [videoId], keeping its partial file so it can resume later. */
    public func pause(_ videoId: String) async {
        guard var job = await jobStore.job(id: videoId) else { return }
        switch job.state {
        case .queued:
            job.state = .paused
            job.pausedByUser = true
            job.lastError = nil
            await updateJob(job)
        case .resolving, .downloading, .verifying:
            cancellationBoxes[videoId]?.deletePartialOnCancel = false
            job.state = .paused
            job.pausedByUser = true
            job.lastError = nil
            await updateJob(job)
            activeTasks[videoId]?.cancel()
        default:
            return
        }
    }

    /** Resumes a paused job. */
    public func resume(_ videoId: String) async {
        guard var job = await jobStore.job(id: videoId), job.state == .paused else { return }
        job.state = .queued
        job.pausedByUser = false
        job.lastError = nil
        await updateJob(job)
        await start()
    }

    /** Retries one failed job as a fresh attempt. */
    public func retry(_ videoId: String) async {
        guard var job = await jobStore.job(id: videoId), job.state == .failed else { return }
        job.state = .queued
        job.attempts = 0
        job.lastError = nil
        await updateJob(job)
        await start()
    }

    /** Retries every failed job as a fresh attempt. */
    public func retryFailed() async {
        let failed = await jobStore.all().filter { $0.state == .failed }
        for var job in failed {
            job.state = .queued
            job.attempts = 0
            job.lastError = nil
            await updateJob(job)
        }
        if !failed.isEmpty { await start() }
    }

    /** Forgets one job record (the audio file itself is untouched). */
    public func removeJobRecord(_ videoId: String) async {
        await jobStore.remove(id: videoId)
    }

    /** Forgets completed and cancelled job records. */
    public func clearFinished() async {
        await jobStore.removeAll { $0.state == .completed || $0.state == .cancelled }
    }

    // MARK: - Running

    private func pump() async {
        guard resumed else { return }
        while activeTasks.count < maxConcurrentJobs {
            guard let next = await jobStore.all().first(where: { $0.state == .queued }) else { break }
            #if canImport(UIKit)
            await beginBackgroundTaskIfNeeded()
            #endif
            let task = Task { [weak self] in
                guard let self else { return }
                await self.run(job: next)
                await self.taskFinished(id: next.videoId)
            }
            activeTasks[next.videoId] = task
        }
        if activeTasks.isEmpty {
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
        activeTasks[id] = nil
        cancellationBoxes[id] = nil
        await pump()
    }

    /**
     * One job's whole attempt loop: resolve a stream, check the disk,
     * fetch with resume, verify the file, record it. Recoverable failures
     * back off and try again; anything else fails the job with a reason.
     */
    private func run(job: DownloadJob) async {
        guard var job = await jobStore.job(id: job.videoId), job.state == .queued else { return }
        while job.attempts < Self.maxAttemptsPerJob {
            guard !Task.isCancelled else { return }
            // The gates pause the job without burning an attempt.
            if UserDefaults.standard.bool(forKey: "downloads.wifiOnly"), !(await NetworkMonitor.shared.isWiFi) {
                job.state = .paused
                job.lastError = "Waiting for Wi-Fi."
                await updateJob(job)
                return
            }
            if !(await NetworkMonitor.shared.isOnline) {
                job.state = .paused
                job.lastError = "Waiting for a connection."
                await updateJob(job)
                return
            }
            job.attempts += 1
            job.state = .resolving
            await updateJob(job)
            let stream: Innertube.Stream
            do {
                stream = try await Innertube.shared.stream(job.videoId)
            } catch {
                if shouldPauseForConnectivity(error) {
                    job.state = .paused
                    job.lastError = "Waiting for a connection."
                    await updateJob(job)
                    return
                }
                job.lastError = String(describing: error)
                if isRetryableDownloadError(error), job.attempts < Self.maxAttemptsPerJob {
                    await updateJob(job)
                    await backoff(forAttempt: job.attempts, retryAfter: retryAfterSeconds(from: error))
                    continue
                }
                job.state = .failed
                await updateJob(job)
                return
            }
            // Don't start a download the disk can't hold.
            if let free = freeDiskSpace() {
                let required: Int64
                if let expected = stream.contentLength, expected > 0 {
                    required = expected + Self.diskSpaceReserveBytes
                } else {
                    required = Self.minimumFreeSpaceBytes
                }
                if free < required {
                    job.state = .failed
                    job.lastError = "Not enough free space to save “\(job.song.title)”."
                    await updateJob(job)
                    return
                }
            }
            job.state = .downloading
            job.expectedBytes = stream.contentLength
            if job.fileName == nil {
                job.fileName = job.videoId + "." + SongDownloader.fileExtension(for: stream.mimeType)
            }
            await updateJob(job)
            let fileName = job.fileName!
            let destination = store.downloadsFolder.appendingPathComponent(fileName)
            let videoId = job.videoId
            let cancellation = SongDownloader.Cancellation()
            cancellationBoxes[videoId] = cancellation
            do {
                let bytes = try await SongDownloader.fetch(
                    stream, to: destination, session: session,
                    progress: { [weak self] fraction in
                        Task { await self?.noteProgress(id: videoId, fraction: fraction) }
                    },
                    resolveFreshStream: { try await Innertube.shared.stream(videoId) },
                    cancellation: cancellation
                )
                job.state = .verifying
                await updateJob(job)
                // The file must be there, the size the fetch reported, and
                // the record must save — only then is the song downloaded.
                guard let size = fileSize(at: destination), size == bytes, size > 0 else {
                    job.state = .failed
                    job.lastError = "The saved file didn't match the download."
                    await updateJob(job)
                    return
                }
                let recorded = store.addDownload(DownloadedSong(song: job.song, fileName: fileName, bytes: bytes, loudnessDb: stream.loudnessDb))
                guard recorded else {
                    job.state = .failed
                    job.lastError = "The download finished but couldn't be recorded."
                    await updateJob(job)
                    return
                }
                job.state = .completed
                job.progress = 1
                job.bytesWritten = bytes
                job.lastError = nil
                await updateJob(job)
                return
            } catch is CancellationError {
                // Cancelled or paused: cancel() / pause() already set the state.
                return
            } catch {
                if shouldPauseForConnectivity(error) {
                    job.state = .paused
                    job.lastError = "Waiting for a connection."
                    await updateJob(job)
                    return
                }
                job.lastError = String(describing: error)
                if isRetryableDownloadError(error), job.attempts < Self.maxAttemptsPerJob {
                    await updateJob(job)
                    await backoff(forAttempt: job.attempts, retryAfter: retryAfterSeconds(from: error))
                    continue
                }
                job.state = .failed
                await updateJob(job)
                return
            }
        }
        // Attempts spent without reaching a terminal state.
        if let current = await jobStore.job(id: job.videoId),
           [.queued, .resolving, .downloading, .verifying].contains(current.state) {
            var failed = current
            failed.state = .failed
            failed.lastError = failed.lastError ?? "The download didn't finish."
            await updateJob(failed)
        }
    }

    private func noteProgress(id: String, fraction: Double) async {
        guard var job = await jobStore.job(id: id), job.state == .downloading else { return }
        if let expected = job.expectedBytes, expected > 0 {
            job.progress = min(1, max(0, fraction))
            job.bytesWritten = Int64(Double(expected) * job.progress)
        } else if let fileName = job.fileName {
            // No known total: the fraction is meaningless, the partial size isn't.
            job.bytesWritten = fileSize(at: partialURL(fileName: fileName)) ?? job.bytesWritten
        }
        await jobStore.updateProgress(job)
        emit(job)
    }

    private func updateJob(_ job: DownloadJob) async {
        var job = job
        job.updatedAt = Date()
        await jobStore.upsert(job)
        emit(job)
    }

    private func emit(_ job: DownloadJob) {
        eventContinuation?.yield(job)
    }

    private func backoff(forAttempt attempt: Int, retryAfter: TimeInterval? = nil) async {
        guard let wait = RetryPolicy.download.delay(forAttempt: attempt, retryAfter: retryAfter), wait > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
    }

    /** What the server asked us to wait, when a failure carries it. */
    private func retryAfterSeconds(from error: Error) -> TimeInterval? {
        if let failure = error as? Innertube.Failure, case .rateLimited(let seconds) = failure {
            return seconds.map { TimeInterval($0) }
        }
        if let failure = error as? SongDownloader.Failure, case .rateLimited(let seconds) = failure {
            return seconds
        }
        return nil
    }

    /** True for failures a later attempt can plausibly survive. */
    private func isRetryableDownloadError(_ error: Error) -> Bool {
        if let failure = error as? Innertube.Failure {
            switch failure {
            case .rateLimited: return true
            case .badResponse(let code): return RetryPolicy.download.isRetryable(status: code)
            case .unplayable, .noStream: return false
            }
        }
        if let failure = error as? SongDownloader.Failure {
            switch failure {
            case .badResponse(let code): return RetryPolicy.download.isRetryable(status: code)
            case .rateLimited: return true
            case .incomplete: return true // The next attempt resumes from the bytes kept.
            case .notAudio, .notAFile, .empty: return false
            }
        }
        if error is CancellationError { return false }
        return RetryPolicy.download.isRetryable(error: error)
    }

    private func shouldPauseForConnectivity(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        return urlError.code == .notConnectedToInternet
    }

    /** Free bytes on the downloads volume, nil when the system won't say. */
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

    /** Deletes `.part` files no live job owns (failed jobs keep theirs, for retry). */
    private func removeOrphanPartials() async {
        let liveStates: [DownloadJobState] = [.queued, .resolving, .downloading, .verifying, .paused, .failed]
        let live = Set(
            await jobStore.all()
                .filter { liveStates.contains($0.state) }
                .compactMap { $0.fileName.map { $0 + ".part" } }
        )
        guard let items = try? FileManager.default.contentsOfDirectory(at: store.downloadsFolder, includingPropertiesForKeys: nil) else { return }
        for item in items where item.pathExtension == "part" && !live.contains(item.lastPathComponent) {
            try? FileManager.default.removeItem(at: item)
        }
    }

    // MARK: - Background execution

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

    /** The system is about to suspend the app: persist running jobs as queued. */
    private func handleBackgroundExpiration() async {
        for id in activeTasks.keys {
            if var job = await jobStore.job(id: id), [.resolving, .downloading, .verifying].contains(job.state) {
                job.state = .queued
                job.lastError = "Interrupted — will resume."
                await updateJob(job)
            }
        }
        await endBackgroundTaskIfNeeded()
    }
    #endif

    /**
     * Registers the background-processing task. The app must call this at
     * launch (`OpenTuneApp.init`); it only registers — the system decides
     * when the task runs. Requires the `processing` background mode and the
     * task identifier in `BGTaskSchedulerPermittedIdentifiers`.
     */
    public static func registerBackgroundTasks() {
        #if canImport(BackgroundTasks) && !os(macOS)
        BGTaskScheduler.shared.register(forTaskWithIdentifier: backgroundTaskIdentifier, using: nil) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task {
                let store = LibraryStore(directory: Self.defaultDirectory())
                let manager = DownloadManager.instance(for: store)
                await manager.runBackgroundProcessingTask(processingTask)
            }
        }
        #endif
    }

    /** Asks the system to run the download task later; best-effort, may be refused. */
    public static func scheduleBackgroundRefresh() {
        #if canImport(BackgroundTasks) && !os(macOS)
        let request = BGProcessingTaskRequest(identifier: backgroundTaskIdentifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    private func scheduleBackgroundRefreshIfNeeded() {
        guard !backgroundRefreshScheduled else { return }
        backgroundRefreshScheduled = true
        Self.scheduleBackgroundRefresh()
    }

    #if canImport(BackgroundTasks) && !os(macOS)
    /**
     * Runs the queue from a background launch: reconcile, drain what fits,
     * and schedule another pass when jobs remain. The system caps how long
     * this may run; `waitForDrain` gives up after ten minutes.
     */
    public func runBackgroundProcessingTask(_ task: BGProcessingTask) async {
        task.expirationHandler = {
            Task { await self.cancelActiveJobsForBackgroundExpiration() }
        }
        await resumeOnLaunch()
        await waitForDrain(timeout: 600)
        let remaining = await jobStore.all().filter {
            [.queued, .resolving, .downloading, .verifying].contains($0.state)
        }.count
        backgroundRefreshScheduled = false
        if remaining > 0 { Self.scheduleBackgroundRefresh() }
        task.setTaskCompleted(success: remaining == 0)
    }

    private func cancelActiveJobsForBackgroundExpiration() async {
        for id in activeTasks.keys {
            // Keep the partials: the jobs resume on the next launch.
            cancellationBoxes[id]?.deletePartialOnCancel = false
            activeTasks[id]?.cancel()
            if var job = await jobStore.job(id: id), [.resolving, .downloading, .verifying].contains(job.state) {
                job.state = .queued
                job.lastError = "Interrupted — will resume."
                await updateJob(job)
            }
        }
    }

    private func waitForDrain(timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !activeTasks.isEmpty, Date() < deadline {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }
    #endif
}
