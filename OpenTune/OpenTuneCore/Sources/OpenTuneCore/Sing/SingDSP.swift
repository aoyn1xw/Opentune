import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

#if canImport(Accelerate)
private final class SingFFTSetupCache: @unchecked Sendable {
    static let shared = SingFFTSetupCache()
    private let lock = NSLock()
    private var setups: [Int: FFTSetup] = [:]

    deinit {
        for setup in setups.values {
            vDSP_destroy_fftsetup(setup)
        }
    }

    func setup(forLog2N log2n: Int) -> FFTSetup? {
        lock.lock()
        defer { lock.unlock() }
        if let existing = setups[log2n] {
            return existing
        }
        guard let created = vDSP_create_fftsetup(vDSP_Length(log2n), FFTRadix(kFFTRadix2)) else {
            return nil
        }
        setups[log2n] = created
        return created
    }
}
#endif

public enum SingFFT {
    public static func transform(real: inout [Float], imag: inout [Float], inverse: Bool) {
        let n = real.count
        guard n == imag.count, n > 0, (n & (n - 1)) == 0 else { return }
        #if canImport(Accelerate)
        let log2n = n.trailingZeroBitCount
        if log2n > 0, let setup = SingFFTSetupCache.shared.setup(forLog2N: log2n) {
            let direction = FFTDirection(inverse ? kFFTDirection_Inverse : kFFTDirection_Forward)
            real.withUnsafeMutableBufferPointer { realBuf in
                imag.withUnsafeMutableBufferPointer { imagBuf in
                    guard let realBase = realBuf.baseAddress, let imagBase = imagBuf.baseAddress else { return }
                    var split = DSPSplitComplex(realp: realBase, imagp: imagBase)
                    vDSP_fft_zip(setup, &split, 1, vDSP_Length(log2n), direction)
                    if inverse {
                        var scale = 1.0 / Float(n)
                        vDSP_vsmul(realBase, 1, &scale, realBase, 1, vDSP_Length(n))
                        vDSP_vsmul(imagBase, 1, &scale, imagBase, 1, vDSP_Length(n))
                    }
                }
            }
            return
        }
        if n == 1 { return }
        #endif
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 {
                j ^= bit
                bit >>= 1
            }
            j ^= bit
            if i < j {
                real.swapAt(i, j)
                imag.swapAt(i, j)
            }
        }
        var length = 2
        while length <= n {
            let angle = (inverse ? 2 : -2) * Float.pi / Float(length)
            let wReal = cos(angle)
            let wImag = sin(angle)
            var i = 0
            while i < n {
                var wr: Float = 1
                var wi: Float = 0
                for k in 0..<(length / 2) {
                    let evenR = real[i + k]
                    let evenI = imag[i + k]
                    let oddR = real[i + k + length / 2]
                    let oddI = imag[i + k + length / 2]
                    let tR = oddR * wr - oddI * wi
                    let tI = oddR * wi + oddI * wr
                    real[i + k] = evenR + tR
                    imag[i + k] = evenI + tI
                    real[i + k + length / 2] = evenR - tR
                    imag[i + k + length / 2] = evenI - tI
                    let nextWR = wr * wReal - wi * wImag
                    wi = wr * wImag + wi * wReal
                    wr = nextWR
                }
                i += length
            }
            length <<= 1
        }
        if inverse {
            let scale = 1 / Float(n)
            for i in 0..<n {
                real[i] *= scale
                imag[i] *= scale
            }
        }
    }
}

public struct SingSpectrogram: Sendable {
    public var bins: Int
    public var frames: Int
    public var real: [Float]
    public var imag: [Float]

    public init(bins: Int, frames: Int) {
        let safeBins = max(0, bins)
        let safeFrames = max(0, frames)
        self.bins = safeBins
        self.frames = safeFrames
        self.real = [Float](repeating: 0, count: safeBins * safeFrames)
        self.imag = [Float](repeating: 0, count: safeBins * safeFrames)
    }

