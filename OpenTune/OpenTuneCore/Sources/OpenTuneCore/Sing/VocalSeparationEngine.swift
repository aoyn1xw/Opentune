import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(CoreML)
@preconcurrency import CoreML
#endif

public final class VocalSeparationEngine: @unchecked Sendable {
    public static let shared = VocalSeparationEngine()

    private let modelManager: SingModelManager
    private let stemCache: SingStemCache
    private let lock = NSLock()
    private var memoryPressureObserver: NSObjectProtocol?

    #if canImport(CoreML)
    private var loadedModels: [SingModelID: MLModel] = [:]
    private var runnerOverride: (any SingModelRunner)?
    #endif

    public init(modelManager: SingModelManager = .shared, stemCache: SingStemCache = .shared) {
        self.modelManager = modelManager
        self.stemCache = stemCache
        self.memoryPressureObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("com.opentune.memoryPressure"),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.unloadModels()
        }
    }

    deinit {
        if let memoryPressureObserver {
            NotificationCenter.default.removeObserver(memoryPressureObserver)
        }
    }

    public func unloadModels() {
        #if canImport(CoreML)
        lock.withLock {
            loadedModels.removeAll()
        }
        #endif
    }

    public var isSupportedOnThisPlatform: Bool {
        #if canImport(CoreML) && canImport(AVFoundation)
        return true
        #else
        return false
        #endif
    }

    #if canImport(CoreML)
    public func setTestRunner(_ runner: (any SingModelRunner)?) {
        lock.lock()
        defer { lock.unlock() }
        runnerOverride = runner
    }
    #endif

    public func separate(
        sourceURL: URL,
        videoId: String,
        model: SingModelDescriptor,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> SingSeparatedStems {
        #if canImport(CoreML) && canImport(AVFoundation)
        if let cached = await stemCache.stems(for: videoId, sourceURL: sourceURL) {
            progress(1)
            return cached
        }
        guard modelManager.isReadyOnDisk(model) else { throw SingError.modelNotReady }
        guard model.downloadable else {
            throw SingError.modelNotConfigured(model.conversionStatus ?? "This model has no verified download yet.")
        }
        let separation = Task.detached(priority: .userInitiated) { [self] in
            try await BackgroundWorkCoordinator.shared.run(lane: .vocalSeparation, priority: .userRequested) {
                try Task.checkCancellation()
                return try await self.performSeparation(sourceURL: sourceURL, videoId: videoId, model: model, progress: progress)
            }
        }
        return try await withTaskCancellationHandler {
            try await separation.value
        } onCancel: {
            separation.cancel()
        }
        #else
        throw SingError.unsupportedPlatform
        #endif
    }

    #if canImport(CoreML) && canImport(AVFoundation)

    private func performSeparation(
        sourceURL: URL, videoId: String, model: SingModelDescriptor,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> SingSeparatedStems {
        guard model.fftSize > 0, (model.fftSize & (model.fftSize - 1)) == 0,
              model.hopSize > 0, model.segmentSamples >= 2,
              model.framesPerSegment > 0, model.sampleRate > 0 else {
            throw SingError.modelNotConfigured("Invalid model DSP parameters.")
        }
        let runner = try await loadRunner(for: model)
        let file = try openAudioFile(sourceURL)
        let totalFrames = estimatedFrames44k(file)
        let segmentSamples = model.segmentSamples
        let hop = segmentSamples / 2
        guard hop > 0 else {
            throw SingError.modelNotConfigured("Invalid model segment length.")
        }
        let totalSegments = max(1, Int((totalFrames + Int64(hop) - 1) / Int64(hop)))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("opentune-sing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vocalsTempURL = tempDir.appendingPathComponent("vocals.wav")
        let instrumentalTempURL = tempDir.appendingPathComponent("instrumental.wav")
        let vocalsWriter = try SingWAVWriter(url: vocalsTempURL, sampleRate: model.sampleRate, channels: 2)
        let instrumentalWriter = try SingWAVWriter(url: instrumentalTempURL, sampleRate: model.sampleRate, channels: 2)

        var windowLeft = [Float]()
        var windowRight = [Float]()
        var pendingVocals: (left: [Float], right: [Float])?
        var pendingInstrumental: (left: [Float], right: [Float])?
        var samplesWritten: Int64 = 0
        var segmentIndex = 0
        var framesReadTotal: Int64 = 0

        guard let readFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: model.sampleRate, channels: 2, interleaved: false),
              let readBuffer = AVAudioPCMBuffer(pcmFormat: readFormat, frameCapacity: AVAudioFrameCount(hop)) else {
            throw SingError.undecodableFile("Could not allocate the decode buffer.")
        }

        while true {
            try Task.checkCancellation()
            while windowLeft.count < segmentSamples {
                readBuffer.frameLength = 0
                let buffer = readBuffer
                do {
                    try file.read(into: buffer)
                } catch {
                    throw SingError.undecodableFile(error.localizedDescription)
                }
                let read = Int(buffer.frameLength)
                if read == 0 { break }
                framesReadTotal += Int64(read)
                guard let left = buffer.floatChannelData?[0], let right = buffer.floatChannelData?[1] else { break }
                windowLeft.append(contentsOf: UnsafeBufferPointer(start: left, count: read))
                windowRight.append(contentsOf: UnsafeBufferPointer(start: right, count: read))
            }
            let isLast = windowLeft.count < segmentSamples
            guard !windowLeft.isEmpty else { break }
            if windowLeft.count < segmentSamples {
                windowLeft.append(contentsOf: [Float](repeating: 0, count: segmentSamples - windowLeft.count))
                windowRight.append(contentsOf: [Float](repeating: 0, count: segmentSamples - windowRight.count))
            }
            let segmentLeft = Array(windowLeft.prefix(segmentSamples))
            let segmentRight = Array(windowRight.prefix(segmentSamples))

            let (vocalsLeft, vocalsRight, instrumentalLeft, instrumentalRight) = try runSegment(
                left: segmentLeft, right: segmentRight, model: model, runner: runner
            )

            let writeCap = max(0, totalFrames - samplesWritten)
            if let pendingV = pendingVocals, let pendingI = pendingInstrumental {
                let (vL, vR) = crossfade(previous: pendingV, current: (vocalsLeft, vocalsRight), overlap: hop)
                let (iL, iR) = crossfade(previous: pendingI, current: (instrumentalLeft, instrumentalRight), overlap: hop)
                let take = Int(min(Int64(hop), writeCap))
                try writeStereo(writer: vocalsWriter, left: Array(vL.prefix(take)), right: Array(vR.prefix(take)))
                try writeStereo(writer: instrumentalWriter, left: Array(iL.prefix(take)), right: Array(iR.prefix(take)))
                samplesWritten += Int64(take)
            } else {
                let take = Int(min(Int64(hop), writeCap))
                try writeStereo(writer: vocalsWriter, left: Array(vocalsLeft.prefix(take)), right: Array(vocalsRight.prefix(take)))
                try writeStereo(writer: instrumentalWriter, left: Array(instrumentalLeft.prefix(take)), right: Array(instrumentalRight.prefix(take)))
                samplesWritten += Int64(take)
            }
            pendingVocals = (Array(vocalsLeft.suffix(hop)), Array(vocalsRight.suffix(hop)))
            pendingInstrumental = (Array(instrumentalLeft.suffix(hop)), Array(instrumentalRight.suffix(hop)))

            segmentIndex += 1
            progress(min(1, Double(segmentIndex) / Double(totalSegments)))
            windowLeft.removeFirst(min(hop, windowLeft.count))
            windowRight.removeFirst(min(hop, windowRight.count))
            if isLast { break }
        }

        if let pendingV = pendingVocals, let pendingI = pendingInstrumental {
            let remaining = max(0, framesReadTotal - samplesWritten)
            let take = Int(min(Int64(hop), remaining))
            if take > 0 {
                try writeStereo(writer: vocalsWriter, left: Array(pendingV.left.prefix(take)), right: Array(pendingV.right.prefix(take)))
                try writeStereo(writer: instrumentalWriter, left: Array(pendingI.left.prefix(take)), right: Array(pendingI.right.prefix(take)))
                samplesWritten += Int64(take)
            }
        }
        try vocalsWriter.finalize()
        try instrumentalWriter.finalize()
        progress(1)
        return try await stemCache.store(
            videoId: videoId, sourceURL: sourceURL, modelID: model.id,
            sampleRate: model.sampleRate, durationSeconds: Double(framesReadTotal) / model.sampleRate,
            vocalsTempURL: vocalsTempURL, instrumentalTempURL: instrumentalTempURL
        )
    }

    private func openAudioFile(_ url: URL) throws -> AVAudioFile {
        do {
            return try AVAudioFile(forReading: url)
        } catch {
            throw SingError.undecodableFile(error.localizedDescription)
        }
    }

    private func estimatedFrames44k(_ file: AVAudioFile) -> Int64 {
        let rate = file.fileFormat.sampleRate
        guard rate > 0 else { return 0 }
        return Int64(Double(file.length) / rate * 44_100)
    }

    private func runSegment(
        left: [Float], right: [Float], model: SingModelDescriptor, runner: any SingModelRunner
    ) throws -> (vocalsLeft: [Float], vocalsRight: [Float], instrumentalLeft: [Float], instrumentalRight: [Float]) {
        try Task.checkCancellation()
        let bins = model.fftSize / 2 + 1
        let frames = model.framesPerSegment
        let leftSpec = padOrTruncate(SingDSP.stft(left, fftSize: model.fftSize, hopSize: model.hopSize), to: frames)
        let rightSpec = padOrTruncate(SingDSP.stft(right, fftSize: model.fftSize, hopSize: model.hopSize), to: frames)
        try Task.checkCancellation()
        let (vocalsLeft, vocalsRight, instrumentalLeft, instrumentalRight): (SingSpectrogram, SingSpectrogram, SingSpectrogram, SingSpectrogram) = try autoreleasepool {
            let input = try packInput(left: leftSpec, right: rightSpec, bins: bins, frames: frames)
            let output = try runner.predict(input: input)
            return try unpackOutput(
                output, model: model, mixLeft: leftSpec, mixRight: rightSpec, bins: bins, frames: frames
            )
        }
        try Task.checkCancellation()
        let vL = SingDSP.istft(vocalsLeft, fftSize: model.fftSize, hopSize: model.hopSize, length: model.segmentSamples)
        let vR = SingDSP.istft(vocalsRight, fftSize: model.fftSize, hopSize: model.hopSize, length: model.segmentSamples)
        let iL = SingDSP.istft(instrumentalLeft, fftSize: model.fftSize, hopSize: model.hopSize, length: model.segmentSamples)
        let iR = SingDSP.istft(instrumentalRight, fftSize: model.fftSize, hopSize: model.hopSize, length: model.segmentSamples)
        return (vL, vR, iL, iR)
    }

    private func padOrTruncate(_ spec: SingSpectrogram, to frames: Int) -> SingSpectrogram {
        if spec.frames == frames { return spec }
        var out = SingSpectrogram(bins: spec.bins, frames: frames)
        let copy = min(spec.frames, frames)
        for frame in 0..<copy {
            for bin in 0..<spec.bins {
                out[bin, frame] = spec[bin, frame]
            }
        }
        return out
    }

    private func packInput(left: SingSpectrogram, right: SingSpectrogram, bins: Int, frames: Int) throws -> MLMultiArray {
        let input = try MLMultiArray(shape: [1, 4, bins, frames] as [NSNumber], dataType: .float32)
        let ptr = input.dataPointer.bindMemory(to: Float.self, capacity: 4 * bins * frames)
        for frame in 0..<frames {
            for bin in 0..<bins {
                let (lr, li) = left[bin, frame]
                let (rr, ri) = right[bin, frame]
                ptr[(0 * bins + bin) * frames + frame] = lr
                ptr[(1 * bins + bin) * frames + frame] = li
                ptr[(2 * bins + bin) * frames + frame] = rr
                ptr[(3 * bins + bin) * frames + frame] = ri
            }
        }
        return input
    }

    private func unpackOutput(
        _ output: MLMultiArray, model: SingModelDescriptor,
        mixLeft: SingSpectrogram, mixRight: SingSpectrogram, bins: Int, frames: Int
    ) throws -> (SingSpectrogram, SingSpectrogram, SingSpectrogram, SingSpectrogram) {
        let shape = output.shape.map { $0.intValue }
        let ptr = output.dataPointer.bindMemory(to: Float.self, capacity: output.count)
        func stemSpectrogram(channelOffset: Int) -> SingSpectrogram {
            var spec = SingSpectrogram(bins: bins, frames: frames)
            for frame in 0..<frames {
                for bin in 0..<bins {
                    let base = ((channelOffset * bins) + bin) * frames + frame
                    let r = ptr[base]
                    let i = ptr[base + bins * frames]
                    spec[bin, frame] = (r, i)
                }
            }
            return spec
        }
        func complexSubtract(_ a: SingSpectrogram, _ b: SingSpectrogram) -> SingSpectrogram {
            var out = SingSpectrogram(bins: a.bins, frames: a.frames)
            for frame in 0..<a.frames {
                for bin in 0..<a.bins {
                    let (ar, ai) = a[bin, frame]
                    let (br, bi) = b[bin, frame]
                    out[bin, frame] = (ar - br, ai - bi)
                }
            }
            return out
        }
        func complexAdd(_ spectra: [SingSpectrogram]) -> SingSpectrogram {
            var out = SingSpectrogram(bins: bins, frames: frames)
            for spec in spectra {
                for frame in 0..<frames {
                    for bin in 0..<bins {
                        let (r, i) = spec[bin, frame]
                        let (or, oi) = out[bin, frame]
                        out[bin, frame] = (or + r, oi + i)
                    }
                }
            }
            return out
        }

        switch model.outputKind {
        case .vocalsOnly:
            guard shape == [1, 4, bins, frames] else {
                throw SingError.unexpectedModelOutput("Expected [1, 4, \(bins), \(frames)], got \(shape).")
            }
            let vL = stemSpectrogram(channelOffset: 0)
            let vR = stemSpectrogram(channelOffset: 2)
            return (vL, vR, complexSubtract(mixLeft, vL), complexSubtract(mixRight, vR))
        case .allStems:
            if shape == [1, 16, bins, frames] || shape == [4, 4, bins, frames] {
                guard (0..<4).contains(model.vocalsStemIndex) else {
                    throw SingError.modelNotConfigured("Invalid vocals stem index \(model.vocalsStemIndex).")
                }
                var stemsL: [SingSpectrogram] = []
                var stemsR: [SingSpectrogram] = []
                for s in 0..<4 {
                    stemsL.append(stemSpectrogram(channelOffset: s * 4))
                    stemsR.append(stemSpectrogram(channelOffset: s * 4 + 2))
                }
                let vL = stemsL[model.vocalsStemIndex]
                let vR = stemsR[model.vocalsStemIndex]
                let iL = complexAdd(stemsL.enumerated().filter { $0.offset != model.vocalsStemIndex }.map(\.element))
                let iR = complexAdd(stemsR.enumerated().filter { $0.offset != model.vocalsStemIndex }.map(\.element))
                return (vL, vR, iL, iR)
            }
            throw SingError.unexpectedModelOutput("Expected [1, 16, \(bins), \(frames)] or [4, 4, \(bins), \(frames)], got \(shape).")
        }
    }

    private func crossfade(
        previous: (left: [Float], right: [Float]),
        current: (left: [Float], right: [Float]),
        overlap: Int
    ) -> (left: [Float], right: [Float]) {
        guard overlap > 0 else { return ([], []) }
        func blend(_ prev: [Float], _ cur: [Float]) -> [Float] {
            let count = min(overlap, min(prev.count, cur.count))
            guard count > 0 else { return [Float](repeating: 0, count: overlap) }
            var out = [Float](repeating: 0, count: overlap)
            for i in 0..<count {
                let t = Float(i) / Float(overlap)
                let angle = t * Float.pi / 2
                let a = cos(angle)
                let b = sin(angle)
                out[i] = prev[i] * a * a + cur[i] * b * b
            }
            return out
        }
        return (
            blend(previous.left, Array(current.left.prefix(overlap))),
            blend(previous.right, Array(current.right.prefix(overlap)))
        )
    }

    private func writeStereo(writer: SingWAVWriter, left: [Float], right: [Float]) throws {
        guard left.count == right.count else {
            throw SingError.unexpectedModelOutput("Stem channel lengths did not match (\(left.count) vs \(right.count)).")
        }
        var interleaved = [Float]()
        interleaved.reserveCapacity(left.count * 2)
        for i in 0..<left.count {
            interleaved.append(left[i])
            interleaved.append(right[i])
        }
        try writer.append(interleaved)
    }

    private func loadRunner(for model: SingModelDescriptor) async throws -> any SingModelRunner {
        if let override = lock.withLock({ runnerOverride }) {
            return override
        }
        guard let packageURL = modelManager.packageURL(for: model.id) else {
            throw SingError.modelNotReady
        }
        let mlModel: MLModel
        if let cached = lock.withLock({ loadedModels[model.id] }) {
            mlModel = cached
        } else {
            let compiledURL = modelManager.compiledModelURL(for: model.id)
            let packageMtime = packageContentsMtime(packageURL)
            let compiledMtime = (try? FileManager.default.attributesOfItem(atPath: compiledURL.path)[.modificationDate] as? Date) ?? .distantPast
            let compiled: URL
            if FileManager.default.fileExists(atPath: compiledURL.path), compiledMtime >= packageMtime {
                compiled = compiledURL
            } else {
                let fresh: URL
                do {
                    fresh = try await MLModel.compileModel(at: packageURL)
                } catch {
                    throw SingError.modelNotConfigured("Could not compile the model package: \(error.localizedDescription)")
                }
                try? FileManager.default.removeItem(at: compiledURL)
                if (try? FileManager.default.moveItem(at: fresh, to: compiledURL)) != nil {
                    compiled = compiledURL
                } else {
                    compiled = fresh
                }
            }
            let config = MLModelConfiguration()
            config.computeUnits = .cpuAndGPU
            do {
                mlModel = try MLModel(contentsOf: compiled, configuration: config)
            } catch {
                throw SingError.modelNotConfigured("Could not load the compiled model: \(error.localizedDescription)")
            }
            lock.withLock {
                loadedModels[model.id] = mlModel
            }
        }
        return CoreMLModelRunner(model: mlModel, inputFeatureName: model.inputFeatureName, outputFeatureName: model.outputFeatureName)
    }

    private func packageContentsMtime(_ packageURL: URL) -> Date {
        guard let enumerator = FileManager.default.enumerator(
            at: packageURL, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return .distantPast }
        var newest = Date.distantPast
        for case let url as URL in enumerator {
            if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date > newest {
                newest = date
            }
        }
        return newest
    }
    #endif
}

#if canImport(CoreML)
public protocol SingModelRunner: Sendable {
    func predict(input: MLMultiArray) throws -> MLMultiArray
}

public struct CoreMLModelRunner: SingModelRunner, @unchecked Sendable {
    private let model: MLModel
    private let inputFeatureName: String?
    private let outputFeatureName: String?

    public init(model: MLModel, inputFeatureName: String?, outputFeatureName: String?) {
        self.model = model
        self.inputFeatureName = inputFeatureName
        self.outputFeatureName = outputFeatureName
    }

    public func predict(input: MLMultiArray) throws -> MLMultiArray {
        let description = model.modelDescription
        let inputName: String
        if let hint = inputFeatureName, description.inputDescriptionsByName[hint] != nil {
            inputName = hint
        } else {
            let multiArrayInputs = description.inputDescriptionsByName.values.filter { $0.type == .multiArray }
            guard multiArrayInputs.count == 1, let name = multiArrayInputs.first?.name else {
                throw SingError.unexpectedModelOutput(
                    "Could not find the model's input feature (candidates: \(description.inputDescriptionsByName.keys.sorted().joined(separator: ", ")))."
                )
            }
            inputName = name
        }
        let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: input)])
        let output = try model.prediction(from: provider)
        let outputName: String
        if let hint = outputFeatureName, output.featureNames.contains(hint) {
            outputName = hint
        } else {
            let multiArrayOutputs = output.featureNames.filter { output.featureValue(for: $0)?.type == .multiArray }
            guard multiArrayOutputs.count == 1, let name = multiArrayOutputs.first else {
                throw SingError.unexpectedModelOutput(
                    "Could not find the model's output feature (candidates: \(output.featureNames.sorted().joined(separator: ", ")))."
                )
            }
            outputName = name
        }
        guard let array = output.featureValue(for: outputName)?.multiArrayValue else {
            throw SingError.unexpectedModelOutput("Output feature \(outputName) is not a multi-array.")
        }
        return array
    }
}
#endif
