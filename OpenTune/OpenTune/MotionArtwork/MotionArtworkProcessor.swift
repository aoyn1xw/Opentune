import AVFoundation
import CoreImage
import Foundation
import ImageIO
import OpenTuneCore
import UniformTypeIdentifiers

struct MotionArtworkRendition: Sendable {
    let videoURL: URL
    let previewURL: URL
    let durationSeconds: Double
    let pixelSide: Int
    let byteCount: Int64

    func discard() {
        try? FileManager.default.removeItem(at: videoURL)
        try? FileManager.default.removeItem(at: previewURL)
    }
}

enum MotionArtworkError: LocalizedError, Equatable {
    case unreadable
    case noVideo
    case notAnimated
    case tooShort
    case tooSmall
    case tooLarge
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .unreadable: "This file can't be read as a video or animated image."
        case .noVideo: "This file has no video to use as motion artwork."
        case .notAnimated: "This image isn't animated. Choose a video, GIF or animated image."
        case .tooShort: "This clip is too short. Motion artwork needs at least half a second of video."
        case .tooSmall: "This clip is too small. Motion artwork needs at least 96 pixels on its shortest side."
        case .tooLarge: "This file is larger than 2 GB. Choose a shorter clip."
        case .encodingFailed: "The motion artwork couldn't be prepared on this device."
        }
    }
}

enum MotionArtworkProcessor {
    static func makeRendition(from source: URL) async throws -> MotionArtworkRendition {
        let values = try? source.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
        guard let bytes = values?.fileSize, bytes > 0 else { throw MotionArtworkError.unreadable }
        guard Int64(bytes) <= MotionArtworkPolicy.maximumSourceBytes else { throw MotionArtworkError.tooLarge }
        let type = values?.contentType ?? UTType(filenameExtension: source.pathExtension)
        let frames: any MotionArtworkFrameSource
        if type?.conforms(to: .image) == true {
            frames = try MotionArtworkImageFrames(url: source)
        } else {
            frames = try await MotionArtworkVideoFrames(url: source)
        }

        let token = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory
        let videoURL = directory.appendingPathComponent("motion-artwork-\(token).mp4")
        let previewURL = directory.appendingPathComponent("motion-artwork-\(token).jpg")
        do {
            let encoder = try MotionArtworkEncoder(output: videoURL, side: frames.side, frameRate: frames.frameRate)
            let result = try await encoder.encode(frames)
            guard MotionArtworkPolicy.isMoving(frameCount: result.frames, seconds: result.seconds) else {
                throw result.frames > 1 ? MotionArtworkError.tooShort : MotionArtworkError.notAnimated
            }
            try await writePreview(of: videoURL, to: previewURL)
            let size = (try? videoURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return MotionArtworkRendition(
                videoURL: videoURL, previewURL: previewURL, durationSeconds: result.seconds,
                pixelSide: frames.side, byteCount: Int64(size)
            )
        } catch {
            try? FileManager.default.removeItem(at: videoURL)
            try? FileManager.default.removeItem(at: previewURL)
            throw error
        }
    }

    static func hasVideoTrack(_ url: URL) async -> Bool? {
        guard let tracks = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video) else { return nil }
        return !tracks.isEmpty
    }

    static func squared(_ image: CIImage, side: Int) -> CIImage {
        let target = CGFloat(side)
        let extent = image.extent
        let scale = target / min(extent.width, extent.height)
        var output = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        if scale < 0.999 {
            output = output.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
        }
        let scaled = output.extent
        let crop = CGRect(x: (scaled.midX - target / 2).rounded(), y: (scaled.midY - target / 2).rounded(), width: target, height: target)
        let frame = CGRect(x: 0, y: 0, width: target, height: target)
        return output
            .cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            .composited(over: CIImage(color: .black).cropped(to: frame))
            .cropped(to: frame)
    }

    private static func writePreview(of video: URL, to destination: URL) async throws {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        let image = try await generator.image(at: .zero).image
        guard let writer = CGImageDestinationCreateWithURL(destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MotionArtworkError.encodingFailed
        }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw MotionArtworkError.encodingFailed }
    }
}

