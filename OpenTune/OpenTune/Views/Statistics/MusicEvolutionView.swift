import Charts
import OpenTuneCore
import SwiftUI

struct MusicEvolutionView: View {
    private struct Point: Identifiable {
        let series: String
        let bucket: String
        let order: Int
        let share: Double
        let plays: Int

        var id: String { "\(series)|\(order)" }
    }

    @State private var granularity = EvolutionGranularity.month
    @State private var span = 12

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppSpacing.lg) {
                VStack(spacing: AppSpacing.sm) {
                    Picker("Grouping", selection: $granularity) {
                        Text("Months").tag(EvolutionGranularity.month)
                        Text("Quarters").tag(EvolutionGranularity.quarter)
                        Text("Years").tag(EvolutionGranularity.year)
                    }
                    .pickerStyle(.segmented)
                    Picker("Range", selection: $span) {
                        Text("Last 6").tag(6)
                        Text("Last 12").tag(12)
                        Text("Everything").tag(0)
                    }
                    .pickerStyle(.segmented)
                }
                StatisticsLoader(granularity) { [granularity] store in
                    try await store.evolution(granularity)
                } content: { report in
                    if report.isEmpty {
                        StatisticsEmptyState()
                    } else {
                        content(trimmed(report))
                    }
                }
            }
            .padding(AppSpacing.md)
            .statisticsPage()
        }
        .bottomScrollClearance()
        .background(AppTheme.background)
        .navigationTitle("Music Evolution")
        .navigationBarTitleDisplayMode(.large)
    }

    private func trimmed(_ report: EvolutionReport) -> EvolutionReport {
        guard span > 0, report.buckets.count > span else { return report }
        var result = report
        result.buckets = Array(report.buckets.suffix(span))
        result.artistSeries = report.artistSeries.map { trim($0) }
        result.genreSeries = report.genreSeries.map { trim($0) }
        return result
    }

    private func trim(_ series: EvolutionSeries) -> EvolutionSeries {
        var result = series
        result.plays = Array(series.plays.suffix(span))
        result.shares = Array(series.shares.suffix(span))
        return result
    }

    private func label(_ bucket: EvolutionBucket, in report: EvolutionReport) -> String {
        StatFormat.bucket(bucket.id, startDay: bucket.startDay, granularity: report.granularity)
    }

    @ViewBuilder
    private func content(_ report: EvolutionReport) -> some View {
        if let since = report.trackedSince {
            Text("Based on listening recorded since \(since.formatted(date: .abbreviated, time: .omitted)).")
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
        }
        section("Listening Frequency", "Plays in each period") {
            Chart(report.buckets) { bucket in
                BarMark(x: .value("Period", label(bucket, in: report)), y: .value("Plays", bucket.plays))
                    .foregroundStyle(AppTheme.accent.gradient)
                    .cornerRadius(4)
                    .accessibilityLabel(label(bucket, in: report))
                    .accessibilityValue("\(StatFormat.plays(bucket.plays)), \(bucket.activeDays) days with listening")
            }
            .evolutionScroll(report, label: label)
            .frame(height: 180)
            .accessibilityLabel("Plays per period")
        }
        if report.buckets.contains(where: { $0.listenedMs > 0 }) {
            section("Listening Time", "Hours in each period") {
                Chart(report.buckets) { bucket in
                    BarMark(x: .value("Period", label(bucket, in: report)), y: .value("Hours", Double(bucket.listenedMs) / 3_600_000))
                        .foregroundStyle(AppTheme.accent.gradient)
                        .cornerRadius(4)
                        .accessibilityLabel(label(bucket, in: report))
                        .accessibilityValue(StatFormat.duration(bucket.listenedMs))
                }
                .evolutionScroll(report, label: label)
                .frame(height: 180)
                .accessibilityLabel("Listening time per period")
            }
        }
        section("Discovery", "Songs and artists heard for the first time") {
            Chart(report.buckets) { bucket in
                BarMark(x: .value("Period", label(bucket, in: report)), y: .value("Count", bucket.newSongs))
                    .foregroundStyle(by: .value("Kind", String(localized: "New songs")))
                    .position(by: .value("Kind", String(localized: "New songs")))
                    .accessibilityLabel("\(label(bucket, in: report)), new songs")
                    .accessibilityValue("\(bucket.newSongs)")
                BarMark(x: .value("Period", label(bucket, in: report)), y: .value("Count", bucket.newArtists))
                    .foregroundStyle(by: .value("Kind", String(localized: "New artists")))
                    .position(by: .value("Kind", String(localized: "New artists")))
                    .accessibilityLabel("\(label(bucket, in: report)), new artists")
                    .accessibilityValue("\(bucket.newArtists)")
            }
            .chartForegroundStyleScale(range: [AppTheme.accent, AppTheme.accent.opacity(0.45)])
            .evolutionScroll(report, label: label)
            .frame(height: 200)
            .accessibilityLabel("First-time songs and artists per period")
            Text("The first period always looks like a burst of discovery because nothing was recorded before it.")
                .font(.caption2)
                .foregroundStyle(AppTheme.tertiaryText)
        }
        shares("Artists", "Share of plays for your most played artists", report.artistSeries, report: report)
        if report.genreSeries.isEmpty {
            section("Genres", "") {
                Text("None of the songs you played carry genre metadata, so there is no genre trend to show.")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            shares("Genres", StatisticsDefinitions.genres, report.genreSeries, report: report)
        }
        if let latest = report.buckets.last(where: { $0.plays > 0 }) {
            section("Latest Period", label(latest, in: report)) {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    ForEach(latest.topArtists) { artist in
                        HStack {
                            Text(artist.name)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.primaryText)
                                .lineLimit(1)
                            Spacer()
                            Text("\(StatFormat.percent(artist.share)) · \(StatFormat.plays(artist.plays))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(AppTheme.subtle)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Text("\(latest.uniqueSongs.formatted()) songs · \(latest.uniqueArtists.formatted()) artists · \(StatFormat.percent(latest.discoveryRate)) first-time songs")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }
            }
        }
    }

    private func section<Content: View>(_ title: LocalizedStringKey, _ strapline: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(AppTheme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                if !strapline.isEmpty {
                    Text(strapline)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
            }
            VStack(alignment: .leading, spacing: AppSpacing.sm, content: content)
                .padding(AppSpacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .statisticsCard()
        }
    }

    @ViewBuilder
    private func shares(_ title: LocalizedStringKey, _ strapline: String, _ series: [EvolutionSeries], report: EvolutionReport) -> some View {
        let points = series.flatMap { item in
            report.buckets.enumerated().compactMap { index, bucket -> Point? in
                guard index < item.shares.count else { return nil }
                return Point(series: item.name, bucket: label(bucket, in: report), order: index, share: item.shares[index], plays: item.plays[index])
            }
        }
        if !points.isEmpty {
            section(title, strapline) {
                Chart(points) { point in
                    if report.buckets.count > 1 {
                        LineMark(x: .value("Period", point.bucket), y: .value("Share", point.share * 100))
                            .foregroundStyle(by: .value("Name", point.series))
                            .interpolationMethod(.monotone)
                            .accessibilityLabel("\(point.series), \(point.bucket)")
                            .accessibilityValue("\(StatFormat.percent(point.share)), \(StatFormat.plays(point.plays))")
                    }
                    PointMark(x: .value("Period", point.bucket), y: .value("Share", point.share * 100))
                        .foregroundStyle(by: .value("Name", point.series))
                        .symbolSize(report.buckets.count > 1 ? 24 : 80)
                        .accessibilityLabel("\(point.series), \(point.bucket)")
                        .accessibilityValue("\(StatFormat.percent(point.share)), \(StatFormat.plays(point.plays))")
                }
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let share = value.as(Double.self) { Text("\(Int(share))%") }
                        }
                    }
                }
                .chartLegend(position: .bottom, alignment: .leading)
                .evolutionScroll(report, label: label)
                .frame(height: 240)
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func evolutionScroll(_ report: EvolutionReport, label: (EvolutionBucket, EvolutionReport) -> String) -> some View {
        if report.buckets.count > 12 {
            chartScrollableAxes(.horizontal)
                .chartXVisibleDomain(length: 12)
                .chartScrollPosition(initialX: label(report.buckets[report.buckets.count - 12], report))
        } else {
            self
        }
    }
}
