import Foundation

public actor ListeningStatisticsStore {
    public static let shared = ListeningStatisticsStore(cache: .shared) {
        OpenTuneCacheLocations.authoritativeRoot.appendingPathComponent("ListeningStatistics", isDirectory: true)
    }

    public static let sessionGap: TimeInterval = 30 * 60
    public static let resumeWindow: TimeInterval = 5 * 60

    public enum RecordOutcome: Sendable, Equatable {
        case recorded, merged, duplicate, failed
    }

    private struct Accumulator {
        var totals = StatisticsTotals()
        var counters: [String: StatisticsCounter] = [:]
        var daily: [StatisticsDayActivity] = []
        var hourPlays = [Int](repeating: 0, count: 24)
        var hourMs = [Int64](repeating: 0, count: 24)
        var weekdayPlays = [Int](repeating: 0, count: 7)
        var weekdayMs = [Int64](repeating: 0, count: 7)

        mutating func add(_ day: ListeningDayRollup) {
            totals.add(day.totals)
            for (id, counter) in day.songs { counters[id, default: StatisticsCounter()].add(counter) }
            daily.append(StatisticsDayActivity(day))
            for hour in 0..<24 {
                hourPlays[hour] += day.hourPlays[hour]
                hourMs[hour] += day.hourMs[hour]
            }
            let weekday = StatisticsDay.weekdayIndex(day.day)
            weekdayPlays[weekday] += day.totals.plays
            weekdayMs[weekday] += day.totals.listenedMs
        }
    }

    private let directoryProvider: @Sendable () -> URL
    private let cache: ListeningStatisticsCache?
    private var openLog: ListeningEventLog?
    private var index = ListeningStatisticsIndex()
    private var songs: [String: StatisticsSongInfo] = [:]
    private var months: [String: ListeningMonthRollup] = [:]
    private var dirtyMonths: Set<String> = []
    private var indexDirty = false
    private var migrationDone = false
    private var parsed: (month: String, revision: Int, entries: [TimelineEntry])?
    private var artistMemo: (revision: Int, songsRevision: Int, list: [ArtistSummary], firstDays: [String: Int])?

    public init(cache: ListeningStatisticsCache? = nil, directory: @escaping @Sendable () -> URL) {
        self.cache = cache
        directoryProvider = directory
    }

    private func url(_ name: String, in log: ListeningEventLog) -> URL {
        log.directory.appendingPathComponent(name)
    }

    private func rollupURL(_ month: String, in log: ListeningEventLog) -> URL {
        url("rollup-\(month).json", in: log)
    }

    @discardableResult
    private func open() -> ListeningEventLog {
        if let openLog { return openLog }
        let log = ListeningEventLog(directory: directoryProvider())
        openLog = log
        let dictionary = log.readSongs()
        songs = dictionary.songs
        if dictionary.lines > max(64, dictionary.songs.count * 2) { log.rewriteSongs(songs) }
        migrationDone = FileManager.default.fileExists(atPath: url("migration.json", in: log).path)
        let logMonths = log.months()
        if let data = try? Data(contentsOf: url("index.json", in: log)),
           let stored = try? JSONDecoder().decode(ListeningStatisticsIndex.self, from: data),
           stored.schema == ListeningStatisticsIndex.currentSchema {
            index = stored
            reconcile(logMonths, log: log)
        } else if !logMonths.isEmpty {
            rebuildAggregates(log)
        }
        return log
    }

    private func reconcile(_ logMonths: [String], log: ListeningEventLog) {
        var consistent = Set(index.logOffsets.keys).isSubset(of: logMonths)
        for month in logMonths where consistent {
            let size = log.size(month: month)
            let known = index.logOffsets[month] ?? 0
            if size < known {
                consistent = false
            } else if size > known {
                guard var rollup = known == 0 && index.monthRevisions[month] == nil
                    ? ListeningMonthRollup(month: month) : storedRollup(month, log: log) else {
                    consistent = false
                    break
                }
                for record in log.read(month: month, from: known) {
                    ListeningAggregator.apply(record, month: &rollup, index: &index)
                }
                months[month] = rollup
                dirtyMonths.insert(month)
                index.logOffsets[month] = size
                index.monthRevisions[month, default: 0] += 1
                index.revision += 1
                indexDirty = true
            }
        }
        if consistent { persist(log) } else { rebuildAggregates(log) }
    }

    private func storedRollup(_ month: String, log: ListeningEventLog) -> ListeningMonthRollup? {
        guard let data = try? Data(contentsOf: rollupURL(month, in: log)),
              let rollup = try? JSONDecoder().decode(ListeningMonthRollup.self, from: data),
              rollup.logOffset == (index.logOffsets[month] ?? 0) else { return nil }
        return rollup
    }

    private func rebuildAggregates(_ log: ListeningEventLog) {
        months.removeAll()
        dirtyMonths.removeAll()
        parsed = nil
        artistMemo = nil
        var fresh = ListeningStatisticsIndex()
        fresh.revision = index.revision + 1
        fresh.songsRevision = index.songsRevision
        let names = (try? FileManager.default.contentsOfDirectory(atPath: log.directory.path)) ?? []
        for name in names where name.hasPrefix("rollup-") {
            try? FileManager.default.removeItem(at: url(name, in: log))
        }
        for month in log.months() {
            let size = log.size(month: month)
            var rollup = ListeningMonthRollup(month: month)
            for record in log.read(month: month) {
                ListeningAggregator.apply(record, month: &rollup, index: &fresh)
            }
            rollup.logOffset = size
            write(rollup, to: rollupURL(month, in: log))
            fresh.logOffsets[month] = size
            fresh.monthRevisions[month] = (index.monthRevisions[month] ?? 0) + 1
        }
        index = fresh
        indexDirty = false
        write(index, to: url("index.json", in: log))
    }

    private func write<Value: Encodable>(_ value: Value, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func markMigrated(_ log: ListeningEventLog) {
        migrationDone = true
        try? Data("{}".utf8).write(to: url("migration.json", in: log), options: .atomic)
    }

    private func persist(_ log: ListeningEventLog) {
        for month in dirtyMonths.sorted() {
            guard var rollup = months[month] else { continue }
            rollup.logOffset = index.logOffsets[month] ?? 0
            months[month] = rollup
            write(rollup, to: rollupURL(month, in: log))
        }
        dirtyMonths.removeAll()
        if indexDirty {
            write(index, to: url("index.json", in: log))
            indexDirty = false
        }
        let keep = Set(months.keys.sorted().suffix(2))
        months = months.filter { keep.contains($0.key) }
    }

    private func rollup(_ month: String) -> ListeningMonthRollup? {
        if let loaded = months[month] { return loaded }
        guard index.monthRevisions[month] != nil, let log = openLog else { return nil }
        if let stored = storedRollup(month, log: log) { return stored }
        rebuildAggregates(log)
        return storedRollup(month, log: log)
    }

    private func noteSongs(_ candidates: [Song], overwrite: Bool, log: ListeningEventLog) {
        var changed: [StatisticsSongInfo] = []
        for song in candidates {
            let info = StatisticsSongInfo(song)
            guard songs[song.videoId] != info, overwrite || songs[song.videoId] == nil else { continue }
            songs[song.videoId] = info
            changed.append(info)
        }
        guard !changed.isEmpty else { return }
        try? log.appendSongs(changed)
        index.songsRevision += 1
        indexDirty = true
    }

    private func commit(_ records: [ListeningEventRecord], log: ListeningEventLog) -> Bool {
        guard !records.isEmpty else { return true }
        let grouped = Dictionary(grouping: records, by: \.monthKey)
        var succeeded = true
        for month in grouped.keys.sorted() {
            guard let batch = grouped[month] else { continue }
            var target = rollup(month) ?? ListeningMonthRollup(month: month)
            guard let size = try? log.append(batch, month: month) else {
                succeeded = false
                continue
            }
            for record in batch { ListeningAggregator.apply(record, month: &target, index: &index) }
            months[month] = target
            dirtyMonths.insert(month)
            index.logOffsets[month] = size
            index.monthRevisions[month, default: 0] += 1
            if parsed?.month == month { parsed = nil }
        }
        index.revision += 1
        indexDirty = true
        return succeeded
    }

    public func prepare() {
        open()
    }

    public func record(_ session: ListeningSession, timeZone: TimeZone = .current) -> RecordOutcome {
        let log = open()
        guard !index.recentIDs.contains(session.id) else { return .duplicate }
        // Only a delayed delivery can fall outside the recent-ID window. Keep the
        // normal append path independent of the number of months on disk.
        if let latest = index.lastEventAt, session.endedAt <= latest,
           index.monthRevisions.keys.contains(where: { rollup($0)?.eventIDs.contains(session.id) == true }) {
            return .duplicate
        }
        var record: ListeningEventRecord?
        if let last = index.lastEvent, last.videoId == session.song.videoId, session.startPositionMs > 0 {
            let gap = session.startedAt.timeIntervalSince(last.endedAt)
            if gap > -5, gap < Self.resumeWindow { record = ListeningAggregator.merged(session, into: last) }
        }
        let merged = record != nil
        if record == nil {
            let offset = timeZone.secondsFromGMT(for: session.startedAt)
            let day = StatisticsDay.day(of: session.startedAt, offset: offset)
            let newSession = index.lastEvent.map {
                $0.day != day || session.startedAt.timeIntervalSince($0.endedAt) >= Self.sessionGap
            } ?? true
            record = ListeningEventRecord(session: session, tzOffset: offset, newSession: newSession)
        }
        guard let record else { return .failed }
        noteSongs([session.song], overwrite: true, log: log)
        guard commit([record], log: log) else { return .failed }
        return merged ? .merged : .recorded
    }

    public func importLegacyHistory(_ history: [PlayRecord], before cutoff: Date, timeZone: TimeZone = .current) -> Int {
        let log = open()
        guard !migrationDone else { return 0 }
        var seen = Set<UUID>()
        var persistedIDs = Set<UUID>()
        var loadedMonth: String?
        var records: [ListeningEventRecord] = []
        var imported: [Song] = []
        var previous: (end: Date, day: Int)?
        for item in history.filter({ $0.playedAt < cutoff }).sorted(by: { $0.playedAt < $1.playedAt }) {
            let id = StatisticsKeys.importedID(videoId: item.song.videoId, playedAt: item.playedAt)
            guard seen.insert(id).inserted else { continue }
            let offset = timeZone.secondsFromGMT(for: item.playedAt)
            let day = StatisticsDay.day(of: item.playedAt, offset: offset)
            let listened = item.durationListenedMs.map { max(0, $0) }
            let end = item.playedAt.addingTimeInterval(Double(listened ?? 0) / 1_000)
            let newSession = previous.map {
                $0.day != day || item.playedAt.timeIntervalSince($0.end) >= Self.sessionGap
            } ?? true
            previous = (end, day)
            let month = StatisticsDay.monthKey(day)
            if month != loadedMonth {
                let period = StatisticsPeriod.month(containing: day)
                // A retry may run in another time zone and assign a boundary
                // event to the month on either side of its original local day.
                let adjacent = [StatisticsDay.monthKey(period.startDay - 1), StatisticsDay.monthKey(period.endDay + 1)]
                persistedIDs = rollup(month)?.eventIDs ?? []
                for key in adjacent {
                    if let ids = rollup(key)?.eventIDs { persistedIDs.formUnion(ids) }
                }
                loadedMonth = month
            }
            guard !persistedIDs.contains(id) else { continue }
            records.append(ListeningEventRecord(
                id: id, videoId: item.song.videoId, startedAt: item.playedAt, endedAt: end, listenedMs: listened,
                trackDurationMs: item.song.durationMs, completed: item.completed, skipped: false, countsAsPlay: true,
                endReason: nil, wasShuffled: false, isOffline: false, tzOffset: offset, imported: true, newSession: newSession
            ))
            imported.append(item.song)
        }
        noteSongs(imported, overwrite: false, log: log)
        guard commit(records, log: log) else { return 0 }
        markMigrated(log)
        persist(log)
        return records.count
    }

    public func flush() {
        guard let openLog else { return }
        persist(openLog)
    }

    public func rebuild() {
        rebuildAggregates(open())
    }

    public func clear() async {
        let log = open()
        log.removeAll()
        let revision = index.revision + 1
        index = ListeningStatisticsIndex()
        index.revision = revision
        songs.removeAll()
        months.removeAll()
        dirtyMonths.removeAll()
        indexDirty = false
        parsed = nil
        artistMemo = nil
        markMigrated(log)
        await cache?.clearCache()
    }

    public func purgeMemory() {
        parsed = nil
        artistMemo = nil
        guard let log = openLog else { return }
        persist(log)
        openLog = nil
        index = ListeningStatisticsIndex()
        songs.removeAll()
        months.removeAll()
    }

    public func storageBytes() -> Int64 {
        open().totalBytes()
    }

    public func revision() -> Int {
        open()
        return index.revision
    }

    public func hasCompletedMigration() -> Bool {
        open()
        return migrationDone
    }

    public func snapshotForVerification() -> (index: ListeningStatisticsIndex, months: [String: ListeningMonthRollup]) {
        open()
        var all: [String: ListeningMonthRollup] = [:]
        for month in index.monthRevisions.keys { all[month] = rollup(month) }
        return (index, all)
    }

    public func songInfo(_ videoId: String) -> StatisticsSongInfo? {
        open()
        return songs[videoId]
    }

    private func monthKeys(in period: StatisticsPeriod) -> [String] {
        if period.kind == .allTime { return index.monthRevisions.keys.sorted() }
        return period.monthKeys.filter { index.monthRevisions[$0] != nil }
    }

    private func signature(_ period: StatisticsPeriod) -> String {
        var keys = monthKeys(in: period)
        if let previous = period.previous { keys += monthKeys(in: previous) }
        let sum = keys.reduce(0) { $0 + (index.monthRevisions[$1] ?? 0) }
        return "\(keys.count).\(sum).\(index.songsRevision).\(index.importedEvents)"
    }

    private func accumulate(_ period: StatisticsPeriod) throws -> Accumulator {
        var accumulator = Accumulator()
        for month in monthKeys(in: period) {
            try Task.checkCancellation()
            guard let rollup = rollup(month) else { continue }
            for day in rollup.days.keys.sorted() where period.contains(day) {
                if let value = rollup.days[day] { accumulator.add(value) }
            }
        }
        return accumulator
    }

    private func totals(_ period: StatisticsPeriod) -> StatisticsTotals {
        var result = StatisticsTotals()
        for month in monthKeys(in: period) {
            guard let rollup = rollup(month) else { continue }
            for (day, value) in rollup.days where period.contains(day) { result.add(value.totals) }
        }
        return result
    }

    private func artistDirectory() -> (list: [ArtistSummary], firstDays: [String: Int]) {
        if let artistMemo, artistMemo.revision == index.revision, artistMemo.songsRevision == index.songsRevision {
            return (artistMemo.list, artistMemo.firstDays)
        }
        var table: [String: ArtistSummary] = [:]
        var best: [String: (id: String, plays: Int)] = [:]
        for (id, life) in index.songs {
            guard let info = songs[id] else { continue }
            let key = info.artistKey
            guard !key.isEmpty else { continue }
            var entry = table[key] ?? ArtistSummary(
                key: key, name: info.artist, artistId: info.artistId, artwork: info.thumbnail, plays: 0, listenedMs: 0,
                songCount: 0, firstAt: life.firstAt, lastAt: life.lastAt, firstDay: life.firstDay
            )
            entry.plays += life.plays
            entry.listenedMs += life.listenedMs
            if life.plays > 0 { entry.songCount += 1 }
            if life.firstAt < entry.firstAt {
                entry.firstAt = life.firstAt
                entry.firstDay = life.firstDay
            }
            entry.lastAt = max(entry.lastAt, life.lastAt)
            if entry.artistId == nil { entry.artistId = info.artistId }
            let top = best[key]
            if top == nil || life.plays > (top?.plays ?? 0) || (life.plays == top?.plays && id < (top?.id ?? "")) {
                best[key] = (id, life.plays)
                entry.name = info.artist.trimmingCharacters(in: .whitespacesAndNewlines)
                entry.artwork = info.thumbnail ?? entry.artwork
            }
            table[key] = entry
        }
        var list = table.values.filter { $0.plays > 0 }.sorted { a, b in
            if a.plays != b.plays { return a.plays > b.plays }
            if a.listenedMs != b.listenedMs { return a.listenedMs > b.listenedMs }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        for position in list.indices { list[position].rank = position + 1 }
        let firstDays = table.mapValues(\.firstDay)
        artistMemo = (index.revision, index.songsRevision, list, firstDays)
        return (list, firstDays)
    }

    public func headline(now: Date = Date(), timeZone: TimeZone = .current, firstWeekday: Int = 1) -> StatisticsHeadline {
        open()
        var headline = StatisticsHeadline()
        headline.revision = index.revision
        headline.totals = index.totals
        headline.uniqueSongs = index.songs.values.reduce(0) { $0 + ($1.plays > 0 ? 1 : 0) }
        headline.uniqueArtists = artistDirectory().list.count
        headline.activeDays = index.activeDayCount
        headline.trackedSince = index.firstEventAt
        headline.lastEventAt = index.lastEventAt
        headline.importedEvents = index.importedEvents
        let today = StatisticsDay.today(now: now, timeZone: timeZone)
        let streaks = StatisticsStreaks.report(qualifyingDays: index.qualifyingDays, today: today)
        headline.currentStreak = streaks.currentLength
        headline.longestStreak = streaks.longestLength
        headline.listenedToday = streaks.listenedToday
        let week = StatisticsPeriod.week(containing: today, firstWeekday: firstWeekday)
        headline.today = totals(.day(today))
        headline.thisWeek = totals(week)
        headline.lastWeek = week.previous.map(totals) ?? StatisticsTotals()
        headline.thisMonth = totals(.month(containing: today))
        return headline
    }

    public func summary(for period: StatisticsPeriod, limit: Int = 50) async throws -> PeriodSummary {
        open()
        let key = "summary.\(period.cacheKey).\(limit)"
        if let cached = await cache?.value(PeriodSummary.self, key: key, signature: signature(period)) { return cached }
        let current = signature(period)
        let result = try computeSummary(period, limit: limit)
        await cache?.store(result, key: key, signature: current)
        return result
    }

    private func computeSummary(_ period: StatisticsPeriod, limit: Int) throws -> PeriodSummary {
        let accumulator = try accumulate(period)
        var summary = PeriodSummary(period: period)
        summary.totals = accumulator.totals
        summary.daily = accumulator.daily
        summary.activeDays = accumulator.daily.count
        summary.hourPlays = accumulator.hourPlays
        summary.hourMs = accumulator.hourMs
        summary.weekdayPlays = accumulator.weekdayPlays
        summary.weekdayMs = accumulator.weekdayMs
        summary.trackedSince = index.firstEventAt
        summary.busiestDay = accumulator.daily.max {
            $0.listenedMs != $1.listenedMs ? $0.listenedMs < $1.listenedMs : $0.plays < $1.plays
        }
        let sets = StatisticsRanking.build(counters: accumulator.counters, songs: songs)
        var previousSets: StatisticsRanking.Sets?
        if let previous = period.previous {
            let earlier = try accumulate(previous)
            if earlier.totals.events > 0 {
                previousSets = StatisticsRanking.build(counters: earlier.counters, songs: songs)
                summary.previousTotals = earlier.totals
                summary.comparedToPrevious = true
            }
        }
        summary.topSongs = StatisticsRanking.withMovement(sets.songs, previous: previousSets?.songs, limit: limit)
        summary.topArtists = StatisticsRanking.withMovement(sets.artists, previous: previousSets?.artists, limit: limit)
        summary.topAlbums = StatisticsRanking.withMovement(sets.albums, previous: previousSets?.albums, limit: limit)
        summary.topGenres = StatisticsRanking.withMovement(sets.genres, previous: previousSets?.genres, limit: limit)
        summary.genreTaggedPlays = sets.genreTaggedPlays
        summary.uniqueSongs = sets.songs.count
        summary.uniqueArtists = sets.artists.count
        summary.uniqueAlbums = sets.albums.count
        let discoveredSongs = sets.songs.filter { index.songs[$0.key].map { period.contains($0.firstDay) } ?? false }
        summary.newSongCount = discoveredSongs.count
        summary.newSongs = Array(discoveredSongs.prefix(limit))
        let firstDays = artistDirectory().firstDays
        let discoveredArtists = sets.artists.filter { firstDays[$0.key].map(period.contains) ?? false }
        summary.newArtistCount = discoveredArtists.count
        summary.newArtists = Array(discoveredArtists.prefix(limit))
        let qualifying = index.qualifyingDays.filter(period.contains)
        summary.qualifyingDays = qualifying.count
        summary.longestStreak = StatisticsStreaks.longest(in: qualifying)
        summary.milestones = StatisticsMilestones.evaluate(
            listenedMs: summary.totals.listenedMs, plays: summary.totals.plays, uniqueSongs: summary.uniqueSongs,
            uniqueArtists: summary.uniqueArtists, longestStreak: summary.longestStreak
        )
        return summary
    }

    public func streaks(now: Date = Date(), timeZone: TimeZone = .current) -> StreakReport {
        open()
        return StatisticsStreaks.report(
            qualifyingDays: index.qualifyingDays, today: StatisticsDay.today(now: now, timeZone: timeZone)
        )
    }

    public func activity(from startDay: Int, to endDay: Int) throws -> [StatisticsDayActivity] {
        open()
        return try accumulate(.custom(from: startDay, to: endDay)).daily
    }

    public func trackedMonths() -> [String] {
        open()
        return index.monthRevisions.keys.sorted()
    }

    private func entries(for month: String) -> [TimelineEntry] {
        let revision = index.monthRevisions[month] ?? 0
        if let parsed, parsed.month == month, parsed.revision == revision { return parsed.entries }
        guard let log = openLog else { return [] }
        var positions: [UUID: Int] = [:]
        var entries: [TimelineEntry] = []
        for record in log.read(month: month) {
            if let parent = record.continues {
                guard let position = positions[parent] else { continue }
                entries[position].listenedMs = (entries[position].listenedMs ?? 0) + (record.listenedMs ?? 0)
                entries[position].endedAt = max(entries[position].endedAt, record.endedAt)
                entries[position].trackDurationMs = max(entries[position].trackDurationMs, record.trackDurationMs)
                entries[position].fragments += 1
                if record.countsAsPlay { entries[position].countsAsPlay = true }
                if record.completed == true { entries[position].completed = true }
                if let delta = record.skipDelta, delta != 0 { entries[position].skipped = delta > 0 }
                continue
            }
            guard positions[record.id] == nil else { continue }
            positions[record.id] = entries.count
            entries.append(TimelineEntry(
                id: record.id, song: songs[record.videoId] ?? .unknown(record.videoId), startedAt: record.startedAt,
                endedAt: record.endedAt, listenedMs: record.listenedMs, trackDurationMs: record.trackDurationMs,
                completed: record.completed, skipped: record.skipped, countsAsPlay: record.countsAsPlay,
                wasShuffled: record.wasShuffled, isOffline: record.isOffline, imported: record.imported,
                tzOffset: record.tzOffset, day: record.day, sessionID: record.id, newSession: record.newSession
            ))
        }
        entries.sort { $0.startedAt < $1.startedAt }
        var session: UUID?
        var previousDay: Int?
        for position in entries.indices {
            if entries[position].newSession || session == nil || previousDay != entries[position].day {
                session = entries[position].id
            }
            previousDay = entries[position].day
            entries[position].sessionID = session ?? entries[position].id
        }
        entries.reverse()
        parsed = (month, revision, entries)
        return entries
    }

    public func timeline(
        after cursor: TimelineCursor? = nil, limit: Int = 60, filter: TimelineFilter = TimelineFilter()
    ) throws -> TimelinePage {
        open()
        var keys = index.monthRevisions.keys.sorted(by: >)
        if let start = filter.startDay { keys = keys.filter { $0 >= StatisticsDay.monthKey(start) } }
        if let end = filter.endDay { keys = keys.filter { $0 <= StatisticsDay.monthKey(end) } }
        if let cursor { keys = keys.filter { $0 <= cursor.month } }
        let needle = filter.search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var page = TimelinePage()
        for month in keys {
            try Task.checkCancellation()
            let all = entries(for: month)
            var offset = cursor?.month == month ? cursor?.offset ?? 0 : 0
            while offset < all.count {
                let entry = all[offset]
                offset += 1
                guard filter.matches(entry, needle: needle) else { continue }
                page.entries.append(entry)
                if page.entries.count >= max(1, limit) {
                    page.next = TimelineCursor(month: month, offset: offset)
                    return page
                }
            }
        }
        return page
    }

    public func dayDetail(_ day: Int) -> DayDetail {
        open()
        var detail = DayDetail(day: day)
        let month = StatisticsDay.monthKey(day)
        guard let value = rollup(month)?.days[day] else { return detail }
        detail.totals = value.totals
        detail.hourMs = value.hourMs
        detail.hourPlays = value.hourPlays
        let sets = StatisticsRanking.build(counters: value.songs, songs: songs)
        detail.uniqueSongs = sets.songs.count
        detail.topSongs = Array(sets.songs.prefix(10))
        detail.artists = sets.artists
        for entry in entries(for: month).reversed() where entry.day == day {
            if detail.sessions.last?.id == entry.sessionID {
                let position = detail.sessions.count - 1
                detail.sessions[position].endedAt = max(detail.sessions[position].endedAt, entry.endedAt)
                detail.sessions[position].listenedMs += entry.listenedMs ?? 0
                detail.sessions[position].plays += entry.countsAsPlay ? 1 : 0
                detail.sessions[position].entries.append(entry)
            } else {
                detail.sessions.append(StatisticsSessionSummary(
                    id: entry.sessionID, startedAt: entry.startedAt, endedAt: entry.endedAt, tzOffset: entry.tzOffset,
                    listenedMs: entry.listenedMs ?? 0, plays: entry.countsAsPlay ? 1 : 0, entries: [entry]
                ))
            }
        }
        return detail
    }

    public func artists() -> [ArtistSummary] {
        open()
        return artistDirectory().list
    }

    public func artistInsights(key: String, now: Date = Date(), timeZone: TimeZone = .current) async throws -> ArtistInsights? {
        open()
        let today = StatisticsDay.today(now: now, timeZone: timeZone)
        let cacheKey = "artist.\(key)"
        let stamp = "\(index.revision).\(index.songsRevision).\(today)"
        if let cached = await cache?.value(ArtistInsights.self, key: cacheKey, signature: stamp) { return cached }
        let current = "\(index.revision).\(index.songsRevision).\(today)"
        guard let result = try computeArtistInsights(key: key, today: today) else { return nil }
        await cache?.store(result, key: cacheKey, signature: current)
        return result
    }

    private func computeArtistInsights(key: String, today: Int) throws -> ArtistInsights? {
        let directory = artistDirectory().list
        guard let artist = directory.first(where: { $0.key == key }) else { return nil }
        let ids = Set(songs.values.lazy.filter { $0.artistKey == key }.map(\.videoId))
        var lifetime: [String: StatisticsCounter] = [:]
        var firstSong: (id: String, at: Date)?
        for id in ids {
            guard let life = index.songs[id] else { continue }
            lifetime[id] = StatisticsCounter(plays: life.plays, listenedMs: life.listenedMs)
            if firstSong.map({ life.firstAt < $0.at }) ?? true { firstSong = (id, life.firstAt) }
        }
        var monthly: [StatisticsBucket] = []
        var recentCounters: [String: StatisticsCounter] = [:]
        var daily: [Int: StatisticsDayActivity] = [:]
        var recent = StatisticsCounter()
        var previousRecent = StatisticsCounter()
        let known = index.monthRevisions.keys.sorted()
        let firstMonth = StatisticsDay.monthKey(artist.firstDay)
        var cursor = StatisticsPeriod.month(containing: artist.firstDay)
        let lastMonth = max(known.last ?? firstMonth, firstMonth)
        while let key = cursor.monthKeys.first, key <= lastMonth {
            try Task.checkCancellation()
            var bucket = StatisticsBucket(id: key, startDay: cursor.startDay)
            if let rollup = rollup(key) {
                for (day, value) in rollup.days {
                    var counter = StatisticsCounter()
                    if value.songs.count < ids.count {
                        for (id, songCounter) in value.songs where ids.contains(id) {
                            counter.add(songCounter)
                            if day > today - 30, day <= today { recentCounters[id, default: StatisticsCounter()].add(songCounter) }
                        }
                    } else {
                        for id in ids {
                            guard let songCounter = value.songs[id] else { continue }
                            counter.add(songCounter)
                            if day > today - 30, day <= today { recentCounters[id, default: StatisticsCounter()].add(songCounter) }
                        }
                    }
                    bucket.plays += counter.plays
                    bucket.listenedMs += counter.listenedMs
                    if day > today - 30, day <= today {
                        recent.add(counter)
                        daily[day] = StatisticsDayActivity(day: day, listenedMs: counter.listenedMs, plays: counter.plays)
                    } else if day > today - 60, day <= today - 30 {
                        previousRecent.add(counter)
                    }
                }
            }
            monthly.append(bucket)
            guard let following = cursor.next else { break }
            cursor = following
        }
        let totalPlays = max(1, index.totals.plays)
        return ArtistInsights(
            artist: artist, artistCount: directory.count, shareOfPlays: Double(artist.plays) / Double(totalPlays),
            favourites: Array(StatisticsRanking.build(counters: lifetime, songs: songs).songs.prefix(25)),
            firstSong: firstSong.flatMap { songs[$0.id] }, monthly: monthly,
            recentDaily: ((today - 29)...today).map { daily[$0] ?? StatisticsDayActivity(day: $0) },
            recent: recent, previousRecent: previousRecent,
            recentSongs: Array(StatisticsRanking.build(counters: recentCounters, songs: songs).songs.prefix(10))
        )
    }

    public func evolution(_ granularity: EvolutionGranularity, seriesLimit: Int = 5) async throws -> EvolutionReport {
        open()
        let key = "evolution.\(granularity.rawValue).\(seriesLimit)"
        if let cached = await cache?.value(EvolutionReport.self, key: key, signature: "\(index.revision).\(index.songsRevision)") {
            return cached
        }
        let current = "\(index.revision).\(index.songsRevision)"
        let result = try computeEvolution(granularity, seriesLimit: seriesLimit)
        await cache?.store(result, key: key, signature: current)
        return result
    }

    private func computeEvolution(_ granularity: EvolutionGranularity, seriesLimit: Int) throws -> EvolutionReport {
        var report = EvolutionReport(granularity: granularity)
        report.trackedSince = index.firstEventAt
        var buckets: [String: EvolutionBucket] = [:]
        var artistPlays: [String: [String: Int]] = [:]
        var genrePlays: [String: [String: Int]] = [:]
        var artistNames: [String: String] = [:]
        var genreNames: [String: String] = [:]
        var pending: (bucket: EvolutionBucket, counters: [String: StatisticsCounter])?

        func close() {
            guard let open = pending else { return }
            var bucket = open.bucket
            let counters = open.counters
            let sets = StatisticsRanking.build(counters: counters, songs: songs)
            bucket.uniqueSongs = sets.songs.count
            bucket.uniqueArtists = sets.artists.count
            bucket.genreTaggedPlays = sets.genreTaggedPlays
            bucket.topArtists = sets.artists.prefix(seriesLimit).map {
                EvolutionShare(key: $0.key, name: $0.name, plays: $0.plays, share: Double($0.plays) / Double(max(1, bucket.plays)))
            }
            bucket.topGenres = sets.genres.prefix(seriesLimit).map {
                EvolutionShare(key: $0.key, name: $0.name, plays: $0.plays, share: Double($0.plays) / Double(max(1, sets.genreTaggedPlays)))
            }
            artistPlays[bucket.id] = Dictionary(uniqueKeysWithValues: sets.artists.map { ($0.key, $0.plays) })
            genrePlays[bucket.id] = Dictionary(uniqueKeysWithValues: sets.genres.map { ($0.key, $0.plays) })
            for entry in sets.artists where artistNames[entry.key] == nil { artistNames[entry.key] = entry.name }
            for entry in sets.genres where genreNames[entry.key] == nil { genreNames[entry.key] = entry.name }
            buckets[bucket.id] = bucket
            pending = nil
        }

        for month in index.monthRevisions.keys.sorted() {
            try Task.checkCancellation()
            guard let rollup = rollup(month) else { continue }
            for day in rollup.days.keys.sorted() {
                guard let value = rollup.days[day] else { continue }
                let slot = granularity.bucket(for: day)
                if pending?.bucket.id != slot.id {
                    close()
                    pending = (EvolutionBucket(id: slot.id, startDay: slot.startDay), [:])
                }
                pending?.bucket.listenedMs += value.totals.listenedMs
                pending?.bucket.plays += value.totals.plays
                pending?.bucket.untimedPlays += value.totals.untimedPlays
                pending?.bucket.activeDays += 1
                for (id, counter) in value.songs { pending?.counters[id, default: StatisticsCounter()].add(counter) }
            }
        }
        close()
        guard let first = buckets.values.map(\.startDay).min(), let last = buckets.values.map(\.startDay).max() else {
            return report
        }
        for life in index.songs.values where life.plays > 0 {
            buckets[granularity.bucket(for: life.firstDay).id]?.newSongs += 1
        }
        let directory = artistDirectory()
        let active = Set(directory.list.map(\.key))
        for (key, day) in directory.firstDays where active.contains(key) {
            buckets[granularity.bucket(for: day).id]?.newArtists += 1
        }
        var start = first
        while start <= last {
            let slot = granularity.bucket(for: start)
            report.buckets.append(buckets[slot.id] ?? EvolutionBucket(id: slot.id, startDay: slot.startDay))
            start = granularity.nextStart(after: slot.startDay)
        }

        func series(_ plays: [String: [String: Int]], names: [String: String], denominator: (EvolutionBucket) -> Int) -> [EvolutionSeries] {
            var totals: [String: Int] = [:]
            for table in plays.values {
                for (key, count) in table { totals[key, default: 0] += count }
            }
            let top = totals.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(seriesLimit)
            return top.map { key, _ in
                let counts = report.buckets.map { plays[$0.id]?[key] ?? 0 }
                let shares = zip(report.buckets, counts).map { bucket, count in
                    Double(count) / Double(max(1, denominator(bucket)))
                }
                return EvolutionSeries(key: key, name: names[key] ?? key, plays: counts, shares: shares)
            }
        }
        report.artistSeries = series(artistPlays, names: artistNames) { $0.plays }
        report.genreSeries = series(genrePlays, names: genreNames) { $0.genreTaggedPlays }
        return report
    }

    public func report(for period: StatisticsPeriod, limit: Int = 25, generatedAt: Date = Date()) async throws -> ListeningReport {
        ListeningReport(generatedAt: generatedAt, summary: try await summary(for: period, limit: limit))
    }
}
