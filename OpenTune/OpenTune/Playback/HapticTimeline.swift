import AVFoundation
import OpenTuneCore

struct HapticEvent: Codable, Hashable, Sendable {
    var time: Float
    var intensity: Float
    var sharpness: Float
}

enum HapticTimelineAnalyzer {
    private static let hopSeconds = 0.0116
    private static let minimumGapSeconds: Float = 0.085
    private static let silenceFloor: Float = 1e-5

    static func analyze(fileURL: URL) throws -> [HapticEvent] {
        let file = try AVAudioFile(forReading: fileURL)
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        guard sampleRate > 0, file.length > 0 else { return [] }
        let hop = max(128, Int((sampleRate * hopSeconds).rounded()))
        let chunkFrames: AVAudioFrameCount = 32_768
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else { return [] }

        let lowCoefficient = Float(1 - exp(-2 * Double.pi * 150 / sampleRate))
        let midCoefficient = Float(1 - exp(-2 * Double.pi * 2_000 / sampleRate))
        var lowState: Float = 0
        var midState: Float = 0
        var lowSum: Float = 0
        var highSum: Float = 0
        var fullSum: Float = 0
        var inHop = 0
        var lowEnergy: [Float] = []
        var highEnergy: [Float] = []
        var fullEnergy: [Float] = []
        let expectedHops = Int(file.length) / hop + 1
        lowEnergy.reserveCapacity(expectedHops)
        highEnergy.reserveCapacity(expectedHops)
        fullEnergy.reserveCapacity(expectedHops)

        while file.framePosition < file.length {
            try Task.checkCancellation()
            buffer.frameLength = 0
            try file.read(into: buffer, frameCount: chunkFrames)
            let frames = Int(buffer.frameLength)
            guard frames > 0, let channels = buffer.floatChannelData else { break }
            let channelCount = Int(format.channelCount)
            let scale = 1 / Float(max(1, channelCount))
            for frame in 0..<frames {
                var sample: Float = 0
                for channel in 0..<channelCount { sample += channels[channel][frame] }
                sample *= scale
                lowState += lowCoefficient * (sample - lowState)
                midState += midCoefficient * (sample - midState)
                let high = sample - midState
                lowSum += lowState * lowState
                highSum += high * high
                fullSum += sample * sample
                inHop += 1
                if inHop == hop {
                    let divisor = Float(hop)
                    lowEnergy.append(lowSum / divisor)
                    highEnergy.append(highSum / divisor)
                    fullEnergy.append(fullSum / divisor)
                    lowSum = 0
                    highSum = 0
                    fullSum = 0
                    inHop = 0
                }
            }
        }
        return events(low: lowEnergy, high: highEnergy, full: fullEnergy, hopDuration: Float(Double(hop) / sampleRate))
    }

    static func events(low: [Float], high: [Float], full: [Float], hopDuration: Float) -> [HapticEvent] {
        let count = min(low.count, high.count, full.count)
        guard count > 16 else { return [] }
        var lowFlux = [Float](repeating: 0, count: count)
        var highFlux = [Float](repeating: 0, count: count)
        var onset = [Float](repeating: 0, count: count)
        for index in 1..<count {
            lowFlux[index] = max(0, log1p(1_000 * low[index]) - log1p(1_000 * low[index - 1]))
            highFlux[index] = max(0, log1p(4_000 * high[index]) - log1p(4_000 * high[index - 1]))
            onset[index] = lowFlux[index] + 0.6 * highFlux[index]
        }

        let neighbourhood = 4
        let history = max(8, Int(0.5 / hopDuration))
        let lookahead = max(2, Int(0.1 / hopDuration))
        var prefix = [Float](repeating: 0, count: count + 1)
        for index in 0..<count { prefix[index + 1] = prefix[index] + onset[index] }

        var peaks: [(index: Int, strength: Float)] = []
        for index in neighbourhood..<(count - neighbourhood) {
            let value = onset[index]
            guard value > 0.02, full[index] > silenceFloor else { continue }
            var isPeak = true
            for other in (index - neighbourhood)...(index + neighbourhood) where other != index && onset[other] > value {
                isPeak = false
                break
            }
            guard isPeak else { continue }
            let start = max(0, index - history)
            let end = min(count, index + lookahead + 1)
            let mean = (prefix[end] - prefix[start]) / Float(end - start)
            guard value > mean * 1.6 + 0.02 else { continue }
            if let last = peaks.last, Float(index - last.index) * hopDuration < minimumGapSeconds {
                if value > last.strength { peaks[peaks.count - 1] = (index, value) }
            } else {
                peaks.append((index, value))
            }
        }
        guard !peaks.isEmpty else { return [] }

        let sorted = peaks.map(\.strength).sorted()
        let reference = max(0.05, sorted[min(sorted.count - 1, Int(Float(sorted.count) * 0.95))])
        return peaks.map { peak in
            let total = lowFlux[peak.index] + highFlux[peak.index]
            let brightness = total > 0 ? highFlux[peak.index] / total : 0.5
            return HapticEvent(
                time: Float(peak.index) * hopDuration,
                intensity: min(1, 0.35 + 0.65 * min(1, peak.strength / reference)),
                sharpness: 0.15 + 0.6 * brightness
            )
        }
    }
}

