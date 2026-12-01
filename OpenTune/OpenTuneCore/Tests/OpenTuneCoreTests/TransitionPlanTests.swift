import Foundation
import Testing
@testable import OpenTuneCore

struct TransitionPlanTests {
    private func analysis(
        duration: Double, bpm: Double? = nil, beatOffset: Double = 0, leading: Double = 0, trailing: Double = 0, quietTail: Double = 0
    ) -> TrackAudioAnalysis {
        let buckets = TrackAudioAnalysis.waveformBuckets
        let waveform = (0..<buckets).map { i -> Float in
            let t = (Double(i) + 0.5) / Double(buckets) * duration
            if t < leading || t > duration - trailing { return 0 }
            if t > duration - trailing - quietTail { return 0.05 }
            return 0.7
        }
        var beats: [Double] = []
        if let bpm {
            var t = beatOffset
            while t < duration { beats.append(t); t += 60 / bpm }
        }
        return TrackAudioAnalysis(videoId: "t", durationSeconds: duration, tempoBPM: bpm, beatTimes: beats, energy: 0.5, waveform: waveform)
    }

    @Test func legacySettingsMigrateIntoTheDefaultProfile() {
        let profile = TransitionProfile.migrated(crossfadeDuration: 7, curve: .sCurve, gapless: false)
        #expect(profile.crossfadeDuration == 7)
        #expect(profile.overlapSeconds == 7)
        #expect(profile.fadeInCurve == .sCurve && profile.fadeOutCurve == .sCurve)
        #expect(!profile.gapless)
        let untouched = TransitionProfile.migrated(crossfadeDuration: nil, curve: nil, gapless: nil)
        #expect(untouched == .standard)
        #expect(!untouched.crossfades && untouched.gapless)
    }

