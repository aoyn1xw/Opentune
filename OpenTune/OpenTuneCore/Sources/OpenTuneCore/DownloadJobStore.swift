import Foundation

/** What a download is doing, for the queue, the UI and the retry logic. */
public enum DownloadJobState: String, Codable, Sendable, CaseIterable {
    /** Waiting for a free slot. */
    case queued
    /** Resolving a fresh stream URL. */
    case resolving
    /** Fetching pieces. */
    case downloading
    /** Stopped by the user, or waiting for Wi-Fi / a connection. */
    case paused
    /** The file is fetched; its bytes are being checked before it's recorded. */
    case verifying
    /** Saved, validated and recorded in the library. */
    case completed
    /** Gave up after its attempts; retrying is an explicit action. */
    case failed
    /** Cancelled by the user; never resumes itself. */
    case cancelled
}

/**
 * One download job, persisted to disk so a batch survives relaunch and
 * termination. The record is the queue: there is no separate in-memory
 * queue to lose. New fields must decode tolerantly — an old jobs file
 * must still load.
 */
public struct DownloadJob: Codable, Sendable, Identifiable, Hashable {
    public var id: String { videoId }
    public var videoId: String
    public var song: Song
    public var state: DownloadJobState
    /** 0 to 1, where the total is known; 0 while it isn't. */
    public var progress: Double
    public var bytesWritten: Int64
    public var expectedBytes: Int64?
    /** Whole attempts (resolve + fetch) spent so far. */
    public var attempts: Int
    public var lastError: String?
    /** `videoId.ext` once a stream was resolved; nil before that. */
    public var fileName: String?
    /** True when the user paused it; system pauses (Wi-Fi, offline) are false. */
    public var pausedByUser: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(song: Song) {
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
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

/**
 * The download jobs file (`downloads-jobs.json`, next to `library.json`),
 * written atomically. Progress is persisted at most once every two seconds
 * per job — a piece lands more often than that — while every state change
 * is written through at once.
 */
public actor DownloadJobStore {
    public let file: URL
    private var jobs: [String: DownloadJob] = [:]
    private var lastProgressPersist: [String: Date] = [:]
    /** Progress writes are throttled to one per job per this interval. */
    private static let progressPersistInterval: TimeInterval = 2

    public init(directory: URL) {
        self.file = directory.appendingPathComponent("downloads-jobs.json")
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode([DownloadJob].self, from: data) {
            jobs = Dictionary(decoded.map { ($0.videoId, $0) }, uniquingKeysWith: { _, last in last })
        } else if FileManager.default.fileExists(atPath: file.path) {
            // Unreadable jobs file: keep the bytes aside and start empty
            // rather than silently dropping the queue.
            let backup = directory.appendingPathComponent("downloads-jobs.json.corrupt-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: file, to: backup)
        }
    }

    /** Every job, oldest first. */
    public func all() -> [DownloadJob] {
        jobs.values.sorted { $0.createdAt < $1.createdAt }
    }

    public func job(id: String) -> DownloadJob? { jobs[id] }

    /** Inserts or replaces [job] and writes the file at once. */
    public func upsert(_ job: DownloadJob) {
        jobs[job.videoId] = job
        persist()
    }

    /** Records progress without a disk write on every piece. */
    public func updateProgress(_ job: DownloadJob) {
        jobs[job.videoId] = job
        let now = Date()
        if let last = lastProgressPersist[job.videoId], now.timeIntervalSince(last) < Self.progressPersistInterval { return }
        lastProgressPersist[job.videoId] = now
        persist()
    }

    public func remove(id: String) {
        jobs[id] = nil
        lastProgressPersist[id] = nil
        persist()
    }

    public func removeAll(matching predicate: (DownloadJob) -> Bool) {
        jobs = jobs.filter { !predicate($0.value) }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(all()) else { return }
        try? data.write(to: file, options: [.atomic])
    }
}
