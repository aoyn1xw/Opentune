import Foundation

public enum EffectsKernelParameter {
    public static let active = 0
    public static let fullChain = 1
    public static let firstBand = 2
    public static let preamp = 12
    public static let bass = 13
    public static let treble = 14
    public static let presence = 15
    public static let width = 16
    public static let balance = 17
    public static let mono = 18
    public static let compression = 19
    public static let outputGain = 20
    public static let trackGain = 21
    public static let limiter = 22
    public static let count = 23

    public static func values(
        profile: AudioEffectsProfile, bypassed: Bool, fullChain: Bool, trackGainDb: Float, limiter: Bool
    ) -> [Float] {
        let p = profile.clamped()
        var v = [Float](repeating: 0, count: count)
        v[active] = bypassed || p.isNeutral ? 0 : 1
        v[Self.fullChain] = fullChain ? 1 : 0
        if p.equalizerEnabled {
            for i in 0..<AudioEffectsProfile.bandCount { v[firstBand + i] = p.bands[i] }
            v[preamp] = p.preampDb
        }
        v[bass] = p.bassDb
        v[treble] = p.trebleDb
        v[presence] = p.vocalPresenceDb
        v[width] = p.stereoWidth
        v[balance] = p.balance
        v[mono] = p.monoAudio ? 1 : 0
        v[compression] = p.compression
        v[outputGain] = p.outputGainDb
        v[trackGain] = trackGainDb.isFinite ? min(max(trackGainDb, -40), 24) : 0
        v[Self.limiter] = limiter ? 1 : 0
        return v
    }
}

public struct CompressorCurve: Equatable, Sendable {
    public var thresholdDb: Float
    public var ratio: Float
    public var makeupDb: Float
    public static let attackSeconds: Float = 0.008
    public static let releaseSeconds: Float = 0.16

    public init(amount: Float) {
        let a = min(max(amount, 0), 1)
        thresholdDb = -10 - 14 * a
        ratio = 1.5 + 2.5 * a
        makeupDb = 0.5 * -thresholdDb * (1 - 1 / ratio)
    }

    public func gainDb(forLevelDb level: Float) -> Float {
        level > thresholdDb ? (thresholdDb - level) * (1 - 1 / ratio) : 0
    }
}

public final class EffectsKernel {
    public static let limiterCeiling: Float = 0.966
    private static let biquadCount = 13
    private static let bassIndex = 10
    private static let trebleIndex = 11
    private static let presenceIndex = 12
    private static let blockFrames = 32

    private let count = EffectsKernelParameter.count
    private let target: UnsafeMutablePointer<Float>
    private let current: UnsafeMutablePointer<Float>
    private let coefficients: UnsafeMutablePointer<Float>
    private let state: UnsafeMutablePointer<Float>
    private let engaged: UnsafeMutablePointer<Bool>
    private var sampleRate: Float = 44_100
    private var smoothing: Float = 0.02
    private var leftGain: Float = 1
    private var rightGain: Float = 1
    private var gainSmoothing: Float = 0.003
    private var snapGain = true
    private var compressorEnvelope: Float = 0
    private var limiterGain: Float = 1
    private var attackCoefficient: Float = 0
    private var releaseCoefficient: Float = 0
    private var limiterRelease: Float = 0
    private var primed = false

    public init() {
        target = .allocate(capacity: count)
        current = .allocate(capacity: count)
        coefficients = .allocate(capacity: Self.biquadCount * 5)
        state = .allocate(capacity: Self.biquadCount * 4)
        engaged = .allocate(capacity: Self.biquadCount)
        target.initialize(repeating: 0, count: count)
        current.initialize(repeating: 0, count: count)
        coefficients.initialize(repeating: 0, count: Self.biquadCount * 5)
        state.initialize(repeating: 0, count: Self.biquadCount * 4)
        engaged.initialize(repeating: false, count: Self.biquadCount)
        target[EffectsKernelParameter.width] = 1
        current[EffectsKernelParameter.width] = 1
        prepare(sampleRate: 44_100)
    }

    deinit {
        target.deallocate()
        current.deallocate()
        coefficients.deallocate()
        state.deallocate()
        engaged.deallocate()
    }

    public func prepare(sampleRate rate: Double) {
        sampleRate = Float(rate > 8_000 ? rate : 44_100)
        smoothing = 1 - exp(-Float(Self.blockFrames) / (sampleRate * 0.03))
        attackCoefficient = 1 - exp(-1 / (sampleRate * CompressorCurve.attackSeconds))
        releaseCoefficient = 1 - exp(-1 / (sampleRate * CompressorCurve.releaseSeconds))
        limiterRelease = 1 - exp(-1 / (sampleRate * 0.12))
        gainSmoothing = 1 - exp(-Float(Self.blockFrames) / (sampleRate * 0.25))
        snapGain = true
        reset()
        primed = false
    }