    public subscript(bin: Int, frame: Int) -> (real: Float, imag: Float) {
        get { (real[frame * bins + bin], imag[frame * bins + bin]) }
        set {
            real[frame * bins + bin] = newValue.real
            imag[frame * bins + bin] = newValue.imag
        }
    }
}

public enum SingDSP {
    public static func hannWindow(size: Int) -> [Float] {
        guard size > 0 else { return [] }
        return (0..<size).map { n in
            0.5 - 0.5 * cos(2 * Float.pi * Float(n) / Float(size))
        }
    }

    public static func stft(_ samples: [Float], fftSize: Int, hopSize: Int) -> SingSpectrogram {
        guard fftSize > 0, (fftSize & (fftSize - 1)) == 0, hopSize > 0 else {
            return SingSpectrogram(bins: max(0, fftSize / 2 + 1), frames: 0)
        }
        let bins = fftSize / 2 + 1
        let frames = 1 + samples.count / hopSize
        var out = SingSpectrogram(bins: bins, frames: frames)
        let window = hannWindow(size: fftSize)
        let pad = fftSize / 2
        var real = [Float](repeating: 0, count: fftSize)
        var imag = [Float](repeating: 0, count: fftSize)
        for frame in 0..<frames {
            let center = frame * hopSize
            let startIdx = center - pad
            let endIdx = startIdx + fftSize
            #if canImport(Accelerate)
            if startIdx >= 0, endIdx <= samples.count {
                samples.withUnsafeBufferPointer { sampleBuf in
                    window.withUnsafeBufferPointer { winBuf in
                        real.withUnsafeMutableBufferPointer { realBuf in
                            imag.withUnsafeMutableBufferPointer { imagBuf in
                                guard let sBase = sampleBuf.baseAddress,
                                      let wBase = winBuf.baseAddress,
                                      let rBase = realBuf.baseAddress,
                                      let iBase = imagBuf.baseAddress else { return }
                                vDSP_vmul(sBase.advanced(by: startIdx), 1, wBase, 1, rBase, 1, vDSP_Length(fftSize))
                                vDSP_vclr(iBase, 1, vDSP_Length(fftSize))
                            }
                        }
                    }
                }
            } else {
                for n in 0..<fftSize {
                    let index = startIdx + n
                    let value: Float = (index >= 0 && index < samples.count) ? samples[index] : 0
                    real[n] = value * window[n]
                    imag[n] = 0
                }
            }
            #else
            for n in 0..<fftSize {
                let index = startIdx + n
                let value: Float = (index >= 0 && index < samples.count) ? samples[index] : 0
                real[n] = value * window[n]
                imag[n] = 0
            }
            #endif
            SingFFT.transform(real: &real, imag: &imag, inverse: false)
            let dstBase = frame * bins
            for bin in 0..<bins {
                out.real[dstBase + bin] = real[bin]
                out.imag[dstBase + bin] = imag[bin]
            }
        }
        return out
    }

