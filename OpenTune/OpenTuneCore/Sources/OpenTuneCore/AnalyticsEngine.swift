import Foundation

public struct TimeBucketStats: Codable, Hashable, Sendable {
    public var label: String
    public var startDate: Date
    public var playCount: Int
    public var totalDurationMs: Int64

    public init(label: String, startDate: Date, playCount: Int, totalDurationMs: Int64) {
        self.label = label
        self.startDate = startDate
        self.playCount = playCount
        self.totalDurationMs = totalDurationMs
    }
}

public struct RankedItem: Codable, Hashable, Sendable {
    public var name: String
    public var id: String?
    public var playCount: Int
    public var totalDurationMs: Int64

    public init(name: String, id: String? = nil, playCount: Int, totalDurationMs: Int64) {
        self.name = name
        self.id = id
        self.playCount = playCount
        self.totalDurationMs = totalDurationMs
    }
}

public struct ListeningMilestone: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var description: String
    public var achieved: Bool
    public var progress: Double

    public init(id: String, title: String, description: String, achieved: Bool, progress: Double) {
        self.id = id
        self.title = title
        self.description = description
        self.achieved = achieved
        self.progress = min(1.0, max(0.0, progress))
    }
}

public struct ListeningStats: Codable, Hashable, Sendable {
    public var totalPlays: Int
    public var totalListeningTimeMs: Int64
    public var uniqueSongsCount: Int
    public var uniqueArtistsCount: Int
    public var topTracks: [RankedItem]
    public var topArtists: [RankedItem]
    public var topAlbums: [RankedItem]
    public var dailyBuckets: [TimeBucketStats]
    public var weeklyBuckets: [TimeBucketStats]
    public var monthlyBuckets: [TimeBucketStats]
    public var currentStreakDays: Int
    public var longestStreakDays: Int
    public var completionRate: Double
    public var repeatRate: Double
    public var milestones: [ListeningMilestone]

    public static let empty = ListeningStats(
        totalPlays: 0,
        totalListeningTimeMs: 0,
        uniqueSongsCount: 0,
        uniqueArtistsCount: 0,
        topTracks: [],
        topArtists: [],
        topAlbums: [],
        dailyBuckets: [],
        weeklyBuckets: [],
        monthlyBuckets: [],
        currentStreakDays: 0,
        longestStreakDays: 0,
        completionRate: 0,
        repeatRate: 0,
        milestones: []
    )
}

public enum AnalyticsEngine {
    public static func computeStats(
        from store: LibraryStore,
        now: Date = Date(),
        topLimit: Int = 10
    ) -> ListeningStats {
        let history = store.history
        let skips = store.skips
        let totalPlays = history.count

        var totalListeningTimeMs: Int64 = 0
        var uniqueSongIds = Set<String>()
        var uniqueArtists = Set<String>()
        var repeatPlays = 0
        var completedCount = 0
        var completionDenominator = 0

        var trackAgg: [String: (name: String, count: Int, durationMs: Int64)] = [:]
        var artistAgg: [String: (id: String?, count: Int, durationMs: Int64)] = [:]
        var albumAgg: [String: (id: String?, count: Int, durationMs: Int64)] = [:]

        for record in history.reversed() {
            let song = record.song
            let listened = record.durationListenedMs ?? song.durationMs
            totalListeningTimeMs += max(0, listened)

            if !uniqueSongIds.insert(song.videoId).inserted {
                repeatPlays += 1
            }
            if !song.artist.isEmpty {
                uniqueArtists.insert(song.artist)
            }

            if let completed = record.completed {
                completionDenominator += 1
                if completed { completedCount += 1 }
            }

            var t = trackAgg[song.videoId] ?? (song.title, 0, 0)
            t.count += 1
            t.durationMs += max(0, listened)
            trackAgg[song.videoId] = t

            if !song.artist.isEmpty {
                var a = artistAgg[song.artist] ?? (song.artistId, 0, 0)
                a.count += 1
                a.durationMs += max(0, listened)
                artistAgg[song.artist] = a
            }

            if let album = song.albumName, !album.isEmpty {
                var al = albumAgg[album] ?? (song.albumId, 0, 0)
                al.count += 1
                al.durationMs += max(0, listened)
                albumAgg[album] = al
            }
        }

        let topTracks = trackAgg
            .map { RankedItem(name: $0.value.name, id: $0.key, playCount: $0.value.count, totalDurationMs: $0.value.durationMs) }
            .sorted { $0.playCount != $1.playCount ? $0.playCount > $1.playCount : $0.totalDurationMs > $1.totalDurationMs }
            .prefix(topLimit)
            .map { $0 }

        let topArtists = artistAgg
            .map { RankedItem(name: $0.key, id: $0.value.id, playCount: $0.value.count, totalDurationMs: $0.value.durationMs) }
            .sorted { $0.playCount != $1.playCount ? $0.playCount > $1.playCount : $0.totalDurationMs > $1.totalDurationMs }
            .prefix(topLimit)
            .map { $0 }

        let topAlbums = albumAgg
            .map { RankedItem(name: $0.key, id: $0.value.id, playCount: $0.value.count, totalDurationMs: $0.value.durationMs) }
            .sorted { $0.playCount != $1.playCount ? $0.playCount > $1.playCount : $0.totalDurationMs > $1.totalDurationMs }
            .prefix(topLimit)
            .map { $0 }

        let completionRate: Double
        if completionDenominator > 0 {
            completionRate = Double(completedCount) / Double(completionDenominator)
        } else if totalPlays + skips.count > 0 {
            completionRate = Double(totalPlays) / Double(totalPlays + skips.count)
        } else {
            completionRate = 0
        }

        let repeatRate = totalPlays > 0 ? Double(repeatPlays) / Double(totalPlays) : 0
        let (currentStreak, longestStreak) = computeStreaks(from: history, now: now)

        let dailyBuckets = computeBuckets(history: history, component: .day, count: 14, now: now, format: "yyyy-MM-dd")
        let weeklyBuckets = computeBuckets(history: history, component: .weekOfYear, count: 8, now: now, format: "yyyy-'W'ww")
        let monthlyBuckets = computeBuckets(history: history, component: .month, count: 6, now: now, format: "yyyy-MM")

        let milestones = buildMilestones(
            totalPlays: totalPlays,
            totalMs: totalListeningTimeMs,
            uniqueSongs: uniqueSongIds.count,
            longestStreak: longestStreak
        )

        return ListeningStats(
            totalPlays: totalPlays,
            totalListeningTimeMs: totalListeningTimeMs,
            uniqueSongsCount: uniqueSongIds.count,
            uniqueArtistsCount: uniqueArtists.count,
            topTracks: topTracks,
            topArtists: topArtists,
            topAlbums: topAlbums,
            dailyBuckets: dailyBuckets,
            weeklyBuckets: weeklyBuckets,
            monthlyBuckets: monthlyBuckets,
            currentStreakDays: currentStreak,
            longestStreakDays: longestStreak,
            completionRate: completionRate,
            repeatRate: repeatRate,
            milestones: milestones
        )
    }