protocol MotionArtworkFrameSource: AnyObject, Sendable {
    var side: Int { get }
    var frameRate: Double { get }
    func next() -> (image: CIImage, time: CMTime, duration: CMTime)?
    func cancel()
}

private final class MotionArtworkVideoFrames: MotionArtworkFrameSource, @unchecked Sendable {
    let side: Int
    let frameRate: Double
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let orientation: CGImagePropertyOrientation
    private let start: CMTime
    private let limit: CMTime
    private let minimumInterval: Double
    private var lastTime: Double?

    init(url: URL) async throws {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .video) else { throw MotionArtworkError.unreadable }
        guard let track = tracks.first else { throw MotionArtworkError.noVideo }
        guard let (size, transform, nominalRate, range) = try? await track.load(.naturalSize, .preferredTransform, .nominalFrameRate, .timeRange) else {
            throw MotionArtworkError.unreadable
        }
        guard let loop = MotionArtworkPolicy.loopDuration(assetSeconds: range.duration.seconds) else { throw MotionArtworkError.tooShort }
        let oriented = CGRect(origin: .zero, size: size).applying(transform)
        guard let render = MotionArtworkPolicy.renderSize(width: Double(abs(oriented.width)), height: Double(abs(oriented.height))) else {
            throw MotionArtworkError.tooSmall
        }
        side = render.side
        frameRate = MotionArtworkPolicy.frameRate(nominal: Double(nominalRate))
        minimumInterval = 0.9 / frameRate
        orientation = Self.orientation(of: transform)
        start = range.start
        limit = CMTime(seconds: loop, preferredTimescale: 600)
        guard let reader = try? AVAssetReader(asset: asset) else { throw MotionArtworkError.unreadable }
        reader.timeRange = CMTimeRange(start: range.start, duration: limit)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MotionArtworkError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw MotionArtworkError.unreadable }
        self.reader = reader
        self.output = output
    }

    func next() -> (image: CIImage, time: CMTime, duration: CMTime)? {
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(sample), start)
            let seconds = time.seconds
            guard seconds.isFinite, seconds >= 0, time < limit else { continue }
            if let lastTime, seconds - lastTime < minimumInterval { continue }
            lastTime = seconds
            let length = CMSampleBufferGetDuration(sample)
            let duration = length.isNumeric && length.seconds > 0 ? length : CMTime(seconds: 1 / frameRate, preferredTimescale: 600)
            return (CIImage(cvPixelBuffer: buffer).oriented(orientation), time, duration)
        }
        return nil
    }

    func cancel() {
        reader.cancelReading()
    }

    private static func orientation(of transform: CGAffineTransform) -> CGImagePropertyOrientation {
        let a = transform.a.rounded(), b = transform.b.rounded(), c = transform.c.rounded(), d = transform.d.rounded()
        switch (a, b, c, d) {
        case (0, 1, -1, 0): return .right
        case (0, -1, 1, 0): return .left
        case (-1, 0, 0, -1): return .down
        case (-1, 0, 0, 1): return .upMirrored
        case (1, 0, 0, -1): return .downMirrored
        default: return .up
        }
    }
}

private final class MotionArtworkImageFrames: MotionArtworkFrameSource, @unchecked Sendable {
    let side: Int
    let frameRate: Double
    private let source: CGImageSource
    private let times: [Double]
    private let delays: [Double]
    private var index = 0

