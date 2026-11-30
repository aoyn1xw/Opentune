import Foundation

/**
 * The signal processing Sing owns: STFT / iSTFT, chunking, stem mixing,
 * and 16-bit PCM WAV writing. Pure Swift and Foundation-only, so it
 * builds and tests on Linux as well as on Apple platforms.
 *
 * Deliberately no Accelerate/vDSP fast path in v1: the pure-Swift FFT is
 * slow for a three-minute song (tens of seconds of CPU in the worst case)
 * but it is one code path, identical on every platform, and the Mac gate
 * measures it before anyone optimises. A vDSP FFT behind
 * `#if canImport(Accelerate)` is the named follow-up if the measurement
 * says it is needed — the STFT/iSTFT contract below must not change.
 *
 * Conventions (these are the model's contract — do not change them
 * without updating the catalog and the conversion script):
 * - Periodic Hann window, centered frames (fftSize/2 of zero padding on
 *   each side), hop = fftSize/4, which satisfies constant overlap-add.
 * - Forward FFT uses the e^(-2πi) convention; the inverse scales by 1/N.
 * - A `Spectrogram` holds bins 0...fftSize/2 (the non-redundant half).
 * - iSTFT divides by the summed squared window, so STFT → iSTFT is the
 *   identity up to floating-point error (tested in `SingTests`).
 */

// MARK: - FFT

