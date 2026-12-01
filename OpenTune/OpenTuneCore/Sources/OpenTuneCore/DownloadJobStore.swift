import Foundation

public enum DownloadJobState: String, Codable, Sendable, CaseIterable {
    case queued
    case resolving
    case downloading
    case paused
    case verifying
    case completed
    case failed
    case cancelled

    public var isActiveOrQueued: Bool {
        switch self {
        case .queued, .resolving, .downloading, .verifying:
            return true
        case .paused, .completed, .failed, .cancelled:
            return false
        }
    }
}

public enum DownloadPriority: Int, Codable, Comparable, Hashable, Sendable {
    case low = 0
    case normal = 1
    case high = 2

    public static func < (lhs: DownloadPriority, rhs: DownloadPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum DownloadFailureCategory: String, Codable, Hashable, Sendable {
    case networkUnavailable
    case wifiRequired
    case rateLimited
    case expiredStream
    case insufficientStorage
    case unsupportedStream
    case corruptedAudio
    case serverError
    case persistenceFailed
    case unknown

    public var displayTitle: String {
        switch self {
        case .networkUnavailable: return "No Internet Connection"
        case .wifiRequired: return "Waiting for Wi-Fi"
        case .rateLimited: return "Temporarily Rate-Limited"
        case .expiredStream: return "Stream Link Expired"
        case .insufficientStorage: return "Insufficient Storage"
        case .unsupportedStream: return "Offline Save Unavailable"
        case .corruptedAudio: return "Audio Verification Failed"
        case .serverError: return "Service Unavailable"
        case .persistenceFailed: return "Disk Write Failed"
        case .unknown: return "Download Failed"
        }
    }
}

public enum DownloadOrigin: String, Codable, Hashable, Sendable {
    case manual
    case automatic
}

public struct DownloadJob: Codable, Sendable, Identifiable, Hashable {
    public var id: String { videoId }
    public var videoId: String
    public var song: Song
    public var state: DownloadJobState
    public var progress: Double
    public var bytesWritten: Int64
    public var expectedBytes: Int64?
    public var attempts: Int
    public var lastError: String?
    public var fileName: String?
    public var pausedByUser: Bool
    public var priority: DownloadPriority
    public var batchId: String?
    public var batchTitle: String?
    public var failureCategory: DownloadFailureCategory?
    public var origin: DownloadOrigin
    public var createdAt: Date
    public var updatedAt: Date

    public var isAutomatic: Bool { origin == .automatic }

    public var hasKnownProgress: Bool {
        if state == .completed { return true }
        guard let expectedBytes, expectedBytes > 0 else { return false }
        return true
    }

    public init(
        song: Song,
        priority: DownloadPriority = .normal,
        batchId: String? = nil,
        batchTitle: String? = nil,
        origin: DownloadOrigin = .manual
    ) {
        self.origin = origin
        self.videoId = song.videoId
        self.song = song
        self.state = .queued
        self.progress = 0
        self.bytesWritten = 0
        self.expectedBytes = nil
        self.attempts = 0
        self.lastError = nil
        self.fileName = nil
        self.pausedByUser = false
        self.priority = priority
        self.batchId = batchId
        self.batchTitle = batchTitle
        self.failureCategory = nil
        self.createdAt = Date()
        self.updatedAt = Date()
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        videoId = try c.decode(String.self, forKey: .videoId)
        song = try c.decode(Song.self, forKey: .song)
        state = try c.decodeIfPresent(DownloadJobState.self, forKey: .state) ?? .queued
        progress = try c.decodeIfPresent(Double.self, forKey: .progress) ?? 0
        bytesWritten = try c.decodeIfPresent(Int64.self, forKey: .bytesWritten) ?? 0
        expectedBytes = try c.decodeIfPresent(Int64.self, forKey: .expectedBytes)
        attempts = try c.decodeIfPresent(Int.self, forKey: .attempts) ?? 0
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
        pausedByUser = try c.decodeIfPresent(Bool.self, forKey: .pausedByUser) ?? false
        priority = try c.decodeIfPresent(DownloadPriority.self, forKey: .priority) ?? .normal
        batchId = try c.decodeIfPresent(String.self, forKey: .batchId)
        batchTitle = try c.decodeIfPresent(String.self, forKey: .batchTitle)
        failureCategory = try c.decodeIfPresent(DownloadFailureCategory.self, forKey: .failureCategory)
        origin = try c.decodeIfPresent(DownloadOrigin.self, forKey: .origin) ?? .manual
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

public struct DownloadBatchSummary: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var totalTracks: Int
    public var completedTracks: Int
    public var activeTracks: Int
    public var queuedTracks: Int
    public var pausedTracks: Int
    public var failedTracks: Int
    public var bytesWritten: Int64
    public var knownExpectedBytes: Int64?

    public init(
        id: String,
        title: String,
        totalTracks: Int,
        completedTracks: Int,
        activeTracks: Int,
        queuedTracks: Int,
        pausedTracks: Int,
        failedTracks: Int,
        bytesWritten: Int64,
        knownExpectedBytes: Int64?
    ) {
        self.id = id
        self.title = title
        self.totalTracks = totalTracks
        self.completedTracks = completedTracks
        self.activeTracks = activeTracks
        self.queuedTracks = queuedTracks
        self.pausedTracks = pausedTracks
        self.failedTracks = failedTracks
        self.bytesWritten = bytesWritten
        self.knownExpectedBytes = knownExpectedBytes
    }

    public var byteFraction: Double? {
        guard let expected = knownExpectedBytes, expected > 0 else { return nil }
        return min(1.0, max(0.0, Double(bytesWritten) / Double(expected)))
    }

    public var isFinished: Bool {
        activeTracks == 0 && queuedTracks == 0 && pausedTracks == 0
    }
}

public actor DownloadStore {
    public let file: URL
    private var jobs: [String: DownloadJob] = [:]
    private var lastProgressPersist: [String: Date] = [:]
    private var persistTask: Task<Void, Never>?
    private var dirty = false
    private static let progressPersistInterval: TimeInterval = 2.0

    public init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.file = directory.appendingPathComponent("downloads-jobs.json")
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode([DownloadJob].self, from: data) {
            jobs = Dictionary(decoded.map { ($0.videoId, $0) }, uniquingKeysWith: { _, last in last })
        } else if FileManager.default.fileExists(atPath: file.path) {
            let backup = directory.appendingPathComponent("downloads-jobs.json.corrupt-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: file, to: backup)
        }
    }

    public func all() -> [DownloadJob] {
        jobs.values.sorted {
            if $0.priority != $1.priority { return $0.priority > $1.priority }
            return $0.createdAt < $1.createdAt
        }
    }

    public func job(id: String) -> DownloadJob? {
        jobs[id]
    }

    public func upsert(_ job: DownloadJob, immediate: Bool = false) {
        jobs[job.videoId] = job
        if immediate {
            flushNow()
        } else {
            schedulePersist()
        }
    }

    public func upsertAll(_ batch: [DownloadJob]) {
        guard !batch.isEmpty else { return }
        for job in batch {
            jobs[job.videoId] = job
        }
        flushNow()
    }

    public func updateProgress(_ job: DownloadJob) {
        jobs[job.videoId] = job
        let now = Date()
        if let last = lastProgressPersist[job.videoId], now.timeIntervalSince(last) < Self.progressPersistInterval {
            return
        }
        lastProgressPersist[job.videoId] = now
        schedulePersist()
    }

    public func remove(id: String) {
        guard jobs.removeValue(forKey: id) != nil else { return }
        lastProgressPersist.removeValue(forKey: id)
        schedulePersist()
    }

    public func remove(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        var changed = false
        for id in ids {
            if jobs.removeValue(forKey: id) != nil {
                changed = true
            }
            lastProgressPersist.removeValue(forKey: id)
        }
        if changed {
            flushNow()
        }
    }

    public func removeAll(matching predicate: (DownloadJob) -> Bool) {
        let before = jobs.count
        jobs = jobs.filter { !predicate($0.value) }
        if jobs.count != before {
            flushNow()
        }
    }

    public func flushNow() {
        persistTask?.cancel()
        persistTask = nil
        dirty = false
        writeSnapshotNow()
    }

    private func schedulePersist() {
        dirty = true
        guard persistTask == nil else { return }
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self else { return }
            await self.commitScheduledPersist()
        }
    }

    private func commitScheduledPersist() {
        persistTask = nil
        guard dirty else { return }
        dirty = false
        writeSnapshotNow()
    }

    private func writeSnapshotNow() {
        let ordered = jobs.values.sorted { $0.createdAt < $1.createdAt }
        guard let data = try? JSONEncoder().encode(ordered) else { return }
        try? data.write(to: file, options: [.atomic])
    }
}

public typealias DownloadJobStore = DownloadStore
