import Foundation

public struct ListeningReport: Codable, Hashable, Sendable {
    public var generatedAt: Date
    public var summary: PeriodSummary
    public var definitions: [String]

    public init(generatedAt: Date = Date(), summary: PeriodSummary, definitions: [String] = StatisticsDefinitions.all) {
        self.generatedAt = generatedAt
        self.summary = summary
        self.definitions = definitions
    }

    public var periodTitle: String { summary.period.title }
}

public enum ReportLine: Hashable, Sendable {
    case title(String)
    case subtitle(String)
    case heading(String)
    case keyValue(String, String)
    case row(rank: Int, name: String, detail: String, value: String)
    case note(String)

    var weight: Int {
        switch self {
        case .title: return 3
        case .heading, .note: return 2
        case .subtitle, .keyValue, .row: return 1
        }
    }
}

public struct ReportLayout: Hashable, Sendable {
    public var pages: [[ReportLine]]
}

public enum ListeningReportEncoder {
    public static func duration(_ ms: Int64) -> String {
        let minutes = max(0, ms / 60_000)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    static func minutes(_ ms: Int64) -> String {
        String(format: "%.1f", Double(ms) / 60_000)
    }

    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func percent(_ value: Double?) -> String {
        value.map { "\(Int(($0 * 100).rounded()))%" } ?? "Not recorded"
    }

    public static func fileName(_ report: ListeningReport, extension ext: String) -> String {
        let period = report.summary.period
        let name: String
        switch period.kind {
        case .allTime: name = "all-time"
        case .day: name = StatisticsDay.isoString(period.startDay)
        case .month: name = StatisticsDay.monthKey(period.startDay)
        case .year: name = "\(StatisticsDay.civil(period.startDay).year)"
        case .week, .custom: name = "\(StatisticsDay.isoString(period.startDay))_\(StatisticsDay.isoString(period.endDay))"
        }
        return "OpenTune-Listening-Report-\(name).\(ext)"
    }

    static func totals(_ report: ListeningReport) -> [(String, String)] {
        let summary = report.summary
        let totals = summary.totals
        var rows: [(String, String)] = [
            ("Listening time", duration(totals.listenedMs)),
            ("Plays", "\(totals.plays)"),
            ("Sessions", "\(totals.sessions)"),
            ("Days with listening", "\(summary.activeDays)"),
            ("Different songs", "\(summary.uniqueSongs)"),
            ("Different artists", "\(summary.uniqueArtists)"),
            ("Different albums", "\(summary.uniqueAlbums)"),
            ("Completion rate", percent(totals.completionRate)),
            ("Skips", "\(totals.skips)"),
            ("Offline plays", "\(totals.offlinePlays)"),
            ("Longest streak in period (days)", "\(summary.longestStreak)"),
        ]
        if totals.untimedPlays > 0 {
            rows.insert(("Plays recorded before detailed tracking (no listening time)", "\(totals.untimedPlays)"), at: 2)
        }
        if summary.period.kind != .allTime {
            rows.append(("Songs heard for the first time", "\(summary.newSongCount)"))
            rows.append(("Artists heard for the first time", "\(summary.newArtistCount)"))
        }
        return rows
    }

    static func charts(_ report: ListeningReport) -> [(String, [StatisticsRankedEntry])] {
        let summary = report.summary
        var sections = [
            ("Top Songs", summary.topSongs), ("Top Artists", summary.topArtists),
            ("Top Albums", summary.topAlbums), ("Top Genres", summary.topGenres),
        ]
        if summary.period.kind != .allTime {
            sections.append(("First-Time Songs", summary.newSongs))
            sections.append(("First-Time Artists", summary.newArtists))
        }
        return sections
    }

    static func escape(_ field: String) -> String {
        guard field.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func line(_ fields: [String]) -> String {
        fields.map(escape).joined(separator: ",")
    }

    public static func csv(_ report: ListeningReport) -> String {
        let summary = report.summary
        var lines = [line(["Section", "Key", "Value"])]
        lines.append(line(["Report", "Period", report.periodTitle]))
        lines.append(line(["Report", "Generated", iso(report.generatedAt)]))
        if let since = summary.trackedSince { lines.append(line(["Report", "Statistics since", iso(since)])) }
        lines.append(line(["Totals", "Listening minutes", minutes(summary.totals.listenedMs)]))
        for (key, value) in totals(report).dropFirst() { lines.append(line(["Totals", key, value])) }
        lines.append("")
        lines.append(line(["Chart", "Rank", "Name", "Detail", "Plays", "Listening minutes", "Previous rank"]))
        for (title, entries) in charts(report) {
            for entry in entries {
                lines.append(line([
                    title, "\(entry.rank)", entry.name, entry.subtitle ?? "", "\(entry.plays)",
                    minutes(entry.listenedMs), entry.previousRank.map { "\($0)" } ?? "",
                ]))
            }
        }
        lines.append("")
        lines.append(line(["Day", "Plays", "Listening minutes", "Sessions"]))
        for day in summary.daily {
            lines.append(line([StatisticsDay.isoString(day.day), "\(day.plays)", minutes(day.listenedMs), "\(day.sessions)"]))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    private struct Document: Encodable {
        struct Period: Encodable {
            var kind: String
            var title: String
            var start: String?
            var end: String?
        }

        struct Entry: Encodable {
            var rank: Int
            var name: String
            var detail: String?
            var plays: Int
            var listenedMs: Int64
            var previousRank: Int?
        }

        struct Day: Encodable {
            var date: String
            var plays: Int
            var listenedMs: Int64
            var sessions: Int
        }

        var generatedAt: String
        var statisticsSince: String?
        var period: Period
        var totals: StatisticsTotals
        var daysWithListening: Int
        var differentSongs: Int
        var differentArtists: Int
        var differentAlbums: Int
        var longestStreakDays: Int
        var firstTimeSongCount: Int?
        var firstTimeArtistCount: Int?
        var charts: [String: [Entry]]
        var daily: [Day]
        var definitions: [String]
    }

    public static func json(_ report: ListeningReport) throws -> Data {
        let summary = report.summary
        let bounded = summary.period.kind != .allTime
        var charts: [String: [Document.Entry]] = [:]
        let names = ["Top Songs": "topSongs", "Top Artists": "topArtists", "Top Albums": "topAlbums", "Top Genres": "topGenres", "First-Time Songs": "firstTimeSongs", "First-Time Artists": "firstTimeArtists"]
        for (title, entries) in self.charts(report) {
            charts[names[title] ?? title] = entries.map {
                Document.Entry(rank: $0.rank, name: $0.name, detail: $0.subtitle, plays: $0.plays, listenedMs: $0.listenedMs, previousRank: $0.previousRank)
            }
        }
        let document = Document(
            generatedAt: iso(report.generatedAt),
            statisticsSince: summary.trackedSince.map(iso),
            period: Document.Period(
                kind: summary.period.kind.rawValue, title: report.periodTitle,
                start: bounded ? StatisticsDay.isoString(summary.period.startDay) : nil,
                end: bounded ? StatisticsDay.isoString(summary.period.endDay) : nil
            ),
            totals: summary.totals, daysWithListening: summary.activeDays, differentSongs: summary.uniqueSongs,
            differentArtists: summary.uniqueArtists, differentAlbums: summary.uniqueAlbums,
            longestStreakDays: summary.longestStreak,
            firstTimeSongCount: bounded ? summary.newSongCount : nil,
            firstTimeArtistCount: bounded ? summary.newArtistCount : nil,
            charts: charts,
            daily: summary.daily.map {
                Document.Day(date: StatisticsDay.isoString($0.day), plays: $0.plays, listenedMs: $0.listenedMs, sessions: $0.sessions)
            },
            definitions: report.definitions
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(document)
    }

    public static func layout(_ report: ListeningReport, rowsPerPage: Int = 40, chartRows: Int = 10) -> ReportLayout {
        var lines: [ReportLine] = [.title("Listening Report"), .subtitle(report.periodTitle)]
        if let since = report.summary.trackedSince {
            lines.append(.subtitle("Statistics since \(String(iso(since).prefix(10)))"))
        }
        lines.append(.heading("Totals"))
        lines += totals(report).map { .keyValue($0.0, $0.1) }
        for (title, entries) in charts(report) where !entries.isEmpty {
            lines.append(.heading(title))
            lines += entries.prefix(chartRows).map {
                .row(rank: $0.rank, name: $0.name, detail: $0.subtitle ?? "", value: "\($0.plays) plays · \(duration($0.listenedMs))")
            }
        }
        let achieved = report.summary.milestones.filter(\.achieved)
        if !achieved.isEmpty {
            lines.append(.heading("Milestones"))
            lines += achieved.map { .keyValue($0.title, "Reached") }
        }
        lines.append(.heading("How these numbers are counted"))
        lines += report.definitions.map { .note($0) }

        var pages: [[ReportLine]] = []
        var page: [ReportLine] = []
        var used = 0
        for (position, line) in lines.enumerated() {
            var needed = line.weight
            if case .heading = line, position + 1 < lines.count { needed += lines[position + 1].weight }
            if used + needed > rowsPerPage, !page.isEmpty {
                pages.append(page)
                page = []
                used = 0
            }
            page.append(line)
            used += line.weight
        }
        if !page.isEmpty { pages.append(page) }
        return ReportLayout(pages: pages)
    }
}