    @Test func profileClampsAndDecodesAdditively() throws {
        let wild = TransitionProfile(crossfadeDuration: 40, overlapSeconds: 99, outgoingEndOffset: -3, incomingStartOffset: 80, transitionVolume: 0.1)
        #expect(wild.crossfadeDuration == 12)
        #expect(wild.overlapSeconds == 12)
        #expect(wild.outgoingEndOffset == 0)
        #expect(wild.incomingStartOffset == 15)
        #expect(wild.transitionVolume == 0.5)
        let old = try JSONDecoder().decode(TransitionProfile.self, from: #"{"crossfadeDuration":5}"#.data(using: .utf8)!)
        #expect(old.overlapSeconds == 5)
        #expect(old.gapless)
        #expect(old.fadeInCurve == .equalPower)
        let library = try JSONDecoder().decode(TransitionLibrary.self, from: "{}".data(using: .utf8)!)
        #expect(library.overrides.isEmpty)
        #expect(library.allPresets.count == TransitionPreset.builtIn.count)
    }

    @Test func plainCrossfadeEndsAtTheEndOfTheSong() {
        let plan = try! #require(TransitionPlanner.plan(
            profile: TransitionProfile(crossfadeDuration: 6), outgoing: .init(duration: 200), incoming: .init(duration: 180)
        ))
        #expect(plan.outgoingFadeStart == 194)
        #expect(plan.outgoingEnd == 200)
        #expect(plan.overlap == 6)
        #expect(plan.incomingEntryDelay == 0)
        #expect(plan.totalDuration == 6)
        #expect(plan.incomingStart == 0)
        #expect(plan.incomingPositionAtHandover == 6)
        #expect(plan.adjustments.isEmpty)
    }

    @Test func noCrossfadeMeansNoPlan() {
        #expect(TransitionPlanner.plan(profile: .standard, outgoing: .init(duration: 200), incoming: .init(duration: 200)) == nil)
        #expect(TransitionPlanner.plan(profile: TransitionProfile(crossfadeDuration: 6), outgoing: .init(duration: 0), incoming: .init(duration: 200)) == nil)
        #expect(TransitionPlanner.plan(profile: TransitionProfile(crossfadeDuration: 6), outgoing: .init(duration: 0.6), incoming: .init(duration: 200)) == nil)
    }

    @Test func startAndEndPointsAndPartialOverlap() {
        let profile = TransitionProfile(crossfadeDuration: 8, overlapSeconds: 2, outgoingEndOffset: 5, incomingStartOffset: 3)
        let plan = try! #require(TransitionPlanner.plan(profile: profile, outgoing: .init(duration: 100), incoming: .init(duration: 100)))
        #expect(plan.outgoingEnd == 95)
        #expect(plan.outgoingFadeStart == 87)
        #expect(plan.overlap == 2)
        #expect(plan.incomingEntryDelay == 6)
        #expect(plan.totalDuration == 14)
        #expect(plan.incomingStart == 3)
        #expect(plan.incomingPositionAtHandover == 5)
        #expect(plan.incomingResume == 11)
        #expect(plan.incomingGain(at: 5.9) == 0)
        #expect(plan.incomingGain(at: 14) == 1)
        #expect(plan.outgoingGain(at: 0) == 1)
        #expect(plan.outgoingGain(at: 8) == 0)
    }

    @Test func fadeIsShortenedForShortSongs() {
        let plan = try! #require(TransitionPlanner.plan(
            profile: TransitionProfile(crossfadeDuration: 12), outgoing: .init(duration: 10), incoming: .init(duration: 300)
        ))
        #expect(plan.fadeDuration == 5)
        #expect(plan.adjustments.contains(.shortenedForTrackLength))
    }

    @Test func curvesAreAppliedSeparatelyAndVolumeDips() {
        let profile = TransitionProfile(crossfadeDuration: 4, fadeOutCurve: .linear, fadeInCurve: .equalPower, transitionVolume: 0.5)
        let plan = try! #require(TransitionPlanner.plan(profile: profile, outgoing: .init(duration: 60), incoming: .init(duration: 60)))
        #expect(abs(plan.outgoingGain(at: 2) - 0.5 * 0.5) < 1e-9)
        #expect(abs(plan.incomingGain(at: 2) - sin(Double.pi / 4) * 0.5) < 1e-9)
        #expect(abs(plan.outgoingGain(at: 0.0001) - 1) < 0.001)
        #expect(abs(plan.incomingGain(at: 3.9999) - 1) < 0.001)
        let flat = try! #require(TransitionPlanner.plan(
            profile: TransitionProfile(crossfadeDuration: 4), outgoing: .init(duration: 60), incoming: .init(duration: 60)
        ))
        for step in 0...40 {
            let t = Double(step) / 10
            let power = pow(flat.outgoingGain(at: t), 2) + pow(flat.incomingGain(at: t), 2)
            if t > 0, t < 4 { #expect(abs(power - 1) < 1e-9) }
        }
    }

    @Test func automaticSkipsSilenceAndShortensQuietEndings() {
        let profile = TransitionProfile(crossfadeDuration: 8, automatic: true)
        let outgoing = analysis(duration: 200, trailing: 4, quietTail: 12)
        let incoming = analysis(duration: 180, leading: 2.5)
        let plan = try! #require(TransitionPlanner.plan(
            profile: profile, outgoing: .init(duration: 200, analysis: outgoing), incoming: .init(duration: 180, analysis: incoming)
        ))
        #expect(plan.adjustments.contains(.skippedTrailingSilence))
        #expect(plan.adjustments.contains(.skippedLeadingSilence))
        #expect(plan.adjustments.contains(.shortenedForQuietEnding))
        #expect(abs(plan.outgoingEnd - 196) < 0.6)
        #expect(abs(plan.incomingStart - 2.5) < 0.5)
        #expect(abs(plan.fadeDuration - 4.8) < 1e-9)

        let manual = try! #require(TransitionPlanner.plan(
            profile: TransitionProfile(crossfadeDuration: 8), outgoing: .init(duration: 200, analysis: outgoing),
            incoming: .init(duration: 180, analysis: incoming)
        ))
        #expect(manual.adjustments.isEmpty)
        #expect(manual.outgoingEnd == 200)
    }

    @Test func automaticAlignsTheEntryToABeat() {
        let profile = TransitionProfile(crossfadeDuration: 6, automatic: true)
        let outgoing = analysis(duration: 200.2, bpm: 120, beatOffset: 0.1)
        let incoming = analysis(duration: 180, bpm: 121, beatOffset: 0.3)
        let plan = try! #require(TransitionPlanner.plan(
            profile: profile, outgoing: .init(duration: 200.2, analysis: outgoing), incoming: .init(duration: 180, analysis: incoming)
        ))
        #expect(plan.adjustments.contains(.beatMatched))
        let entry = plan.outgoingEnd - plan.overlap
        let phase = (entry - 0.1).truncatingRemainder(dividingBy: 0.5)
        #expect(min(phase, 0.5 - phase) < 1e-6)
        #expect(plan.outgoingEnd <= 200.2)
        #expect(abs(plan.incomingStart - 0.3) < 1e-9)

        let mismatched = analysis(duration: 180, bpm: 95, beatOffset: 0.3)
        let aligned = try! #require(TransitionPlanner.plan(
            profile: profile, outgoing: .init(duration: 200.2, analysis: outgoing), incoming: .init(duration: 180, analysis: mismatched)
        ))
        #expect(aligned.adjustments.contains(.beatAligned))
        #expect(!aligned.adjustments.contains(.beatMatched))
        #expect(aligned.incomingStart == 0)
    }

    @Test func tempoCompatibilityAllowsHalfAndDoubleTime() {
        #expect(TransitionPlanner.temposCompatible(120, 124))
        #expect(TransitionPlanner.temposCompatible(70, 140))
        #expect(TransitionPlanner.temposCompatible(140, 70))
        #expect(!TransitionPlanner.temposCompatible(120, 100))
        #expect(!TransitionPlanner.temposCompatible(nil, 100))
    }

    @Test func overridesWinOverTheDefaultProfile() {
        var library = TransitionLibrary()
        let custom = TransitionProfile(crossfadeDuration: 3)
        library.overrides[TransitionProfile.pairKey(outgoing: "a", incoming: "b")] = custom
        #expect(library.profile(outgoing: "a", incoming: "b", default: .standard) == custom)
        #expect(library.profile(outgoing: "b", incoming: "a", default: .standard) == .standard)
    }

    @Test func leadTimeCoversFadeOffsetAndPreroll() {
        #expect(TransitionPlanner.leadTime(profile: .standard, preroll: 3) == 0)
        #expect(TransitionPlanner.leadTime(profile: TransitionProfile(crossfadeDuration: 6, outgoingEndOffset: 2), preroll: 3) == 11)
        #expect(TransitionPlanner.leadTime(profile: TransitionProfile(crossfadeDuration: 6, automatic: true), preroll: 3) == 29)
    }

    @Test func legacyCrossfadePlannerStillPlans() {
        let input = CrossfadePlanner.Input(
            crossfadeDuration: 6, pipelineSupportsCrossfade: true, repeatMode: .off, sleepAtSongEnd: false,
            alreadyCrossfading: false, isPlaying: true, duration: 200, position: 195, index: 0, queueCount: 2
        )
        #expect(CrossfadePlanner.plan(input)?.targetIndex == 1)
    }
}