    init(url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw MotionArtworkError.unreadable
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw MotionArtworkError.unreadable }
        guard count > 1 else { throw MotionArtworkError.notAnimated }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              let render = MotionArtworkPolicy.renderSize(width: width, height: height) else {
            throw MotionArtworkError.tooSmall
        }
        var times: [Double] = []
        var delays: [Double] = []
        var elapsed = 0.0
        for frame in 0..<count {
            let remaining = MotionArtworkPolicy.maximumLoopSeconds - elapsed
            guard remaining > 0 else { break }
            let delay = min(Self.delay(of: source, at: frame), remaining)
            times.append(elapsed)
            delays.append(delay)
            elapsed += delay
        }
        guard MotionArtworkPolicy.loopDuration(assetSeconds: elapsed) != nil else { throw MotionArtworkError.tooShort }
        self.source = source
        self.times = times
        self.delays = delays
        side = render.side
        frameRate = MotionArtworkPolicy.frameRate(nominal: Double(times.count) / elapsed)
    }

    func next() -> (image: CIImage, time: CMTime, duration: CMTime)? {
        while index < times.count {
            let current = index
            index += 1
            guard let image = CGImageSourceCreateImageAtIndex(source, current, [kCGImageSourceShouldCache: false] as CFDictionary) else { continue }
            return (
                CIImage(cgImage: image),
                CMTime(seconds: times[current], preferredTimescale: 600),
                CMTime(seconds: delays[current], preferredTimescale: 600)
            )
        }
        return nil
    }

    func cancel() {}

    private static func delay(of source: CGImageSource, at index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let candidates: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime)
        ]
        for (dictionary, unclamped, clamped) in candidates {
            guard let values = properties[dictionary] as? [CFString: Any] else { continue }
            let value = (values[unclamped] as? NSNumber)?.doubleValue ?? (values[clamped] as? NSNumber)?.doubleValue ?? 0
            return value > 0.011 ? value : 0.1
        }
        return 0.1
    }
}

private final class MotionArtworkEncoder: @unchecked Sendable {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private let queue = DispatchQueue(label: "opentune.motionartwork.encoder", qos: .utility)
    private let side: Int
    private let lock = NSLock()
    private var cancelled = false
    private var finished = false
    private var frames = 0
    private var end = CMTime.zero

    init(output: URL, side: Int, frameRate: Double) throws {
        self.side = side
        guard let writer = try? AVAssetWriter(outputURL: output, fileType: .mp4) else { throw MotionArtworkError.encodingFailed }
        writer.shouldOptimizeForNetworkUse = true
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: side,
            AVVideoHeightKey: side,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(600_000, side * side * 3),
                AVVideoMaxKeyFrameIntervalKey: Int(frameRate.rounded()),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: Int(frameRate.rounded())
            ] as [String: Any]
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw MotionArtworkError.encodingFailed }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: side,
                kCVPixelBufferHeightKey as String: side
            ]
        )
        guard writer.canAdd(input) else { throw MotionArtworkError.encodingFailed }
        writer.add(input)
        self.writer = writer
        self.input = input
        self.adaptor = adaptor
    }

    func encode(_ source: any MotionArtworkFrameSource) async throws -> (frames: Int, seconds: Double) {
        guard writer.startWriting() else { throw MotionArtworkError.encodingFailed }
        writer.startSession(atSourceTime: .zero)
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    input.requestMediaDataWhenReady(on: queue) { [self] in
                        pump(source, continuation)
                    }
                }
            } onCancel: {
                lock.withLock { cancelled = true }
            }
        } catch {
            source.cancel()
            writer.cancelWriting()
            throw error
        }
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        guard writer.status == .completed else { throw MotionArtworkError.encodingFailed }
        return (frames, end.seconds)
    }

    private func pump(_ source: any MotionArtworkFrameSource, _ continuation: CheckedContinuation<Void, Error>) {
        guard !finished else { return }
        while input.isReadyForMoreMediaData {
            if lock.withLock({ cancelled }) {
                return finish(continuation, .failure(CancellationError()))
            }
            guard let frame = source.next() else {
                return finish(continuation, .success(()))
            }
            let appended = autoreleasepool { append(frame.image, at: frame.time) }
            guard appended else {
                return finish(continuation, .failure(MotionArtworkError.encodingFailed))
            }
            frames += 1
            end = min(CMTimeAdd(frame.time, frame.duration), CMTime(seconds: MotionArtworkPolicy.maximumLoopSeconds, preferredTimescale: 600))
        }
    }

    private func append(_ image: CIImage, at time: CMTime) -> Bool {
        guard let pool = adaptor.pixelBufferPool else { return false }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return false }
        context.render(
            MotionArtworkProcessor.squared(image, side: side),
            to: buffer,
            bounds: CGRect(x: 0, y: 0, width: side, height: side),
            colorSpace: colorSpace
        )
        return adaptor.append(buffer, withPresentationTime: time)
    }

    private func finish(_ continuation: CheckedContinuation<Void, Error>, _ result: Result<Void, Error>) {
        finished = true
        input.markAsFinished()
        continuation.resume(with: result)
    }
}
