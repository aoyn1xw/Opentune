import Foundation

public struct KWeightingFilter: Sendable {
    private var b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
    private var hb0: Double, hb1: Double, hb2: Double, ha1: Double, ha2: Double
    private var s1 = 0.0, s2 = 0.0, h1 = 0.0, h2 = 0.0

    public init(sampleRate: Double) {
        let fs = max(sampleRate, 8_000)
        do {
            let f0 = 1681.974450955533, gain = 3.999843853973347, q = 0.7071752369554196
            let k = tan(Double.pi * f0 / fs)
            let vh = pow(10, gain / 20)
            let vb = pow(vh, 0.4996667741545416)
            let a0 = 1 + k / q + k * k
            b0 = (vh + vb * k / q + k * k) / a0
            b1 = 2 * (k * k - vh) / a0
            b2 = (vh - vb * k / q + k * k) / a0
            a1 = 2 * (k * k - 1) / a0
            a2 = (1 - k / q + k * k) / a0
        }
        do {
            let f0 = 38.13547087602444, q = 0.5003270373238773
            let k = tan(Double.pi * f0 / fs)
            let a0 = 1 + k / q + k * k
            hb0 = 1
            hb1 = -2
            hb2 = 1
            ha1 = 2 * (k * k - 1) / a0
            ha2 = (1 - k / q + k * k) / a0
        }
    }

    @inline(__always)
    public mutating func process(_ x: Double) -> Double {
        let y = b0 * x + s1
        s1 = b1 * x - a1 * y + s2
        s2 = b2 * x - a2 * y
        let z = hb0 * y + h1
        h1 = hb1 * y - ha1 * z + h2
        h2 = hb2 * y - ha2 * z
        return z
    }
}

public struct LoudnessMeter: Sendable {
    public static let absoluteGate = -70.0
    public static let relativeGate = -10.0

    private var filters: [KWeightingFilter]
    private let hopFrames: Int
    private var hopSum = 0.0
    private var inHop = 0
    private var hops: [Double] = []
    public private(set) var peak: Float = 0

    public init(sampleRate: Double, channels: Int) {
        filters = Array(repeating: KWeightingFilter(sampleRate: sampleRate), count: max(1, min(channels, 2)))
        hopFrames = max(1, Int((max(sampleRate, 8_000) * 0.1).rounded()))
    }

    public mutating func append(left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>?) {
        let stereo = right != nil && filters.count > 1
        var localPeak = peak
        for i in 0..<left.count {
            let l = left[i]
            localPeak = max(localPeak, abs(l))
            let wl = filters[0].process(Double(l))
            var sum = wl * wl
            if stereo, let right, i < right.count {
                let r = right[i]
                localPeak = max(localPeak, abs(r))
                let wr = filters[1].process(Double(r))
                sum += wr * wr
            }
            hopSum += sum
            inHop += 1
            if inHop == hopFrames {
                hops.append(hopSum / Double(hopFrames))
                hopSum = 0
                inHop = 0
            }
        }
        peak = localPeak
    }

    public mutating func append(left: [Float], right: [Float]? = nil) {
        left.withUnsafeBufferPointer { l in
            if let right {
                right.withUnsafeBufferPointer { r in append(left: l, right: r) }
            } else {
                append(left: l, right: nil)
            }
        }
    }

    public var peakDb: Double? {
        peak > 0 ? 20 * log10(Double(peak)) : nil
    }

    public var integratedLoudness: Double? {
        guard hops.count >= 4 else { return nil }
        var blocks: [Double] = []
        blocks.reserveCapacity(hops.count - 3)
        var window = hops[0] + hops[1] + hops[2] + hops[3]
        blocks.append(window / 4)
        if hops.count > 4 {
            for i in 4..<hops.count {
                window += hops[i] - hops[i - 4]
                blocks.append(max(0, window) / 4)
            }
        }
        let absolute = pow(10, (Self.absoluteGate + 0.691) / 10)
        let gated = blocks.filter { $0 > absolute }
        guard !gated.isEmpty else { return nil }
        let mean = gated.reduce(0, +) / Double(gated.count)
        let relative = mean * pow(10, Self.relativeGate / 10)
        let final = gated.filter { $0 > relative }
        guard !final.isEmpty else { return nil }
        let power = final.reduce(0, +) / Double(final.count)
        guard power > 0 else { return nil }
        return -0.691 + 10 * log10(power)
    }
}

public enum LoudnessMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case track, album

    public var id: String { rawValue }
    public var title: String { self == .track ? "Track" : "Album" }
}

public struct LoudnessSettings: Codable, Hashable, Sendable {
    public static let targetRange: ClosedRange<Double> = -23 ... -11
    public static let defaultTarget = -14.0
    public static let maximumBoostDb = 12.0
    public static let minimumAlbumTracks = 3

    public var isEnabled: Bool
    public var mode: LoudnessMode
    public var targetLUFS: Double
    public var peakProtection: Bool

    public init(isEnabled: Bool = true, mode: LoudnessMode = .track, targetLUFS: Double = LoudnessSettings.defaultTarget, peakProtection: Bool = true) {
        self.isEnabled = isEnabled
        self.mode = mode
        self.targetLUFS = min(max(targetLUFS.isFinite ? targetLUFS : Self.defaultTarget, Self.targetRange.lowerBound), Self.targetRange.upperBound)
        self.peakProtection = peakProtection
    }

