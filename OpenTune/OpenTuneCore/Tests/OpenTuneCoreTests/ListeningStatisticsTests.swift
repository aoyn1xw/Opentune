import Foundation
import Testing
@testable import OpenTuneCore

private let utc = TimeZone(identifier: "UTC")!
private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
private let tokyo = TimeZone(identifier: "Asia/Tokyo")!

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0, in zone: TimeZone = utc) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

private func track(_ id: String, artist: String = "Artist", album: String? = nil, genre: String? = nil) -> Song {
    Song(videoId: id, title: "Song \(id)", artist: artist, durationText: "3:20", albumName: album, genre: genre)
}

private func play(
    _ song: Song, at start: Date, listened: Int64 = 180_000, duration: Int64 = 200_000, position: Int64 = 0,
    reason: ListeningSession.EndReason = .finished, offline: Bool = false, id: UUID = UUID()
) -> ListeningSession {
    ListeningSession(
        id: id, song: song, startedAt: start, endedAt: start.addingTimeInterval(Double(listened) / 1_000),
        listenedMs: listened, trackDurationMs: duration, startPositionMs: position, endReason: reason, isOffline: offline
    )
}

private final class Workspace: @unchecked Sendable {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("opentune-statistics-\(UUID().uuidString)", isDirectory: true)

    var data: URL { root.appendingPathComponent("data", isDirectory: true) }

    func store() -> ListeningStatisticsStore {
        let data = data
        let cacheURL = root.appendingPathComponent("cache", isDirectory: true)
        return ListeningStatisticsStore(cache: ListeningStatisticsCache { cacheURL }) { data }
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }
}

@Suite struct ListeningStatisticsTests {
    @Test func civilDayMathRoundTripsAndHandlesLeapYears() {
        for day in stride(from: -800, through: 30_000, by: 37) {
            let c = StatisticsDay.civil(day)
            #expect(StatisticsDay.day(year: c.year, month: c.month, day: c.day) == day)
        }
        #expect(StatisticsDay.day(year: 1970, month: 1, day: 1) == 0)
        #expect(StatisticsDay.daysInMonth(year: 2024, month: 2) == 29)
        #expect(StatisticsDay.daysInMonth(year: 2025, month: 2) == 28)
        #expect(StatisticsDay.weekdayIndex(StatisticsDay.day(year: 2025, month: 6, day: 1)) == 0)
        #expect(StatisticsDay.monthKey(StatisticsDay.day(year: 2025, month: 3, day: 9)) == "2025-03")
    }

    @Test func periodsCoverCalendarUnitsAndStepBackwards() {
        let day = StatisticsDay.day(year: 2025, month: 1, day: 15)
        let month = StatisticsPeriod.month(containing: day)
        #expect(month.dayCount == 31)
        #expect(month.previous == .month(year: 2024, month: 12))
        #expect(month.next == .month(year: 2025, month: 2))
        let week = StatisticsPeriod.week(containing: day, firstWeekday: 2)
        #expect(StatisticsDay.weekdayIndex(week.startDay) == 1)
        #expect(week.dayCount == 7)
        #expect(week.contains(day))
        #expect(StatisticsPeriod.year(2024).dayCount == 366)
        #expect(StatisticsPeriod.custom(from: day, to: day + 44).monthKeys == ["2025-01", "2025-02"])
        #expect(StatisticsPeriod.allTime.previous == nil)
    }

