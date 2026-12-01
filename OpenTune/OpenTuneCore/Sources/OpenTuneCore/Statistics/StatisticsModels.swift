import Foundation

public enum StatisticsDefinitions {
    public static let play = "A play is a track you listened to for at least 30 seconds or half of its length."
    public static let listeningTime = "Listening time counts only real forward playback; pauses, seeks and buffering are excluded."
    public static let session = "A session is a run of tracks on the same day with less than 30 minutes between them."
    public static let qualifyingDay = "A day counts toward a streak when it has at least one play, using the local date where you were listening."
    public static let discovery = "A discovery is a song or artist whose first recorded listen falls in the period."
    public static let completion = "Completed means the track finished or at least 90% of it was heard."
    public static let skip = "A skip is a track you moved on from before it counted as a play."
    public static let untimed = "Plays recorded before detailed tracking are counted as plays but carry no listening time."
    public static let genres = "Genres cover only songs that carry genre metadata."
    public static let artists = "Artists are grouped by the artist credit stored with each song."
    public static let all = [play, listeningTime, session, qualifyingDay, discovery, completion, skip, untimed, genres, artists]
}

public struct StatisticsRankedEntry: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case song, artist, album, genre
    }

    public var kind: Kind
    public var key: String
    public var name: String
    public var subtitle: String?
    public var artwork: String?
    public var artistId: String?
    public var albumId: String?
    public var plays: Int
    public var listenedMs: Int64
    public var rank = 0
    public var previousRank: Int?
    public var isNewEntry = false

    public init(
        kind: Kind, key: String, name: String, subtitle: String? = nil, artwork: String? = nil,
        artistId: String? = nil, albumId: String? = nil, plays: Int, listenedMs: Int64
    ) {
        self.kind = kind
        self.key = key
        self.name = name
        self.subtitle = subtitle
        self.artwork = artwork
        self.artistId = artistId
        self.albumId = albumId
        self.plays = plays
        self.listenedMs = listenedMs
    }

    public var id: String { "\(kind.rawValue):\(key)" }
    public var movement: Int? { previousRank.map { $0 - rank } }
}

public enum StatisticsRanking {
    public struct Sets: Sendable {
        public var songs: [StatisticsRankedEntry] = []
        public var artists: [StatisticsRankedEntry] = []
        public var albums: [StatisticsRankedEntry] = []
        public var genres: [StatisticsRankedEntry] = []
        public var genreTaggedPlays = 0
    }

    public static func sorted(_ entries: [StatisticsRankedEntry]) -> [StatisticsRankedEntry] {
        var result = entries.filter { $0.plays > 0 }.sorted { a, b in
            if a.plays != b.plays { return a.plays > b.plays }
            if a.listenedMs != b.listenedMs { return a.listenedMs > b.listenedMs }
            let order = a.name.localizedCaseInsensitiveCompare(b.name)
            if order != .orderedSame { return order == .orderedAscending }
            return a.key < b.key
        }
        for index in result.indices { result[index].rank = index + 1 }
        return result
    }

    public static func build(counters: [String: StatisticsCounter], songs: [String: StatisticsSongInfo]) -> Sets {
        var sets = Sets()
        sets.songs = sorted(counters.map { id, counter in
            let info = songs[id] ?? .unknown(id)
            return StatisticsRankedEntry(
                kind: .song, key: id, name: info.title, subtitle: info.artist, artwork: info.thumbnail,
                artistId: info.artistId, albumId: info.albumId, plays: counter.plays, listenedMs: counter.listenedMs
            )
        })
        var artists: [String: StatisticsRankedEntry] = [:]
        var albums: [String: StatisticsRankedEntry] = [:]
        var genres: [String: StatisticsRankedEntry] = [:]
        for entry in sets.songs {
            let info = songs[entry.key] ?? .unknown(entry.key)
            let counter = StatisticsCounter(plays: entry.plays, listenedMs: entry.listenedMs)
            let artistKey = info.artistKey
            if !artistKey.isEmpty {
                merge(&artists, key: artistKey, counter: counter) {
                    StatisticsRankedEntry(kind: .artist, key: artistKey, name: info.artist.trimmingCharacters(in: .whitespacesAndNewlines), artwork: info.thumbnail, artistId: info.artistId, plays: 0, listenedMs: 0)
                }
                if artists[artistKey]?.artistId == nil { artists[artistKey]?.artistId = info.artistId }
            }
            if let albumKey = info.albumKey {
                merge(&albums, key: albumKey, counter: counter) {
                    StatisticsRankedEntry(kind: .album, key: albumKey, name: info.album ?? "", subtitle: info.artist, artwork: info.thumbnail, artistId: info.artistId, albumId: info.albumId, plays: 0, listenedMs: 0)
                }
            }
            if let genreKey = info.genreKey {
                sets.genreTaggedPlays += entry.plays
                merge(&genres, key: genreKey, counter: counter) {
                    StatisticsRankedEntry(kind: .genre, key: genreKey, name: info.genre?.trimmingCharacters(in: .whitespacesAndNewlines) ?? genreKey, plays: 0, listenedMs: 0)
                }
            }
        }
        sets.artists = sorted(Array(artists.values))
        sets.albums = sorted(Array(albums.values))
        sets.genres = sorted(Array(genres.values))
        return sets
    }