    public static func istft(_ spectrogram: SingSpectrogram, fftSize: Int, hopSize: Int, length: Int) -> [Float] {
        guard length > 0 else { return [] }
        guard fftSize > 0, (fftSize & (fftSize - 1)) == 0, hopSize > 0 else {
            return [Float](repeating: 0, count: length)
        }
        let bins = fftSize / 2 + 1
        let frames = spectrogram.frames
        guard spectrogram.bins == bins, frames > 0 else {
            return [Float](repeating: 0, count: length)
        }
        let paddedLength = (frames - 1) * hopSize + fftSize
        var out = [Float](repeating: 0, count: paddedLength)
        var envelope = [Float](repeating: 0, count: paddedLength)
        let window = hannWindow(size: fftSize)
        var windowSq = [Float](repeating: 0, count: fftSize)
        #if canImport(Accelerate)
        vDSP_vsq(window, 1, &windowSq, 1, vDSP_Length(fftSize))
        #else
        for n in 0..<fftSize { windowSq[n] = window[n] * window[n] }
        #endif
        var real = [Float](repeating: 0, count: fftSize)
        var imag = [Float](repeating: 0, count: fftSize)
        for frame in 0..<frames {
            let srcBase = frame * bins
            for bin in 0..<bins {
                real[bin] = spectrogram.real[srcBase + bin]
                imag[bin] = spectrogram.imag[srcBase + bin]
            }
            for bin in 1..<(fftSize / 2) {
                real[fftSize - bin] = real[bin]
                imag[fftSize - bin] = -imag[bin]
            }
            SingFFT.transform(real: &real, imag: &imag, inverse: true)
            let start = frame * hopSize
            #if canImport(Accelerate)
            real.withUnsafeBufferPointer { realBuf in
                window.withUnsafeBufferPointer { winBuf in
                    windowSq.withUnsafeBufferPointer { winSqBuf in
                        out.withUnsafeMutableBufferPointer { outBuf in
                            envelope.withUnsafeMutableBufferPointer { envBuf in
                                guard let rBase = realBuf.baseAddress,
                                      let wBase = winBuf.baseAddress,
                                      let wSqBase = winSqBuf.baseAddress,
                                      let oBase = outBuf.baseAddress?.advanced(by: start),
                                      let eBase = envBuf.baseAddress?.advanced(by: start) else { return }
                                vDSP_vma(rBase, 1, wBase, 1, oBase, 1, oBase, 1, vDSP_Length(fftSize))
                                vDSP_vadd(eBase, 1, wSqBase, 1, eBase, 1, vDSP_Length(fftSize))
                            }
                        }
                    }
                }
            }
            #else
            for n in 0..<fftSize {
                out[start + n] += real[n] * window[n]
                envelope[start + n] += windowSq[n]
            }
            #endif
        }
        let pad = fftSize / 2
        var result = [Float](repeating: 0, count: length)
        for i in 0..<length {
            let index = pad + i
            guard index < paddedLength else { break }
            let env = envelope[index]
            result[i] = env > 1e-8 ? out[index] / env : 0
        }
        return result
    }

    public static func add(_ a: [Float], _ b: [Float]) -> [Float] {
        let count = min(a.count, b.count)
        guard count > 0 else { return [] }
        #if canImport(Accelerate)
        var out = [Float](repeating: 0, count: count)
        var low: Float = -1
        var high: Float = 1
        a.withUnsafeBufferPointer { aBuf in
            b.withUnsafeBufferPointer { bBuf in
                out.withUnsafeMutableBufferPointer { oBuf in
                    guard let aBase = aBuf.baseAddress, let bBase = bBuf.baseAddress, let oBase = oBuf.baseAddress else { return }
                    vDSP_vadd(aBase, 1, bBase, 1, oBase, 1, vDSP_Length(count))
                    vDSP_vclip(oBase, 1, &low, &high, oBase, 1, vDSP_Length(count))
                }
            }
        }
        return out
        #else
        return (0..<count).map { min(1, max(-1, a[$0] + b[$0])) }
        #endif
    }

    public static func subtract(_ a: [Float], _ b: [Float]) -> [Float] {
        let count = min(a.count, b.count)
        guard count > 0 else { return [] }
        #if canImport(Accelerate)
        var out = [Float](repeating: 0, count: count)
        var low: Float = -1
        var high: Float = 1
        a.withUnsafeBufferPointer { aBuf in
            b.withUnsafeBufferPointer { bBuf in
                out.withUnsafeMutableBufferPointer { oBuf in
                    guard let aBase = aBuf.baseAddress, let bBase = bBuf.baseAddress, let oBase = oBuf.baseAddress else { return }
                    vDSP_vsub(bBase, 1, aBase, 1, oBase, 1, vDSP_Length(count))
                    vDSP_vclip(oBase, 1, &low, &high, oBase, 1, vDSP_Length(count))
                }
            }
        }
        return out
        #else
        return (0..<count).map { min(1, max(-1, a[$0] - b[$0])) }
        #endif
    }
}

