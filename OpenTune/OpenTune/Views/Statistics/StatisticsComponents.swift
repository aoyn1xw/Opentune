import Charts
import OpenTuneCore
import SwiftUI

enum StatFormat {
    private static let gmt = TimeZone(secondsFromGMT: 0) ?? .gmt

    static func duration(_ ms: Int64) -> String {
        let minutes = max(0, ms / 60_000)
        if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
        return ms > 0 && minutes == 0 ? "<1m" : "\(minutes)m"
    }

    static func minutes(_ ms: Int64) -> Double { Double(ms) / 60_000 }

    static func plays(_ count: Int) -> String {
        count == 1 ? "1 play" : "\(count.formatted()) plays"
    }

    static func day(_ day: Int, weekday: Bool = false, year: Bool = true) -> String {
        var style = Date.FormatStyle(timeZone: gmt).day().month(.abbreviated)
        if year { style = style.year() }
        if weekday { style = style.weekday(.wide) }
        return StatisticsDay.date(day).formatted(style)
    }

    static func month(_ day: Int) -> String {
        StatisticsDay.date(day).formatted(Date.FormatStyle(timeZone: gmt).month(.wide).year())
    }

    static func shortMonth(_ day: Int) -> String {
        StatisticsDay.date(day).formatted(Date.FormatStyle(timeZone: gmt).month(.abbreviated).year(.twoDigits))
    }

    static func time(_ date: Date, offset: Int) -> String {
        date.formatted(Date.FormatStyle(timeZone: TimeZone(secondsFromGMT: offset) ?? .current).hour().minute())
    }

    static func period(_ period: StatisticsPeriod) -> String {
        switch period.kind {
        case .allTime: return String(localized: "All Time")
        case .day: return day(period.startDay, weekday: true)
        case .week, .custom: return "\(day(period.startDay, year: false)) – \(day(period.endDay))"
        case .month: return month(period.startDay)
        case .year: return "\(StatisticsDay.civil(period.startDay).year)"
        }
    }

    static func kind(_ kind: StatisticsPeriod.Kind) -> String {
        switch kind {
        case .day: return String(localized: "Day")
        case .week: return String(localized: "Week")
        case .month: return String(localized: "Month")
        case .year: return String(localized: "Year")
        case .custom: return String(localized: "Custom")
        case .allTime: return String(localized: "All Time")
        }
    }

    static func bucket(_ id: String, startDay: Int, granularity: EvolutionGranularity) -> String {
        granularity == .month ? shortMonth(startDay) : id.replacingOccurrences(of: "-", with: " ")
    }

    static func localDate(_ day: Int) -> Date {
        let c = StatisticsDay.civil(day)
        return Calendar.current.date(from: DateComponents(year: c.year, month: c.month, day: c.day, hour: 12)) ?? StatisticsDay.date(day)
    }

    static func day(for date: Date) -> Int {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return StatisticsDay.day(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }

    static func hour(_ hour: Int) -> String {
        let date = Calendar.current.date(from: DateComponents(year: 2024, month: 1, day: 1, hour: hour)) ?? Date()
        return date.formatted(.dateTime.hour())
    }

    static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }
}

extension View {
    func statisticsCard() -> some View {
        background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
    }

    func statisticsPage() -> some View {
        frame(maxWidth: 860).frame(maxWidth: .infinity)
    }
}

struct StatisticsLoader<Key: Hashable & Sendable, Value: Sendable, Content: View>: View {
    private struct Trigger: Hashable {
        let key: Key
        let revision: Int
    }

    @ObservedObject private var statistics = ListeningStatisticsManager.shared
    @State private var value: Value?
    @State private var failed = false

    private let key: Key
    private let load: @Sendable (ListeningStatisticsStore) async throws -> Value
    private let content: (Value) -> Content

    init(
        _ key: Key,
        load: @escaping @Sendable (ListeningStatisticsStore) async throws -> Value,
        @ViewBuilder content: @escaping (Value) -> Content
    ) {
        self.key = key
        self.load = load
        self.content = content
    }