    private static func merge(
        _ table: inout [String: StatisticsRankedEntry], key: String, counter: StatisticsCounter,
        make: () -> StatisticsRankedEntry
    ) {
        var entry = table[key] ?? make()
        entry.plays += counter.plays
        entry.listenedMs += counter.listenedMs
        table[key] = entry
    }

    public static func withMovement(
        _ current: [StatisticsRankedEntry], previous: [StatisticsRankedEntry]?, limit: Int
    ) -> [StatisticsRankedEntry] {
        var top = Array(current.prefix(limit))
        guard let previous else { return top }
        let ranks = Dictionary(previous.map { ($0.key, $0.rank) }, uniquingKeysWith: { first, _ in first })
        for index in top.indices {
            top[index].previousRank = ranks[top[index].key]
            top[index].isNewEntry = ranks[top[index].key] == nil
        }
        return top
    }
}

public struct StatisticsDayActivity: Codable, Hashable, Sendable, Identifiable {
    public var day: Int
    public var listenedMs: Int64
    public var plays: Int
    public var sessions: Int
    public var untimedPlays: Int

    public init(day: Int, listenedMs: Int64 = 0, plays: Int = 0, sessions: Int = 0, untimedPlays: Int = 0) {
        self.day = day
        self.listenedMs = listenedMs
        self.plays = plays
        self.sessions = sessions
        self.untimedPlays = untimedPlays
    }

    init(_ rollup: ListeningDayRollup) {
        self.init(
            day: rollup.day, listenedMs: rollup.totals.listenedMs, plays: rollup.totals.plays,
            sessions: rollup.totals.sessions, untimedPlays: rollup.totals.untimedPlays
        )
    }

    public var id: Int { day }
}

public struct StatisticsMilestone: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var detail: String
    public var achieved: Bool
    public var progress: Double
    public var achievedDay: Int?

    public init(id: String, title: String, detail: String, achieved: Bool, progress: Double, achievedDay: Int? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.achieved = achieved
        self.progress = min(1, max(0, progress))
        self.achievedDay = achievedDay
    }
}

public enum StatisticsMilestones {
    public static let hours = [1, 5, 10, 24, 50, 100, 250, 500, 1_000, 2_500, 5_000, 10_000]
    public static let plays = [10, 50, 100, 250, 500, 1_000, 2_500, 5_000, 10_000, 25_000, 50_000, 100_000]
    public static let streaks = [3, 7, 14, 30, 60, 100, 200, 365, 500, 730, 1_000]
    public static let artists = [10, 25, 50, 100, 250, 500, 1_000]
    public static let songs = [25, 100, 250, 500, 1_000, 2_500, 5_000, 10_000]

    static func ladder(_ id: String, value: Double, thresholds: [Int], title: (Int) -> String, detail: (Int) -> String) -> [StatisticsMilestone] {
        var result: [StatisticsMilestone] = []
        if let reached = thresholds.last(where: { Double($0) <= value }) {
            result.append(StatisticsMilestone(id: "\(id)-\(reached)", title: title(reached), detail: detail(reached), achieved: true, progress: 1))
        }
        if let next = thresholds.first(where: { Double($0) > value }) {
            result.append(StatisticsMilestone(id: "\(id)-\(next)", title: title(next), detail: detail(next), achieved: false, progress: value / Double(next)))
        }
        return result
    }