    private enum CodingKeys: String, CodingKey { case isEnabled, mode, targetLUFS, peakProtection }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true,
            mode: (try? c.decodeIfPresent(LoudnessMode.self, forKey: .mode)) ?? .track,
            targetLUFS: try c.decodeIfPresent(Double.self, forKey: .targetLUFS) ?? Self.defaultTarget,
            peakProtection: try c.decodeIfPresent(Bool.self, forKey: .peakProtection) ?? true
        )
    }
}

public struct LoudnessMeasurement: Codable, Hashable, Sendable {
    public enum Source: String, Codable, Sendable {
        case analysis, replayGain, iTunNORM, streamMetadata

        public var title: String {
            switch self {
            case .analysis: return "Measured (BS.1770)"
            case .replayGain: return "ReplayGain tag"
            case .iTunNORM: return "iTunNORM tag"
            case .streamMetadata: return "Stream metadata"
            }
        }

        var rank: Int {
            switch self {
            case .analysis: return 3
            case .replayGain: return 2
            case .iTunNORM: return 1
            case .streamMetadata: return 0
            }
        }
    }

    public static let replayGainReference = -18.0
    public static let streamReference = -14.0

    public var lufs: Double
    public var peakDb: Double?
    public var source: Source

    public init(lufs: Double, peakDb: Double? = nil, source: Source) {
        self.lufs = lufs
        self.peakDb = peakDb
        self.source = source
    }

    public init(replayGain info: ReplayGainInfo) {
        let peakDb = info.peak.flatMap { $0 > 0 ? 20 * log10($0) : nil }
        self.init(
            lufs: Self.replayGainReference - info.gainDb,
            peakDb: peakDb,
            source: info.source == "iTunNORM" ? .iTunNORM : .replayGain
        )
    }

    public init(streamLoudnessDb: Double) {
        self.init(lufs: Self.streamReference + streamLoudnessDb, peakDb: nil, source: .streamMetadata)
    }

    public static func best(_ candidates: [LoudnessMeasurement?]) -> LoudnessMeasurement? {
        candidates.compactMap { $0 }.max { $0.source.rank < $1.source.rank }
    }
}

public struct AlbumLoudness: Hashable, Sendable {
    public var lufs: Double
    public var peakDb: Double?
    public var trackCount: Int

    public init(lufs: Double, peakDb: Double?, trackCount: Int) {
        self.lufs = lufs
        self.peakDb = peakDb
        self.trackCount = trackCount
    }

    public static func derive(from tracks: [LoudnessMeasurement], minimumTracks: Int = LoudnessSettings.minimumAlbumTracks) -> AlbumLoudness? {
        let usable = tracks.filter { $0.lufs.isFinite }
        guard usable.count >= max(1, minimumTracks) else { return nil }
        let power = usable.reduce(0.0) { $0 + pow(10, $1.lufs / 10) } / Double(usable.count)
        guard power > 0 else { return nil }
        let peaks = usable.compactMap(\.peakDb)
        return AlbumLoudness(
            lufs: 10 * log10(power),
            peakDb: peaks.count == usable.count ? peaks.max() : nil,
            trackCount: usable.count
        )
    }
}

public struct LoudnessGain: Hashable, Sendable {
    public enum Basis: String, Sendable { case off, unmeasured, track, album }

    public var gainDb: Double
    public var basis: Basis
    public var source: LoudnessMeasurement.Source?
    public var limitedByPeak: Bool
    public var limitedByPipeline: Bool

    public static let none = LoudnessGain(gainDb: 0, basis: .off, source: nil, limitedByPeak: false, limitedByPipeline: false)

    public var linear: Double { pow(10, gainDb / 20) }

    public static func compute(
        settings: LoudnessSettings, track: LoudnessMeasurement?, album: AlbumLoudness?, pipelineCanBoost: Bool
    ) -> LoudnessGain {
        guard settings.isEnabled else { return .none }
        let useAlbum = settings.mode == .album && album != nil
        guard let lufs = useAlbum ? album?.lufs : track?.lufs, lufs.isFinite else {
            return LoudnessGain(gainDb: 0, basis: .unmeasured, source: nil, limitedByPeak: false, limitedByPipeline: false)
        }
        let peakDb = useAlbum ? album?.peakDb : track?.peakDb
        var gain = settings.targetLUFS - lufs
        var limitedByPeak = false
        var limitedByPipeline = false
        if gain > 0 {
            if !pipelineCanBoost {
                gain = 0
                limitedByPipeline = true
            } else {
                let ceiling: Double
                if let peakDb {
                    ceiling = max(0, -peakDb)
                } else {
                    ceiling = settings.peakProtection ? 0 : LoudnessSettings.maximumBoostDb
                }
                let allowed = settings.peakProtection ? min(ceiling, LoudnessSettings.maximumBoostDb) : LoudnessSettings.maximumBoostDb
                if gain > allowed {
                    gain = allowed
                    limitedByPeak = true
                }
            }
        }
        gain = max(gain, -40)
        return LoudnessGain(
            gainDb: gain, basis: useAlbum ? .album : .track, source: useAlbum ? nil : track?.source,
            limitedByPeak: limitedByPeak, limitedByPipeline: limitedByPipeline
        )
    }
}