    @Test func incrementalAggregationEqualsRebuildFromTheLog() async throws {
        let workspace = Workspace()
        let store = workspace.store()
        var seed: UInt64 = 42
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        var clock = date(2025, 1, 28, 8)
        var legacy: [PlayRecord] = []
        for index in 0..<40 {
            legacy.append(PlayRecord(
                song: track("old\(index % 9)", artist: "Old \(index % 3)"),
                playedAt: date(2024, 12, 1 + index % 28, 9 + index % 10),
                durationListenedMs: index % 4 == 0 ? 90_000 : nil, completed: index % 5 == 0 ? true : nil
            ))
        }
        for index in 0..<260 {
            clock.addTimeInterval(Double([200, 240, 900, 2_400, 30_000, 90_000][next(6)]))
            let song = track("s\(next(23))", artist: "Artist \(next(6))", album: "Album \(next(4))", genre: ["Pop", "Jazz", nil][next(3)])
            let listened = Int64([4_000, 12_000, 45_000, 150_000, 200_000][next(5)])
            let reason: ListeningSession.EndReason = [.finished, .skippedNext, .stopped, .replaced][next(4)]
            let zone = [utc, losAngeles, tokyo][next(3)]
            #expect(await store.record(play(song, at: clock, listened: listened, reason: reason, offline: next(4) == 0), timeZone: zone) == .recorded)
            if reason == .stopped, index % 3 == 0 {
                let resumed = play(song, at: clock.addingTimeInterval(Double(listened) / 1_000 + 60), listened: 60_000, position: listened)
                #expect(await store.record(resumed, timeZone: zone) == .merged)
                clock.addTimeInterval(130)
            }
            if index == 120 {
                #expect(await store.importLegacyHistory(legacy, before: date(2025, 1, 1)) == 40)
            }
            if index % 50 == 0 { await store.flush() }
        }
        await store.flush()
        let incremental = await store.snapshotForVerification()
        await store.rebuild()
        let rebuilt = await store.snapshotForVerification()

        #expect(incremental.index.totals == rebuilt.index.totals)
        #expect(incremental.index.songs == rebuilt.index.songs)
        #expect(incremental.index.qualifyingDays == rebuilt.index.qualifyingDays)
        #expect(incremental.index.activeDayCount == rebuilt.index.activeDayCount)
        #expect(incremental.index.firstEventAt == rebuilt.index.firstEventAt)
        #expect(incremental.index.importedEvents == 40)
        #expect(rebuilt.index.importedEvents == 40)
        #expect(incremental.index.lastEvent == rebuilt.index.lastEvent)
        #expect(incremental.months.count == rebuilt.months.count)
        #expect(incremental.months.count >= 3)
        for (month, rollup) in incremental.months {
            #expect(rollup.days == rebuilt.months[month]?.days)
        }
        let daySum = incremental.months.values.flatMap(\.days.values).reduce(into: StatisticsTotals()) { $0.add($1.totals) }
        #expect(daySum == incremental.index.totals)

        let reopened = workspace.store()
        let fresh = await reopened.snapshotForVerification()
        #expect(fresh.index.totals == incremental.index.totals)
        let all = try await reopened.summary(for: .allTime)
        #expect(all.totals == incremental.index.totals)
        #expect(all.topSongs.reduce(0) { $0 + $1.plays } == incremental.index.totals.plays)
    }

    @Test func duplicateSessionIdentifiersAreCountedOnce() async throws {
        let workspace = Workspace()
        let store = workspace.store()
        let session = play(track("a"), at: date(2025, 5, 1))
        #expect(await store.record(session, timeZone: utc) == .recorded)
        #expect(await store.record(session, timeZone: utc) == .duplicate)
        await store.flush()
        let reopened = workspace.store()
        #expect(await reopened.record(session, timeZone: utc) == .duplicate)
        let headline = await reopened.headline(now: date(2025, 5, 1, 20), timeZone: utc)
        #expect(headline.totals.plays == 1)
        #expect(headline.totals.events == 1)
        #expect(headline.totals.listenedMs == 180_000)
    }

    @Test func delayedDuplicateSurvivesRecentWindowEvictionAndRelaunch() async {
        let workspace = Workspace()
        let store = workspace.store()
        let start = date(2025, 1, 31)
        let song = track("a")
        let original = play(song, at: start)
        _ = await store.record(original, timeZone: utc)
        for offset in 1...ListeningStatisticsIndex.recentLimit {
            _ = await store.record(play(song, at: start.addingTimeInterval(Double(offset) * 600)), timeZone: utc)
        }
        await store.flush()
        let reopened = workspace.store()
        #expect(await reopened.record(original, timeZone: tokyo) == .duplicate)
        let headline = await reopened.headline()
        #expect(headline.totals.plays == ListeningStatisticsIndex.recentLimit + 1)
    }

    @Test func resumedFragmentMergesIntoThePreviousPlay() async throws {
        let workspace = Workspace()
        let store = workspace.store()
        let song = track("a")
        let start = date(2025, 5, 1, 10)
        #expect(await store.record(play(song, at: start, listened: 20_000, reason: .stopped), timeZone: utc) == .recorded)
        var headline = await store.headline(now: start, timeZone: utc)
        #expect(headline.totals.plays == 0)
        #expect(headline.currentStreak == 0)

        let resumed = play(song, at: start.addingTimeInterval(140), listened: 170_000, position: 20_000, reason: .finished)
        #expect(await store.record(resumed, timeZone: utc) == .merged)
        headline = await store.headline(now: start, timeZone: utc)
        #expect(headline.totals.events == 1)
        #expect(headline.totals.plays == 1)
        #expect(headline.totals.completions == 1)
        #expect(headline.totals.completionSamples == 1)
        #expect(headline.totals.listenedMs == 190_000)
        #expect(headline.totals.sessions == 1)
        #expect(headline.currentStreak == 1)

        let page = try await store.timeline()
        #expect(page.entries.count == 1)
        #expect(page.entries.first?.fragments == 2)
        #expect(page.entries.first?.listenedMs == 190_000)
        #expect(page.entries.first?.completed == true)

        let restart = play(song, at: start.addingTimeInterval(400), listened: 60_000, position: 0, reason: .skippedNext)
        #expect(await store.record(restart, timeZone: utc) == .recorded)
        let late = play(song, at: start.addingTimeInterval(460 + 600), listened: 60_000, position: 60_000, reason: .stopped)
        #expect(await store.record(late, timeZone: utc) == .recorded)
        let other = play(track("b"), at: start.addingTimeInterval(1_200), listened: 60_000, position: 5_000)
        #expect(await store.record(other, timeZone: utc) == .recorded)
        headline = await store.headline(now: start, timeZone: utc)
        #expect(headline.totals.events == 4)
        #expect(headline.totals.plays == 4)
    }