    public static func evaluate(
        listenedMs: Int64, plays: Int, uniqueSongs: Int, uniqueArtists: Int, longestStreak: Int
    ) -> [StatisticsMilestone] {
        let hoursValue = Double(listenedMs) / 3_600_000
        return ladder("hours", value: hoursValue, thresholds: hours, title: { "\($0.formatted()) \($0 == 1 ? "Hour" : "Hours") Listened" }, detail: { "Listen for \($0.formatted()) \($0 == 1 ? "hour" : "hours")" })
            + ladder("plays", value: Double(plays), thresholds: self.plays, title: { "\($0.formatted()) Plays" }, detail: { "Reach \($0.formatted()) plays" })
            + ladder("songs", value: Double(uniqueSongs), thresholds: songs, title: { "\($0.formatted()) Different Songs" }, detail: { "Play \($0.formatted()) different songs" })
            + ladder("artists", value: Double(uniqueArtists), thresholds: artists, title: { "\($0.formatted()) Different Artists" }, detail: { "Play \($0.formatted()) different artists" })
            + ladder("streak", value: Double(longestStreak), thresholds: streaks, title: { "\($0.formatted())-Day Streak" }, detail: { "Listen \($0.formatted()) days in a row" })
    }
}

public struct StatisticsStreakRun: Codable, Hashable, Sendable, Identifiable {
    public var startDay: Int
    public var endDay: Int

    public init(startDay: Int, endDay: Int) {
        self.startDay = startDay
        self.endDay = endDay
    }

    public var length: Int { endDay - startDay + 1 }
    public var id: Int { startDay }
}

public struct StreakReport: Codable, Hashable, Sendable {
    public var today: Int
    public var current: StatisticsStreakRun?
    public var longest: StatisticsStreakRun?
    public var runs: [StatisticsStreakRun]
    public var qualifyingDayCount: Int
    public var listenedToday: Bool
    public var milestones: [StatisticsMilestone]
    public var recentQualifyingDays: [Int]

    public var currentLength: Int { current?.length ?? 0 }
    public var longestLength: Int { longest?.length ?? 0 }
}

public enum StatisticsStreaks {
    public static func runs(_ days: [Int]) -> [StatisticsStreakRun] {
        var result: [StatisticsStreakRun] = []
        for day in days {
            if let last = result.last, day <= last.endDay + 1 {
                result[result.count - 1].endDay = max(last.endDay, day)
            } else {
                result.append(StatisticsStreakRun(startDay: day, endDay: day))
            }
        }
        return result
    }

    public static func longest(in days: [Int]) -> Int {
        runs(days).map(\.length).max() ?? 0
    }

    public static func report(qualifyingDays: [Int], today: Int, recentWindow: Int = 84) -> StreakReport {
        let days = qualifyingDays.filter { $0 <= today }
        let all = runs(days)
        let current = all.last.flatMap { $0.endDay >= today - 1 ? $0 : nil }
        let longest = all.reduce(nil as StatisticsStreakRun?) { best, run in
            guard let best else { return run }
            return run.length > best.length ? run : best
        }
        let longestLength = longest?.length ?? 0
        var milestones: [StatisticsMilestone] = []
        for threshold in StatisticsMilestones.streaks {
            if threshold <= longestLength, let run = all.first(where: { $0.length >= threshold }) {
                milestones.append(StatisticsMilestone(
                    id: "streak-\(threshold)", title: "\(threshold.formatted())-Day Streak",
                    detail: "Listened \(threshold.formatted()) days in a row", achieved: true, progress: 1,
                    achievedDay: run.startDay + threshold - 1
                ))
            } else {
                milestones.append(StatisticsMilestone(
                    id: "streak-\(threshold)", title: "\(threshold.formatted())-Day Streak",
                    detail: "Listen \(threshold.formatted()) days in a row", achieved: false,
                    progress: Double(current?.length ?? 0) / Double(threshold)
                ))
                break
            }
        }
        return StreakReport(
            today: today, current: current, longest: longest,
            runs: Array(all.filter { $0.length >= 2 }.reversed().prefix(50)),
            qualifyingDayCount: days.count, listenedToday: days.last == today,
            milestones: milestones, recentQualifyingDays: days.filter { $0 > today - recentWindow }
        )
    }
}