public final class SingWAVWriter {
    public let url: URL
    public let sampleRate: Double
    public let channels: Int
    private var handle: FileHandle?
    private var framesWritten: Int64 = 0
    private var closed = false

    public init(url: URL, sampleRate: Double, channels: Int) throws {
        guard sampleRate > 0, channels > 0 else {
            throw SingError.undecodableFile("Invalid WAV writer format (sampleRate: \(sampleRate), channels: \(channels)).")
        }
        self.url = url
        self.sampleRate = sampleRate
        self.channels = channels
        FileManager.default.createFile(atPath: url.path, contents: Data(count: 44))
        guard let handle = try? FileHandle(forWritingTo: url) else {
            throw SingError.downloadFailed("Could not create \(url.lastPathComponent).")
        }
        self.handle = handle
        try writeHeader(dataBytes: 0)
    }

    public func append(_ samples: [Float]) throws {
        guard let handle, !closed, !samples.isEmpty else { return }
        guard channels > 0, samples.count % channels == 0 else {
            throw SingError.unexpectedModelOutput("PCM sample count (\(samples.count)) is not divisible by channel count (\(channels)).")
        }
        #if canImport(Accelerate) && _endian(little)
        var scaled = [Float](repeating: 0, count: samples.count)
        var low: Float = -1
        var high: Float = 1
        var gain: Float = 32767
        var pcm16 = [Int16](repeating: 0, count: samples.count)
        samples.withUnsafeBufferPointer { srcBuf in
            scaled.withUnsafeMutableBufferPointer { scaledBuf in
                pcm16.withUnsafeMutableBufferPointer { dstBuf in
                    guard let sBase = srcBuf.baseAddress,
                          let scBase = scaledBuf.baseAddress,
                          let dBase = dstBuf.baseAddress else { return }
                    vDSP_vclip(sBase, 1, &low, &high, scBase, 1, vDSP_Length(samples.count))
                    vDSP_vsmul(scBase, 1, &gain, scBase, 1, vDSP_Length(samples.count))
                    vDSP_vfixr16(scBase, 1, dBase, 1, vDSP_Length(samples.count))
                }
            }
        }
        let bytes = pcm16.withUnsafeBufferPointer { Data(buffer: $0) }
        try handle.write(contentsOf: bytes)
        #else
        var bytes = Data(capacity: samples.count * 2)
        bytes.reserveCapacity(samples.count * 2)
        for sample in samples {
            let clamped = min(1, max(-1, sample))
            var value = Int16((clamped * 32767).rounded())
            if value == -32768 { value = -32767 }
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { bytes.append(contentsOf: $0) }
        }
        try handle.write(contentsOf: bytes)
        #endif
        framesWritten += Int64(samples.count / channels)
    }

    public func finalize() throws {
        guard let handle, !closed else { return }
        closed = true
        let dataBytes = UInt32(framesWritten * Int64(channels) * 2)
        try handle.seek(toOffset: 0)
        try writeHeader(dataBytes: dataBytes)
        try handle.close()
        self.handle = nil
    }

    private func writeHeader(dataBytes: UInt32) throws {
        guard let handle else { return }
        var header = Data()
        func append(_ string: String) { header.append(contentsOf: string.utf8) }
        func append32(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { header.append(contentsOf: $0) }
        }
        func append16(_ value: UInt16) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { header.append(contentsOf: $0) }
        }
        let byteRate = UInt32(sampleRate) * UInt32(channels) * 2
        append("RIFF")
        append32(36 + dataBytes)
        append("WAVE")
        append("fmt ")
        append32(16)
        append16(1)
        append16(UInt16(channels))
        append32(UInt32(sampleRate))
        append32(byteRate)
        append16(UInt16(channels * 2))
        append16(16)
        append("data")
        append32(dataBytes)
        try handle.write(contentsOf: header)
    }
}