    @Test func mergedSkipStopsBeingASkipOnceItCountsAsAPlay() async {
        let workspace = Workspace()
        let store = workspace.store()
        let song = track("a")
        let start = date(2025, 5, 1, 10)
        _ = await store.record(play(song, at: start, listened: 10_000, reason: .replaced), timeZone: utc)
        #expect(await store.headline(now: start, timeZone: utc).totals.skips == 1)
        _ = await store.record(play(song, at: start.addingTimeInterval(30), listened: 40_000, position: 10_000, reason: .skippedNext), timeZone: utc)
        let totals = await store.headline(now: start, timeZone: utc).totals
        #expect(totals.skips == 0)
        #expect(totals.plays == 1)
        #expect(totals.completions == 0)
    }

    @Test func streaksFollowLocalDaysAcrossDaylightSavingAndTimeZones() async {
        let workspace = Workspace()
        let store = workspace.store()
        _ = await store.record(play(track("a"), at: date(2025, 3, 8, 23, 30, in: losAngeles)), timeZone: losAngeles)
        _ = await store.record(play(track("b"), at: date(2025, 3, 9, 23, 30, in: losAngeles)), timeZone: losAngeles)
        _ = await store.record(play(track("c"), at: date(2025, 3, 10, 0, 10, in: losAngeles)), timeZone: losAngeles)
        var report = await store.streaks(now: date(2025, 3, 10, 9, 0, in: losAngeles), timeZone: losAngeles)
        #expect(report.currentLength == 3)
        #expect(report.longest?.startDay == StatisticsDay.day(year: 2025, month: 3, day: 8))
        #expect(report.listenedToday)

        _ = await store.record(play(track("d"), at: date(2025, 6, 1, 23, 0, in: tokyo)), timeZone: tokyo)
        _ = await store.record(play(track("e"), at: date(2025, 6, 2, 20, 0, in: losAngeles)), timeZone: losAngeles)
        report = await store.streaks(now: date(2025, 6, 3, 8, 0, in: losAngeles), timeZone: losAngeles)
        #expect(report.currentLength == 2)
        #expect(report.current?.startDay == StatisticsDay.day(year: 2025, month: 6, day: 1))
        #expect(!report.listenedToday)
        #expect(report.longestLength == 3)

        report = await store.streaks(now: date(2025, 6, 4, 8, 0, in: losAngeles), timeZone: losAngeles)
        #expect(report.currentLength == 0)
        #expect(report.qualifyingDayCount == 5)
    }

    @Test func streakReportHandlesGapsMilestonesAndNonQualifyingDays() async {
        let base = 20_000
        let days = Array(base..<(base + 8)) + [base + 10, base + 11] + [base + 20]
        let report = StatisticsStreaks.report(qualifyingDays: days, today: base + 21)
        #expect(report.longestLength == 8)
        #expect(report.currentLength == 1)
        #expect(report.runs.map(\.length) == [2, 8])
        #expect(report.milestones.filter(\.achieved).map(\.id) == ["streak-3", "streak-7"])
        #expect(report.milestones.first { $0.id == "streak-7" }?.achievedDay == base + 6)
        #expect(report.milestones.last?.id == "streak-14")
        #expect(report.milestones.last?.achieved == false)
        #expect(StatisticsStreaks.report(qualifyingDays: [], today: base).currentLength == 0)

        let workspace = Workspace()
        let store = workspace.store()
        _ = await store.record(play(track("a"), at: date(2025, 5, 1)), timeZone: utc)
        _ = await store.record(play(track("b"), at: date(2025, 5, 2), listened: 5_000, reason: .skippedNext), timeZone: utc)
        _ = await store.record(play(track("c"), at: date(2025, 5, 3)), timeZone: utc)
        let live = await store.streaks(now: date(2025, 5, 3, 18), timeZone: utc)
        #expect(live.currentLength == 1)
        #expect(live.longestLength == 1)
        #expect(live.qualifyingDayCount == 2)
    }