public struct PeriodSummary: Codable, Hashable, Sendable {
    public var period: StatisticsPeriod
    public var totals = StatisticsTotals()
    public var activeDays = 0
    public var qualifyingDays = 0
    public var longestStreak = 0
    public var uniqueSongs = 0
    public var uniqueArtists = 0
    public var uniqueAlbums = 0
    public var topSongs: [StatisticsRankedEntry] = []
    public var topArtists: [StatisticsRankedEntry] = []
    public var topAlbums: [StatisticsRankedEntry] = []
    public var topGenres: [StatisticsRankedEntry] = []
    public var genreTaggedPlays = 0
    public var newSongs: [StatisticsRankedEntry] = []
    public var newSongCount = 0
    public var newArtists: [StatisticsRankedEntry] = []
    public var newArtistCount = 0
    public var daily: [StatisticsDayActivity] = []
    public var hourPlays = [Int](repeating: 0, count: 24)
    public var hourMs = [Int64](repeating: 0, count: 24)
    public var weekdayPlays = [Int](repeating: 0, count: 7)
    public var weekdayMs = [Int64](repeating: 0, count: 7)
    public var busiestDay: StatisticsDayActivity?
    public var milestones: [StatisticsMilestone] = []
    public var comparedToPrevious = false
    public var previousTotals: StatisticsTotals?
    public var trackedSince: Date?

    public init(period: StatisticsPeriod) {
        self.period = period
    }

    public var isEmpty: Bool { totals.events == 0 }

    public func entries(_ kind: StatisticsRankedEntry.Kind) -> [StatisticsRankedEntry] {
        switch kind {
        case .song: return topSongs
        case .artist: return topArtists
        case .album: return topAlbums
        case .genre: return topGenres
        }
    }
}

public struct StatisticsHeadline: Codable, Hashable, Sendable {
    public var revision = 0
    public var totals = StatisticsTotals()
    public var uniqueSongs = 0
    public var uniqueArtists = 0
    public var activeDays = 0
    public var trackedSince: Date?
    public var lastEventAt: Date?
    public var currentStreak = 0
    public var longestStreak = 0
    public var listenedToday = false
    public var today = StatisticsTotals()
    public var thisWeek = StatisticsTotals()
    public var lastWeek = StatisticsTotals()
    public var thisMonth = StatisticsTotals()
    public var importedEvents = 0

    public init() {}

    public var isEmpty: Bool { totals.events == 0 }
}

public struct TimelineEntry: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var song: StatisticsSongInfo
    public var startedAt: Date
    public var endedAt: Date
    public var listenedMs: Int64?
    public var trackDurationMs: Int64
    public var completed: Bool?
    public var skipped: Bool
    public var countsAsPlay: Bool
    public var wasShuffled: Bool
    public var isOffline: Bool
    public var imported: Bool
    public var tzOffset: Int
    public var day: Int
    public var sessionID: UUID
    public var fragments = 1
    var newSession: Bool
}

public struct TimelineFilter: Hashable, Sendable {
    public enum Outcome: String, CaseIterable, Sendable {
        case completed, skipped
    }

    public var search = ""
    public var startDay: Int?
    public var endDay: Int?
    public var artistKey: String?
    public var likedIDs: Set<String>?
    public var outcome: Outcome?
    public var offlineOnly = false

    public init() {}

    public var isActive: Bool {
        !search.trimmingCharacters(in: .whitespaces).isEmpty || startDay != nil || endDay != nil
            || artistKey != nil || likedIDs != nil || outcome != nil || offlineOnly
    }

    func matches(_ entry: TimelineEntry, needle: String) -> Bool {
        if let startDay, entry.day < startDay { return false }
        if let endDay, entry.day > endDay { return false }
        if offlineOnly, !entry.isOffline { return false }
        if let likedIDs, !likedIDs.contains(entry.song.videoId) { return false }
        if let artistKey, entry.song.artistKey != artistKey { return false }
        switch outcome {
        case .completed: if entry.completed != true { return false }
        case .skipped: if !entry.skipped { return false }
        case nil: break
        }
        guard !needle.isEmpty else { return true }
        return entry.song.title.lowercased().contains(needle)
            || entry.song.artist.lowercased().contains(needle)
            || (entry.song.album?.lowercased().contains(needle) ?? false)
    }
}

public struct TimelineCursor: Hashable, Sendable {
    public var month: String
    public var offset: Int
}

public struct TimelinePage: Sendable {
    public var entries: [TimelineEntry] = []
    public var next: TimelineCursor?
}

public struct StatisticsSessionSummary: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var startedAt: Date
    public var endedAt: Date
    public var tzOffset: Int
    public var listenedMs: Int64
    public var plays: Int
    public var entries: [TimelineEntry]
}

