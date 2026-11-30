import Charts
import OpenTuneCore
import SwiftUI

/** Displays genuine listening analytics computed by `AnalyticsEngine`. */
struct StatisticsView: View {
    @EnvironmentObject private var library: Library
    @State private var activityPeriod: ActivityPeriod = .daily
    @State private var topCategory: TopCategory = .tracks

    enum ActivityPeriod: String, CaseIterable, Identifiable {
        case daily = "Daily"
        case weekly = "Weekly"
        case monthly = "Monthly"
        var id: String { rawValue }
    }

    enum TopCategory: String, CaseIterable, Identifiable {
        case tracks = "Tracks"
        case artists = "Artists"
        case albums = "Albums"
        var id: String { rawValue }
    }

    private var stats: ListeningStats { library.listeningStats }

    var body: some View {
        Group {
            if stats.totalPlays == 0 {
                ContentUnavailableView(
                    "No listening stats yet",
                    systemImage: "chart.bar.xaxis",
                    description: Text("Play some music to unlock your listening time, streaks, top artists, and milestones.")
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: AppSpacing.lg) {
                        summaryGrid
                        streaksAndRatesCard
                        activityChartSection
                        topItemsSection
                        milestonesSection
                    }
                    .padding(AppSpacing.md)
                }
                .bottomScrollClearance()
            }
        }
        .background(AppTheme.background)
        .navigationTitle("Listening Statistics")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Overview Grid