    @Test func periodRollUpsCombineDailyAggregates() async throws {
        let workspace = Workspace()
        let store = workspace.store()
        let plays: [(Int, Int, Int)] = [(2024, 12, 30), (2024, 12, 31), (2025, 1, 1), (2025, 1, 2), (2025, 1, 15), (2025, 2, 1), (2025, 2, 1), (2025, 7, 4)]
        for (offset, item) in plays.enumerated() {
            let when = date(item.0, item.1, item.2, 10 + offset)
            _ = await store.record(play(track("s\(offset % 3)", artist: "Artist \(offset % 2)"), at: when, listened: 100_000), timeZone: utc)
        }
        let january = try await store.summary(for: .month(year: 2025, month: 1))
        #expect(january.totals.plays == 3)
        #expect(january.totals.listenedMs == 300_000)
        #expect(january.activeDays == 3)
        #expect(january.daily.map(\.day) == [1, 2, 15].map { StatisticsDay.day(year: 2025, month: 1, day: $0) })
        #expect(january.comparedToPrevious)
        #expect(january.previousTotals?.plays == 2)

        let week = try await store.summary(for: .week(containing: StatisticsDay.day(year: 2025, month: 1, day: 1), firstWeekday: 2))
        #expect(week.totals.plays == 4)
        #expect(week.longestStreak == 4)

        let year = try await store.summary(for: .year(2025))
        #expect(year.totals.plays == 6)
        #expect(year.totals.sessions == 6)
        #expect(year.weekdayPlays.reduce(0, +) == 6)
        #expect(year.hourPlays.reduce(0, +) == 6)
        #expect(year.busiestDay?.day == StatisticsDay.day(year: 2025, month: 2, day: 1))

        let custom = try await store.summary(for: .custom(from: StatisticsDay.day(year: 2024, month: 12, day: 31), to: StatisticsDay.day(year: 2025, month: 2, day: 1)))
        #expect(custom.totals.plays == 6)

        let all = try await store.summary(for: .allTime)
        #expect(all.totals.plays == 8)
        #expect(!all.comparedToPrevious)

        let day = try await store.summary(for: .day(StatisticsDay.day(year: 2025, month: 2, day: 1)))
        #expect(day.totals.plays == 2)
        #expect(day.totals.sessions == 2)

        _ = await store.record(play(track("s9"), at: date(2025, 1, 20), listened: 100_000), timeZone: utc)
        let refreshed = try await store.summary(for: .month(year: 2025, month: 1))
        #expect(refreshed.totals.plays == 4)
        let activity = try await store.activity(from: StatisticsDay.day(year: 2025, month: 1, day: 1), to: StatisticsDay.day(year: 2025, month: 1, day: 31))
        #expect(activity.count == 4)
    }

    @Test func rankingBreaksTiesDeterministicallyAndTracksMovement() async throws {
        let entries = [
            StatisticsRankedEntry(kind: .song, key: "3", name: "beta", plays: 5, listenedMs: 100),
            StatisticsRankedEntry(kind: .song, key: "1", name: "Alpha", plays: 5, listenedMs: 100),
            StatisticsRankedEntry(kind: .song, key: "2", name: "Zed", plays: 5, listenedMs: 900),
            StatisticsRankedEntry(kind: .song, key: "5", name: "alpha", plays: 5, listenedMs: 100),
            StatisticsRankedEntry(kind: .song, key: "4", name: "Top", plays: 9, listenedMs: 1),
            StatisticsRankedEntry(kind: .song, key: "6", name: "Never", plays: 0, listenedMs: 50_000),
        ]
        let ranked = StatisticsRanking.sorted(entries)
        #expect(ranked.map(\.key) == ["4", "2", "1", "5", "3"])
        #expect(ranked.map(\.rank) == [1, 2, 3, 4, 5])
        #expect(StatisticsRanking.sorted(entries.reversed()).map(\.key) == ranked.map(\.key))

        let workspace = Workspace()
        let store = workspace.store()
        let a = track("a", artist: "Ada"), b = track("b", artist: "Bo"), c = track("c", artist: "Cy")
        for (index, song) in [a, a, b].enumerated() {
            _ = await store.record(play(song, at: date(2025, 4, 3 + index)), timeZone: utc)
        }
        for (index, song) in [b, b, b, a, c, c].enumerated() {
            _ = await store.record(play(song, at: date(2025, 5, 3 + index)), timeZone: utc)
        }
        let may = try await store.summary(for: .month(year: 2025, month: 5))
        #expect(may.topSongs.map(\.key) == ["b", "c", "a"])
        #expect(may.topSongs.map(\.previousRank) == [2, nil, 1])
        #expect(may.topSongs.map(\.movement) == [1, nil, -2])
        #expect(may.topSongs.map(\.isNewEntry) == [false, true, false])
        #expect(may.topArtists.first?.name == "Bo")
        let april = try await store.summary(for: .month(year: 2025, month: 4))
        #expect(!april.comparedToPrevious)
        #expect(april.topSongs.allSatisfy { $0.previousRank == nil && !$0.isNewEntry })
    }

    @Test func interruptedMigrationResumesAfterIndexRebuild() async throws {
        let workspace = Workspace()
        let store = workspace.store()
        let start = date(2025, 2, 1)
        let song = track("legacy")
        let history = (0...ListeningStatisticsIndex.recentLimit + 1).map {
            PlayRecord(song: song, playedAt: start.addingTimeInterval(Double($0) * 600))
        }
        let cutoff = date(2025, 3, 1)
        let partial = Array(history.dropLast())
        #expect(await store.importLegacyHistory(partial, before: cutoff, timeZone: utc) == partial.count)
        // Simulate a crash after appending a batch, before checkpointing completion.
        for name in ["migration.json", "index.json"] {
            try FileManager.default.removeItem(at: workspace.data.appendingPathComponent(name))
        }
        let reopened = workspace.store()
        #expect(await reopened.importLegacyHistory(history, before: cutoff, timeZone: utc) == 1)
        let headline = await reopened.headline()
        #expect(headline.totals.plays == history.count)
        #expect(headline.totals.sessions == 3)
    }

