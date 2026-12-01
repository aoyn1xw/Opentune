import Foundation

public struct RepeatSection: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var start: Double
    public var end: Double
    public var createdAt: Date

    public init(id: String = UUID().uuidString, name: String = "", start: Double, end: Double, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.start = start
        self.end = end
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey { case id, name, start, end, createdAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        start = try c.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try c.decodeIfPresent(Double.self, forKey: .end) ?? 0
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
    }

    public var length: Double { end - start }
}

public struct SavedRepeatSections: Codable, Equatable, Sendable {
    public var sections: [RepeatSection]
    public var lastUsedId: String?

    public init(sections: [RepeatSection] = [], lastUsedId: String? = nil) {
        self.sections = sections
        self.lastUsedId = lastUsedId
    }

    private enum CodingKeys: String, CodingKey { case sections, lastUsedId }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sections = try c.decodeIfPresent([RepeatSection].self, forKey: .sections) ?? []
        lastUsedId = try c.decodeIfPresent(String.self, forKey: .lastUsedId)
    }

    public var lastUsed: RepeatSection? { sections.first { $0.id == lastUsedId } }

    public mutating func save(_ section: RepeatSection) {
        if let i = sections.firstIndex(where: { $0.id == section.id }) {
            sections[i] = section
        } else {
            sections.append(section)
        }
        lastUsedId = section.id
    }

    public mutating func remove(_ id: String) {
        sections.removeAll { $0.id == id }
        if lastUsedId == id { lastUsedId = nil }
    }
}

public enum SectionRepeat {
    public static let minimumLength = 1.0
    public static let defaultLength = 10.0

    public static func normalized(start: Double, end: Double, duration: Double) -> ClosedRange<Double>? {
        guard start.isFinite, end.isFinite, duration.isFinite, duration >= minimumLength else { return nil }
        var s = min(max(start, 0), duration)
        var e = min(max(end, 0), duration)
        if e < s { swap(&s, &e) }
        if e - s < minimumLength {
            e = min(duration, s + minimumLength)
            s = max(0, e - minimumLength)
        }
        return s...e
    }

    public static func settingStart(_ time: Double, current: ClosedRange<Double>?, duration: Double) -> ClosedRange<Double>? {
        guard duration.isFinite, duration >= minimumLength else { return nil }
        let start = min(max(time, 0), duration - minimumLength)
        if let current, current.upperBound - start >= minimumLength {
            return start...current.upperBound
        }
        return start...min(duration, start + max(minimumLength, defaultLength))
    }

    public static func settingEnd(_ time: Double, current: ClosedRange<Double>?, duration: Double) -> ClosedRange<Double>? {
        guard duration.isFinite, duration >= minimumLength else { return nil }
        let end = min(max(time, minimumLength), duration)
        if let current, end - current.lowerBound >= minimumLength {
            return current.lowerBound...end
        }
        return max(0, end - max(minimumLength, defaultLength))...end
    }

    public static func nudging(_ range: ClosedRange<Double>, startBy: Double = 0, endBy: Double = 0, duration: Double) -> ClosedRange<Double> {
        var s = range.lowerBound + startBy
        var e = range.upperBound + endBy
        s = min(max(0, s), max(0, duration - minimumLength))
        e = min(max(minimumLength, e), duration)
        if startBy != 0, e - s < minimumLength { s = max(0, e - minimumLength) }
        if endBy != 0, e - s < minimumLength { e = min(duration, s + minimumLength) }
        return normalized(start: s, end: e, duration: duration) ?? range
    }

    public static func loopTarget(position: Double, section: ClosedRange<Double>, tolerance: Double = 0.02) -> Double? {
        position >= section.upperBound - tolerance ? section.lowerBound : nil
    }

    public static func entryPosition(position: Double, section: ClosedRange<Double>) -> Double? {
        position < section.lowerBound || position >= section.upperBound ? section.lowerBound : nil
    }

    public static func wrapped(frame: Int64, start: Int64, loopStart: Int64, loopEnd: Int64) -> Int64 {
        guard loopEnd > loopStart, start < loopEnd, frame >= loopEnd else { return frame }
        return loopStart + (frame - loopEnd) % (loopEnd - loopStart)
    }

    public static func section(
        fromLineStarts starts: [Double], lineEnds ends: [Double], first: Int, last: Int, duration: Double
    ) -> ClosedRange<Double>? {
        guard !starts.isEmpty, starts.count == ends.count else { return nil }
        let a = min(max(min(first, last), 0), starts.count - 1)
        let b = min(max(max(first, last), 0), starts.count - 1)
        let nextStart = b + 1 < starts.count ? starts[b + 1] : duration
        let end = ends[b] > starts[b] ? min(ends[b], nextStart) : nextStart
        return normalized(start: starts[a], end: max(end, starts[b]), duration: duration)
    }
}