    var body: some View {
        ZStack {
            if let value {
                content(value)
            } else if failed {
                ContentUnavailableView(
                    "Statistics couldn't be loaded",
                    systemImage: "exclamationmark.triangle",
                    description: Text("The listening statistics on this device couldn't be read. Try again in a moment.")
                )
            } else {
                Color.clear.frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .task(id: Trigger(key: key, revision: statistics.revision)) {
            await statistics.prepareForDisplay()
            do {
                let loaded = try await load(statistics.store)
                guard !Task.isCancelled else { return }
                value = loaded
                failed = false
            } catch {
                if !Task.isCancelled { failed = value == nil }
            }
        }
    }
}

struct StatisticsEmptyState: View {
    @EnvironmentObject private var library: Library
    var title: LocalizedStringKey = "No listening recorded yet"
    var message: LocalizedStringKey = "Play some music and your statistics will build up from what you actually listen to."

    var body: some View {
        if library.isRecordingHistory {
            ContentUnavailableView(title, systemImage: "chart.bar.xaxis", description: Text(message))
        } else {
            ContentUnavailableView(
                "History recording is turned off in Privacy settings",
                systemImage: "eye.slash",
                description: Text("Turn it back on to record what you listen to. Nothing is counted while it is off.")
            )
        }
    }
}

struct StatisticsPeriodBar: View {
    @Binding var period: StatisticsPeriod
    var kinds: [StatisticsPeriod.Kind] = [.month, .year, .custom]

    private var today: Int { StatisticsDay.today() }

    private var kind: Binding<StatisticsPeriod.Kind> {
        Binding(
            get: { period.kind },
            set: { kind in
                period = kind == .custom
                    ? .custom(from: today - 29, to: today)
                    : .of(kind, containing: today, firstWeekday: Calendar.current.firstWeekday)
            }
        )
    }

    private func bound(_ keyPath: WritableKeyPath<StatisticsPeriod, Int>) -> Binding<Date> {
        Binding(
            get: { StatFormat.localDate(period[keyPath: keyPath]) },
            set: { date in
                var start = period.startDay
                var end = period.endDay
                if keyPath == \.startDay { start = StatFormat.day(for: date) } else { end = StatFormat.day(for: date) }
                period = .custom(from: min(start, end), to: max(start, end))
            }
        )
    }

    @ViewBuilder
    private var customBounds: some View {
        DatePicker("From", selection: bound(\.startDay), in: ...Date(), displayedComponents: .date)
        DatePicker("To", selection: bound(\.endDay), in: ...Date(), displayedComponents: .date)
    }

    var body: some View {
        VStack(spacing: AppSpacing.sm) {
            if kinds.count > 1 {
                Picker("Period", selection: kind) {
                    ForEach(kinds, id: \.self) { Text(StatFormat.kind($0)).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            if period.kind == .custom {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppSpacing.md) { customBounds }
                    VStack(spacing: AppSpacing.xs) { customBounds }
                }
                .font(.subheadline)
            } else if period.kind != .allTime {
                HStack {
                    Button {
                        if let previous = period.previous { period = previous }
                    } label: {
                        Image(systemName: "chevron.left").frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Previous period")
                    Spacer(minLength: 0)
                    Text(StatFormat.period(period))
                        .font(.headline)
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    Button {
                        if let next = period.next { period = next }
                    } label: {
                        Image(systemName: "chevron.right").frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled((period.next?.startDay ?? .max) > today)
                    .accessibilityLabel("Next period")
                }
                .tint(AppTheme.textAccent)
            }
        }
    }
}

struct StatisticsMovementBadge: View {
    let entry: StatisticsRankedEntry

    var body: some View {
        Group {
            if entry.isNewEntry {
                Text("NEW")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(AppTheme.textAccent)
                    .accessibilityLabel("New entry")
            } else if let movement = entry.movement, movement != 0 {
                Label("\(abs(movement))", systemImage: movement > 0 ? "arrow.up" : "arrow.down")
                    .labelStyle(.titleAndIcon)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(movement > 0 ? AppTheme.success : AppTheme.destructive)
                    .accessibilityLabel(movement > 0 ? "Up \(movement)" : "Down \(abs(movement))")
            } else if entry.previousRank != nil {
                Image(systemName: "minus")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.tertiaryText)
                    .accessibilityLabel("No change")
            }
        }
        .frame(minWidth: 34)
    }
}

struct StatisticsRankRow: View {
    @PlayerHandle private var player
    @Environment(\.openRoute) private var openRoute
    @ScaledMetric(relativeTo: .body) private var artworkSize: CGFloat = 44

    let entry: StatisticsRankedEntry
    var showsMovement = false

    var body: some View {
        switch entry.kind {
        case .artist:
            NavigationLink(value: StatisticsDestination.artistInsights(key: entry.key)) { label }
                .buttonStyle(.plain)
        case .song:
            Button { withSong { player, song in player.play([song]) } } label: { label }
                .buttonStyle(.plain)
                .accessibilityHint("Double tap to play")
                .contextMenu {
                    Button { withSong { player, song in player.playNext(song) } } label: {
                        Label("Play next", systemImage: "text.insert")
                    }
                    Button { withSong { player, song in player.addToQueue(song) } } label: {
                        Label("Add to queue", systemImage: "text.append")
                    }
                }
        case .album:
            if let albumId = entry.albumId, let openRoute {
                Button { openRoute(.collection(browseId: albumId, title: entry.name)) } label: { label }
                    .buttonStyle(.plain)
            } else {
                label
            }
        case .genre:
            label
        }
    }

    private func withSong(_ action: @escaping @MainActor (Player, Song) -> Void) {
        let player = player
        let key = entry.key
        Haptics.selection()
        Task {
            guard let info = await ListeningStatisticsManager.shared.store.songInfo(key) else { return }
            action(player, info.song)
        }
    }

    private var label: some View {
        HStack(spacing: AppSpacing.sm) {
            Text("\(entry.rank)")
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(entry.rank <= 3 ? AppTheme.textAccent : AppTheme.subtle)
                .frame(minWidth: 26)
            if entry.kind != .genre {
                Artwork(url: entry.artwork, circle: entry.kind == .artist)
                    .frame(width: artworkSize, height: artworkSize)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name.isEmpty ? String(localized: "Unknown") : entry.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(1)
                if let subtitle = entry.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if showsMovement { StatisticsMovementBadge(entry: entry) }
            VStack(alignment: .trailing, spacing: 1) {
                Text("\(entry.plays.formatted())")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(AppTheme.primaryText)
                Text(StatFormat.duration(entry.listenedMs))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(AppTheme.subtle)
            }
        }
        .padding(.vertical, AppSpacing.xxs)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(["\(entry.rank). \(entry.name)", entry.subtitle ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityValue("\(StatFormat.plays(entry.plays)), \(StatFormat.duration(entry.listenedMs))")
    }
}

struct StatisticsRankList: View {
    let title: LocalizedStringKey
    let entries: [StatisticsRankedEntry]
    var showsMovement = false
    var footnote: String?

    var body: some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                Text(title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(AppTheme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: AppSpacing.xs) {
                    ForEach(entries) { StatisticsRankRow(entry: $0, showsMovement: showsMovement) }
                    if let footnote {
                        Text(footnote)
                            .font(.caption2)
                            .foregroundStyle(AppTheme.tertiaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(AppSpacing.md)
                .statisticsCard()
            }
        }
    }
}

struct StatisticsTile: View {
    let title: LocalizedStringKey
    let value: String
    var detail: String?
    var systemImage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
            HStack(spacing: AppSpacing.xxs) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(AppTheme.textAccent)
                        .accessibilityHidden(true)
                }
                Text(title)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(AppTheme.subtle)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.subtle)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppSpacing.md)
        .statisticsCard()
        .accessibilityElement(children: .combine)
    }
}

struct StatisticsTileGrid<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: AppSpacing.sm)], spacing: AppSpacing.sm) {
            content()
        }
    }
}

