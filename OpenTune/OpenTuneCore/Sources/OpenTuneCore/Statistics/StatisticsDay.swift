import Foundation

public enum StatisticsDay {
    public static func day(of date: Date, offset: Int) -> Int {
        Int(((date.timeIntervalSince1970 + Double(offset)) / 86_400).rounded(.down))
    }

    public static func hour(of date: Date, offset: Int) -> Int {
        let local = date.timeIntervalSince1970 + Double(offset)
        let seconds = local - (local / 86_400).rounded(.down) * 86_400
        return min(23, max(0, Int(seconds / 3_600)))
    }

    public static func today(now: Date = Date(), timeZone: TimeZone = .current) -> Int {
        day(of: now, offset: timeZone.secondsFromGMT(for: now))
    }

    public static func civil(_ day: Int) -> (year: Int, month: Int, day: Int) {
        let z = day + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, d)
    }

    public static func day(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    public static func daysInMonth(year: Int, month: Int) -> Int {
        let next = month == 12 ? day(year: year + 1, month: 1, day: 1) : day(year: year, month: month + 1, day: 1)
        return next - day(year: year, month: month, day: 1)
    }

    public static func monthKey(year: Int, month: Int) -> String {
        "\(year)-\(month < 10 ? "0" : "")\(month)"
    }

    public static func monthKey(_ day: Int) -> String {
        let c = civil(day)
        return monthKey(year: c.year, month: c.month)
    }

    public static func parseMonthKey(_ key: String) -> (year: Int, month: Int)? {
        let parts = key.split(separator: "-")
        guard parts.count == 2, let year = Int(parts[0]), let month = Int(parts[1]), (1...12).contains(month) else { return nil }
        return (year, month)
    }

    public static func weekdayIndex(_ day: Int) -> Int {
        ((day + 4) % 7 + 7) % 7
    }

    public static func date(_ day: Int) -> Date {
        Date(timeIntervalSince1970: Double(day) * 86_400)
    }

    public static func isoString(_ day: Int) -> String {
        let c = civil(day)
        return "\(monthKey(year: c.year, month: c.month))-\(c.day < 10 ? "0" : "")\(c.day)"
    }

    public static let monthNames = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December",
    ]
}

public struct StatisticsPeriod: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case day, week, month, year, custom, allTime
    }

    public var kind: Kind
    public var startDay: Int
    public var endDay: Int

    public init(kind: Kind, startDay: Int, endDay: Int) {
        self.kind = kind
        self.startDay = min(startDay, endDay)
        self.endDay = max(startDay, endDay)
    }

    public static let allTime = StatisticsPeriod(kind: .allTime, startDay: -1_000_000, endDay: 10_000_000)

    public static func day(_ day: Int) -> StatisticsPeriod {
        StatisticsPeriod(kind: .day, startDay: day, endDay: day)
    }

    public static func week(containing day: Int, firstWeekday: Int = 1) -> StatisticsPeriod {
        let shift = ((StatisticsDay.weekdayIndex(day) - (firstWeekday - 1)) % 7 + 7) % 7
        return StatisticsPeriod(kind: .week, startDay: day - shift, endDay: day - shift + 6)
    }

    public static func month(year: Int, month: Int) -> StatisticsPeriod {
        let start = StatisticsDay.day(year: year, month: month, day: 1)
        return StatisticsPeriod(kind: .month, startDay: start, endDay: start + StatisticsDay.daysInMonth(year: year, month: month) - 1)
    }

    public static func month(containing day: Int) -> StatisticsPeriod {
        let c = StatisticsDay.civil(day)
        return month(year: c.year, month: c.month)
    }

    public static func year(_ year: Int) -> StatisticsPeriod {
        StatisticsPeriod(
            kind: .year,
            startDay: StatisticsDay.day(year: year, month: 1, day: 1),
            endDay: StatisticsDay.day(year: year, month: 12, day: 31)
        )
    }

    public static func year(containing day: Int) -> StatisticsPeriod {
        year(StatisticsDay.civil(day).year)
    }

    public static func custom(from start: Int, to end: Int) -> StatisticsPeriod {
        StatisticsPeriod(kind: .custom, startDay: start, endDay: end)
    }

    public static func of(_ kind: Kind, containing day: Int, firstWeekday: Int = 1) -> StatisticsPeriod {
        switch kind {
        case .day: return .day(day)
        case .week: return .week(containing: day, firstWeekday: firstWeekday)
        case .month: return .month(containing: day)
        case .year: return .year(containing: day)
        case .custom: return .custom(from: day, to: day)
        case .allTime: return .allTime
        }
    }

    public var dayCount: Int { endDay - startDay + 1 }

    public func contains(_ day: Int) -> Bool { day >= startDay && day <= endDay }

    public var previous: StatisticsPeriod? { shifted(by: -1) }
    public var next: StatisticsPeriod? { shifted(by: 1) }

    private func shifted(by direction: Int) -> StatisticsPeriod? {
        switch kind {
        case .allTime:
            return nil
        case .day, .week, .custom:
            let span = dayCount * direction
            return StatisticsPeriod(kind: kind, startDay: startDay + span, endDay: endDay + span)
        case .month:
            let c = StatisticsDay.civil(startDay)
            let index = c.year * 12 + (c.month - 1) + direction
            return .month(year: Int((Double(index) / 12).rounded(.down)), month: ((index % 12) + 12) % 12 + 1)
        case .year:
            return .year(StatisticsDay.civil(startDay).year + direction)
        }
    }

    public var monthKeys: [String] {
        guard kind != .allTime else { return [] }
        let start = StatisticsDay.civil(startDay)
        let end = StatisticsDay.civil(endDay)
        var keys: [String] = []
        var index = start.year * 12 + start.month - 1
        let last = end.year * 12 + end.month - 1
        while index <= last {
            keys.append(StatisticsDay.monthKey(year: index / 12, month: index % 12 + 1))
            index += 1
        }
        return keys
    }

    public var cacheKey: String { "\(kind.rawValue)_\(startDay)_\(endDay)" }

    public var title: String {
        switch kind {
        case .allTime:
            return "All Time"
        case .day:
            return StatisticsDay.isoString(startDay)
        case .week, .custom:
            return "\(StatisticsDay.isoString(startDay)) – \(StatisticsDay.isoString(endDay))"
        case .month:
            let c = StatisticsDay.civil(startDay)
            return "\(StatisticsDay.monthNames[c.month - 1]) \(c.year)"
        case .year:
            return "\(StatisticsDay.civil(startDay).year)"
        }
    }
}
