import Foundation

public struct TrackAudioAnalysis: Codable, Hashable, Sendable {
    public static let waveformBuckets = 600

    public var videoId: String
    public var durationSeconds: Double
    public var tempoBPM: Double?
    public var beatTimes: [Double]
    public var energy: Double
    public var integratedLoudnessLUFS: Double?
    public var peakDb: Double?
    public var waveform: [Float]
    public var analyzedAt: Date

    public init(
        videoId: String, durationSeconds: Double, tempoBPM: Double? = nil, beatTimes: [Double] = [], energy: Double = 0,
        integratedLoudnessLUFS: Double? = nil, peakDb: Double? = nil, waveform: [Float] = [], analyzedAt: Date = Date()
    ) {
        self.videoId = videoId
        self.durationSeconds = durationSeconds
        self.tempoBPM = tempoBPM
        self.beatTimes = beatTimes
        self.energy = energy
        self.integratedLoudnessLUFS = integratedLoudnessLUFS
        self.peakDb = peakDb
        self.waveform = waveform
        self.analyzedAt = analyzedAt
    }

    private enum CodingKeys: String, CodingKey {
        case videoId, durationSeconds, tempoBPM, beatTimes, energy, integratedLoudnessLUFS, peakDb, waveform, analyzedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        videoId = try c.decode(String.self, forKey: .videoId)
        durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0
        tempoBPM = try c.decodeIfPresent(Double.self, forKey: .tempoBPM)
        beatTimes = try c.decodeIfPresent([Double].self, forKey: .beatTimes) ?? []
        energy = try c.decodeIfPresent(Double.self, forKey: .energy) ?? 0
        integratedLoudnessLUFS = try c.decodeIfPresent(Double.self, forKey: .integratedLoudnessLUFS)
        peakDb = try c.decodeIfPresent(Double.self, forKey: .peakDb)
        waveform = try c.decodeIfPresent([Float].self, forKey: .waveform) ?? []
        analyzedAt = try c.decodeIfPresent(Date.self, forKey: .analyzedAt) ?? Date(timeIntervalSince1970: 0)
    }

    public var loudness: LoudnessMeasurement? {
        integratedLoudnessLUFS.map { LoudnessMeasurement(lufs: $0, peakDb: peakDb, source: .analysis) }
    }

    public func level(at seconds: Double) -> Float {
        guard !waveform.isEmpty, durationSeconds > 0 else { return 0 }
        let i = Int((seconds / durationSeconds) * Double(waveform.count))
        return waveform[min(max(i, 0), waveform.count - 1)]
    }

    public func waveformSlice(from start: Double, to end: Double, buckets: Int) -> [Float] {
        guard !waveform.isEmpty, durationSeconds > 0, buckets > 0, end > start else { return [] }
        return (0..<buckets).map { i in
            level(at: start + (end - start) * (Double(i) + 0.5) / Double(buckets))
        }
    }

    public static let silenceThreshold: Float = 0.012

    public var leadingSilence: Double {
        guard !waveform.isEmpty, durationSeconds > 0 else { return 0 }
        let first = waveform.firstIndex { $0 > Self.silenceThreshold } ?? 0
        return Double(first) / Double(waveform.count) * durationSeconds
    }

    public var trailingSilence: Double {
        guard !waveform.isEmpty, durationSeconds > 0 else { return 0 }
        guard let last = waveform.lastIndex(where: { $0 > Self.silenceThreshold }) else { return 0 }
        return Double(waveform.count - 1 - last) / Double(waveform.count) * durationSeconds
    }

    public func relativeEnergy(from start: Double, to end: Double) -> Double? {
        guard !waveform.isEmpty, durationSeconds > 0, end > start else { return nil }
        let total = waveform.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(waveform.count)
        guard total > 0 else { return nil }
        let lo = min(max(Int(start / durationSeconds * Double(waveform.count)), 0), waveform.count - 1)
        let hi = min(max(Int((end / durationSeconds * Double(waveform.count)).rounded(.up)), lo + 1), waveform.count)
        let part = waveform[lo..<hi].reduce(0.0) { $0 + Double($1) * Double($1) } / Double(hi - lo)
        return (part / total).squareRoot()
    }

    public func nearestBeat(to seconds: Double, within tolerance: Double) -> Double? {
        guard !beatTimes.isEmpty else { return nil }
        var lo = 0
        var hi = beatTimes.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if beatTimes[mid] < seconds { lo = mid + 1 } else { hi = mid }
        }
        let candidates = [lo - 1, lo].filter { beatTimes.indices.contains($0) }.map { beatTimes[$0] }
        guard let best = candidates.min(by: { abs($0 - seconds) < abs($1 - seconds) }), abs(best - seconds) <= tolerance else { return nil }
        return best
    }
}