actor HapticTimelineStore {
    static let shared = HapticTimelineStore()

    private static let formatVersion = 1
    private static let maxFiles = 400

    private struct Stored: Codable {
        var version: Int
        var events: [HapticEvent]
    }

    private let directory: URL
    private var memory: [String: [HapticEvent]] = [:]
    private var memoryOrder: [String] = []
    private var running: [String: Task<[HapticEvent]?, Never>] = [:]

    init() {
        directory = OpenTuneCacheLocations.disposableRoot.appendingPathComponent("Haptics", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func cached(_ videoId: String) -> [HapticEvent]? {
        if let hit = memory[videoId] { return hit }
        guard let data = try? Data(contentsOf: fileURL(videoId)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.version == Self.formatVersion else { return nil }
        remember(stored.events, for: videoId)
        return stored.events
    }

    func timeline(for videoId: String, localFile: URL?) async -> [HapticEvent]? {
        if let hit = cached(videoId) { return hit }
        if let task = running[videoId] { return await task.value }
        let task = Task<[HapticEvent]?, Never>(priority: .utility) {
            if let localFile {
                return try? HapticTimelineAnalyzer.analyze(fileURL: localFile)
            }
            return await Self.analyzeStream(videoId)
        }
        running[videoId] = task
        let events = await task.value
        running[videoId] = nil
        guard let events, !Task.isCancelled else { return nil }
        remember(events, for: videoId)
        if let data = try? JSONEncoder().encode(Stored(version: Self.formatVersion, events: events)) {
            try? data.write(to: fileURL(videoId), options: .atomic)
            prune()
        }
        return events
    }

    func clear() {
        memory.removeAll()
        memoryOrder.removeAll()
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files { try? FileManager.default.removeItem(at: file) }
    }

    private static func analyzeStream(_ videoId: String) async -> [HapticEvent]? {
        guard let stream = try? await Innertube.shared.stream(videoId, preferDirectFile: true), !stream.isHLS else { return nil }
        let name = "haptics-\(UUID().uuidString).\(SongDownloader.fileExtension(for: stream.mimeType))"
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            try? FileManager.default.removeItem(at: temporary)
            try? FileManager.default.removeItem(at: temporary.appendingPathExtension("part"))
        }
        guard (try? await SongDownloader.fetch(stream, to: temporary)) != nil, !Task.isCancelled else { return nil }
        return try? HapticTimelineAnalyzer.analyze(fileURL: temporary)
    }

    private func remember(_ events: [HapticEvent], for videoId: String) {
        memory[videoId] = events
        memoryOrder.removeAll { $0 == videoId }
        memoryOrder.append(videoId)
        while memoryOrder.count > 6 {
            memory[memoryOrder.removeFirst()] = nil
        }
    }

    private func fileURL(_ videoId: String) -> URL {
        let safe = videoId.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" ? String($0) : "_" }.joined()
        return directory.appendingPathComponent("\(safe).json")
    }

    private func prune() {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        ), files.count > Self.maxFiles else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (url, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - Self.maxFiles) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