    public func reset() {
        for i in 0..<(Self.biquadCount * 4) { state[i] = 0 }
        compressorEnvelope = 0
        limiterGain = 1
    }

    public func setTarget(_ values: UnsafePointer<Float>) {
        for i in 0..<count { target[i] = values[i] }
    }

    public func setTarget(_ values: [Float]) {
        guard values.count >= count else { return }
        values.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress { setTarget(base) }
        }
    }

    public var isIdle: Bool {
        effectiveTargetIsNeutral && settled && target[EffectsKernelParameter.trackGain] == 0
            && leftGain == 1 && rightGain == 1 && !limiterEngaged
    }

    private var limiterEngaged: Bool {
        target[EffectsKernelParameter.limiter] > 0.5 && target[EffectsKernelParameter.fullChain] > 0.5
    }

    private var effectiveTargetIsNeutral: Bool { target[EffectsKernelParameter.active] < 0.5 }

    private var settled: Bool {
        for i in EffectsKernelParameter.firstBand...EffectsKernelParameter.outputGain where current[i] != neutral(i) { return false }
        return current[EffectsKernelParameter.trackGain] == target[EffectsKernelParameter.trackGain]
    }

    private func neutral(_ index: Int) -> Float {
        index == EffectsKernelParameter.width ? 1 : 0
    }

    private func goal(_ index: Int) -> Float {
        if index == EffectsKernelParameter.trackGain { return target[index] }
        return target[EffectsKernelParameter.active] > 0.5 ? target[index] : neutral(index)
    }

    private func advanceParameters() -> Bool {
        var redesign = false
        let snap = !primed
        for i in EffectsKernelParameter.firstBand...EffectsKernelParameter.trackGain {
            let wanted = goal(i)
            let before = current[i]
            guard before != wanted else { continue }
            let rate = i == EffectsKernelParameter.trackGain ? gainSmoothing : smoothing
            var next = snap ? wanted : before + (wanted - before) * rate
            if abs(next - wanted) < 0.002 { next = wanted }
            current[i] = next
            if i < EffectsKernelParameter.width, i != EffectsKernelParameter.preamp { redesign = true }
        }
        if snap { redesign = true }
        primed = true
        return redesign
    }

    private func design() {
        let full = target[EffectsKernelParameter.fullChain] > 0.5
        for i in 0..<AudioEffectsProfile.bandCount {
            let gain = current[EffectsKernelParameter.firstBand + i]
            engaged[i] = full && abs(gain) > 0.005
            if engaged[i] {
                Biquad.peaking(frequency: AudioEffectsProfile.bandFrequencies[i], q: 1.41, gainDb: gain, sampleRate: sampleRate, into: coefficients + i * 5)
            }
        }
        let bass = current[EffectsKernelParameter.bass]
        engaged[Self.bassIndex] = full && abs(bass) > 0.005
        if engaged[Self.bassIndex] {
            Biquad.shelf(low: true, frequency: AudioEffectsProfile.bassFrequency, gainDb: bass, sampleRate: sampleRate, into: coefficients + Self.bassIndex * 5)
        }
        let treble = current[EffectsKernelParameter.treble]
        engaged[Self.trebleIndex] = full && abs(treble) > 0.005
        if engaged[Self.trebleIndex] {
            Biquad.shelf(low: false, frequency: AudioEffectsProfile.trebleFrequency, gainDb: treble, sampleRate: sampleRate, into: coefficients + Self.trebleIndex * 5)
        }
        let presence = current[EffectsKernelParameter.presence]
        engaged[Self.presenceIndex] = abs(presence) > 0.005
        if engaged[Self.presenceIndex] {
            Biquad.peaking(frequency: AudioEffectsProfile.presenceFrequency, q: 0.9, gainDb: presence, sampleRate: sampleRate, into: coefficients + Self.presenceIndex * 5)
        }
    }

    @inline(__always)
    private func filter(_ x: Float, _ index: Int, _ channel: Int) -> Float {
        let c = coefficients + index * 5
        let s = state + index * 4 + channel * 2
        let y = c[0] * x + s[0]
        s[0] = c[1] * x - c[3] * y + s[1]
        s[1] = c[2] * x - c[4] * y
        return y
    }

    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?, frames: Int) {
        guard frames > 0 else { return }
        if primed, isIdle { return }
        var offset = 0
        while offset < frames {
            let n = min(Self.blockFrames, frames - offset)
            if advanceParameters() { design() }
            processBlock(left: left + offset, right: right.map { $0 + offset }, frames: n)
            offset += n
        }
    }

    private func processBlock(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?, frames: Int) {
        let full = target[EffectsKernelParameter.fullChain] > 0.5
        let width = current[EffectsKernelParameter.width]
        let balance = current[EffectsKernelParameter.balance]
        let compression = full ? current[EffectsKernelParameter.compression] : 0
        let preampDb = full ? current[EffectsKernelParameter.preamp] : 0
        let totalDb = current[EffectsKernelParameter.outputGain] + current[EffectsKernelParameter.trackGain]
        let curve = CompressorCurve(amount: compression)
        let base = powf(10, (totalDb + (compression > 0.001 ? curve.makeupDb * min(1, compression * 4) : 0)) / 20)
        let leftGoal = base * (balance > 0 ? 1 - balance : 1)
        let rightGoal = base * (balance < 0 ? 1 + balance : 1)
        let preamp = powf(10, preampDb / 20)
        let limiter = full && target[EffectsKernelParameter.limiter] > 0.5
        var shaping = false
        for b in 0...Self.trebleIndex where engaged[b] { shaping = true }
        let monoMix = current[EffectsKernelParameter.mono]
        let stage = width != 1 || monoMix != 0 || engaged[Self.presenceIndex]
        if snapGain {
            leftGain = leftGoal
            rightGain = rightGoal
            snapGain = false
        }

        let leftStep = (leftGoal - leftGain) / Float(frames)
        let rightStep = (rightGoal - rightGain) / Float(frames)
        for i in 0..<frames {
            var l = left[i]
            var r = right?[i] ?? l
            if shaping || preamp != 1 {
                l *= preamp
                r *= preamp
                for b in 0...Self.trebleIndex where engaged[b] {
                    l = filter(l, b, 0)
                    r = filter(r, b, 1)
                }
            }
            if stage {
                var mid = (l + r) * 0.5
                let side = (l - r) * 0.5 * width * (1 - monoMix)
                if engaged[Self.presenceIndex] { mid = filter(mid, Self.presenceIndex, 0) }
                l = mid + side
                r = mid - side
            }
            if compression > 0.001 {
                let level = max(abs(l), abs(r))
                let k = level > compressorEnvelope ? attackCoefficient : releaseCoefficient
                compressorEnvelope += (level - compressorEnvelope) * k
                let levelDb = 20 * log10f(max(compressorEnvelope, 1e-6))
                let reduction = curve.gainDb(forLevelDb: levelDb)
                if reduction < 0 {
                    let g = powf(10, reduction / 20)
                    l *= g
                    r *= g
                }
            }
            leftGain += leftStep
            rightGain += rightStep
            l *= leftGain
            r *= rightGain
            if limiter {
                let peak = max(abs(l), abs(r))
                let wanted = peak > Self.limiterCeiling ? Self.limiterCeiling / peak : 1
                limiterGain = wanted < limiterGain ? wanted : limiterGain + (wanted - limiterGain) * limiterRelease
                l *= limiterGain
                r *= limiterGain
            }
            left[i] = l
            right?[i] = r
        }
        leftGain = leftGoal
        rightGain = rightGoal
    }

    public func process(left: inout [Float], right: inout [Float]) {
        let frames = min(left.count, right.count)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                process(left: lp, right: rp, frames: frames)
            }
        }
    }
}