public enum TempoEstimator {
    public struct Result: Equatable, Sendable {
        public var bpm: Double
        public var beats: [Double]
    }

    public static func estimate(onsets: [Float], hopSeconds: Double) -> Result? {
        let n = onsets.count
        guard hopSeconds > 0, Double(n) * hopSeconds >= 8 else { return nil }
        let mean = onsets.reduce(0, +) / Float(n)
        var deviation: Float = 0
        for value in onsets { deviation += (value - mean) * (value - mean) }
        deviation = (deviation / Float(n)).squareRoot()
        guard deviation > 1e-6 else { return nil }
        let envelope = onsets.map { max(0, ($0 - mean) / deviation) }

        let minLag = max(2, Int((60.0 / 200.0) / hopSeconds))
        let maxLag = min(n / 2, Int((60.0 / 60.0) / hopSeconds))
        guard maxLag > minLag + 2 else { return nil }
        let window = min(n, Int(90 / hopSeconds))
        let start = (n - window) / 2
        var scores = [Double](repeating: 0, count: maxLag + 2)
        var best = minLag
        var bestScore = -Double.infinity
        for lag in minLag...(maxLag + 1) {
            var sum: Float = 0
            let end = start + window - lag
            if end > start {
                for i in start..<end { sum += envelope[i] * envelope[i + lag] }
            }
            let bpm = 60.0 / (Double(lag) * hopSeconds)
            let octave = log2(bpm / 120.0)
            let weight = exp(-0.5 * (octave / 0.9) * (octave / 0.9))
            scores[lag] = Double(sum) / Double(max(1, end - start)) * weight
            if lag <= maxLag, scores[lag] > bestScore {
                bestScore = scores[lag]
                best = lag
            }
        }
        guard bestScore > 0 else { return nil }
        var period = Double(best)
        if best > minLag, best < maxLag {
            let a = scores[best - 1], b = scores[best], c = scores[best + 1]
            let denominator = a - 2 * b + c
            if abs(denominator) > 1e-12 { period += 0.5 * (a - c) / denominator }
        }
        let beats = trackBeats(envelope: envelope, period: period).map { Double($0) * hopSeconds }
        guard beats.count >= 4 else { return nil }
        var bpm = 60.0 / (period * hopSeconds)
        if let first = beats.first, let last = beats.last, last > first {
            let measured = 60.0 * Double(beats.count - 1) / (last - first)
            if abs(measured - bpm) / bpm < 0.04 { bpm = measured }
        }
        return Result(bpm: bpm, beats: beats)
    }

    static func trackBeats(envelope: [Float], period: Double) -> [Int] {
        let n = envelope.count
        guard n > 0, period >= 2 else { return [] }
        let tightness: Float = 100
        let lo = Int((period * 0.5).rounded())
        let hi = Int((period * 2).rounded())
        var penalties = [Float](repeating: 0, count: hi - lo + 1)
        for gap in lo...hi {
            let ratio = Float(log(Double(gap) / period))
            penalties[gap - lo] = -tightness * ratio * ratio
        }
        var score = [Float](repeating: 0, count: n)
        var previous = [Int32](repeating: -1, count: n)
        for t in 0..<n {
            var bestValue: Float = 0
            var bestIndex: Int32 = -1
            if t >= lo {
                let from = max(0, t - hi)
                let to = t - lo
                if to >= from {
                    for source in from...to {
                        let value = score[source] + penalties[t - source - lo]
                        if bestIndex < 0 || value > bestValue {
                            bestValue = value
                            bestIndex = Int32(source)
                        }
                    }
                }
            }
            score[t] = envelope[t] + (bestIndex >= 0 ? bestValue : 0)
            previous[t] = bestIndex
        }
        let tailStart = max(0, n - Int(period.rounded(.up)) - 1)
        var cursor = tailStart
        for t in tailStart..<n where score[t] > score[cursor] { cursor = t }
        var beats: [Int] = []
        while cursor >= 0 {
            beats.append(cursor)
            cursor = Int(previous[cursor])
        }
        return beats.reversed()
    }
}

public struct AudioAnalysisAccumulator: Sendable {
    public static let hopSeconds = 0.0116

    private let sampleRate: Double
    private let hop: Int
    private var meter: LoudnessMeter
    private var lowState: Float = 0
    private var midState: Float = 0
    private let lowCoefficient: Float
    private let midCoefficient: Float
    private var lowSum: Float = 0
    private var highSum: Float = 0
    private var inHop = 0
    private var previousLow: Float = 0
    private var previousHigh: Float = 0
    private var onsets: [Float] = []
    private var bucketFrames: Int
    private var bucketPeak: Float = 0
    private var inBucket = 0
    private var peaks: [Float] = []
    private var squareSum = 0.0
    public private(set) var frames: Int = 0