    private static func computeStreaks(from history: [PlayRecord], now: Date) -> (current: Int, longest: Int) {
        guard !history.isEmpty else { return (0, 0) }
        let calendar = Calendar.current
        let days = Set(history.map { calendar.startOfDay(for: $0.playedAt) }).sorted()
        guard !days.isEmpty else { return (0, 0) }

        var longest = 1
        var run = 1
        for i in 1..<days.count {
            if let nextDay = calendar.date(byAdding: .day, value: 1, to: days[i - 1]),
               calendar.isDate(nextDay, inSameDayAs: days[i]) {
                run += 1
                longest = max(longest, run)
            } else {
                run = 1
            }
        }

        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        var current = 0
        if let lastDay = days.last, calendar.isDate(lastDay, inSameDayAs: today) || calendar.isDate(lastDay, inSameDayAs: yesterday) {
            current = 1
            var cursor = lastDay
            for day in days.dropLast().reversed() {
                if let expectedPrev = calendar.date(byAdding: .day, value: -1, to: cursor),
                   calendar.isDate(day, inSameDayAs: expectedPrev) {
                    current += 1
                    cursor = day
                } else {
                    break
                }
            }
        }
        return (current, longest)
    }

    private static func computeBuckets(
        history: [PlayRecord],
        component: Calendar.Component,
        count: Int,
        now: Date,
        format: String
    ) -> [TimeBucketStats] {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format

        var buckets: [TimeBucketStats] = []
        for offset in stride(from: count - 1, through: 0, by: -1) {
            guard let anchor = calendar.date(byAdding: component, value: -offset, to: now),
                  let interval = calendar.dateInterval(of: component, for: anchor) else { continue }
            let matching = history.filter { interval.contains($0.playedAt) }
            let duration = matching.reduce(Int64(0)) { $0 + max(0, $1.durationListenedMs ?? $1.song.durationMs) }
            buckets.append(TimeBucketStats(
                label: formatter.string(from: interval.start),
                startDate: interval.start,
                playCount: matching.count,
                totalDurationMs: duration
            ))
        }
        return buckets
    }

    private static func buildMilestones(
        totalPlays: Int,
        totalMs: Int64,
        uniqueSongs: Int,
        longestStreak: Int
    ) -> [ListeningMilestone] {
        let hours = Double(totalMs) / 3_600_000.0
        return [
            ListeningMilestone(
                id: "plays-50",
                title: "First 50 Plays",
                description: "Listen to 50 tracks",
                achieved: totalPlays >= 50,
                progress: Double(totalPlays) / 50.0
            ),
            ListeningMilestone(
                id: "plays-250",
                title: "Dedicated Listener",
                description: "Reach 250 total plays",
                achieved: totalPlays >= 250,
                progress: Double(totalPlays) / 250.0
            ),
            ListeningMilestone(
                id: "hours-10",
                title: "10 Hours Tuned In",
                description: "Listen for 10 hours total",
                achieved: hours >= 10,
                progress: hours / 10.0
            ),
            ListeningMilestone(
                id: "songs-100",
                title: "Explorer",
                description: "Play 100 unique songs",
                achieved: uniqueSongs >= 100,
                progress: Double(uniqueSongs) / 100.0
            ),
            ListeningMilestone(
                id: "streak-7",
                title: "7-Day Streak",
                description: "Listen every day for a week",
                achieved: longestStreak >= 7,
                progress: Double(longestStreak) / 7.0
            ),
        ]
    }
}
