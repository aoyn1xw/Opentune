import Combine
import Foundation
import OpenTuneCore
import SwiftUI

@MainActor
final class DownloadProgressObserver: ObservableObject {
    static let shared = DownloadProgressObserver()

    @Published private(set) var jobsById: [String: DownloadJob] = [:]
    @Published private(set) var activeJobs: [DownloadJob] = []
    @Published private(set) var queuedJobs: [DownloadJob] = []
    @Published private(set) var pausedJobs: [DownloadJob] = []
    @Published private(set) var failedJobs: [DownloadJob] = []
    @Published private(set) var batches: [DownloadBatchSummary] = []
    @Published private(set) var counts = DownloadManager.Counts()

    private var downloadManager: DownloadManager?
    private weak var library: Library?
    private var streamTask: Task<Void, Never>?
    private var coalesceTask: Task<Void, Never>?
    private var stagedJobs: [String: DownloadJob] = [:]

    private init() {}

    func attach(library: Library, manager: DownloadManager) {
        self.library = library
        self.downloadManager = manager
        streamTask?.cancel()
        streamTask = Task { [weak self] in
            let initial = await manager.jobs()
            guard !Task.isCancelled, let self else { return }
            self.seed(with: initial)

            for await job in manager.eventStream() {
                guard !Task.isCancelled else { return }
                self.ingest(job)
            }
        }
    }

    func job(for videoId: String) -> DownloadJob? {
        jobsById[videoId]
    }

    func state(for videoId: String) -> DownloadJobState? {
        jobsById[videoId]?.state
    }

    func isQueuedOrActive(_ videoId: String) -> Bool {
        guard let state = jobsById[videoId]?.state else { return false }
        return [.queued, .resolving, .downloading, .verifying, .paused].contains(state)
    }

    func determinateFraction(for videoId: String) -> Double? {
        guard let job = jobsById[videoId] else { return nil }
        switch job.state {
        case .completed:
            return 1.0
        case .downloading:
            guard let expected = job.expectedBytes, expected > 0 else { return nil }
            return min(1.0, max(0.0, job.progress))
        default:
            return nil
        }
    }

    func reload() async {
        guard let downloadManager else { return }
        let all = await downloadManager.jobs()
        seed(with: all)
    }

    func pause(_ videoId: String) {
        guard let downloadManager else { return }
        Task { await downloadManager.pause(videoId) }
    }

    func pauseAll() {
        guard let downloadManager else { return }
        Task { await downloadManager.pauseAll() }
    }

    func resume(_ videoId: String) {
        guard let downloadManager else { return }
        Task { await downloadManager.resume(videoId) }
    }

    func resumeAll() {
        guard let downloadManager else { return }
        Task { await downloadManager.resumeAll() }
    }

    func retry(_ videoId: String) {
        guard let downloadManager else { return }
        Task { await downloadManager.retry(videoId) }
    }

    func retryFailed() {
        guard let downloadManager else { return }
        Task { await downloadManager.retryFailed() }
    }

    func prioritize(_ videoId: String) {
        guard let downloadManager else { return }
        Task { await downloadManager.prioritize(videoId) }
    }

    func cancel(_ videoId: String) {
        guard let downloadManager else { return }
        Task { await downloadManager.cancel(videoId) }
    }

    var automaticCounts: DownloadManager.Counts {
        var counts = DownloadManager.Counts()
        counts.active = activeJobs.reduce(0) { $0 + ($1.isAutomatic ? 1 : 0) }
        counts.queued = queuedJobs.reduce(0) { $0 + ($1.isAutomatic ? 1 : 0) }
        counts.paused = pausedJobs.reduce(0) { $0 + ($1.isAutomatic ? 1 : 0) }
        counts.failed = failedJobs.reduce(0) { $0 + ($1.isAutomatic ? 1 : 0) }
        return counts
    }

    var incompleteIds: Set<String> {
        OfflineAvailability.incompleteIds(in: jobsById.values)
    }

    func cancelAll() {
        guard let downloadManager else { return }
        Task { await downloadManager.cancelAll() }
    }

    func clearFinished() {
        guard let downloadManager else { return }
        Task {
            await downloadManager.clearFinished()
            await reload()
        }
    }

    private func seed(with all: [DownloadJob]) {
        stagedJobs = Dictionary(all.map { ($0.videoId, $0) }, uniquingKeysWith: { _, latest in latest })
        publishStagedNow()
    }

    private func ingest(_ job: DownloadJob) {
        let previousState = stagedJobs[job.videoId]?.state
        stagedJobs[job.videoId] = job

        let stateChanged = previousState != job.state
        if stateChanged {
            coalesceTask?.cancel()
            coalesceTask = nil
            publishStagedNow()
            if job.state == .completed || job.state == .failed {
                library?.handleDownloadTerminalState(job)
            }
            return
        }

        guard coalesceTask == nil else { return }
        coalesceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, let self else { return }
            self.coalesceTask = nil
            self.publishStagedNow()
        }
    }

    private func publishStagedNow() {
        let all = stagedJobs.values.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.createdAt < rhs.createdAt
        }

        var nextActive: [DownloadJob] = []
        var nextQueued: [DownloadJob] = []
        var nextPaused: [DownloadJob] = []
        var nextFailed: [DownloadJob] = []
        var nextCounts = DownloadManager.Counts()

        for item in all {
            switch item.state {
            case .resolving, .downloading, .verifying:
                nextActive.append(item)
                nextCounts.active += 1
            case .queued:
                nextQueued.append(item)
                nextCounts.queued += 1
            case .paused:
                nextPaused.append(item)
                nextCounts.paused += 1
            case .failed:
                nextFailed.append(item)
                nextCounts.failed += 1
            case .completed:
                nextCounts.completed += 1
            case .cancelled:
                nextCounts.cancelled += 1
            }
        }

        jobsById = stagedJobs
        if activeJobs != nextActive { activeJobs = nextActive }
        if queuedJobs != nextQueued { queuedJobs = nextQueued }
        if pausedJobs != nextPaused { pausedJobs = nextPaused }
        if failedJobs != nextFailed { failedJobs = nextFailed }
        if counts != nextCounts { counts = nextCounts }
        batches = Self.computeBatches(from: all)
    }

    private static func computeBatches(from jobs: [DownloadJob]) -> [DownloadBatchSummary] {
        let grouped = Dictionary(grouping: jobs.filter { $0.batchId != nil }) { $0.batchId! }
        return grouped.compactMap { batchId, items -> DownloadBatchSummary? in
            var completed = 0
            var active = 0
            var queued = 0
            var paused = 0
            var failed = 0
            var written: Int64 = 0
            var expectedTotal: Int64 = 0
            var allKnown = true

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
                } else if item.state == .completed {
                    expectedTotal += item.bytesWritten
                } else {
                    allKnown = false
                }
            }
            let total = completed + active + queued + paused + failed
            guard total > 0, (active + queued + paused + failed) > 0 else { return nil }
            return DownloadBatchSummary(
                id: batchId,
                title: items.compactMap(\.batchTitle).first ?? "Batch Download",
                totalTracks: total,
                completedTracks: completed,
                activeTracks: active,
                queuedTracks: queued,
                pausedTracks: paused,
                failedTracks: failed,
                bytesWritten: written,
                knownExpectedBytes: (allKnown && expectedTotal > 0) ? expectedTotal : nil
            )
        }
        .sorted { $0.title < $1.title }
    }
}
