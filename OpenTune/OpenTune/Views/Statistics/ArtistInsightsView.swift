import Charts
import OpenTuneCore
import SwiftUI

struct ArtistInsightsListView: View {
    @State private var search = ""

    var body: some View {
        StatisticsLoader("artists") { store in
            await store.artists()
        } content: { artists in
            let needle = search.trimmingCharacters(in: .whitespaces).lowercased()
            let visible = needle.isEmpty ? artists : artists.filter { $0.key.contains(needle) }
            if artists.isEmpty {
                StatisticsEmptyState()
            } else {
                List {
                    Section {
                        ForEach(visible) { artist in
                            NavigationLink(value: StatisticsDestination.artistInsights(key: artist.key)) {
                                ArtistSummaryRow(artist: artist)
                            }
                        }
                    } footer: {
                        Text(StatisticsDefinitions.artists)
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .bottomScrollClearance()
                .overlay {
                    if visible.isEmpty { ContentUnavailableView.search(text: search) }
                }
            }
        }
        .background(AppTheme.background)
        .navigationTitle("Artist Insights")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $search, prompt: "Search artists")
    }
}

private struct ArtistSummaryRow: View {
    @ScaledMetric(relativeTo: .body) private var artworkSize: CGFloat = 46
    let artist: ArtistSummary