    public init(sampleRate: Double, channels: Int, expectedFrames: Int) {
        let rate = max(sampleRate, 8_000)
        self.sampleRate = rate
        hop = max(64, Int((rate * Self.hopSeconds).rounded()))
        meter = LoudnessMeter(sampleRate: rate, channels: channels)
        lowCoefficient = Float(1 - exp(-2 * Double.pi * 150 / rate))
        midCoefficient = Float(1 - exp(-2 * Double.pi * 2_000 / rate))
        bucketFrames = max(1, expectedFrames / (TrackAudioAnalysis.waveformBuckets * 4))
        onsets.reserveCapacity(expectedFrames / hop + 1)
        peaks.reserveCapacity(TrackAudioAnalysis.waveformBuckets * 4 + 8)
    }

    public mutating func append(left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>?) {
        meter.append(left: left, right: right)
        for i in 0..<left.count {
            var sample = left[i]
            var magnitude = abs(sample)
            if let right, i < right.count {
                magnitude = max(magnitude, abs(right[i]))
                sample = (sample + right[i]) * 0.5
            }
            squareSum += Double(sample) * Double(sample)
            bucketPeak = max(bucketPeak, magnitude)
            inBucket += 1
            if inBucket >= bucketFrames {
                peaks.append(bucketPeak)
                bucketPeak = 0
                inBucket = 0
            }
            lowState += lowCoefficient * (sample - lowState)
            midState += midCoefficient * (sample - midState)
            let high = sample - midState
            lowSum += lowState * lowState
            highSum += high * high
            inHop += 1
            if inHop == hop {
                let low = log1p(1_000 * lowSum / Float(hop))
                let bright = log1p(4_000 * highSum / Float(hop))
                onsets.append(max(0, low - previousLow) + 0.6 * max(0, bright - previousHigh))
                previousLow = low
                previousHigh = bright
                lowSum = 0
                highSum = 0
                inHop = 0
            }
        }
        frames += left.count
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

    public static func envelope(_ peaks: [Float], buckets: Int) -> [Float] {
        guard !peaks.isEmpty, buckets > 0 else { return [] }
        var result = [Float](repeating: 0, count: buckets)
        for (i, peak) in peaks.enumerated() {
            let slot = min(buckets - 1, i * buckets / peaks.count)
            result[slot] = max(result[slot], peak)
        }
        if peaks.count < buckets {
            for slot in 0..<buckets {
                result[slot] = peaks[min(peaks.count - 1, slot * peaks.count / buckets)]
            }
        }
        return result.map { min(1, max(0, $0)) }
    }

    public func finish(videoId: String, now: Date = Date()) -> TrackAudioAnalysis? {
        guard frames > 0 else { return nil }
        var allPeaks = peaks
        if inBucket > 0 { allPeaks.append(bucketPeak) }
        let duration = Double(frames) / sampleRate
        let hopDuration = Double(hop) / sampleRate
        let tempo = TempoEstimator.estimate(onsets: onsets, hopSeconds: hopDuration)
        let rms = (squareSum / Double(frames)).squareRoot()
        let rmsDb = rms > 0 ? 20 * log10(rms) : -120
        let loudnessScore = min(1, max(0, (rmsDb + 40) / 34))
        let threshold = (onsets.reduce(0, +) / Float(max(1, onsets.count))) * 2.5 + 0.05
        var onsetCount = 0
        if onsets.count > 2 {
            for i in 1..<(onsets.count - 1) where onsets[i] > threshold && onsets[i] >= onsets[i - 1] && onsets[i] > onsets[i + 1] {
                onsetCount += 1
            }
        }
        let onsetScore = min(1, Double(onsetCount) / max(duration, 1) / 6)
        return TrackAudioAnalysis(
            videoId: videoId,
            durationSeconds: duration,
            tempoBPM: tempo?.bpm,
            beatTimes: tempo?.beats ?? [],
            energy: min(1, max(0, 0.7 * loudnessScore + 0.3 * onsetScore)),
            integratedLoudnessLUFS: meter.integratedLoudness,
            peakDb: meter.peakDb,
            waveform: Self.envelope(allPeaks, buckets: TrackAudioAnalysis.waveformBuckets),
            analyzedAt: now
        )
    }
}

public actor AudioAnalysisStore: FeatureCacheParticipant {
    public static let shared = AudioAnalysisStore()
    public static let formatVersion = 1
    public static let maxDiskBytes: Int64 = 24 * 1024 * 1024

    public nonisolated let cacheID = "audio-analysis"
    public nonisolated let cacheDisplayName = "Audio Analysis"

    private struct Stored: Codable {
        var version: Int
        var analysis: TrackAudioAnalysis
    }

    private struct LedgerEntry: Codable {
        var measurement: LoudnessMeasurement
        var albumKey: String?
    }

    private let directory: URL
    private var memory: [String: TrackAudioAnalysis] = [:]
    private var order: [String] = []
    private var ledger: [String: LedgerEntry]?
    private var ledgerDirty = false
    private var ledgerSaveTask: Task<Void, Never>?

    public init(directory: URL? = nil) {
        self.directory = directory ?? FeatureCacheDirectory.url("AudioAnalysis")
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    public func cached(_ videoId: String) -> TrackAudioAnalysis? {
        if let hit = memory[videoId] { return hit }
        guard let data = try? Data(contentsOf: fileURL(videoId)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.version == Self.formatVersion else { return nil }
        remember(stored.analysis)
        return stored.analysis
    }

    public func store(_ analysis: TrackAudioAnalysis, albumKey: String? = nil) {
        remember(analysis)
        if let data = try? JSONEncoder().encode(Stored(version: Self.formatVersion, analysis: analysis)) {
            try? data.write(to: fileURL(analysis.videoId), options: .atomic)
        }
        if let loudness = analysis.loudness {
            recordLoudness(loudness, for: analysis.videoId, albumKey: albumKey)
        }
    }

    public func loudness(for videoId: String) -> LoudnessMeasurement? {
        loadLedger()[videoId]?.measurement
    }

    public func recordLoudness(_ measurement: LoudnessMeasurement, for videoId: String, albumKey: String?) {
        var entries = loadLedger()
        if let existing = entries[videoId], existing.measurement.source.rank > measurement.source.rank {
            guard existing.albumKey == nil, let albumKey else { return }
            entries[videoId]?.albumKey = albumKey
        } else {
            guard entries[videoId]?.measurement != measurement || entries[videoId]?.albumKey != albumKey else { return }
            entries[videoId] = LedgerEntry(measurement: measurement, albumKey: albumKey ?? entries[videoId]?.albumKey)
        }
        if entries.count > 6_000 {
            for key in entries.keys.prefix(entries.count - 5_000) { entries[key] = nil }
        }
        ledger = entries
        scheduleLedgerSave()
    }

    public func albumLoudness(_ albumKey: String) -> AlbumLoudness? {
        AlbumLoudness.derive(from: loadLedger().values.filter { $0.albumKey == albumKey }.map(\.measurement))
    }

    public func albumMeasurementCount(_ albumKey: String) -> Int {
        loadLedger().values.reduce(0) { $0 + ($1.albumKey == albumKey ? 1 : 0) }
    }

    public func flush() {
        ledgerSaveTask?.cancel()
        ledgerSaveTask = nil
        saveLedger()
    }

    public func cacheMetrics() -> FeatureCacheMetrics {
        let usage = FeatureCacheDirectory.usage(of: directory)
        return FeatureCacheMetrics(
            id: cacheID, displayName: cacheDisplayName, diskBytes: usage.bytes, diskEntries: usage.entries, memoryEntries: memory.count
        )
    }

    public func purgeCacheMemory() {
        memory.removeAll()
        order.removeAll()
    }

    public func clearCache() {
        purgeCacheMemory()
        ledgerSaveTask?.cancel()
        ledgerSaveTask = nil
        ledger = [:]
        ledgerDirty = false
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files { try? FileManager.default.removeItem(at: file) }
    }

    public func pruneCache() {
        FeatureCacheDirectory.prune(directory, maxBytes: Self.maxDiskBytes)
    }

    private var ledgerURL: URL { directory.appendingPathComponent("loudness-ledger.json") }

    private func loadLedger() -> [String: LedgerEntry] {
        if let ledger { return ledger }
        let loaded = (try? Data(contentsOf: ledgerURL)).flatMap { try? JSONDecoder().decode([String: LedgerEntry].self, from: $0) } ?? [:]
        ledger = loaded
        return loaded
    }

    private func scheduleLedgerSave() {
        ledgerDirty = true
        guard ledgerSaveTask == nil else { return }
        ledgerSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await self?.finishLedgerSave()
        }
    }

    private func finishLedgerSave() {
        ledgerSaveTask = nil
        saveLedger()
    }

    private func saveLedger() {
        guard ledgerDirty, let ledger, let data = try? JSONEncoder().encode(ledger) else { return }
        ledgerDirty = false
        try? data.write(to: ledgerURL, options: .atomic)
    }

    private func remember(_ analysis: TrackAudioAnalysis) {
        memory[analysis.videoId] = analysis
        order.removeAll { $0 == analysis.videoId }
        order.append(analysis.videoId)
        while order.count > 8 { memory[order.removeFirst()] = nil }
    }

    private func fileURL(_ videoId: String) -> URL {
        let safe = videoId.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" ? String($0) : "_" }.joined()
        return directory.appendingPathComponent("\(safe).json")
    }
}
