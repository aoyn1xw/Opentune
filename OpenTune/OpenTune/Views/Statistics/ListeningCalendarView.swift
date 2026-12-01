import Charts
import OpenTuneCore
import SwiftUI

struct ListeningCalendarView: View {
    private struct Cell: Identifiable {
        let day: Int
        let column: Int
        let row: Int
        let activity: StatisticsDayActivity?

        var id: Int { day }
    }

    @State private var month = StatisticsPeriod.month(containing: StatisticsDay.today())
    @State private var selectedDay: Int? = StatisticsDay.today()

    private var today: Int { StatisticsDay.today() }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppSpacing.lg) {
                StatisticsPeriodBar(period: $month, kinds: [.month])
                StatisticsLoader(month) { [month] store in
                    try await store.activity(from: month.startDay, to: month.endDay)
                } content: { activity in
                    heatmap(activity)
                }
                if let selectedDay, month.contains(selectedDay) {
                    StatisticsLoader(selectedDay) { store in
                        await store.dayDetail(selectedDay)
                    } content: { detail in
                        dayDetail(detail)
                    }
                } else {
                    Text("Select a day to see what you listened to.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
            }
            .padding(AppSpacing.md)
            .statisticsPage()
        }
        .bottomScrollClearance()
        .background(AppTheme.background)
        .navigationTitle("Listening Calendar")
        .navigationBarTitleDisplayMode(.large)
    }

    private func cells(_ activity: [StatisticsDayActivity]) -> [Cell] {
        let byDay = Dictionary(activity.map { ($0.day, $0) }, uniquingKeysWith: { first, _ in first })
        let firstWeekday = Calendar.current.firstWeekday - 1
        let lead = ((StatisticsDay.weekdayIndex(month.startDay) - firstWeekday) % 7 + 7) % 7
        return (month.startDay...month.endDay).map { day in
            let position = day - month.startDay + lead
            return Cell(day: day, column: position % 7, row: position / 7, activity: byDay[day])
        }
    }

    private func weight(_ activity: StatisticsDayActivity?, peakMs: Int64, peakPlays: Int) -> Double {
        guard let activity, activity.plays > 0 || activity.listenedMs > 0 else { return 0 }
        let ratio = peakMs > 0 && activity.listenedMs > 0
            ? Double(activity.listenedMs) / Double(peakMs)
            : Double(activity.plays) / Double(max(1, peakPlays))
        return 0.25 + 0.75 * min(1, ratio)
    }

    private func selectionDescription(_ cells: [Cell]) -> String {
        guard let cell = cells.first(where: { $0.day == selectedDay }) else { return String(localized: "No day selected") }
        let detail = cell.activity.map { "\(StatFormat.duration($0.listenedMs)), \(StatFormat.plays($0.plays))" }
            ?? String(localized: "No listening recorded")
        return "\(StatFormat.day(cell.day, weekday: true)), \(detail)"
    }

    private func heatmap(_ activity: [StatisticsDayActivity]) -> some View {
        let cells = cells(activity)
        let rows = (cells.last?.row ?? 0) + 1
        let peakMs = activity.map(\.listenedMs).max() ?? 0
        let peakPlays = activity.map(\.plays).max() ?? 0
        let symbols = Calendar.current.veryShortStandaloneWeekdaySymbols
        let firstWeekday = Calendar.current.firstWeekday - 1
        let total = activity.reduce(Int64(0)) { $0 + $1.listenedMs }
        let plays = activity.reduce(0) { $0 + $1.plays }
        return VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { column in
                    Text(symbols[(column + firstWeekday) % 7])
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.subtle)
                        .frame(maxWidth: .infinity)
                }
            }
            .accessibilityHidden(true)
            Chart(cells) { cell in
                let strength = weight(cell.activity, peakMs: peakMs, peakPlays: peakPlays)
                RectangleMark(
                    xStart: .value("Column", Double(cell.column) + 0.06), xEnd: .value("Column", Double(cell.column) + 0.94),
                    yStart: .value("Row", -Double(cell.row) - 0.94), yEnd: .value("Row", -Double(cell.row) - 0.06)
                )
                .foregroundStyle(cell.day > today ? Color.clear : AppTheme.accent.opacity(strength == 0 ? 0.08 : strength))
                .cornerRadius(6)
                .annotation(position: .overlay) {
                    Text("\(cell.day - month.startDay + 1)")
                        .font(.caption.weight(cell.day == selectedDay ? .bold : .regular).monospacedDigit())
                        .foregroundStyle(strength > 0.6 ? Color.white : (cell.day > today ? AppTheme.tertiaryText : AppTheme.primaryText))
                        .underline(cell.day == selectedDay)
                }
                .accessibilityLabel(StatFormat.day(cell.day, weekday: true))
                .accessibilityValue(cell.activity.map { "\(StatFormat.duration($0.listenedMs)), \(StatFormat.plays($0.plays))" } ?? String(localized: "No listening recorded"))
            }
            .chartXScale(domain: 0...7)
            .chartYScale(domain: -Double(rows)...0)
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            guard let frame = proxy.plotFrame.map({ geometry[$0] }),
                                  let x: Double = proxy.value(atX: location.x - frame.minX),
                                  let y: Double = proxy.value(atY: location.y - frame.minY) else { return }
                            let column = Int(x.rounded(.down))
                            let row = Int((-y).rounded(.down))
                            guard let cell = cells.first(where: { $0.column == column && $0.row == row }), cell.day <= today else { return }
                            Haptics.selection()
                            selectedDay = cell.day
                        }
                }
            }
            .frame(height: CGFloat(rows) * 46)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Listening calendar, \(StatFormat.month(month.startDay))")
            .accessibilityValue(selectionDescription(cells))
            .accessibilityHint("Swipe up or down to choose a day")
            .accessibilityAdjustableAction { direction in
                let last = min(month.endDay, today)
                guard last >= month.startDay else { return }
                let current = selectedDay.flatMap { month.contains($0) ? $0 : nil }
                switch direction {
                case .increment: selectedDay = min(last, (current ?? month.startDay - 1) + 1)
                case .decrement: selectedDay = max(month.startDay, (current ?? last + 1) - 1)
                @unknown default: break
                }
            }
            HStack(spacing: AppSpacing.xs) {
                Text("Less")
                ForEach([0.08, 0.25, 0.5, 0.75, 1.0], id: \.self) { level in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(AppTheme.accent.opacity(level))
                        .frame(width: 14, height: 14)
                }
                Text("More")
                Spacer()
                Text("\(StatFormat.duration(total)) · \(StatFormat.plays(plays))")
                    .monospacedDigit()
            }
            .font(.caption2)
            .foregroundStyle(AppTheme.subtle)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(StatFormat.month(month.startDay)): \(StatFormat.duration(total)), \(StatFormat.plays(plays))")
        }
        .padding(AppSpacing.md)
        .statisticsCard()
    }

    @ViewBuilder
    private func dayDetail(_ detail: DayDetail) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: StatFormat.day(detail.day, weekday: true))
            if detail.isEmpty {
                Text("No listening recorded on this day.")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AppSpacing.md)
                    .statisticsCard()
            } else {
                StatisticsTileGrid {
                    StatisticsTile(title: "Listening Time", value: StatFormat.duration(detail.totals.listenedMs), systemImage: "headphones")
                    StatisticsTile(title: "Tracks", value: detail.totals.plays.formatted(), detail: String(localized: "\(detail.uniqueSongs.formatted()) different songs"), systemImage: "music.note")
                    StatisticsTile(title: "Artists", value: detail.artists.count.formatted(), systemImage: "music.mic")
                    StatisticsTile(title: "Sessions", value: detail.totals.sessions.formatted(), systemImage: "play.circle")
                }
                StatisticsUntimedNote(totals: detail.totals)
                sessions(detail)
                NavigationLink(value: StatisticsDestination.timeline(artistKey: nil, artistName: nil, day: detail.day)) {
                    Label("Open This Day in Timeline", systemImage: "clock.arrow.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .liquidGlassButton()
            }
        }
        if !detail.isEmpty {
            StatisticsRankList(title: "Artists", entries: Array(detail.artists.prefix(8)))
            StatisticsRankList(title: "Most Played", entries: Array(detail.topSongs.prefix(5)))
            StatisticsFootnote(lines: [StatisticsDefinitions.session])
        }
    }

    private func sessions(_ detail: DayDetail) -> some View {
        VStack(spacing: 0) {
            ForEach(detail.sessions) { session in
                HStack(spacing: AppSpacing.sm) {
                    Image(systemName: "play.circle")
                        .foregroundStyle(AppTheme.textAccent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(StatFormat.time(session.startedAt, offset: session.tzOffset)) – \(StatFormat.time(session.endedAt, offset: session.tzOffset))")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(AppTheme.primaryText)
                        Text(session.entries.prefix(3).map(\.song.title).joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(StatFormat.duration(session.listenedMs))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(AppTheme.primaryText)
                        Text(session.entries.count == 1 ? String(localized: "1 track") : String(localized: "\(session.entries.count) tracks"))
                            .font(.caption2)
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
