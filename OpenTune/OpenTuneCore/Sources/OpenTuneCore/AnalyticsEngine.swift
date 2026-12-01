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
    public var subtitle: String?
    public var artworkURL: String?

    public init(
        name: String, id: String? = nil, playCount: Int, totalDurationMs: Int64,
        subtitle: String? = nil, artworkURL: String? = nil
    ) {
        self.name = name
        self.id = id
        self.playCount = playCount
        self.totalDurationMs = totalDurationMs
        self.subtitle = subtitle
        self.artworkURL = artworkURL
    }
}

public struct DistributionBucket: Codable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var label: String
    public var playCount: Int
    public var totalDurationMs: Int64

    public init(id: Int, label: String, playCount: Int = 0, totalDurationMs: Int64 = 0) {
        self.id = id
        self.label = label
        self.playCount = playCount
        self.totalDurationMs = totalDurationMs
    }
}

public struct ListeningInsights: Codable, Hashable, Sendable {
    public var hourly: [DistributionBucket] = []
    public var weekdays: [DistributionBucket] = []
    public var topGenres: [RankedItem] = []
    public var decades: [RankedItem] = []
    public var recentTopTracks: [RankedItem] = []
    public var recentTopArtists: [RankedItem] = []
    public var recentTopAlbums: [RankedItem] = []
    public var todayMs: Int64 = 0
    public var thisWeekMs: Int64 = 0
    public var lastWeekMs: Int64 = 0
    public var thisMonthMs: Int64 = 0
    public var last30DaysMs: Int64 = 0
    public var activeDays: Int = 0
    public var firstPlayDate: Date?
    public var busiestDay: TimeBucketStats?
    public var sessionCount: Int = 0
    public var averageSessionMs: Int64 = 0
    public var longestSessionMs: Int64 = 0
    public var skipCount: Int = 0
    public var skipRate: Double = 0
    public var mostSkipped: RankedItem?
    public var newSongsLast30Days: Int = 0
    public var newArtistsLast30Days: Int = 0
    public var topArtistShare: Double = 0
    public var averageTrackMs: Int64 = 0
    public var librarySongCount: Int = 0
    public var likedCount: Int = 0
    public var playlistCount: Int = 0
    public var downloadCount: Int = 0
    public var libraryDurationMs: Int64 = 0
    public var unplayedLibrarySongs: Int = 0

    public init() {}

    public var peakHour: DistributionBucket? {
        hourly.max { $0.playCount < $1.playCount }.flatMap { $0.playCount > 0 ? $0 : nil }
    }

    public var peakWeekday: DistributionBucket? {
        weekdays.max { $0.playCount < $1.playCount }.flatMap { $0.playCount > 0 ? $0 : nil }
    }

    public var averageDailyMsLast30Days: Int64 { last30DaysMs / 30 }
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
    public var insights = ListeningInsights()

    public init(
        totalPlays: Int, totalListeningTimeMs: Int64, uniqueSongsCount: Int, uniqueArtistsCount: Int,
        topTracks: [RankedItem], topArtists: [RankedItem], topAlbums: [RankedItem],
        dailyBuckets: [TimeBucketStats], weeklyBuckets: [TimeBucketStats], monthlyBuckets: [TimeBucketStats],
        currentStreakDays: Int, longestStreakDays: Int, completionRate: Double, repeatRate: Double,
        milestones: [ListeningMilestone], insights: ListeningInsights = ListeningInsights()
    ) {
        self.totalPlays = totalPlays
        self.totalListeningTimeMs = totalListeningTimeMs
        self.uniqueSongsCount = uniqueSongsCount
        self.uniqueArtistsCount = uniqueArtistsCount
        self.topTracks = topTracks
        self.topArtists = topArtists
        self.topAlbums = topAlbums
        self.dailyBuckets = dailyBuckets
        self.weeklyBuckets = weeklyBuckets
        self.monthlyBuckets = monthlyBuckets
        self.currentStreakDays = currentStreakDays
        self.longestStreakDays = longestStreakDays
        self.completionRate = completionRate
        self.repeatRate = repeatRate
        self.milestones = milestones
        self.insights = insights
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalPlays = try c.decodeIfPresent(Int.self, forKey: .totalPlays) ?? 0
        totalListeningTimeMs = try c.decodeIfPresent(Int64.self, forKey: .totalListeningTimeMs) ?? 0
        uniqueSongsCount = try c.decodeIfPresent(Int.self, forKey: .uniqueSongsCount) ?? 0
        uniqueArtistsCount = try c.decodeIfPresent(Int.self, forKey: .uniqueArtistsCount) ?? 0
        topTracks = try c.decodeIfPresent([RankedItem].self, forKey: .topTracks) ?? []
        topArtists = try c.decodeIfPresent([RankedItem].self, forKey: .topArtists) ?? []
        topAlbums = try c.decodeIfPresent([RankedItem].self, forKey: .topAlbums) ?? []
        dailyBuckets = try c.decodeIfPresent([TimeBucketStats].self, forKey: .dailyBuckets) ?? []
        weeklyBuckets = try c.decodeIfPresent([TimeBucketStats].self, forKey: .weeklyBuckets) ?? []
        monthlyBuckets = try c.decodeIfPresent([TimeBucketStats].self, forKey: .monthlyBuckets) ?? []
        currentStreakDays = try c.decodeIfPresent(Int.self, forKey: .currentStreakDays) ?? 0
        longestStreakDays = try c.decodeIfPresent(Int.self, forKey: .longestStreakDays) ?? 0
        completionRate = try c.decodeIfPresent(Double.self, forKey: .completionRate) ?? 0
        repeatRate = try c.decodeIfPresent(Double.self, forKey: .repeatRate) ?? 0
        milestones = try c.decodeIfPresent([ListeningMilestone].self, forKey: .milestones) ?? []
        insights = try c.decodeIfPresent(ListeningInsights.self, forKey: .insights) ?? ListeningInsights()
    }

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

