import OpenTuneCore
import SwiftUI

struct ListeningStreaksView: View {
    var body: some View {
        StatisticsLoader(StatisticsDay.today()) { store in
            await store.streaks()
        } content: { report in
            if report.qualifyingDayCount == 0 {
                StatisticsEmptyState(
                    title: "No streak yet",
                    message: "A day counts once you play at least one track for 30 seconds or half its length."
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AppSpacing.lg) {
                        current(report)
                        StatisticsTileGrid {
                            StatisticsTile(
                                title: "Longest Streak", value: days(report.longestLength),
                                detail: report.longest.map { "\(StatFormat.day($0.startDay, year: false)) – \(StatFormat.day($0.endDay))" },
                                systemImage: "trophy"
                            )
                            StatisticsTile(title: "Days With a Play", value: report.qualifyingDayCount.formatted(), systemImage: "calendar")
                        }
                        recent(report)
                        StatisticsMilestoneList(milestones: report.milestones)
                        history(report)
                        StatisticsFootnote(lines: [StatisticsDefinitions.qualifyingDay, StatisticsDefinitions.play])
                    }
                    .padding(AppSpacing.md)
                    .statisticsPage()
                }
                .bottomScrollClearance()
            }
        }
        .background(AppTheme.background)
        .navigationTitle("Listening Streaks")
        .navigationBarTitleDisplayMode(.large)
    }

    private func days(_ count: Int) -> String {
        count == 1 ? String(localized: "1 day") : String(localized: "\(count.formatted()) days")
    }

    private func current(_ report: StreakReport) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Label("Current Streak", systemImage: "flame.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(report.currentLength > 0 ? Color.orange : AppTheme.subtle)
            Text(days(report.currentLength))
                .font(.system(.largeTitle, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(AppTheme.primaryText)
            Group {
                if report.currentLength == 0 {
                    Text("Play a track today to start a new streak.")
                } else if report.listenedToday {
                    Text("Today is counted. Come back tomorrow to keep it going.")
                } else {
                    Text("Play a track today to keep your streak alive.")
                }
            }
            .font(.subheadline)
            .foregroundStyle(AppTheme.subtle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppSpacing.lg)
        .statisticsCard()
        .accessibilityElement(children: .combine)
    }

    private func recent(_ report: StreakReport) -> some View {
        let firstWeekday = Calendar.current.firstWeekday
        let start = StatisticsPeriod.week(containing: report.today - 77, firstWeekday: firstWeekday).startDay
        let qualifying = Set(report.recentQualifyingDays)
        let count = qualifying.filter { $0 >= start }.count
        return VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: String(localized: "Last 12 Weeks"))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(start...(start + 83), id: \.self) { day in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(day > report.today ? Color.clear : (qualifying.contains(day) ? AppTheme.accent : AppTheme.accent.opacity(0.12)))
                        .frame(height: 18)
                        .overlay {
                            if day == report.today {
                                RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(AppTheme.primaryText, lineWidth: 1)
                            }
                        }
                }
            }
            .padding(AppSpacing.md)
            .statisticsCard()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Last 12 weeks")
            .accessibilityValue("\(count) days with a play")
        }
    }

    @ViewBuilder
    private func history(_ report: StreakReport) -> some View {
        if !report.runs.isEmpty {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                SectionTitle(title: String(localized: "Streak History"))
                VStack(spacing: 0) {
                    ForEach(report.runs) { run in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(days(run.length))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.primaryText)
                                Text("\(StatFormat.day(run.startDay, year: false)) – \(StatFormat.day(run.endDay))")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.subtle)
                            }
                            Spacer()
                            if run == report.current {
                                Text("Current")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.textAccent)
                            } else if run == report.longest {
                                Text("Longest")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.subtle)
                            }
                        }
                        .padding(.vertical, AppSpacing.xs)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.xs)
                .statisticsCard()
            }
        }
    }
}