    @Test func importedHistoryNeverAddsListeningTimeThatWasNotRecorded() async throws {
        let workspace = Workspace()
        let store = workspace.store()
        let history = [
            PlayRecord(song: track("a"), playedAt: date(2025, 2, 1, 9)),
            PlayRecord(song: track("b"), playedAt: date(2025, 2, 1, 9, 10), durationListenedMs: 61_000, completed: true),
            PlayRecord(song: track("a"), playedAt: date(2025, 2, 3, 9)),
            PlayRecord(song: track("live"), playedAt: date(2025, 3, 1, 9)),
        ]
        #expect(await store.importLegacyHistory(history, before: date(2025, 2, 20), timeZone: utc) == 3)
        #expect(await store.importLegacyHistory(history, before: date(2025, 4, 1), timeZone: utc) == 0)
        #expect(await store.hasCompletedMigration())

        let headline = await store.headline(now: date(2025, 2, 3, 20), timeZone: utc)
        #expect(headline.totals.plays == 3)
        #expect(headline.totals.untimedPlays == 2)
        #expect(headline.totals.listenedMs == 61_000)
        #expect(headline.totals.completionSamples == 1)
        #expect(headline.totals.completionRate == 1)
        #expect(headline.totals.sessions == 2)
        #expect(headline.importedEvents == 3)
        #expect(headline.trackedSince == date(2025, 2, 1, 9))

        let february = try await store.summary(for: .month(year: 2025, month: 2))
        #expect(february.topSongs.first?.key == "a")
        #expect(february.topSongs.first?.listenedMs == 0)
        let page = try await store.timeline()
        #expect(page.entries.count == 3)
        #expect(page.entries.allSatisfy { $0.imported })
        #expect(page.entries.first?.listenedMs == nil)

        let reopened = workspace.store()
        #expect(await reopened.importLegacyHistory(history, before: date(2025, 4, 1), timeZone: utc) == 0)
        #expect(await reopened.headline(now: date(2025, 2, 3, 20), timeZone: utc).totals.plays == 3)
    }

