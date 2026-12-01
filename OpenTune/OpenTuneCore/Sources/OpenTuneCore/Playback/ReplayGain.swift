import Foundation

public struct ReplayGainInfo: Codable, Hashable, Sendable {
    public var gainDb: Double
    public var peak: Double?
    public var source: String

    public init(gainDb: Double, peak: Double? = nil, source: String = "ReplayGain") {
        self.gainDb = gainDb
        self.peak = peak
        self.source = source
    }

    public func linearFactor(allowBoost: Bool) -> Double {
        var factor = pow(10, gainDb / 20)
        if let peak, peak > 0 { factor = min(factor, 1 / peak) }
        if !allowBoost || peak == nil { factor = min(factor, 1) }
        return max(0, factor)
    }
}

public enum ReplayGain {
    public static let trackGainKeys = ["replaygain_track_gain"]
    public static let trackPeakKeys = ["replaygain_track_peak"]
    public static let iTunNormKeys = ["itunnorm"]

    public static func parseGain(_ text: String) -> Double? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasSuffix("db") { s = String(s.dropLast(2)).trimmingCharacters(in: .whitespaces) }
        s = s.replacingOccurrences(of: ",", with: ".")
        if s.hasPrefix("+") { s.removeFirst() }
        guard let v = Double(s), v.isFinite, abs(v) <= 64 else { return nil }
        return v
    }

    public static func parsePeak(_ text: String) -> Double? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(s), v.isFinite, v > 0, v < 100 else { return nil }
        return v
    }

    public static func parseITunNORM(_ text: String) -> Double? {
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\0" }).compactMap { UInt32($0, radix: 16) }
        guard words.count >= 2 else { return nil }
        let level = Double(max(words[0], words[1]))
        guard level > 0 else { return nil }
        let gain = -10 * log10(level / 1000)
        guard gain.isFinite, abs(gain) <= 64 else { return nil }
        return gain
    }

    public static func info(fromTags tags: [(key: String, value: String)]) -> ReplayGainInfo? {
        var gain: Double?
        var peak: Double?
        var norm: Double?
        for (key, value) in tags {
            let k = key.lowercased()
            if gain == nil, trackGainKeys.contains(where: k.contains) { gain = parseGain(value) }
            if peak == nil, trackPeakKeys.contains(where: k.contains) { peak = parsePeak(value) }
            if norm == nil, iTunNormKeys.contains(where: k.contains) { norm = parseITunNORM(value) }
        }
        if let gain { return ReplayGainInfo(gainDb: gain, peak: peak, source: "ReplayGain") }
        if let norm { return ReplayGainInfo(gainDb: norm, peak: nil, source: "iTunNORM") }
        return nil
    }

    public static let albumGainKeys = ["replaygain_album_gain"]
    public static let albumPeakKeys = ["replaygain_album_peak"]

    public static func albumInfo(fromTags tags: [(key: String, value: String)]) -> ReplayGainInfo? {
        var gain: Double?
        var peak: Double?
        for (key, value) in tags {
            let k = key.lowercased()
            if gain == nil, albumGainKeys.contains(where: k.contains) { gain = parseGain(value) }
            if peak == nil, albumPeakKeys.contains(where: k.contains) { peak = parsePeak(value) }
        }
        return gain.map { ReplayGainInfo(gainDb: $0, peak: peak, source: "ReplayGain") }
    }
}
