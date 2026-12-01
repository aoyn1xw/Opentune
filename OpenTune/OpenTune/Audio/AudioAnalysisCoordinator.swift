import AVFoundation
import OpenTuneCore

enum AudioFileAnalyzer {
    static let maximumDuration: Double = 30 * 60

    enum Failure: Error {
        case tooLong, unreadable
    }

    static func analyze(fileURL: URL, videoId: String) async throws -> TrackAudioAnalysis {
        let file = try AVAudioFile(forReading: fileURL)
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        guard sampleRate > 0, file.length > 0, format.commonFormat == .pcmFormatFloat32 else { throw Failure.unreadable }
        guard Double(file.length) / sampleRate <= maximumDuration else { throw Failure.tooLong }
        let chunkFrames: AVAudioFrameCount = 32_768
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else { throw Failure.unreadable }
        let channelCount = Int(format.channelCount)
        var accumulator = AudioAnalysisAccumulator(sampleRate: sampleRate, channels: channelCount, expectedFrames: Int(file.length))
        var chunks = 0
        while file.framePosition < file.length {
            try Task.checkCancellation()
            buffer.frameLength = 0
            try file.read(into: buffer, frameCount: chunkFrames)
            let frames = Int(buffer.frameLength)
            guard frames > 0, let channels = buffer.floatChannelData else { break }
            accumulator.append(
                left: UnsafeBufferPointer(start: channels[0], count: frames),
                right: channelCount > 1 ? UnsafeBufferPointer(start: channels[1], count: frames) : nil
            )
            chunks += 1
            if chunks % 8 == 0 { await Task.yield() }
        }
        guard let analysis = accumulator.finish(videoId: videoId) else { throw Failure.unreadable }
        return analysis
    }
}

@MainActor
final class AudioAnalysisCoordinator: ObservableObject {
    static let shared = AudioAnalysisCoordinator()

    struct Request: Sendable {
        var videoId: String
        var url: URL
        var albumKey: String?
    }

    enum Status: Equatable {
        case idle, analyzing, unavailable(String)
    }

    @Published private(set) var analyses: [String: TrackAudioAnalysis] = [:]
    @Published private(set) var status: [String: Status] = [:]
    private var order: [String] = []
    var onResult: ((TrackAudioAnalysis) -> Void)?

    static func albumKey(for song: Song) -> String? {
        if let id = song.albumId, !id.isEmpty { return id }
        if let name = song.albumName, !name.isEmpty { return "\(song.artist)|\(name)".lowercased() }
        return nil
    }

    func analysis(for videoId: String) -> TrackAudioAnalysis? { analyses[videoId] }

    func lookup(_ videoId: String) async -> TrackAudioAnalysis? {
        if let hit = analyses[videoId] { return hit }
        guard let cached = await AudioAnalysisStore.shared.cached(videoId) else { return nil }
        remember(cached)
        return cached
    }

    func requestAutomatic(_ requests: [Request]) {
        let wanted = requests.filter { analyses[$0.videoId] == nil }
        guard !wanted.isEmpty else { return }
        Task {
            await BackgroundWorkCoordinator.shared.schedule(key: "audio-analysis.auto", lane: .intelligence, priority: .aiAndTranslation) {
                for request in wanted {
                    guard !Task.isCancelled else { return }
                    await AudioAnalysisCoordinator.run(request, userInitiated: false)
                }
            }
        }
    }

    func requestNow(_ request: Request) {
        guard analyses[request.videoId] == nil, status[request.videoId] != .analyzing else { return }
        status[request.videoId] = .analyzing
        Task {
            await BackgroundWorkCoordinator.shared.schedule(key: "audio-analysis.user", lane: .intelligence, priority: .userRequested) {
                await AudioAnalysisCoordinator.run(request, userInitiated: true)
            }
        }
    }

    nonisolated private static func run(_ request: Request, userInitiated: Bool) async {
        if let cached = await AudioAnalysisStore.shared.cached(request.videoId) {
            await shared.finish(request, analysis: cached, failure: nil)
            return
        }
        if !userInitiated {
            guard await BackgroundWorkCoordinator.shared.shouldAllowHeavyBackgroundAI() else { return }
            await shared.mark(request.videoId, .analyzing)
        }
        do {
            let analysis = try await AudioFileAnalyzer.analyze(fileURL: request.url, videoId: request.videoId)
            try Task.checkCancellation()
            await AudioAnalysisStore.shared.store(analysis, albumKey: request.albumKey)
            await shared.finish(request, analysis: analysis, failure: nil)
        } catch is CancellationError {
            await shared.mark(request.videoId, .idle)
        } catch AudioFileAnalyzer.Failure.tooLong {
            await shared.finish(request, analysis: nil, failure: "Tracks longer than 30 minutes are not analysed.")
        } catch {
            await shared.finish(request, analysis: nil, failure: "This file could not be decoded for analysis.")
        }
    }

    private func mark(_ videoId: String, _ value: Status) {
        status[videoId] = value == .idle ? nil : value
    }

    private func finish(_ request: Request, analysis: TrackAudioAnalysis?, failure: String?) {
        if let analysis {
            status[request.videoId] = nil
            remember(analysis)
            onResult?(analysis)
        } else if let failure {
            status[request.videoId] = .unavailable(failure)
        }
    }

    private func remember(_ analysis: TrackAudioAnalysis) {
        analyses[analysis.videoId] = analysis
        order.removeAll { $0 == analysis.videoId }
        order.append(analysis.videoId)
        while order.count > 6 {
            let evicted = order.removeFirst()
            analyses[evicted] = nil
            status[evicted] = nil
        }
    }

    func purgeMemory() {
        analyses.removeAll()
        status.removeAll()
        order.removeAll()
    }
}
