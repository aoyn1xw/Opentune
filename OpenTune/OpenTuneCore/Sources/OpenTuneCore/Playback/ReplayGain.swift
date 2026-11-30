import Foundation

/**
 * ReplayGain values read from a file's tags, and the playback level they ask for.
 * `gainDb` is the track gain (negative turns loud masters down); `peak` is the
 * track's sample peak as a linear amplitude (1.0 = full scale), when tagged.
 */
public struct ReplayGainInfo: Codable, Hashable, Sendable {
    public var gainDb: Double
    public var peak: Double?
    /** Where the gain came from: "ReplayGain" or "iTunNORM". */
    public var source: String

    public init(gainDb: Double, peak: Double? = nil, source: String = "ReplayGain") {
        self.gainDb = gainDb
        self.peak = peak
        self.source = source
    }

    /**
     * Linear factor for this gain. With a peak, the factor never takes the
     * peak past full scale (≤ 1/peak). Without `allowBoost` it never exceeds 1;
     * with it, positive gain is only allowed when the peak is known.
     */
    public func linearFactor(allowBoost: Bool) -> Double {
        var factor = pow(10, gainDb / 20)
        if let peak, peak > 0 { factor = min(factor, 1 / peak) }
        if !allowBoost || peak == nil { factor = min(factor, 1) }
        return max(0, factor)
    }
}

public enum ReplayGain {
    /** Metadata keys/identifiers (lower-cased substrings) that carry the track gain. */
    public static let trackGainKeys = ["replaygain_track_gain"]
    public static let trackPeakKeys = ["replaygain_track_peak"]
    public static let iTunNormKeys = ["itunnorm"]

    /** Parses "-6.53 dB", "+2.1dB", "-6,53 dB" or "-6.53"; nil when not a finite number. */
    public static func parseGain(_ text: String) -> Double? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasSuffix("db") { s = String(s.dropLast(2)).trimmingCharacters(in: .whitespaces) }
        s = s.replacingOccurrences(of: ",", with: ".")
        if s.hasPrefix("+") { s.removeFirst() }
        guard let v = Double(s), v.isFinite, abs(v) <= 64 else { return nil }
        return v
    }

    /** Parses a linear peak such as "0.988" or "1.023"; nil unless positive and finite. */
    public static func parsePeak(_ text: String) -> Double? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(s), v.isFinite, v > 0, v < 100 else { return nil }
        return v
    }

    /**
     * Track gain from an iTunes Sound Check `iTunNORM` value: ten hex words;
     * the first two are the left/right levels relative to a 1/1000 reference,
     * so gain = -10·log10(max(L, R) / 1000).
     */
    public static func parseITunNORM(_ text: String) -> Double? {
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\0" }).compactMap { UInt32($0, radix: 16) }
        guard words.count >= 2 else { return nil }
        let level = Double(max(words[0], words[1]))
        guard level > 0 else { return nil }
        let gain = -10 * log10(level / 1000)
        guard gain.isFinite, abs(gain) <= 64 else { return nil }
        return gain
    }

    /**
     * ReplayGain from tag key/value pairs (keys matched case-insensitively by
     * substring, so ID3 TXXX descriptions, iTunes freeform
     * `----:com.apple.iTunes:replaygain_track_gain` and Vorbis names all work).
     * A ReplayGain track gain wins over iTunNORM.
     */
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
}
