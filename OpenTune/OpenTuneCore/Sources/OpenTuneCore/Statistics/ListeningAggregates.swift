import Foundation

public struct StatisticsCounter: Codable, Hashable, Sendable {
    public var plays: Int
    public var listenedMs: Int64

    enum CodingKeys: String, CodingKey {
        case plays = "p", listenedMs = "m"
    }

    public init(plays: Int = 0, listenedMs: Int64 = 0) {
        self.plays = plays
        self.listenedMs = listenedMs
    }

    public mutating func add(_ other: StatisticsCounter) {
        plays += other.plays
        listenedMs += other.listenedMs
    }
}

public struct StatisticsTotals: Codable, Hashable, Sendable {
    public var listenedMs: Int64 = 0
    public var events = 0
    public var plays = 0
    public var untimedPlays = 0
    public var completions = 0
    public var completionSamples = 0
    public var skips = 0
    public var sessions = 0
    public var offlinePlays = 0
    public var shuffledPlays = 0

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        listenedMs = try c.decodeIfPresent(Int64.self, forKey: .listenedMs) ?? 0
        events = try c.decodeIfPresent(Int.self, forKey: .events) ?? 0
        plays = try c.decodeIfPresent(Int.self, forKey: .plays) ?? 0
        untimedPlays = try c.decodeIfPresent(Int.self, forKey: .untimedPlays) ?? 0
        completions = try c.decodeIfPresent(Int.self, forKey: .completions) ?? 0
        completionSamples = try c.decodeIfPresent(Int.self, forKey: .completionSamples) ?? 0
        skips = try c.decodeIfPresent(Int.self, forKey: .skips) ?? 0
        sessions = try c.decodeIfPresent(Int.self, forKey: .sessions) ?? 0
        offlinePlays = try c.decodeIfPresent(Int.self, forKey: .offlinePlays) ?? 0
        shuffledPlays = try c.decodeIfPresent(Int.self, forKey: .shuffledPlays) ?? 0
    }

    public mutating func add(_ other: StatisticsTotals) {
        listenedMs += other.listenedMs
        events += other.events
        plays += other.plays
        untimedPlays += other.untimedPlays
        completions += other.completions
        completionSamples += other.completionSamples
        skips += other.skips
        sessions += other.sessions
        offlinePlays += other.offlinePlays
        shuffledPlays += other.shuffledPlays
    }

    mutating func apply(_ record: ListeningEventRecord) {
        listenedMs += record.listenedMs ?? 0
        if record.completed == true { completions += 1 }
        if record.countsAsPlay {
            plays += 1
            if record.listenedMs == nil { untimedPlays += 1 }
            if record.isOffline { offlinePlays += 1 }
            if record.wasShuffled { shuffledPlays += 1 }
        }
        if record.continues != nil {
            skips += record.skipDelta ?? 0
            return
        }
        events += 1
        if record.newSession { sessions += 1 }
        if record.completed != nil { completionSamples += 1 }
        if record.skipped { skips += 1 }
    }

    public var timedPlays: Int { max(0, plays - untimedPlays) }

    public var completionRate: Double? {
        completionSamples > 0 ? Double(completions) / Double(completionSamples) : nil
    }

    public var skipRate: Double? {
        let timedEvents = events - untimedPlays
        return timedEvents > 0 ? Double(skips) / Double(timedEvents) : nil
    }
}

public struct ListeningDayRollup: Codable, Hashable, Sendable {
    public var day: Int
    public var totals = StatisticsTotals()
    public var songs: [String: StatisticsCounter] = [:]
    public var hourPlays = [Int](repeating: 0, count: 24)
    public var hourMs = [Int64](repeating: 0, count: 24)

    public init(day: Int) {
        self.day = day
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try c.decode(Int.self, forKey: .day)
        totals = try c.decodeIfPresent(StatisticsTotals.self, forKey: .totals) ?? StatisticsTotals()
        songs = try c.decodeIfPresent([String: StatisticsCounter].self, forKey: .songs) ?? [:]
        let plays = try c.decodeIfPresent([Int].self, forKey: .hourPlays) ?? []
        let ms = try c.decodeIfPresent([Int64].self, forKey: .hourMs) ?? []
        hourPlays = plays.count == 24 ? plays : [Int](repeating: 0, count: 24)
        hourMs = ms.count == 24 ? ms : [Int64](repeating: 0, count: 24)
    }

    mutating func apply(_ record: ListeningEventRecord) {
        totals.apply(record)
        let hour = record.hour
        let counter = StatisticsCounter(plays: record.countsAsPlay ? 1 : 0, listenedMs: record.listenedMs ?? 0)
        songs[record.videoId, default: StatisticsCounter()].add(counter)
        hourPlays[hour] += counter.plays
        hourMs[hour] += counter.listenedMs
    }
}

public struct ListeningMonthRollup: Codable, Hashable, Sendable {
    public var month: String
    public var days: [Int: ListeningDayRollup] = [:]
    var eventIDs: Set<UUID> = []
    public var logOffset: UInt64 = 0

    public init(month: String) {
        self.month = month
    }
}

public struct SongLifetime: Codable, Hashable, Sendable {
    public var plays = 0
    public var listenedMs: Int64 = 0
    public var firstAt: Date
    public var lastAt: Date
    public var firstDay: Int
    public var lastDay: Int

    enum CodingKeys: String, CodingKey {
        case plays = "p", listenedMs = "m", firstAt = "f", lastAt = "l", firstDay = "fd", lastDay = "ld"
    }
}

public struct StatisticsLastEvent: Codable, Hashable, Sendable {
    public var id: UUID
    public var videoId: String
    public var startedAt: Date
    public var endedAt: Date
    public var tzOffset: Int
    public var listenedMs: Int64
    public var trackDurationMs: Int64
    public var countsAsPlay: Bool
    public var completed: Bool
    public var skipped: Bool