    @Test func clearingHistoryErasesLogAggregatesAndCaches() async throws {
        let workspace = Workspace()
        let store = workspace.store()
        _ = await store.record(play(track("a"), at: date(2025, 5, 1)), timeZone: utc)
        _ = try await store.summary(for: .allTime)
        await store.flush()
        #expect(await store.storageBytes() > 0)
        let cacheURL = workspace.root.appendingPathComponent("cache")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: cacheURL.path)) ?? []).count == 1)
        await store.clear()
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: cacheURL.path)) ?? []).isEmpty)

        #expect(await store.headline(now: date(2025, 5, 2), timeZone: utc).isEmpty)
        #expect(try await store.summary(for: .allTime).isEmpty)
        #expect(try await store.timeline().entries.isEmpty)
        #expect(await store.artists().isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: workspace.data.path)
        #expect(names == ["migration.json"])
        #expect(await store.importLegacyHistory([PlayRecord(song: track("z"), playedAt: date(2025, 1, 1))], before: date(2025, 6, 1)) == 0)

        _ = await store.record(play(track("b"), at: date(2025, 5, 3)), timeZone: utc)
        let reopened = workspace.store()
        let headline = await reopened.headline(now: date(2025, 5, 3, 20), timeZone: utc)
        #expect(headline.totals.plays == 1)
        #expect(headline.trackedSince == date(2025, 5, 3))
    }

    @Test func truncatedLastLineIsIgnoredAndLaterAppendsStillParse() async throws {
        let workspace = Workspace()
        var store = workspace.store()
        _ = await store.record(play(track("a"), at: date(2025, 5, 1)), timeZone: utc)
        _ = await store.record(play(track("b"), at: date(2025, 5, 2)), timeZone: utc)
        await store.flush()

        let file = workspace.data.appendingPathComponent("events-2025-05.jsonl")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"i":"6F9619FF-8B86-D011-B42D-00C04FC964FF","v":"c","s":17"#.utf8))
        try handle.close()

        store = workspace.store()
        #expect(await store.headline(now: date(2025, 5, 2, 20), timeZone: utc).totals.plays == 2)
        #expect(try await store.timeline().entries.count == 2)
        _ = await store.record(play(track("d"), at: date(2025, 5, 3)), timeZone: utc)
        await store.flush()

        store = workspace.store()
        #expect(try await store.timeline().entries.map(\.song.videoId) == ["d", "b", "a"])
        await store.rebuild()
        let headline = await store.headline(now: date(2025, 5, 3, 20), timeZone: utc)
        #expect(headline.totals.plays == 3)
        #expect(headline.currentStreak == 3)
    }

    @Test func eventsLoggedButNotYetAggregatedAreReplayedOnOpen() async throws {
        let workspace = Workspace()
        let first = workspace.store()
        _ = await first.record(play(track("a"), at: date(2025, 5, 1)), timeZone: utc)
        await first.flush()
        _ = await first.record(play(track("b"), at: date(2025, 5, 1, 13)), timeZone: utc)
        _ = await first.record(play(track("c"), at: date(2025, 6, 1, 13)), timeZone: utc)

        let second = workspace.store()
        let headline = await second.headline(now: date(2025, 6, 1, 20), timeZone: utc)
        #expect(headline.totals.plays == 3)
        #expect(headline.uniqueSongs == 3)
        #expect(try await second.summary(for: .month(year: 2025, month: 5)).totals.plays == 2)

        await first.purgeMemory()
        #expect(await first.headline(now: date(2025, 6, 1, 20), timeZone: utc).totals.plays == 3)
        #expect(await first.record(play(track("c"), at: date(2025, 6, 1, 14)), timeZone: utc) == .recorded)
        #expect(await first.headline(now: date(2025, 6, 1, 20), timeZone: utc).totals.plays == 4)

        try FileManager.default.removeItem(at: workspace.data.appendingPathComponent("index.json"))
        try Data("garbage".utf8).write(to: workspace.data.appendingPathComponent("rollup-2025-05.json"))
        let third = workspace.store()
        #expect(await third.headline(now: date(2025, 6, 1, 20), timeZone: utc).totals.plays == 4)
        #expect(try await third.summary(for: .month(year: 2025, month: 5)).totals.listenedMs == 360_000)
    }

    @Test func discoveriesAreFirstRecordedListensInsideThePeriod() async throws {
        let workspace = Workspace()
        let store = workspace.store()
        let old = track("old", artist: "Veteran")
        _ = await store.record(play(old, at: date(2025, 3, 10)), timeZone: utc)
        _ = await store.record(play(old, at: date(2025, 4, 2)), timeZone: utc)
        _ = await store.record(play(track("fresh", artist: "Newcomer"), at: date(2025, 4, 3)), timeZone: utc)
        _ = await store.record(play(track("fresh", artist: "Newcomer"), at: date(2025, 4, 4)), timeZone: utc)
        _ = await store.record(play(track("deep", artist: "Veteran"), at: date(2025, 4, 5)), timeZone: utc)
        _ = await store.record(play(track("glance", artist: "Passerby"), at: date(2025, 4, 6), listened: 3_000, reason: .skippedNext), timeZone: utc)

        let april = try await store.summary(for: .month(year: 2025, month: 4))
        #expect(april.newSongs.map(\.key) == ["fresh", "deep"])
        #expect(april.newSongCount == 2)
        #expect(april.newArtists.map(\.name) == ["Newcomer"])
        #expect(april.newArtistCount == 1)
        #expect(april.uniqueSongs == 3)
        #expect(april.totals.skips == 1)

        let march = try await store.summary(for: .month(year: 2025, month: 3))
        #expect(march.newSongs.map(\.key) == ["old"])
        #expect(march.newArtists.map(\.name) == ["Veteran"])

        #expect(await store.importLegacyHistory([PlayRecord(song: track("fresh", artist: "Newcomer"), playedAt: date(2025, 1, 5))], before: date(2025, 2, 1), timeZone: utc) == 1)
        let revised = try await store.summary(for: .month(year: 2025, month: 4))
        #expect(revised.newSongs.map(\.key) == ["deep"])
        #expect(revised.newArtistCount == 0)
    }

    @Test func timelinePagesLazilyAndAppliesFilters() async throws {
        let workspace = Workspace()
        let store = workspace.store()
        let start = date(2025, 4, 28, 9)
        for index in 0..<30 {
            let song = track("s\(index)", artist: index % 2 == 0 ? "Even" : "Odd", album: "Album \(index % 3)")
            let when = start.addingTimeInterval(Double(index) * 86_400 / 4)
            let skipped = index % 5 == 0
            _ = await store.record(play(song, at: when, listened: skipped ? 5_000 : 180_000, reason: skipped ? .skippedNext : .finished, offline: index % 3 == 0), timeZone: utc)
        }
        var collected: [TimelineEntry] = []
        var cursor: TimelineCursor?
        var pages = 0
        repeat {
            let page = try await store.timeline(after: cursor, limit: 7)
            #expect(page.entries.count <= 7)
            collected += page.entries
            cursor = page.next
            pages += 1
        } while cursor != nil
        #expect(collected.count == 30)
        #expect(pages >= 5)
        #expect(collected.map(\.startedAt) == collected.map(\.startedAt).sorted(by: >))
        #expect(Set(collected.map(\.id)).count == 30)

        var filter = TimelineFilter()
        filter.artistKey = "even"
        #expect(try await store.timeline(limit: 100, filter: filter).entries.count == 15)
        filter = TimelineFilter()
        filter.outcome = .skipped
        #expect(try await store.timeline(limit: 100, filter: filter).entries.count == 6)
        filter.outcome = .completed
        #expect(try await store.timeline(limit: 100, filter: filter).entries.count == 24)
        filter = TimelineFilter()
        filter.offlineOnly = true
        #expect(try await store.timeline(limit: 100, filter: filter).entries.count == 10)
        filter = TimelineFilter()
        filter.likedIDs = ["s1", "s2", "missing"]
        #expect(try await store.timeline(limit: 100, filter: filter).entries.map(\.song.videoId) == ["s2", "s1"])
        filter = TimelineFilter()
        filter.search = "album 2"
        #expect(try await store.timeline(limit: 100, filter: filter).entries.count == 10)
        filter = TimelineFilter()
        filter.startDay = StatisticsDay.day(year: 2025, month: 5, day: 1)
        filter.endDay = StatisticsDay.day(year: 2025, month: 5, day: 2)
        #expect(try await store.timeline(limit: 100, filter: filter).entries.count == 8)
    }

    @Test func dayDetailGroupsPlaysIntoSessions() async throws {
        let workspace = Workspace()
        let store = workspace.store()
        let morning = date(2025, 5, 1, 8)
        for index in 0..<3 {
            _ = await store.record(play(track("m\(index)", artist: "Ada"), at: morning.addingTimeInterval(Double(index) * 200)), timeZone: utc)
        }
        _ = await store.record(play(track("e0", artist: "Bo"), at: date(2025, 5, 1, 20)), timeZone: utc)
        _ = await store.record(play(track("n0", artist: "Bo"), at: date(2025, 5, 1, 23, 58)), timeZone: utc)
        _ = await store.record(play(track("n1", artist: "Bo"), at: date(2025, 5, 2, 0, 2)), timeZone: utc)

        let detail = await store.dayDetail(StatisticsDay.day(year: 2025, month: 5, day: 1))
        #expect(detail.totals.plays == 5)
        #expect(detail.totals.sessions == 3)
        #expect(detail.sessions.map(\.entries.count) == [3, 1, 1])
        #expect(detail.sessions.first?.listenedMs == 540_000)
        #expect(detail.artists.map(\.name) == ["Ada", "Bo"])
        #expect(detail.uniqueSongs == 5)
        let next = await store.dayDetail(StatisticsDay.day(year: 2025, month: 5, day: 2))
        #expect(next.totals.sessions == 1)
        #expect(next.sessions.count == 1)
        #expect(await store.dayDetail(StatisticsDay.day(year: 2025, month: 5, day: 9)).isEmpty)
    }

    @Test func artistInsightsAndEvolutionComeFromDailyRollUps() async throws {
        let workspace = Workspace()
        let store = workspace.store()
        let ada1 = track("a1", artist: "Ada", genre: "Jazz"), ada2 = track("a2", artist: "ada ", genre: "Jazz")
        let bo = track("b1", artist: "Bo", genre: "Pop")
        for (song, when) in [(ada1, date(2025, 1, 5)), (ada1, date(2025, 1, 6)), (bo, date(2025, 1, 7)), (ada2, date(2025, 3, 2)), (bo, date(2025, 5, 20)), (ada1, date(2025, 5, 28)), (bo, date(2025, 5, 29)), (bo, date(2025, 5, 30))] {
            _ = await store.record(play(song, at: when, listened: 120_000), timeZone: utc)
        }
        let artists = await store.artists()
        #expect(artists.map(\.name) == ["Ada", "Bo"])
        #expect(artists.map(\.plays) == [4, 4])
        #expect(artists.first?.songCount == 2)

        let insights = try #require(try await store.artistInsights(key: "ada", now: date(2025, 6, 1), timeZone: utc))
        #expect(insights.artist.firstAt == date(2025, 1, 5))
        #expect(insights.firstSong?.videoId == "a1")
        #expect(insights.favourites.map(\.key) == ["a1", "a2"])
        #expect(insights.monthly.map(\.id) == ["2025-01", "2025-02", "2025-03", "2025-04", "2025-05"])
        #expect(insights.monthly.map(\.plays) == [2, 0, 1, 0, 1])
        #expect(insights.recent.plays == 1)
        #expect(insights.recentDaily.count == 30)
        #expect(insights.shareOfPlays == 0.5)
        #expect(try await store.artistInsights(key: "nobody") == nil)

        let months = try await store.evolution(.month)
        #expect(months.buckets.map(\.id) == ["2025-01", "2025-02", "2025-03", "2025-04", "2025-05"])
        #expect(months.buckets.map(\.plays) == [3, 0, 1, 0, 4])
        #expect(months.buckets.map(\.newSongs) == [2, 0, 1, 0, 0])
        #expect(months.buckets.map(\.newArtists) == [2, 0, 0, 0, 0])
        #expect(months.buckets.last?.topArtists.first?.name == "Bo")
        #expect(months.buckets.last?.topArtists.first?.share == 0.75)
        #expect(months.artistSeries.first { $0.key == "ada" }?.plays == [2, 0, 1, 0, 1])
        #expect(months.genreSeries.map(\.name).sorted() == ["Jazz", "Pop"])
        let quarters = try await store.evolution(.quarter)
        #expect(quarters.buckets.map(\.id) == ["2025-Q1", "2025-Q2"])
        #expect(quarters.buckets.map(\.plays) == [4, 4])
        let years = try await store.evolution(.year)
        #expect(years.buckets.map(\.plays) == [8])
        #expect(years.buckets.first?.uniqueArtists == 2)
    }
}

