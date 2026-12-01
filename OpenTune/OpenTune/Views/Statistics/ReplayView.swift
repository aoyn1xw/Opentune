import CoreTransferable
import OpenTuneCore
import SwiftUI
import UniformTypeIdentifiers

struct ReplayView: View {
    @State private var period = StatisticsPeriod.month(containing: StatisticsDay.today())

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppSpacing.lg) {
                StatisticsPeriodBar(period: $period, kinds: [.month, .year, .custom])
                StatisticsLoader(period) { [period] store in
                    try await store.summary(for: period, limit: 10)
                } content: { summary in
                    if summary.isEmpty {
                        StatisticsEmptyState(
                            title: "Nothing recorded in this period",
                            message: "OpenTune has no listening recorded for these dates."
                        )
                    } else {
                        content(summary)
                    }
                }
            }
            .padding(AppSpacing.md)
            .statisticsPage()
        }
        .bottomScrollClearance()
        .background(AppTheme.background)
        .navigationTitle("Replay")
        .navigationBarTitleDisplayMode(.large)
    }

    @ViewBuilder
    private func content(_ summary: PeriodSummary) -> some View {
        ReplayHeadline(summary: summary)
        ShareLink(
            item: ReplayCardImage(summary: summary),
            preview: SharePreview(String(localized: "Replay · \(StatFormat.period(summary.period))"))
        ) {
            Label("Share Summary Card", systemImage: "square.and.arrow.up")
                .frame(maxWidth: .infinity)
        }
        .liquidGlassButton(prominent: true)
        StatisticsTileGrid {
            StatisticsTile(title: "Songs", value: summary.uniqueSongs.formatted(), systemImage: "music.note")
            StatisticsTile(title: "Artists", value: summary.uniqueArtists.formatted(), systemImage: "music.mic")
            StatisticsTile(title: "Albums", value: summary.uniqueAlbums.formatted(), systemImage: "square.stack")
            StatisticsTile(title: "Sessions", value: summary.totals.sessions.formatted(), systemImage: "play.circle")
            StatisticsTile(title: "Days With Listening", value: summary.activeDays.formatted(), systemImage: "calendar")
            if let busiest = summary.busiestDay {
                StatisticsTile(
                    title: "Biggest Day", value: StatFormat.day(busiest.day, year: false),
                    detail: "\(StatFormat.duration(busiest.listenedMs)) · \(StatFormat.plays(busiest.plays))", systemImage: "star"
                )
            }
        }
        StatisticsUntimedNote(totals: summary.totals)
        StatisticsRankList(title: "Top Songs", entries: summary.topSongs)
        StatisticsRankList(title: "Top Artists", entries: summary.topArtists)
        StatisticsRankList(title: "Top Albums", entries: summary.topAlbums)
        StatisticsRankList(title: "Top Genres", entries: summary.topGenres, footnote: StatisticsDefinitions.genres)
        discoveries(summary)
        StatisticsMilestoneList(milestones: summary.milestones)
        StatisticsFootnote(lines: [StatisticsDefinitions.play, StatisticsDefinitions.listeningTime])
    }

    @ViewBuilder
    private func discoveries(_ summary: PeriodSummary) -> some View {
        if summary.newSongCount > 0 {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                SectionTitle(title: String(localized: "Discoveries"))
                StatisticsTileGrid {
                    StatisticsTile(title: "First-Time Songs", value: summary.newSongCount.formatted(), systemImage: "sparkles")
                    StatisticsTile(title: "First-Time Artists", value: summary.newArtistCount.formatted(), systemImage: "person.badge.plus")
                }
            }
            StatisticsRankList(title: "Most Played Discoveries", entries: Array(summary.newSongs.prefix(5)))
            StatisticsRankList(
                title: "New Artists", entries: Array(summary.newArtists.prefix(5)),
                footnote: firstListenNote(summary)
            )
        }
    }

    private func firstListenNote(_ summary: PeriodSummary) -> String {
        guard let since = summary.trackedSince else { return StatisticsDefinitions.discovery }
        let date = since.formatted(date: .abbreviated, time: .omitted)
        return StatisticsDefinitions.discovery + " " + String(localized: "OpenTune has no listening recorded before \(date), so anything played earlier cannot be recognised.")
    }
}

private struct ReplayHeadline: View {
    let summary: PeriodSummary

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Text(StatFormat.period(summary.period))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.subtle)
            Text(StatFormat.duration(summary.totals.listenedMs))
                .font(.system(.largeTitle, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("\(StatFormat.plays(summary.totals.plays)) of listening")
                .font(.subheadline)
                .foregroundStyle(AppTheme.subtle)
            if let previous = summary.previousTotals, previous.listenedMs > 0, summary.totals.listenedMs > 0 {
                let change = Double(summary.totals.listenedMs - previous.listenedMs) / Double(previous.listenedMs)
                Label(
                    change >= 0
                        ? "\(StatFormat.percent(change)) more than the previous period"
                        : "\(StatFormat.percent(-change)) less than the previous period",
                    systemImage: change >= 0 ? "arrow.up.right" : "arrow.down.right"
                )
                .font(.caption.weight(.medium))
                .foregroundStyle(change >= 0 ? AppTheme.success : AppTheme.subtle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppSpacing.lg)
        .statisticsCard()
        .accessibilityElement(children: .combine)
    }
}

struct ReplayShareCard: View {
    let summary: PeriodSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "OpenTune Replay")
                    .font(.system(size: 20, weight: .semibold))
                    .opacity(0.85)
                Text(StatFormat.period(summary.period))
                    .font(.system(size: 34, weight: .bold))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(StatFormat.duration(summary.totals.listenedMs))
                    .font(.system(size: 64, weight: .heavy, design: .rounded))
                Text("\(StatFormat.plays(summary.totals.plays)) · \(summary.uniqueSongs.formatted()) songs · \(summary.uniqueArtists.formatted()) artists")
                    .font(.system(size: 18, weight: .medium))
                    .opacity(0.9)
            }
            column("Top Songs", summary.topSongs)
            column("Top Artists", summary.topArtists)
            Spacer(minLength: 0)
            if summary.newSongCount > 0 {
                Text("\(summary.newSongCount.formatted()) songs heard for the first time")
                    .font(.system(size: 18, weight: .semibold))
            }
        }
        .foregroundStyle(.white)
        .padding(40)
        .frame(width: 600, height: 900, alignment: .topLeading)
        .background(
            LinearGradient(
                colors: [AppTheme.accent, AppTheme.accent.opacity(0.75), .black],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        )
        .background(Color.black)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func column(_ title: LocalizedStringKey, _ entries: [StatisticsRankedEntry]) -> some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .opacity(0.75)
                ForEach(entries.prefix(5)) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(entry.rank)")
                            .font(.system(size: 20, weight: .bold).monospacedDigit())
                            .frame(width: 24, alignment: .leading)
                        Text(entry.subtitle.map { $0.isEmpty ? entry.name : "\(entry.name) · \($0)" } ?? entry.name)
                            .font(.system(size: 20, weight: .semibold))
                            .lineLimit(1)
                    }
                }
            }
        }
    }
}

struct ReplayCardImage: Transferable {
    let summary: PeriodSummary

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { card in
            try await card.render()
        }
        .suggestedFileName { "OpenTune-Replay-\($0.summary.period.cacheKey).png" }
    }

    @MainActor
    private func render() throws -> Data {
        let renderer = ImageRenderer(content: ReplayShareCard(summary: summary))
        renderer.scale = 2
        guard let data = renderer.uiImage?.pngData() else { throw CocoaError(.fileWriteUnknown) }
        return data
    }
}
