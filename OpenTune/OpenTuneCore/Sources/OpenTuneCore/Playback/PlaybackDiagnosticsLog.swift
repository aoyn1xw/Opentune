import Foundation

/**
 * One playback event for the persisted diagnostics log: what happened, when,
 * and to which song. The log exists so a "the music stopped by itself" report
 * can be diagnosed from the app instead of guessed at: every stall, stream
 * failure, recovery attempt, interruption and unexpected stop is recorded
 * with its cause, in order.
 *
 * How the Diagnostics destination reads it (no new UI was built for this):
 * - `PlaybackDiagnosticsLog.shared.recentEvents(limit:)` — the full persisted
 *   history (newest last), safe to call from any thread.
 * - `Player.playbackDiagnosticsEvents` — a `@Published` in-memory mirror of
 *   the current session's events (newest last, capped at 100), for SwiftUI.
 * - `PlaybackDiagnosticsLog.shared.clear()` — wipes the persisted log.
 */
public struct PlaybackDiagnosticsEvent: Codable, Sendable, Identifiable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /** A track finished loading and started (stream or local file). */
        case trackLoaded
        /** The current track played to its end. */
        case trackEnded
        /** The listener moved in the queue (next / previous / jump / radio advance). */
        case queueTransition
        /** Playback stalled waiting for data. */
        case buffering
        /** A stall cleared on its own, without a reload. */
        case stallRecovered
        /** The playing item failed (expired stream, bad data, item error). */
        case streamFailed
        /** A stream lookup failed while loading a track (one attempt). */
        case streamLoadFailed
        /** A stream lookup failed on every attempt; the song was skipped or playback stopped. */
        case streamLoadExhausted
        /** A recovery was attempted (re-resolve, nudge, engine restart). */
        case recoveryAttempt
        /** Playback stopped after every recovery was exhausted, or stopped with songs still available. */
        case unexpectedStop
        /** An audio interruption (call, Siri, alarm) began. */
        case interruptionBegan
        /** An audio interruption ended, with the resume decision. */
        case interruptionEnded
        /** The playback audio session could not be configured or activated. */
        case sessionActivationFailed
        /** The audio engine failed to start (route change, media-services reset). */
        case engineStartFailed
        /** The audio engine restarted after a failed start. */
        case engineStartRecovered
        /** The audio engine could not be restarted after every attempt. */
        case engineStartExhausted
        /** Autoplay radio added songs to the queue. */
        case radioAppended
        /** An autoplay radio fetch failed. */
        case radioFailed
        /** An autoplay radio fetch returned no new songs. */
        case radioEmpty
        /** A pending end-of-queue radio advance was dropped because the listener moved on. */
        case radioAdvanceSkipped
        /** The default sleep timer from Settings started with a new listening session. */
        case sleepTimerApplied
        /** The sleep timer fired and stopped playback. */
        case sleepTimerFired
        /** Media services were reset; the player rebuilt its pipeline. */
        case mediaServicesReset
    }

    public var id: UUID
    public var timestamp: Date
    public var kind: Kind
    public var songTitle: String?
    public var songArtist: String?
    public var videoId: String?
    /** Short human-readable summary, e.g. "Stream lookup failed (attempt 1/3)". */
    public var message: String
    /** Supporting detail (error text, attempt counts, resume decision). Never contains credentials. */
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

/**
 * The persisted playback-diagnostics log. Events are appended as JSON lines
 * to `playback-diagnostics.jsonl` in Application Support/OpenTune (the same
 * directory `LibraryStore` keeps `library.json` in), so they survive
 * relaunches. The file is capped (last 500 events, ~512 KB); older events
 * are dropped, never the newest ones.
 *
 * Thread-safe: every call is safe from any thread, including the main actor.
 * Writes go through a private serial queue so playback is never blocked on
 * disk I/O. `record` never throws and never crashes the caller — a logging
 * failure is silently dropped rather than taking playback down with it.
 */
public final class PlaybackDiagnosticsLog: @unchecked Sendable {
    public static let shared = PlaybackDiagnosticsLog()

    /** The persisted log file. */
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

    /** Appends [event] to the in-memory log and to the file. Never throws. */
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

    /** The most recent events, oldest first, up to [limit]. Safe from any thread. */
    public func recentEvents(limit: Int = 100) -> [PlaybackDiagnosticsEvent] {
        queue.sync { Array(events.suffix(max(0, limit))) }
    }

    /** Wipes the in-memory log and deletes the persisted file. */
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