    init(_ record: ListeningEventRecord) {
        id = record.id
        videoId = record.videoId
        startedAt = record.startedAt
        endedAt = record.endedAt
        tzOffset = record.tzOffset
        listenedMs = record.listenedMs ?? 0
        trackDurationMs = record.trackDurationMs
        countsAsPlay = record.countsAsPlay
        completed = record.completed ?? false
        skipped = record.skipped
    }

    mutating func fold(_ continuation: ListeningEventRecord) {
        endedAt = max(endedAt, continuation.endedAt)
        listenedMs += continuation.listenedMs ?? 0
        trackDurationMs = max(trackDurationMs, continuation.trackDurationMs)
        if continuation.countsAsPlay { countsAsPlay = true }
        if continuation.completed == true { completed = true }
        if let delta = continuation.skipDelta { skipped = delta > 0 ? true : (delta < 0 ? false : skipped) }
    }

    public var day: Int { StatisticsDay.day(of: startedAt, offset: tzOffset) }
}

public struct ListeningStatisticsIndex: Codable, Hashable, Sendable {
    public static let currentSchema = 2
    static let recentLimit = 256

    public var schema = ListeningStatisticsIndex.currentSchema
    public var revision = 0
    public var songsRevision = 0
    public var monthRevisions: [String: Int] = [:]
    public var logOffsets: [String: UInt64] = [:]
    public var totals = StatisticsTotals()
    public var songs: [String: SongLifetime] = [:]
    public var qualifyingDays: [Int] = []
    public var activeDayCount = 0
    public var firstEventAt: Date?
    public var lastEventAt: Date?
    public var importedEvents = 0
    public var lastEvent: StatisticsLastEvent?
    public var recentIDs: [UUID] = []

    public init() {}

    mutating func apply(_ record: ListeningEventRecord) {
        totals.apply(record)
        let day = record.day
        let plays = record.countsAsPlay ? 1 : 0
        if var life = songs[record.videoId] {
            life.plays += plays
            life.listenedMs += record.listenedMs ?? 0
            if record.startedAt < life.firstAt {
                life.firstAt = record.startedAt
                life.firstDay = day
            }
            if record.startedAt > life.lastAt {
                life.lastAt = record.startedAt
                life.lastDay = day
            }
            songs[record.videoId] = life
        } else {
            songs[record.videoId] = SongLifetime(
                plays: plays, listenedMs: record.listenedMs ?? 0,
                firstAt: record.startedAt, lastAt: record.startedAt, firstDay: day, lastDay: day
            )
        }
        if record.countsAsPlay { insertQualifying(day) }
        firstEventAt = min(firstEventAt ?? record.startedAt, record.startedAt)
        lastEventAt = max(lastEventAt ?? record.endedAt, record.endedAt)
        if record.imported { importedEvents += 1 }
        noteLast(record)
        remember(record.id)
    }

    mutating func noteLast(_ record: ListeningEventRecord) {
        guard !record.imported else { return }
        if let parent = record.continues {
            if lastEvent?.id == parent { lastEvent?.fold(record) }
        } else if record.startedAt >= (lastEvent?.startedAt ?? .distantPast) {
            lastEvent = StatisticsLastEvent(record)
        }
    }

    mutating func remember(_ id: UUID) {
        recentIDs.append(id)
        if recentIDs.count > Self.recentLimit { recentIDs.removeFirst(recentIDs.count - Self.recentLimit) }
    }

    mutating func insertQualifying(_ day: Int) {
        if let last = qualifyingDays.last, last < day {
            qualifyingDays.append(day)
            return
        }
        var low = 0
        var high = qualifyingDays.count
        while low < high {
            let mid = (low + high) / 2
            if qualifyingDays[mid] < day { low = mid + 1 } else { high = mid }
        }
        if low == qualifyingDays.count || qualifyingDays[low] != day { qualifyingDays.insert(day, at: low) }
    }
}

public enum ListeningAggregator {
    public static func apply(_ record: ListeningEventRecord, month: inout ListeningMonthRollup, index: inout ListeningStatisticsIndex) {
        guard month.eventIDs.insert(record.id).inserted else { return }
        let day = record.day
        if month.days[day] == nil { index.activeDayCount += 1 }
        month.days[day, default: ListeningDayRollup(day: day)].apply(record)
        index.apply(record)
    }

    public static func merged(
        _ session: ListeningSession, into last: StatisticsLastEvent
    ) -> ListeningEventRecord {
        let listened = last.listenedMs + session.listenedMs
        let duration = max(last.trackDurationMs, session.trackDurationMs)
        let fraction = duration > 0 ? min(1, Double(listened) / Double(duration)) : 0
        let counts = listened >= ListeningSession.qualifyingListenMs || (duration > 0 && fraction >= 0.5)
        let completed = session.endReason == .finished || fraction >= 0.9
        let skipped = (session.endReason == .skippedNext || session.endReason == .replaced) && !counts
        return ListeningEventRecord(
            id: session.id, videoId: last.videoId, startedAt: last.startedAt, endedAt: session.endedAt,
            listenedMs: session.listenedMs, trackDurationMs: duration, completed: completed && !last.completed ? true : nil,
            skipped: false, countsAsPlay: counts && !last.countsAsPlay, endReason: session.endReason.rawValue,
            wasShuffled: session.wasShuffled, isOffline: session.isOffline, tzOffset: last.tzOffset,
            continues: last.id, skipDelta: (skipped ? 1 : 0) - (last.skipped ? 1 : 0)
        )
    }
}