public struct DayDetail: Hashable, Sendable {
    public var day: Int
    public var totals = StatisticsTotals()
    public var uniqueSongs = 0
    public var sessions: [StatisticsSessionSummary] = []
    public var topSongs: [StatisticsRankedEntry] = []
    public var artists: [StatisticsRankedEntry] = []
    public var hourMs = [Int64](repeating: 0, count: 24)
    public var hourPlays = [Int](repeating: 0, count: 24)

    public var isEmpty: Bool { totals.events == 0 }
}

public struct ArtistSummary: Codable, Hashable, Sendable, Identifiable {
    public var key: String
    public var name: String
    public var artistId: String?
    public var artwork: String?
    public var plays: Int
    public var listenedMs: Int64
    public var songCount: Int
    public var firstAt: Date
    public var lastAt: Date
    public var firstDay: Int
    public var rank = 0

    public var id: String { key }
}

public struct StatisticsBucket: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var startDay: Int
    public var plays: Int
    public var listenedMs: Int64

    public init(id: String, startDay: Int, plays: Int = 0, listenedMs: Int64 = 0) {
        self.id = id
        self.startDay = startDay
        self.plays = plays
        self.listenedMs = listenedMs
    }
}

public struct ArtistInsights: Codable, Hashable, Sendable {
    public var artist: ArtistSummary
    public var artistCount: Int
    public var shareOfPlays: Double
    public var favourites: [StatisticsRankedEntry]
    public var firstSong: StatisticsSongInfo?
    public var monthly: [StatisticsBucket]
    public var recentDaily: [StatisticsDayActivity]
    public var recent = StatisticsCounter()
    public var previousRecent = StatisticsCounter()
    public var recentSongs: [StatisticsRankedEntry]
}

public enum EvolutionGranularity: String, Codable, CaseIterable, Sendable, Identifiable {
    case month, quarter, year

    public var id: String { rawValue }

    public func bucket(for day: Int) -> (id: String, startDay: Int) {
        let c = StatisticsDay.civil(day)
        switch self {
        case .month:
            return (StatisticsDay.monthKey(year: c.year, month: c.month), StatisticsDay.day(year: c.year, month: c.month, day: 1))
        case .quarter:
            let quarter = (c.month - 1) / 3
            return ("\(c.year)-Q\(quarter + 1)", StatisticsDay.day(year: c.year, month: quarter * 3 + 1, day: 1))
        case .year:
            return ("\(c.year)", StatisticsDay.day(year: c.year, month: 1, day: 1))
        }
    }

    public func nextStart(after startDay: Int) -> Int {
        let c = StatisticsDay.civil(startDay)
        let step = self == .month ? 1 : (self == .quarter ? 3 : 12)
        let index = c.year * 12 + c.month - 1 + step
        return StatisticsDay.day(year: index / 12, month: index % 12 + 1, day: 1)
    }
}

public struct EvolutionShare: Codable, Hashable, Sendable, Identifiable {
    public var key: String
    public var name: String
    public var plays: Int
    public var share: Double

    public var id: String { key }
}

public struct EvolutionBucket: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var startDay: Int
    public var listenedMs: Int64 = 0
    public var plays = 0
    public var untimedPlays = 0
    public var activeDays = 0
    public var uniqueSongs = 0
    public var uniqueArtists = 0
    public var newSongs = 0
    public var newArtists = 0
    public var genreTaggedPlays = 0
    public var topArtists: [EvolutionShare] = []
    public var topGenres: [EvolutionShare] = []

    public var playsPerActiveDay: Double { activeDays > 0 ? Double(plays) / Double(activeDays) : 0 }
    public var discoveryRate: Double { uniqueSongs > 0 ? Double(newSongs) / Double(uniqueSongs) : 0 }
}

public struct EvolutionSeries: Codable, Hashable, Sendable, Identifiable {
    public var key: String
    public var name: String
    public var plays: [Int]
    public var shares: [Double]

    public var id: String { key }
}

public struct EvolutionReport: Codable, Hashable, Sendable {
    public var granularity: EvolutionGranularity
    public var buckets: [EvolutionBucket] = []
    public var artistSeries: [EvolutionSeries] = []
    public var genreSeries: [EvolutionSeries] = []
    public var trackedSince: Date?

    public var isEmpty: Bool { buckets.allSatisfy { $0.plays == 0 } }
}