public enum SingFFT {
    /** In-place radix-2 FFT on split real/imag arrays. `inverse` scales by 1/N. */
    public static func transform(real: inout [Float], imag: inout [Float], inverse: Bool) {
        let n = real.count
        precondition(n == imag.count && n > 0 && (n & (n - 1)) == 0, "FFT size must be a power of two")
        // Bit-reversal permutation.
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
        // Danielson–Lanczos.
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
                    // Multiply the odd term by w.
                    let tR = oddR * wr - oddI * wi
                    let tI = oddR * wi + oddI * wr
                    real[i + k] = evenR + tR
                    imag[i + k] = evenI + tI
                    real[i + k + length / 2] = evenR - tR
                    imag[i + k + length / 2] = evenI - tI
                    // Advance w.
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

// MARK: - Spectrogram

/** A complex spectrogram: bins 0...fftSize/2, frames in time order, frame-major layout. */
public struct SingSpectrogram: Sendable {
    public var bins: Int
    public var frames: Int
    public var real: [Float] // [frame * bins + bin]
    public var imag: [Float]

    public init(bins: Int, frames: Int) {
        self.bins = bins
        self.frames = frames
        self.real = [Float](repeating: 0, count: bins * frames)
        self.imag = [Float](repeating: 0, count: bins * frames)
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
    /** Periodic Hann window: w[n] = 0.5 - 0.5·cos(2πn/N). */
    public static func hannWindow(size: Int) -> [Float] {
        (0..<size).map { n in
            0.5 - 0.5 * cos(2 * Float.pi * Float(n) / Float(size))
        }
    }

    /**
     * Centered STFT of [samples]: `fftSize/2` samples of zero padding on
     * each side, Hann window, hop [hopSize]. Returns `1 + floor(count / hop)`
     * frames; the caller pads or truncates to the model's fixed frame width.
     */
    public static func stft(_ samples: [Float], fftSize: Int, hopSize: Int) -> SingSpectrogram {
        precondition((fftSize & (fftSize - 1)) == 0, "fftSize must be a power of two")
        let bins = fftSize / 2 + 1
        let frames = 1 + samples.count / hopSize
        var out = SingSpectrogram(bins: bins, frames: frames)
        let window = hannWindow(size: fftSize)
        let pad = fftSize / 2
        var real = [Float](repeating: 0, count: fftSize)
        var imag = [Float](repeating: 0, count: fftSize)
        for frame in 0..<frames {
            let center = frame * hopSize
            for n in 0..<fftSize {
                let index = center + n - pad
                let value: Float = (index >= 0 && index < samples.count) ? samples[index] : 0
                real[n] = value * window[n]
                imag[n] = 0
            }
            SingFFT.transform(real: &real, imag: &imag, inverse: false)
            for bin in 0..<bins {
                out[bin, frame] = (real[bin], imag[bin])
            }
        }
        return out
    }

    /**
     * Inverse STFT: each frame is inverse-transformed (rebuilding the full
     * spectrum by conjugate symmetry), windowed again, and overlap-added;
     * the result is divided by the summed squared window, then the leading
     * `fftSize/2` padding samples are dropped and the first [length]
     * samples returned. STFT → iSTFT reconstructs the input (see tests).
     */
    public static func istft(_ spectrogram: SingSpectrogram, fftSize: Int, hopSize: Int, length: Int) -> [Float] {
        precondition((fftSize & (fftSize - 1)) == 0, "fftSize must be a power of two")
        let bins = fftSize / 2 + 1
        precondition(spectrogram.bins == bins, "spectrogram bins do not match fftSize")
        let frames = spectrogram.frames
        let paddedLength = (frames - 1) * hopSize + fftSize
        var out = [Float](repeating: 0, count: paddedLength)
        var envelope = [Float](repeating: 0, count: paddedLength)
        let window = hannWindow(size: fftSize)
        var real = [Float](repeating: 0, count: fftSize)
        var imag = [Float](repeating: 0, count: fftSize)
        for frame in 0..<frames {
            // Rebuild the full spectrum from the non-redundant half.
            for bin in 0..<bins {
                let (r, i) = spectrogram[bin, frame]
                real[bin] = r
                imag[bin] = i
            }
            for bin in 1..<(fftSize / 2) {
                real[fftSize - bin] = real[bin]
                imag[fftSize - bin] = -imag[bin]
            }
            SingFFT.transform(real: &real, imag: &imag, inverse: true)
            let start = frame * hopSize
            for n in 0..<fftSize {
                out[start + n] += real[n] * window[n]
                envelope[start + n] += window[n] * window[n]
            }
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

    /** Element-wise add of two same-length signals, clamped to [-1, 1]. */
    public static func add(_ a: [Float], _ b: [Float]) -> [Float] {
        precondition(a.count == b.count, "mix inputs must have the same length")
        return zip(a, b).map { min(1, max(-1, $0 + $1)) }
    }

    /** Element-wise subtract (mix minus vocals), clamped to [-1, 1]. */
    public static func subtract(_ a: [Float], _ b: [Float]) -> [Float] {
        precondition(a.count == b.count, "subtract inputs must have the same length")
        return zip(a, b).map { min(1, max(-1, $0 - $1)) }
    }
}

// MARK: - WAV writing

/**
 * Streams 16-bit PCM WAV (interleaved, little-endian) to disk without
 * holding the whole file in memory. The header is written first with
 * placeholder sizes and patched by `finalize()`. Float samples are
 * clamped to [-1, 1] and rounded — never silently wrapped.
 */
public final class SingWAVWriter {
    public let url: URL
    public let sampleRate: Double
    public let channels: Int
    private var handle: FileHandle?
    private var framesWritten: Int64 = 0
    private var closed = false

    public init(url: URL, sampleRate: Double, channels: Int) throws {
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

    /** Appends interleaved Float samples ([left, right, left, right, ...] for stereo). */
    public func append(_ samples: [Float]) throws {
        guard let handle, !closed else { return }
        precondition(samples.count % channels == 0, "samples must be whole frames")
        var bytes = Data(capacity: samples.count * 2)
        bytes.reserveCapacity(samples.count * 2)
        for sample in samples {
            let clamped = min(1, max(-1, sample))
            var value = Int16((clamped * 32767).rounded())
            // Avoid the -32768 asymmetry: clamp the one value that overflows Int16's mirror.
            if value == -32768 { value = -32767 }
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { bytes.append(contentsOf: $0) }
        }
        try handle.write(contentsOf: bytes)
        framesWritten += Int64(samples.count / channels)
    }

    /** Patches the header sizes and closes the file. */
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
        append16(1) // PCM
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
