import Foundation

public struct PlaybackDiagnosticsEvent: Codable, Sendable, Identifiable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case trackLoaded
        case trackEnded
        case queueTransition
        case buffering
        case stallRecovered
        case streamFailed
        case streamLoadFailed
        case streamLoadExhausted
        case recoveryAttempt
        case unexpectedStop
        case interruptionBegan
        case interruptionEnded
        case sessionActivationFailed
        case engineStartFailed
        case engineStartRecovered
        case engineStartExhausted
        case radioAppended
        case radioFailed
        case radioEmpty
        case radioAdvanceSkipped
        case sleepTimerApplied
        case sleepTimerFired
        case mediaServicesReset
    }

    public var id: UUID
    public var timestamp: Date
    public var kind: Kind
    public var songTitle: String?
    public var songArtist: String?
    public var videoId: String?
    public var message: String
    public var detail: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        kind: Kind,
        songTitle: String? = nil,
        songArtist: String? = nil,
        videoId: String? = nil,
        message: String,
        detail: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.songTitle = songTitle
        self.songArtist = songArtist
        self.videoId = videoId
        self.message = message
        self.detail = detail
    }
}

public final class PlaybackDiagnosticsLog: @unchecked Sendable {
    public static let shared = PlaybackDiagnosticsLog()

    public let fileURL: URL

    private let queue = DispatchQueue(label: "com.opentune.playback-diagnostics", qos: .utility)
    private var events: [PlaybackDiagnosticsEvent] = []
    private var recordsSinceTrim = 0
    private static let maxEvents = 500
    private static let maxFileBytes = 512 * 1024
    private static let trimToEvents = 250
    private static let fileName = "playback-diagnostics.jsonl"

    public init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent(Self.fileName)
        self.events = Self.loadRecentEvents(from: fileURL, limit: Self.maxEvents)
    }

    public func record(_ event: PlaybackDiagnosticsEvent) {
        queue.async { [weak self] in
            guard let self else { return }
            self.events.append(event)
            if self.events.count > Self.maxEvents {
                self.events.removeFirst(self.events.count - Self.maxEvents)
            }
            if let line = try? JSONEncoder().encode(event) {
                var data = line
                data.append(0x0A)
                self.appendToFile(data)
            }
            self.recordsSinceTrim += 1
            if self.recordsSinceTrim >= 50 {
                self.recordsSinceTrim = 0
                self.trimFileIfNeeded()
            }
        }
    }

    public func recentEvents(limit: Int = 100) -> [PlaybackDiagnosticsEvent] {
        queue.sync { Array(events.suffix(max(0, limit))) }
    }

    public func clear() {
        queue.sync {
            events.removeAll()
            recordsSinceTrim = 0
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func appendToFile(_ data: Data) {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try? data.write(to: fileURL, options: .atomic)
            return
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    private func trimFileIfNeeded() {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.intValue,
              size > Self.maxFileBytes else { return }
        let keep = Array(events.suffix(Self.trimToEvents))
        guard let data = try? keep.map({ try JSONEncoder().encode($0) })
            .reduce(into: Data(), { $0.append($1); $0.append(0x0A) }) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func loadRecentEvents(from url: URL, limit: Int) -> [PlaybackDiagnosticsEvent] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        return lines.suffix(limit).compactMap { line in
            line.data(using: .utf8).flatMap { try? decoder.decode(PlaybackDiagnosticsEvent.self, from: $0) }
        }
    }
}