    var body: some View {
        HStack(spacing: AppSpacing.sm) {
            Text("\(artist.rank)")
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(artist.rank <= 3 ? AppTheme.textAccent : AppTheme.subtle)
                .frame(minWidth: 28)
            Artwork(url: artist.artwork, circle: true)
                .frame(width: artworkSize, height: artworkSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(artist.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(1)
                Text("\(StatFormat.plays(artist.plays)) · \(StatFormat.duration(artist.listenedMs))")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ArtistInsightsView: View {
    enum Metric: String, CaseIterable, Identifiable {
        case plays, minutes

        var id: String { rawValue }
    }

    @Environment(\.openRoute) private var openRoute
    @State private var metric = Metric.plays
    let artistKey: String

    var body: some View {
        StatisticsLoader(artistKey) { [artistKey] store in
            try await store.artistInsights(key: artistKey)
        } content: { insights in
            if let insights {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AppSpacing.lg) {
                        header(insights)
                        tiles(insights)
                        trend(insights)
                        recent(insights)
                        StatisticsRankList(title: "Favourite Tracks", entries: insights.favourites)
                        StatisticsFootnote(lines: [StatisticsDefinitions.artists, StatisticsDefinitions.play])
                    }
                    .padding(AppSpacing.md)
                    .statisticsPage()
                }
                .bottomScrollClearance()
            } else {
                ContentUnavailableView(
                    "No listening recorded for this artist", systemImage: "music.mic",
                    description: Text("Statistics appear once you have played their music.")
                )
            }
        }
        .background(AppTheme.background)
        .navigationTitle("Artist Insights")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func header(_ insights: ArtistInsights) -> some View {
        VStack(spacing: AppSpacing.sm) {
            Artwork(url: insights.artist.artwork, size: Art.card, circle: true)
                .frame(width: 148, height: 148)
            Text(insights.artist.name)
                .font(.title.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)
                .multilineTextAlignment(.center)
            Text("No. \(insights.artist.rank) of \(insights.artistCount.formatted()) artists by plays")
                .font(.subheadline)
                .foregroundStyle(AppTheme.subtle)
            HStack(spacing: AppSpacing.sm) {
                NavigationLink(value: StatisticsDestination.timeline(artistKey: insights.artist.key, artistName: insights.artist.name, day: nil)) {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
                .liquidGlassButton()
                if let openRoute, let artistId = insights.artist.artistId {
                    Button { openRoute(.artist(browseId: artistId)) } label: {
                        Label("Artist Page", systemImage: "person")
                    }
                    .liquidGlassButton()
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func tiles(_ insights: ArtistInsights) -> some View {
        StatisticsTileGrid {
            StatisticsTile(title: "Listening Time", value: StatFormat.duration(insights.artist.listenedMs), systemImage: "headphones")
            StatisticsTile(title: "Plays", value: insights.artist.plays.formatted(), detail: String(localized: "\(StatFormat.percent(insights.shareOfPlays)) of all plays"), systemImage: "play")
            StatisticsTile(title: "Songs Played", value: insights.artist.songCount.formatted(), systemImage: "music.note")
            StatisticsTile(
                title: "First Recorded Listen", value: insights.artist.firstAt.formatted(date: .abbreviated, time: .omitted),
                detail: insights.firstSong?.title, systemImage: "calendar"
            )
            StatisticsTile(title: "Last Listen", value: insights.artist.lastAt.formatted(date: .abbreviated, time: .omitted), systemImage: "clock")
        }
    }

    private func trend(_ insights: ArtistInsights) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack {
                SectionTitle(title: String(localized: "Listening Trend"))
                Picker("Metric", selection: $metric) {
                    Text("Plays").tag(Metric.plays)
                    Text("Minutes").tag(Metric.minutes)
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            Chart(insights.monthly) { bucket in
                let value = metric == .plays ? Double(bucket.plays) : StatFormat.minutes(bucket.listenedMs)
                if insights.monthly.count > 1 {
                    AreaMark(x: .value("Month", StatFormat.localDate(bucket.startDay), unit: .month), y: .value(metric.rawValue, value))
                        .foregroundStyle(AppTheme.accent.opacity(0.18))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Month", StatFormat.localDate(bucket.startDay), unit: .month), y: .value(metric.rawValue, value))
                        .foregroundStyle(AppTheme.accent)
                        .interpolationMethod(.monotone)
                        .accessibilityLabel(StatFormat.month(bucket.startDay))
                        .accessibilityValue("\(StatFormat.plays(bucket.plays)), \(StatFormat.duration(bucket.listenedMs))")
                } else {
                    BarMark(x: .value("Month", StatFormat.localDate(bucket.startDay), unit: .month), y: .value(metric.rawValue, value))
                        .foregroundStyle(AppTheme.accent.gradient)
                        .accessibilityLabel(StatFormat.month(bucket.startDay))
                        .accessibilityValue("\(StatFormat.plays(bucket.plays)), \(StatFormat.duration(bucket.listenedMs))")
                }
            }
            .frame(height: 190)
            .padding(AppSpacing.md)
            .statisticsCard()
            .accessibilityLabel("Monthly listening for \(insights.artist.name)")
        }
    }

    private func recent(_ insights: ArtistInsights) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: String(localized: "Recent Activity"), strapline: String(localized: "Last 30 days"))
            if insights.recent.plays == 0 && insights.recent.listenedMs == 0 {
                Text("No listening recorded in the last 30 days.")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AppSpacing.md)
                    .statisticsCard()
            } else {
                VStack(alignment: .leading, spacing: AppSpacing.sm) {
                    Text("\(StatFormat.plays(insights.recent.plays)) · \(StatFormat.duration(insights.recent.listenedMs))")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(AppTheme.primaryText)
                    if insights.previousRecent.plays > 0 {
                        Text("\(StatFormat.plays(insights.previousRecent.plays)) in the 30 days before")
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                    }
                    Chart(insights.recentDaily) { day in
                        BarMark(x: .value("Day", StatFormat.localDate(day.day), unit: .day), y: .value("Plays", day.plays))
                            .foregroundStyle(AppTheme.accent.gradient)
                            .cornerRadius(2)
                            .accessibilityLabel(StatFormat.day(day.day, weekday: true))
                            .accessibilityValue(StatFormat.plays(day.plays))
                    }
                    .frame(height: 120)
                    .accessibilityLabel("Plays per day, last 30 days")
                }
                .padding(AppSpacing.md)
                .statisticsCard()
                StatisticsRankList(title: "Most Played Recently", entries: Array(insights.recentSongs.prefix(5)))
            }
        }
    }
}