public enum Biquad {
    public static func peaking(frequency: Float, q: Float, gainDb: Float, sampleRate: Float, into c: UnsafeMutablePointer<Float>) {
        let f = min(frequency, sampleRate * 0.45)
        let a = powf(10, gainDb / 40)
        let w = 2 * Float.pi * f / sampleRate
        let alpha = sinf(w) / (2 * q)
        let cosw = cosf(w)
        let a0 = 1 + alpha / a
        c[0] = (1 + alpha * a) / a0
        c[1] = (-2 * cosw) / a0
        c[2] = (1 - alpha * a) / a0
        c[3] = (-2 * cosw) / a0
        c[4] = (1 - alpha / a) / a0
    }

    public static func shelf(low: Bool, frequency: Float, gainDb: Float, sampleRate: Float, into c: UnsafeMutablePointer<Float>) {
        let f = min(frequency, sampleRate * 0.45)
        let a = powf(10, gainDb / 40)
        let w = 2 * Float.pi * f / sampleRate
        let cosw = cosf(w)
        let alpha = sinf(w) / 2 * sqrtf(2)
        let root = 2 * sqrtf(a) * alpha
        if low {
            let a0 = (a + 1) + (a - 1) * cosw + root
            c[0] = a * ((a + 1) - (a - 1) * cosw + root) / a0
            c[1] = 2 * a * ((a - 1) - (a + 1) * cosw) / a0
            c[2] = a * ((a + 1) - (a - 1) * cosw - root) / a0
            c[3] = -2 * ((a - 1) + (a + 1) * cosw) / a0
            c[4] = ((a + 1) + (a - 1) * cosw - root) / a0
        } else {
            let a0 = (a + 1) - (a - 1) * cosw + root
            c[0] = a * ((a + 1) + (a - 1) * cosw + root) / a0
            c[1] = -2 * a * ((a - 1) + (a + 1) * cosw) / a0
            c[2] = a * ((a + 1) + (a - 1) * cosw - root) / a0
            c[3] = 2 * ((a - 1) - (a + 1) * cosw) / a0
            c[4] = ((a + 1) - (a - 1) * cosw - root) / a0
        }
    }
}
