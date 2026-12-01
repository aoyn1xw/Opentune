import Charts
import OpenTuneCore
import SwiftUI

struct StatisticsView: View {
    private struct Hub: Sendable {
        var headline: StatisticsHeadline
        var recent: PeriodSummary
    }

    private struct Entry: Identifiable {
        let destination: StatisticsDestination
        let title: LocalizedStringKey
        let systemImage: String
        let detail: String

        var id: StatisticsDestination { destination }
    }

    @EnvironmentObject private var library: Library

    var body: some View {
        let today = StatisticsDay.today()
        let firstWeekday = Calendar.current.firstWeekday
        StatisticsLoader(today) { store in
            Hub(
                headline: await store.headline(firstWeekday: firstWeekday),
                recent: try await store.summary(for: .custom(from: today - 29, to: today), limit: 12)
            )
        } content: { hub in
            if hub.headline.isEmpty {
                StatisticsEmptyState()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AppSpacing.lg) {
                        hero(hub.headline)
                        if !library.isRecordingHistory { recordingOffNotice }
                        periodRow(hub.headline)
                        areas(hub.headline)
                        activity(hub.recent, today: today)
                        topArtists(hub.recent)
                        rhythm(hub.recent)
                        habits(hub.headline.totals)
                        StatisticsMilestoneList(milestones: StatisticsMilestones.evaluate(
                            listenedMs: hub.headline.totals.listenedMs, plays: hub.headline.totals.plays,
                            uniqueSongs: hub.headline.uniqueSongs, uniqueArtists: hub.headline.uniqueArtists,
                            longestStreak: hub.headline.longestStreak
                        ))
                        StatisticsFootnote(lines: [StatisticsDefinitions.play, StatisticsDefinitions.listeningTime])
                    }
                    .padding(AppSpacing.md)
                    .statisticsPage()
                }
                .bottomScrollClearance()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.background)
    }

    private func hero(_ headline: StatisticsHeadline) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            Label("Total Listening Time", systemImage: "headphones")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.subtle)
            Text(StatFormat.duration(headline.totals.listenedMs))
                .font(.system(.largeTitle, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            HStack(spacing: AppSpacing.lg) {
                heroFact(headline.totals.plays.formatted(), "plays")
                heroFact(headline.uniqueSongs.formatted(), "songs")
                heroFact(headline.uniqueArtists.formatted(), "artists")
                heroFact(headline.activeDays.formatted(), "days")
            }
            if let since = headline.trackedSince {
                Text("Statistics since \(since.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
            }
            StatisticsUntimedNote(totals: headline.totals)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppSpacing.lg)
        .statisticsCard()
        .accessibilityElement(children: .combine)
    }

    private func heroFact(_ value: String, _ label: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.caption2)
                .foregroundStyle(AppTheme.subtle)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }

    private var recordingOffNotice: some View {
        Label("History recording is turned off in Privacy settings. New listening is not being counted.", systemImage: "eye.slash")
            .font(.subheadline)
            .foregroundStyle(AppTheme.subtle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AppSpacing.md)
            .statisticsCard()
    }

    private func periodRow(_ headline: StatisticsHeadline) -> some View {
        StatisticsTileGrid {
            StatisticsTile(title: "Today", value: StatFormat.duration(headline.today.listenedMs), detail: StatFormat.plays(headline.today.plays))
            StatisticsTile(title: "This Week", value: StatFormat.duration(headline.thisWeek.listenedMs), detail: weekDetail(headline))
            StatisticsTile(title: "This Month", value: StatFormat.duration(headline.thisMonth.listenedMs), detail: StatFormat.plays(headline.thisMonth.plays))
        }
    }

    private func weekDetail(_ headline: StatisticsHeadline) -> String {
        guard headline.lastWeek.listenedMs > 0 else { return StatFormat.plays(headline.thisWeek.plays) }
        let change = Double(headline.thisWeek.listenedMs - headline.lastWeek.listenedMs) / Double(headline.lastWeek.listenedMs)
        let percent = StatFormat.percent(abs(change))
        return change >= 0 ? String(localized: "\(percent) more than last week") : String(localized: "\(percent) less than last week")
    }

    private func areas(_ headline: StatisticsHeadline) -> some View {
        let streak = headline.currentStreak == 1
            ? String(localized: "1 day running")
            : String(localized: "\(headline.currentStreak) days running")
        let entries = [
            Entry(destination: .replay, title: "Replay", systemImage: "sparkles.rectangle.stack", detail: String(localized: "Monthly and yearly summaries")),
            Entry(destination: .fullTimeline, title: "Timeline", systemImage: "clock.arrow.circlepath", detail: String(localized: "\(headline.totals.events.formatted()) recorded listens")),
            Entry(destination: .charts, title: "Personal Charts", systemImage: "list.number", detail: String(localized: "Your top songs, artists and albums")),
            Entry(destination: .calendar, title: "Listening Calendar", systemImage: "calendar", detail: String(localized: "\(headline.activeDays.formatted()) days with listening")),
            Entry(destination: .streaks, title: "Listening Streaks", systemImage: "flame", detail: streak),
            Entry(destination: .artists, title: "Artist Insights", systemImage: "music.mic", detail: String(localized: "\(headline.uniqueArtists.formatted()) artists")),
            Entry(destination: .evolution, title: "Music Evolution", systemImage: "chart.line.uptrend.xyaxis", detail: String(localized: "How your taste changes")),
            Entry(destination: .reports, title: "Listening Reports", systemImage: "doc.text", detail: String(localized: "PDF, CSV and JSON")),
        ]
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: AppSpacing.sm)], spacing: AppSpacing.sm) {
            ForEach(entries) { entry in
                NavigationLink(value: entry.destination) {
                    VStack(alignment: .leading, spacing: AppSpacing.xs) {
                        Image(systemName: entry.systemImage)
                            .font(.title2)
                            .foregroundStyle(AppTheme.textAccent)
                            .accessibilityHidden(true)
                        Text(entry.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.primaryText)
                            .multilineTextAlignment(.leading)
                        Text(entry.detail)
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
                    .padding(AppSpacing.md)
                    .statisticsCard()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func activity(_ summary: PeriodSummary, today: Int) -> some View {
        let byDay = Dictionary(summary.daily.map { ($0.day, $0) }, uniquingKeysWith: { first, _ in first })
        let days = ((today - 29)...today).map { byDay[$0] ?? StatisticsDayActivity(day: $0) }
        let timed = summary.totals.listenedMs > 0
        return VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: String(localized: "Last 30 Days"), strapline: "\(StatFormat.duration(summary.totals.listenedMs)) · \(StatFormat.plays(summary.totals.plays))")
            Chart(days) { day in
                BarMark(
                    x: .value("Day", StatFormat.localDate(day.day), unit: .day),
                    y: .value(timed ? "Minutes" : "Plays", timed ? StatFormat.minutes(day.listenedMs) : Double(day.plays))
                )
                .foregroundStyle(AppTheme.accent.gradient)
                .cornerRadius(3)
                .accessibilityLabel(StatFormat.day(day.day, weekday: true))
                .accessibilityValue("\(StatFormat.duration(day.listenedMs)), \(StatFormat.plays(day.plays))")
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            }
            .frame(height: 170)
            .padding(AppSpacing.md)
            .statisticsCard()
            .accessibilityLabel(timed ? "Minutes listened per day, last 30 days" : "Plays per day, last 30 days")
        }
    }

    @ViewBuilder
    private func topArtists(_ summary: PeriodSummary) -> some View {
        if !summary.topArtists.isEmpty {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                SectionTitle(title: String(localized: "Top Artists"), strapline: String(localized: "Last 30 days"))
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: AppSpacing.md) {
                        ForEach(summary.topArtists) { artist in
                            NavigationLink(value: StatisticsDestination.artistInsights(key: artist.key)) {
                                VStack(spacing: AppSpacing.xs) {
                                    Artwork(url: artist.artwork, size: Art.card, circle: true)
                                        .frame(width: 96, height: 96)
                                    Text(artist.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.primaryText)
                                        .lineLimit(1)
                                    Text(StatFormat.plays(artist.plays))
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.subtle)
                                }
                                .frame(width: 104)
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func rhythm(_ summary: PeriodSummary) -> some View {
        if summary.totals.plays > 0 {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                SectionTitle(title: String(localized: "Time of Day"), strapline: String(localized: "Plays by hour, last 30 days"))
                StatisticsHourChart(plays: summary.hourPlays)
                    .padding(AppSpacing.md)
                    .statisticsCard()
            }
        }
    }

    @ViewBuilder
    private func habits(_ totals: StatisticsTotals) -> some View {
        if totals.completionRate != nil || totals.skipRate != nil {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                SectionTitle(title: String(localized: "Habits"))
                HStack(spacing: AppSpacing.sm) {
                    if let completion = totals.completionRate { gauge("Completed", completion, tint: AppTheme.success) }
                    if let skips = totals.skipRate { gauge("Skipped", skips, tint: .orange) }
                    if totals.plays > 0 { gauge("Offline", Double(totals.offlinePlays) / Double(totals.plays), tint: AppTheme.accent) }
                }
                StatisticsFootnote(lines: [StatisticsDefinitions.completion, StatisticsDefinitions.skip])
            }
        }
    }

    private func gauge(_ title: LocalizedStringKey, _ value: Double, tint: Color) -> some View {
        let clamped = min(1, max(0, value))
        return VStack(spacing: AppSpacing.xs) {
            ZStack {
                Circle().stroke(tint.opacity(0.16), lineWidth: 7)
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(tint, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(StatFormat.percent(clamped))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, AppSpacing.xs)
            }
            .frame(width: 66, height: 66)
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.subtle)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppSpacing.md)
        .statisticsCard()
        .accessibilityElement(children: .combine)
    }
}
