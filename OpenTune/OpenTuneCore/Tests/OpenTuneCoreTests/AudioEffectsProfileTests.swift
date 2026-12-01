import Foundation
import Testing
@testable import OpenTuneCore

struct AudioEffectsProfileTests {
    private func sine(_ frequency: Double, amplitude: Float = 0.25, frames: Int = 44_100, rate: Double = 44_100) -> [Float] {
        (0..<frames).map { amplitude * Float(sin(2 * Double.pi * frequency * Double($0) / rate)) }
    }

    private func rms(_ samples: ArraySlice<Float>) -> Float {
        (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }

    private func run(
        _ profile: AudioEffectsProfile, bypassed: Bool = false, full: Bool = true, trackGain: Float = 0, limiter: Bool = false,
        left: [Float], right: [Float]
    ) -> (left: [Float], right: [Float]) {
        let kernel = EffectsKernel()
        kernel.prepare(sampleRate: 44_100)
        kernel.setTarget(EffectsKernelParameter.values(profile: profile, bypassed: bypassed, fullChain: full, trackGainDb: trackGain, limiter: limiter))
        var l = left
        var r = right
        kernel.process(left: &l, right: &r)
        return (l, r)
    }

    @Test func legacyEqualizerSettingsMigrate() {
        let profile = AudioEffectsProfile.migrated(
            eqEnabled: true, preampDb: -3, bands: [6, 5, 20, -40], presetId: "eq-bass-boost", balance: -0.4, mono: true
        )
        #expect(profile.equalizerEnabled)
        #expect(profile.equalizerPresetId == "eq-bass-boost")
        #expect(profile.preampDb == -3)
        #expect(profile.bands == [6, 5, 12, -12, 0, 0, 0, 0, 0, 0])
        #expect(profile.balance == -0.4)
        #expect(profile.monoAudio)
        #expect(profile.stereoWidth == 1 && profile.compression == 0 && profile.reverbMix == 0)
        #expect(AudioEffectsProfile.migrated(eqEnabled: nil, preampDb: nil, bands: nil, presetId: nil, balance: nil, mono: nil) == .neutral)
    }

    @Test func decodingIsAdditiveAndClamped() throws {
        let json = #"{"id":"p1","name":"Car","bands":[1,2,3],"bassDb":40,"stereoWidth":9,"balance":-3,"reverbSpace":"moon"}"#
        let profile = try JSONDecoder().decode(AudioEffectsProfile.self, from: json.data(using: .utf8)!)
        #expect(profile.id == "p1" && profile.name == "Car")
        #expect(profile.bands == [1, 2, 3, 0, 0, 0, 0, 0, 0, 0])
        #expect(profile.bassDb == 12)
        #expect(profile.stereoWidth == 2)
        #expect(profile.balance == -1)
        #expect(profile.reverbSpace == .mediumRoom)
        #expect(profile.clippingProtection)
        let roundTrip = try JSONDecoder().decode(AudioEffectsProfile.self, from: JSONEncoder().encode(profile))
        #expect(roundTrip == profile)
        let library = try JSONDecoder().decode(AudioProfileLibrary.self, from: "{}".data(using: .utf8)!)
        #expect(library.profiles.isEmpty && library.assignments.isEmpty)
    }

    @Test func neutralityAndReset() {
        var profile = AudioEffectsProfile()
        #expect(profile.isNeutral)
        profile.bands[3] = 4
        #expect(profile.isNeutral)
        profile.equalizerEnabled = true
        #expect(!profile.isNeutral)
        profile.reverbMix = 0.3
        profile.outputGainDb = 80
        let clamped = profile.clamped()
        #expect(clamped.outputGainDb == 12)
        let reset = AudioEffectsProfile(id: "x", name: "Mine", bassDb: 6).resettingEffects()
        #expect(reset.isNeutral && reset.id == "x" && reset.name == "Mine")
        let preset = EqualizerPreset(id: "eq-test", name: "Test", preampDb: -20, bands: [1, 2])
        let applied = AudioEffectsProfile().applying(preset)
        #expect(applied.equalizerPresetId == "eq-test")
        #expect(applied.preampDb == -12)
        #expect(applied.bands[1] == 2)
    }

    @Test func profileLibraryManagesProfilesAndRoutes() {
        var library = AudioProfileLibrary()
        let saved = library.save(AudioEffectsProfile(bassDb: 5), name: "Headphones", newId: "a")
        #expect(saved.id == "a" && saved.name == "Headphones")
        let second = library.save(AudioEffectsProfile(trebleDb: 3), name: "headphones", newId: "b")
        #expect(second.name == "headphones 2")
        let copy = library.duplicate("a", newId: "c")
        #expect(copy?.name == "Headphones Copy" && copy?.bassDb == 5)
        library.rename("c", to: "  Car  ")
        #expect(library.profile("c")?.name == "Car")
        library.update("a", with: AudioEffectsProfile(bassDb: 9))
        #expect(library.profile("a")?.bassDb == 9 && library.profile("a")?.name == "Headphones")
        let key = AudioRouteAssignment.key(uid: "AA:BB", portType: "BluetoothA2DPOutput")
        library.assign(profileId: "a", routeKey: key, routeName: "AirPods", portType: "BluetoothA2DPOutput")
        library.assign(profileId: "c", routeKey: key, routeName: "AirPods", portType: "BluetoothA2DPOutput")
        #expect(library.assignments.count == 1)
        #expect(library.profile(forRoute: key)?.id == "c")
        library.assign(profileId: "missing", routeKey: "Speaker", routeName: "Speaker", portType: "Speaker")
        #expect(library.profile(forRoute: "Speaker") == nil)
        library.delete("c")
        #expect(library.profile(forRoute: key) == nil)
        library.assign(profileId: nil, routeKey: key, routeName: "AirPods", portType: "BluetoothA2DPOutput")
        #expect(library.assignments.isEmpty)
        #expect(AudioRouteAssignment.key(uid: "", portType: "Speaker") == "Speaker")
    }

    @Test func bypassedKernelIsBitExact() {
        let input = sine(440)
        var profile = AudioEffectsProfile(equalizerEnabled: true, bands: [6, 6, 6, 6, 6, 6, 6, 6, 6, 6], bassDb: 8, stereoWidth: 2, compression: 1)
        profile.monoAudio = true
        let out = run(profile, bypassed: true, left: input, right: input)
        #expect(out.left == input && out.right == input)
        let neutral = run(AudioEffectsProfile(), left: input, right: input)
        #expect(neutral.left == input)
    }

    @Test func trackGainAppliesEvenWhenEffectsAreBypassed() {
        let input = sine(440)
        let out = run(AudioEffectsProfile(), bypassed: true, trackGain: -6, left: input, right: input)
        #expect(abs(rms(out.left[...]) / rms(input[...]) - pow(10, -6.0 / 20)) < 0.001)
    }

    @Test func equalizerBandBoostsItsFrequencyOnlyInTheFullChain() {
        var profile = AudioEffectsProfile(equalizerEnabled: true)
        profile.bands[5] = 6
        let tone = sine(1_000, amplitude: 0.1)
        let boosted = run(profile, left: tone, right: tone)
        let ratio = rms(boosted.left[8_000...]) / rms(tone[8_000...])
        #expect(abs(20 * log10(ratio) - 6) < 0.3)
        let far = sine(60, amplitude: 0.1)
        let untouched = run(profile, left: far, right: far)
        #expect(abs(20 * log10(rms(untouched.left[8_000...]) / rms(far[8_000...]))) < 0.3)
        let stageOnly = run(profile, full: false, left: tone, right: tone)
        #expect(abs(20 * log10(rms(stageOnly.left[8_000...]) / rms(tone[8_000...]))) < 0.01)
    }

    @Test func bassAndTrebleShelvesBoostTheirEnds() {
        let low = sine(40, amplitude: 0.1)
        let high = sine(14_000, amplitude: 0.1)
        let bass = run(AudioEffectsProfile(bassDb: 6), left: low, right: low)
        #expect(abs(20 * log10(rms(bass.left[8_000...]) / rms(low[8_000...])) - 6) < 0.7)
        let bassHigh = run(AudioEffectsProfile(bassDb: 6), left: high, right: high)
        #expect(abs(20 * log10(rms(bassHigh.left[8_000...]) / rms(high[8_000...]))) < 0.3)
        let treble = run(AudioEffectsProfile(trebleDb: 6), left: high, right: high)
        #expect(abs(20 * log10(rms(treble.left[8_000...]) / rms(high[8_000...])) - 6) < 0.7)
    }

    @Test func monoWidthAndBalanceShapeTheStereoImage() {
        let left = sine(440)
        let right = sine(660)
        let mono = run(AudioEffectsProfile(monoAudio: true), full: false, left: left, right: right)
        for i in stride(from: 20_000, to: 21_000, by: 50) {
            #expect(abs(mono.left[i] - mono.right[i]) < 1e-5)
            #expect(abs(mono.left[i] - (left[i] + right[i]) / 2) < 1e-4)
        }
        let narrow = run(AudioEffectsProfile(stereoWidth: 0), full: false, left: left, right: right)
        #expect(abs(narrow.left[20_000] - narrow.right[20_000]) < 1e-5)
        let wide = run(AudioEffectsProfile(stereoWidth: 2), full: false, left: left, right: right)
        let side = (left[20_000] - right[20_000]) / 2
        #expect(abs((wide.left[20_000] - wide.right[20_000]) / 2 - 2 * side) < 1e-4)
        #expect(abs((wide.left[20_000] + wide.right[20_000]) - (left[20_000] + right[20_000])) < 1e-4)
        let panned = run(AudioEffectsProfile(balance: 1), full: false, left: left, right: left)
        #expect(rms(panned.left[20_000...]) < 1e-4)
        #expect(abs(rms(panned.right[20_000...]) - rms(left[20_000...])) < 1e-3)
    }

    @Test func vocalPresenceLiftsCentredMidrangeButNotTheSides() {
        let tone = sine(3_000, amplitude: 0.1)
        let centred = run(AudioEffectsProfile(vocalPresenceDb: 6), full: false, left: tone, right: tone)
        #expect(abs(20 * log10(rms(centred.left[8_000...]) / rms(tone[8_000...])) - 6) < 0.3)
        let inverted = tone.map { -$0 }
        let sideOnly = run(AudioEffectsProfile(vocalPresenceDb: 6), full: false, left: tone, right: inverted)
        #expect(abs(20 * log10(rms(sideOnly.left[8_000...]) / rms(tone[8_000...]))) < 0.05)
    }

    @Test func limiterKeepsBoostedAudioBelowFullScale() {
        let loud = sine(200, amplitude: 0.9)
        let out = run(AudioEffectsProfile(outputGainDb: 12), limiter: true, left: loud, right: loud)
        #expect(out.left.map(abs).max()! <= EffectsKernel.limiterCeiling + 1e-4)
        #expect(rms(out.left[8_000...]) > rms(loud[8_000...]))
        let unprotected = run(AudioEffectsProfile(outputGainDb: 12), limiter: false, left: loud, right: loud)
        #expect(unprotected.left.map(abs).max()! > 1)
    }

    @Test func compressionReducesDynamicRange() {
        let quiet = sine(500, amplitude: 0.02)
        let loud = sine(500, amplitude: 0.9)
        let profile = AudioEffectsProfile(compression: 1)
        let q = run(profile, left: quiet, right: quiet)
        let l = run(profile, left: loud, right: loud)
        let before = 20 * log10(rms(loud[20_000...]) / rms(quiet[20_000...]))
        let after = 20 * log10(rms(l.left[20_000...]) / rms(q.left[20_000...]))
        #expect(after < before - 6)
        #expect(l.left.allSatisfy { $0.isFinite })
        let curve = CompressorCurve(amount: 1)
        #expect(curve.thresholdDb == -24 && curve.ratio == 4)
        #expect(curve.gainDb(forLevelDb: -30) == 0)
        #expect(abs(curve.gainDb(forLevelDb: -4) - (-15)) < 1e-4)
    }

    @Test func parameterChangesAreRampedWithoutJumps() {
        let kernel = EffectsKernel()
        kernel.prepare(sampleRate: 44_100)
        kernel.setTarget(EffectsKernelParameter.values(profile: .neutral, bypassed: false, fullChain: true, trackGainDb: 0, limiter: false))
        var l = [Float](repeating: 0.5, count: 4_096)
        var r = l
        kernel.process(left: &l, right: &r)
        kernel.setTarget(EffectsKernelParameter.values(profile: .neutral, bypassed: false, fullChain: true, trackGainDb: -12, limiter: false))
        var l2 = [Float](repeating: 0.5, count: 88_200)
        var r2 = l2
        kernel.process(left: &l2, right: &r2)
        var largestStep: Float = abs(l2[0] - 0.5)
        for i in 1..<l2.count { largestStep = max(largestStep, abs(l2[i] - l2[i - 1])) }
        #expect(largestStep < 0.001)
        #expect(abs(l2[l2.count - 1] - 0.5 * pow(10, -12.0 / 20)) < 0.002)
    }

    @Test func parameterVectorReflectsTheProfile() {
        var profile = AudioEffectsProfile(equalizerEnabled: false, preampDb: 3, bassDb: 4, outputGainDb: 2)
        profile.bands[0] = 5
        var values = EffectsKernelParameter.values(profile: profile, bypassed: false, fullChain: true, trackGainDb: 99, limiter: true)
        #expect(values.count == EffectsKernelParameter.count)
        #expect(values[EffectsKernelParameter.active] == 1)
        #expect(values[EffectsKernelParameter.firstBand] == 0 && values[EffectsKernelParameter.preamp] == 0)
        #expect(values[EffectsKernelParameter.bass] == 4)
        #expect(values[EffectsKernelParameter.trackGain] == 24)
        #expect(values[EffectsKernelParameter.limiter] == 1)
        values = EffectsKernelParameter.values(profile: profile, bypassed: true, fullChain: false, trackGainDb: 0, limiter: false)
        #expect(values[EffectsKernelParameter.active] == 0 && values[EffectsKernelParameter.fullChain] == 0)
    }
}