        var trackAgg: [String: Aggregate] = [:]
        var artistAgg: [String: Aggregate] = [:]
        var albumAgg: [String: Aggregate] = [:]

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

            trackAgg[song.videoId, default: Aggregate(name: song.title, id: song.videoId, subtitle: song.artist)]
                .add(listened, artwork: song.thumbnailUrl)

            if !song.artist.isEmpty {
                artistAgg[song.artist, default: Aggregate(name: song.artist, id: song.artistId)]
                    .add(listened, artwork: song.thumbnailUrl)
            }

            if let album = song.albumName, !album.isEmpty {
                albumAgg[album, default: Aggregate(name: album, id: song.albumId, subtitle: song.artist)]
                    .add(listened, artwork: song.thumbnailUrl)
            }
        }

        let topTracks = ranked(trackAgg, limit: topLimit)
        let topArtists = ranked(artistAgg, limit: topLimit)
        let topAlbums = ranked(albumAgg, limit: topLimit)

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
            uniqueArtists: uniqueArtists.count,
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
            milestones: milestones,
            insights: computeInsights(
                from: store, history: history, skips: skips, totalListeningTimeMs: totalListeningTimeMs,
                topArtist: topArtists.first, dailyBuckets: dailyBuckets, now: now, topLimit: topLimit
            )
        )
    }

    private struct Aggregate {
        var name: String
        var id: String?
        var subtitle: String?
        var artwork: String?
        var count = 0
        var durationMs: Int64 = 0

        init(name: String, id: String? = nil, subtitle: String? = nil) {
            self.name = name
            self.id = id
            self.subtitle = subtitle
        }

        mutating func add(_ listened: Int64, artwork: String? = nil) {
            count += 1
            durationMs += max(0, listened)
            if self.artwork == nil, let artwork, !artwork.isEmpty { self.artwork = artwork }
        }
    }

    private static func ranked(_ aggregates: [String: Aggregate], limit: Int) -> [RankedItem] {
        aggregates.values
            .map {
                RankedItem(
                    name: $0.name, id: $0.id, playCount: $0.count, totalDurationMs: $0.durationMs,
                    subtitle: $0.subtitle, artworkURL: $0.artwork
                )
            }
            .sorted {
                if $0.playCount != $1.playCount { return $0.playCount > $1.playCount }
                if $0.totalDurationMs != $1.totalDurationMs { return $0.totalDurationMs > $1.totalDurationMs }
                return $0.name < $1.name
            }
            .prefix(limit)
            .map { $0 }
    }

    private static let sessionGap: TimeInterval = 30 * 60

    private static func computeInsights(
        from store: LibraryStore,
        history: [PlayRecord],
        skips: [SkipRecord],
        totalListeningTimeMs: Int64,
        topArtist: RankedItem?,
        dailyBuckets: [TimeBucketStats],
        now: Date,
        topLimit: Int
    ) -> ListeningInsights {
        var insights = ListeningInsights()
        let calendar = Calendar.current

        let hourFormatter = DateFormatter()
        hourFormatter.setLocalizedDateFormatFromTemplate("j")
        insights.hourly = (0..<24).map { hour in
            let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: now) ?? now
            return DistributionBucket(id: hour, label: hourFormatter.string(from: date))
        }
        let symbols = calendar.shortWeekdaySymbols
        let weekdayOrder = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 }
        insights.weekdays = weekdayOrder.map { DistributionBucket(id: $0 + 1, label: symbols[$0]) }
        let weekdaySlot = Dictionary(uniqueKeysWithValues: weekdayOrder.enumerated().map { ($0.element + 1, $0.offset) })

        let today = calendar.startOfDay(for: now)
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)
        let lastWeek = calendar.date(byAdding: .weekOfYear, value: -1, to: now).flatMap { calendar.dateInterval(of: .weekOfYear, for: $0) }
        let thisMonth = calendar.dateInterval(of: .month, for: now)
        let recentCutoff = now.addingTimeInterval(-30 * 86_400)

        var genreAgg: [String: Aggregate] = [:]
        var decadeAgg: [Int: Aggregate] = [:]
        var recentTracks: [String: Aggregate] = [:]
        var recentArtists: [String: Aggregate] = [:]
        var recentAlbums: [String: Aggregate] = [:]
        var firstPlayBySong: [String: Date] = [:]
        var firstPlayByArtist: [String: Date] = [:]
        var perDay: [Date: (count: Int, durationMs: Int64)] = [:]
        var titles: [String: Song] = [:]
        var trackLengthTotal: Int64 = 0
        var trackLengthCount: Int64 = 0

        let chronological = history.sorted { $0.playedAt < $1.playedAt }
        var sessionStart: Date?
        var sessionEnd: Date?
        var sessionLengths: [TimeInterval] = []

        for record in chronological {
            let song = record.song
            let listened = max(0, record.durationListenedMs ?? song.durationMs)
            let played = record.playedAt
            titles[song.videoId] = song

            let hour = calendar.component(.hour, from: played)
            insights.hourly[hour].playCount += 1
            insights.hourly[hour].totalDurationMs += listened
            if let slot = weekdaySlot[calendar.component(.weekday, from: played)] {
                insights.weekdays[slot].playCount += 1
                insights.weekdays[slot].totalDurationMs += listened
            }

            let day = calendar.startOfDay(for: played)
            perDay[day, default: (0, 0)].count += 1
            perDay[day, default: (0, 0)].durationMs += listened
            if day == today { insights.todayMs += listened }
            if thisWeek?.contains(played) == true { insights.thisWeekMs += listened }
            if lastWeek?.contains(played) == true { insights.lastWeekMs += listened }
            if thisMonth?.contains(played) == true { insights.thisMonthMs += listened }

            if let genre = song.genre?.trimmingCharacters(in: .whitespaces), !genre.isEmpty {
                genreAgg[genre.lowercased(), default: Aggregate(name: genre)].add(listened)
            }
            if let year = song.releaseYear, year > 1900 {
                let decade = year / 10 * 10
                decadeAgg[decade, default: Aggregate(name: "\(decade)s")].add(listened)
            }
            if song.durationMs > 0 {
                trackLengthTotal += song.durationMs
                trackLengthCount += 1
            }

            if firstPlayBySong[song.videoId] == nil { firstPlayBySong[song.videoId] = played }
            if !song.artist.isEmpty, firstPlayByArtist[song.artist] == nil { firstPlayByArtist[song.artist] = played }

            if played >= recentCutoff {
                insights.last30DaysMs += listened
                recentTracks[song.videoId, default: Aggregate(name: song.title, id: song.videoId, subtitle: song.artist)]
                    .add(listened, artwork: song.thumbnailUrl)
                if !song.artist.isEmpty {
                    recentArtists[song.artist, default: Aggregate(name: song.artist, id: song.artistId)]
                        .add(listened, artwork: song.thumbnailUrl)
                }
                if let album = song.albumName, !album.isEmpty {
                    recentAlbums[album, default: Aggregate(name: album, id: song.albumId, subtitle: song.artist)]
                        .add(listened, artwork: song.thumbnailUrl)
                }
            }

            let end = played.addingTimeInterval(Double(listened) / 1000)
            if let currentEnd = sessionEnd, played.timeIntervalSince(currentEnd) <= sessionGap {
                sessionEnd = max(currentEnd, end)
            } else {
                if let start = sessionStart, let finished = sessionEnd { sessionLengths.append(finished.timeIntervalSince(start)) }
                sessionStart = played
                sessionEnd = end
            }
        }
        if let start = sessionStart, let finished = sessionEnd { sessionLengths.append(finished.timeIntervalSince(start)) }

        insights.sessionCount = sessionLengths.count
        if !sessionLengths.isEmpty {
            insights.averageSessionMs = Int64(sessionLengths.reduce(0, +) / Double(sessionLengths.count) * 1000)
            insights.longestSessionMs = Int64((sessionLengths.max() ?? 0) * 1000)
        }
        insights.activeDays = perDay.count
        insights.firstPlayDate = chronological.first?.playedAt
        if let busiest = perDay.max(by: { $0.value.count != $1.value.count ? $0.value.count < $1.value.count : $0.key < $1.key }) {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            insights.busiestDay = TimeBucketStats(
                label: formatter.string(from: busiest.key), startDate: busiest.key,
                playCount: busiest.value.count, totalDurationMs: busiest.value.durationMs
            )
        }
        insights.topGenres = ranked(Dictionary(uniqueKeysWithValues: genreAgg.map { ($0.key, $0.value) }), limit: 6)
        insights.decades = decadeAgg.sorted { $0.key < $1.key }.map {
            RankedItem(name: $0.value.name, playCount: $0.value.count, totalDurationMs: $0.value.durationMs)
        }
        insights.recentTopTracks = ranked(recentTracks, limit: topLimit)
        insights.recentTopArtists = ranked(recentArtists, limit: topLimit)
        insights.recentTopAlbums = ranked(recentAlbums, limit: topLimit)
        insights.newSongsLast30Days = firstPlayBySong.values.filter { $0 >= recentCutoff }.count
        insights.newArtistsLast30Days = firstPlayByArtist.values.filter { $0 >= recentCutoff }.count
        if let topArtist, totalListeningTimeMs > 0 {
            insights.topArtistShare = Double(topArtist.totalDurationMs) / Double(totalListeningTimeMs)
        }
        if trackLengthCount > 0 { insights.averageTrackMs = trackLengthTotal / trackLengthCount }

        insights.skipCount = skips.count
        if history.count + skips.count > 0 {
            insights.skipRate = Double(skips.count) / Double(history.count + skips.count)
        }
        var skipCounts: [String: Int] = [:]
        for skip in skips { skipCounts[skip.videoId, default: 0] += 1 }

        let librarySongs = store.allLibrarySongs()
        for song in librarySongs where titles[song.videoId] == nil { titles[song.videoId] = song }
        if let worst = skipCounts.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key }),
           worst.value > 1, let song = titles[worst.key] {
            insights.mostSkipped = RankedItem(
                name: song.title, id: song.videoId, playCount: worst.value, totalDurationMs: 0,
                subtitle: song.artist, artworkURL: song.thumbnailUrl
            )
        }

        insights.librarySongCount = librarySongs.count
        insights.libraryDurationMs = librarySongs.reduce(Int64(0)) { $0 + max(0, $1.durationMs) }
        insights.unplayedLibrarySongs = librarySongs.filter { firstPlayBySong[$0.videoId] == nil }.count
        insights.likedCount = store.liked.count
        insights.playlistCount = store.playlists.count
        insights.downloadCount = store.downloads.count
        return insights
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
        uniqueArtists: Int,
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
            ListeningMilestone(
                id: "plays-1000",
                title: "1,000 Plays",
                description: "Reach 1,000 total plays",
                achieved: totalPlays >= 1_000,
                progress: Double(totalPlays) / 1_000.0
            ),
            ListeningMilestone(
                id: "hours-100",
                title: "100 Hours Tuned In",
                description: "Listen for 100 hours total",
                achieved: hours >= 100,
                progress: hours / 100.0
            ),
            ListeningMilestone(
                id: "artists-50",
                title: "Wide Taste",
                description: "Play songs from 50 different artists",
                achieved: uniqueArtists >= 50,
                progress: Double(uniqueArtists) / 50.0
            ),
            ListeningMilestone(
                id: "streak-30",
                title: "30-Day Streak",
                description: "Listen every day for a month",
                achieved: longestStreak >= 30,
                progress: Double(longestStreak) / 30.0
            ),
        ]
    }
}