@Suite struct StatisticsReportTests {
    private func report() async throws -> ListeningReport {
        let workspace = Workspace()
        let store = workspace.store()
        let quoted = Song(videoId: "q", title: "Say \"Hi\", Again", artist: "Ada, Bo", durationText: "3:20", albumName: "Greetings", genre: "Pop")
        _ = await store.record(play(quoted, at: date(2025, 5, 1)), timeZone: utc)
        _ = await store.record(play(quoted, at: date(2025, 5, 2)), timeZone: utc)
        _ = await store.record(play(track("b", artist: "Cy"), at: date(2025, 5, 2, 15), listened: 60_000, reason: .stopped), timeZone: utc)
        _ = await store.importLegacyHistory([PlayRecord(song: track("old"), playedAt: date(2025, 5, 1, 6))], before: date(2025, 5, 1, 7), timeZone: utc)
        return try await store.report(for: .month(year: 2025, month: 5), generatedAt: date(2025, 6, 1))
    }

    @Test func csvReportContainsRealTotalsAndEscapedRows() async throws {
        let csv = ListeningReportEncoder.csv(try await report())
        let lines = csv.components(separatedBy: "\r\n")
        #expect(lines.first == "Section,Key,Value")
        #expect(lines.contains("Report,Period,May 2025"))
        #expect(lines.contains("Report,Generated,2025-06-01T12:00:00Z"))
        #expect(lines.contains("Totals,Listening minutes,7.0"))
        #expect(lines.contains("Totals,Plays,4"))
        #expect(lines.contains("Totals,Plays recorded before detailed tracking (no listening time),1"))
        #expect(lines.contains("Totals,Songs heard for the first time,3"))
        #expect(lines.contains(#"Top Songs,1,"Say ""Hi"", Again","Ada, Bo",2,6.0,"#))
        #expect(lines.contains(#"Top Artists,1,"Ada, Bo",,2,6.0,"#))
        #expect(lines.contains("Top Genres,1,Pop,,2,6.0,"))
        #expect(lines.contains("2025-05-01,2,3.0,2"))
        #expect(lines.contains("2025-05-02,2,4.0,2"))
    }