    private var summaryGrid: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: AppSpacing.sm), GridItem(.flexible(), spacing: AppSpacing.sm)],
            spacing: AppSpacing.sm
        ) {
            statTile(
                title: "Listening Time",
                value: formatDuration(ms: stats.totalListeningTimeMs),
                icon: "clock.fill"
            )
            statTile(
                title: "Total Plays",
                value: "\(stats.totalPlays)",
                icon: "play.circle.fill"
            )
            statTile(
                title: "Unique Songs",
                value: "\(stats.uniqueSongsCount)",
                icon: "music.note"
            )
            statTile(
                title: "Unique Artists",
                value: "\(stats.uniqueArtistsCount)",
                icon: "person.2.fill"
            )
        }
    }

    private func statTile(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack(spacing: AppSpacing.xxs) {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(AppTheme.textAccent)
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.subtle)
            }
            Text(value)
                .font(.title2.weight(.bold).monospacedDigit())
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppSpacing.md)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
    }

    // MARK: - Streaks & Rates

    private var streaksAndRatesCard: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: "Habits & Streaks")

            HStack(spacing: AppSpacing.sm) {
                habitMetric(
                    label: "Current Streak",
                    value: "\(stats.currentStreakDays)d",
                    icon: "flame.fill",
                    tint: .orange
                )
                Divider().frame(height: 36)
                habitMetric(
                    label: "Longest Streak",
                    value: "\(stats.longestStreakDays)d",
                    icon: "trophy.fill",
                    tint: .yellow
                )
                Divider().frame(height: 36)
                habitMetric(
                    label: "Completion",
                    value: "\(Int((stats.completionRate * 100).rounded()))%",
                    icon: "checkmark.circle.fill",
                    tint: AppTheme.success
                )
                Divider().frame(height: 36)
                habitMetric(
                    label: "Repeat Rate",
                    value: "\(Int((stats.repeatRate * 100).rounded()))%",
                    icon: "repeat",
                    tint: AppTheme.textAccent
                )
            }
            .padding(AppSpacing.md)
            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
        }
    }

    private func habitMetric(label: String, value: String, icon: String, tint: Color) -> some View {
        VStack(spacing: AppSpacing.xxs) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(tint)
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(AppTheme.primaryText)
            Text(label)
                .font(.caption2)
                .foregroundStyle(AppTheme.subtle)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Activity Chart

    private var activeBuckets: [TimeBucketStats] {
        switch activityPeriod {
        case .daily: return stats.dailyBuckets
        case .weekly: return stats.weeklyBuckets
        case .monthly: return stats.monthlyBuckets
        }
    }

    private var activityChartSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            // The title sits above the picker: side by side with a fixed
            // 210pt picker the row overflows at 320pt.
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                SectionTitle(title: "Listening Activity")
                Picker("Period", selection: $activityPeriod) {
                    ForEach(ActivityPeriod.allCases) { period in
                        Text(LocalizedStringKey(period.rawValue)).tag(period)
                    }
                }
                .pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                Chart(activeBuckets, id: \.startDate) { bucket in
                    BarMark(
                        x: .value("Date", shortLabel(for: bucket)),
                        y: .value("Plays", bucket.playCount)
                    )
                    .foregroundStyle(AppTheme.accent.gradient)
                    .cornerRadius(4)
                }
                .frame(height: 190)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                        AxisValueLabel()
                            .font(.caption2)
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3]))
                            .foregroundStyle(AppTheme.separator)
                        AxisValueLabel()
                            .font(.caption2)
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
            }
            .padding(AppSpacing.md)
            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
        }
    }

    // MARK: - Top Items

    private var activeTopItems: [RankedItem] {
        switch topCategory {
        case .tracks: return stats.topTracks
        case .artists: return stats.topArtists
        case .albums: return stats.topAlbums
        }
    }

    private var topItemsSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            // Same as the activity picker above: stacked, no fixed width.
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                SectionTitle(title: "Most Played")
                Picker("Category", selection: $topCategory) {
                    ForEach(TopCategory.allCases) { cat in
                        Text(LocalizedStringKey(cat.rawValue)).tag(cat)
                    }
                }
                .pickerStyle(.segmented)
            }

            if activeTopItems.isEmpty {
                Text("No \(topCategory.rawValue.lowercased()) data yet.")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                    .padding(AppSpacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(activeTopItems.enumerated()), id: \.offset) { index, item in
                        HStack(spacing: AppSpacing.sm) {
                            Text("\(index + 1)")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(index < 3 ? AppTheme.textAccent : AppTheme.subtle)
                                .frame(width: 24, alignment: .center)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(AppTheme.primaryText)
                                    .lineLimit(1)
                                Text("\(item.playCount) \(item.playCount == 1 ? "play" : "plays") • \(formatDuration(ms: item.totalDurationMs))")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.subtle)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, AppSpacing.md)
                        .padding(.vertical, AppSpacing.sm)

                        if index < activeTopItems.count - 1 {
                            Divider()
                                .background(AppTheme.separator)
                                .padding(.leading, 48)
                        }
                    }
                }
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
            }
        }
    }

    // MARK: - Milestones

    private var milestonesSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: "Milestones")

            VStack(spacing: AppSpacing.sm) {
                ForEach(stats.milestones) { milestone in
                    HStack(spacing: AppSpacing.sm) {
                        Image(systemName: milestone.achieved ? "checkmark.seal.fill" : "circle.dashed")
                            .font(.title3)
                            .foregroundStyle(milestone.achieved ? AppTheme.success : AppTheme.subtle)
                            .frame(width: 28)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(milestone.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.primaryText)
                                Spacer()
                                Text("\(Int((milestone.progress * 100).rounded()))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(milestone.achieved ? AppTheme.success : AppTheme.subtle)
                            }
                            Text(milestone.description)
                                .font(.caption)
                                .foregroundStyle(AppTheme.subtle)
                            ProgressView(value: milestone.progress)
                                .tint(milestone.achieved ? AppTheme.success : AppTheme.accent)
                        }
                    }
                    .padding(AppSpacing.md)
                    .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
                }
            }
        }
    }

    // MARK: - Formatting Helpers

    private func shortLabel(for bucket: TimeBucketStats) -> String {
        switch activityPeriod {
        case .daily:
            return String(bucket.label.suffix(5)) // MM-dd
        case .weekly:
            return String(bucket.label.suffix(3)) // Www
        case .monthly:
            return bucket.label
        }
    }

    private func formatDuration(ms: Int64) -> String {
        let totalMinutes = max(0, ms / 60_000)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(minutes)m"
    }
}