struct StatisticsMilestoneList: View {
    let milestones: [StatisticsMilestone]

    var body: some View {
        if !milestones.isEmpty {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                Text("Milestones")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(AppTheme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: AppSpacing.sm)], spacing: AppSpacing.sm) {
                    ForEach(milestones) { milestone in
                        VStack(alignment: .leading, spacing: AppSpacing.xs) {
                            Image(systemName: milestone.achieved ? "checkmark.seal.fill" : "seal")
                                .font(.title3)
                                .foregroundStyle(milestone.achieved ? AppTheme.success : AppTheme.subtle)
                                .accessibilityHidden(true)
                            Text(milestone.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.primaryText)
                                .lineLimit(2)
                            if let day = milestone.achievedDay {
                                Text("Reached \(StatFormat.day(day))")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.subtle)
                            } else if milestone.achieved {
                                Text("Reached")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.subtle)
                            } else {
                                ProgressView(value: milestone.progress)
                                    .tint(AppTheme.accent)
                                    .accessibilityValue(StatFormat.percent(milestone.progress))
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
                        .padding(AppSpacing.md)
                        .statisticsCard()
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

struct StatisticsFootnote: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
            ForEach(lines, id: \.self) { Text($0) }
        }
        .font(.caption)
        .foregroundStyle(AppTheme.subtle)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StatisticsUntimedNote: View {
    let totals: StatisticsTotals

    var body: some View {
        if totals.untimedPlays > 0 {
            Label {
                Text("\(totals.untimedPlays.formatted()) plays recorded before detailed tracking are counted as plays but have no listening time.")
            } icon: {
                Image(systemName: "info.circle")
            }
            .font(.caption)
            .foregroundStyle(AppTheme.subtle)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct StatisticsHourChart: View {
    let plays: [Int]

    var body: some View {
        Chart(Array(plays.enumerated()), id: \.offset) { hour, count in
            BarMark(x: .value("Hour", hour), y: .value("Plays", count), width: .ratio(0.7))
                .foregroundStyle(AppTheme.accent.gradient)
                .cornerRadius(3)
                .accessibilityLabel(StatFormat.hour(hour))
                .accessibilityValue(StatFormat.plays(count))
        }
        .chartXScale(domain: -0.5...23.5)
        .chartXAxis {
            AxisMarks(values: [0, 6, 12, 18]) { value in
                AxisValueLabel {
                    if let hour = value.as(Int.self) { Text(StatFormat.hour(hour)) }
                }
            }
        }
        .frame(height: 150)
        .accessibilityLabel("Plays by hour of day")
    }
}