    @Test func jsonReportRoundTripsTheSameAggregates() async throws {
        let report = try await report()
        let data = try ListeningReportEncoder.json(report)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let totals = try #require(object["totals"] as? [String: Any])
        #expect(totals["plays"] as? Int == 4)
        #expect(totals["untimedPlays"] as? Int == 1)
        #expect(totals["listenedMs"] as? Int == 420_000)
        let period = try #require(object["period"] as? [String: Any])
        #expect(period["start"] as? String == "2025-05-01")
        #expect(period["end"] as? String == "2025-05-31")
        let charts = try #require(object["charts"] as? [String: Any])
        let songs = try #require(charts["topSongs"] as? [[String: Any]])
        #expect(songs.first?["name"] as? String == "Say \"Hi\", Again")
        #expect(songs.first?["plays"] as? Int == 2)
        #expect((object["daily"] as? [[String: Any]])?.count == 2)
        #expect(object["firstTimeSongCount"] as? Int == 3)
        #expect((object["definitions"] as? [String])?.contains(StatisticsDefinitions.untimed) == true)
        #expect(ListeningReportEncoder.fileName(report, extension: "json") == "OpenTune-Listening-Report-2025-05.json")
    }

    @Test func pdfLayoutPaginatesEveryLineExactlyOnce() async throws {
        let report = try await report()
        let single = ListeningReportEncoder.layout(report, rowsPerPage: 400)
        #expect(single.pages.count == 1)
        let paged = ListeningReportEncoder.layout(report, rowsPerPage: 12)
        #expect(paged.pages.count > 1)
        #expect(paged.pages.flatMap { $0 } == single.pages[0])
        #expect(single.pages[0].first == .title("Listening Report"))
        #expect(single.pages[0].contains(.keyValue("Plays", "4")))
        #expect(single.pages[0].contains(.keyValue("Listening time", "7m")))
        for page in paged.pages {
            if case .heading = page.last { Issue.record("a heading must not be stranded at the bottom of a page") }
        }
    }
}
