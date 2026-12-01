import Foundation

public struct ListeningSession: Codable, Hashable, Sendable, Identifiable {
    public enum EndReason: String, Codable, Sendable {
        case finished
        case skippedNext
        case skippedPrevious
        case replaced
        case stopped
    }

    public var id: UUID
    public var song: Song
    public var startedAt: Date
    public var endedAt: Date
    public var listenedMs: Int64
    public var trackDurationMs: Int64
    public var startPositionMs: Int64
    public var endReason: EndReason
    public var wasShuffled: Bool
    public var isOffline: Bool

    public init(
        id: UUID = UUID(),
        song: Song,
        startedAt: Date,
        endedAt: Date = Date(),
        listenedMs: Int64,
        trackDurationMs: Int64,
        startPositionMs: Int64 = 0,
        endReason: EndReason,
        wasShuffled: Bool = false,
        isOffline: Bool = false
    ) {
        self.id = id
        self.song = song
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.listenedMs = max(0, listenedMs)
        self.trackDurationMs = max(0, trackDurationMs)
        self.startPositionMs = max(0, startPositionMs)
        self.endReason = endReason
        self.wasShuffled = wasShuffled
        self.isOffline = isOffline
    }

    public static let qualifyingListenMs: Int64 = 30_000

    public var listenedFraction: Double {
        guard trackDurationMs > 0 else { return 0 }
        return min(1, Double(listenedMs) / Double(trackDurationMs))
    }

    public var countsAsPlay: Bool {
        if listenedMs >= Self.qualifyingListenMs { return true }
        return trackDurationMs > 0 && listenedFraction >= 0.5
    }

    public var isCompleted: Bool {
        endReason == .finished || listenedFraction >= 0.9
    }

    public var isSkip: Bool {
        (endReason == .skippedNext || endReason == .replaced) && !countsAsPlay
    }
}

public enum ListeningEvent: Sendable {
    case session(ListeningSession)
    case likeChanged(song: Song, liked: Bool, at: Date)
    case historyCleared(at: Date)
}

public final class ListeningEventBus: @unchecked Sendable {
    public static let shared = ListeningEventBus()

    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<ListeningEvent>.Continuation] = [:]

    public init() {}

    public func events(bufferLimit: Int = 256) -> AsyncStream<ListeningEvent> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(max(1, bufferLimit))) { continuation in
            lock.lock()
            continuations[id] = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.continuations.removeValue(forKey: id)
                self.lock.unlock()
            }
        }
    }

    public func publish(_ event: ListeningEvent) {
        lock.lock()
        let targets = Array(continuations.values)
        lock.unlock()
        for continuation in targets { continuation.yield(event) }
    }

    public var subscriberCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return continuations.count
    }
}

public enum ShuffleMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case standard
    case intelligent

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .standard: return "Standard Shuffle"
        case .intelligent: return "Intelligent Shuffle"
        }
    }
}
