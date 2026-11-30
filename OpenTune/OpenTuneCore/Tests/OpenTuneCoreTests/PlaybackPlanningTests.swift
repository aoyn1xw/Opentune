import XCTest
@testable import OpenTuneCore

final class CrossfadePlannerTests: XCTestCase {
    private func input(
        duration: Double = 200, position: Double = 195, crossfade: Double = 6,
        index: Int = 0, count: Int = 3, repeatMode: RepeatMode = .off,
        engine: Bool = false, sleepAtEnd: Bool = false, sleepRemaining: Double? = nil,
        already: Bool = false, playing: Bool = true
    ) -> CrossfadePlanner.Input {
        CrossfadePlanner.Input(
            crossfadeDuration: crossfade, pipelineSupportsCrossfade: !engine, repeatMode: repeatMode,
            sleepAtSongEnd: sleepAtEnd, sleepTimerRemaining: sleepRemaining, alreadyCrossfading: already,
            isPlaying: playing, duration: duration, position: position, index: index, queueCount: count
        )
    }

    func testStartsWithinWindowIntoNextSong() {
        XCTAssertEqual(CrossfadePlanner.plan(input()), .init(targetIndex: 1, fadeSeconds: 5))
        XCTAssertEqual(CrossfadePlanner.plan(input(position: 194)), .init(targetIndex: 1, fadeSeconds: 6))
    }

    func testDoesNotStartBeforeWindow() {
        XCTAssertNil(CrossfadePlanner.plan(input(position: 190)))
    }

    func testFadeLengthHasMinimum() {
        XCTAssertEqual(CrossfadePlanner.plan(input(position: 199.9))?.fadeSeconds, CrossfadePlanner.minimumFade)
    }

    func testOffWhenDisabledOrBlocked() {
        XCTAssertNil(CrossfadePlanner.plan(input(crossfade: 0)))
        XCTAssertNil(CrossfadePlanner.plan(input(engine: true)))
        XCTAssertNil(CrossfadePlanner.plan(input(repeatMode: .one)))
        XCTAssertNil(CrossfadePlanner.plan(input(sleepAtEnd: true)))
        XCTAssertNil(CrossfadePlanner.plan(input(already: true)))
        XCTAssertNil(CrossfadePlanner.plan(input(playing: false)))
        XCTAssertNil(CrossfadePlanner.plan(input(position: 200)))
    }

    func testShortSongsDoNotCrossfade() {
        XCTAssertNil(CrossfadePlanner.plan(input(duration: 7, position: 3)))
    }

    func testEndOfQueue() {
        XCTAssertNil(CrossfadePlanner.plan(input(index: 2, count: 3)))
        XCTAssertEqual(CrossfadePlanner.plan(input(index: 2, count: 3, repeatMode: .all))?.targetIndex, 0)
        XCTAssertNil(CrossfadePlanner.plan(input(index: 0, count: 1, repeatMode: .all)), "no fading a song into itself")
    }

    func testInvalidIndexIsSafe() {
        XCTAssertNil(CrossfadePlanner.plan(input(index: 5, count: 3)))
        XCTAssertNil(CrossfadePlanner.plan(input(index: 0, count: 0)))
        XCTAssertNil(CrossfadePlanner.plan(input(duration: .nan)))
    }

    func testSleepTimerEndingBeforeSongEndBlocks() {
        XCTAssertNil(CrossfadePlanner.plan(input(sleepRemaining: 3)))
        XCTAssertNotNil(CrossfadePlanner.plan(input(sleepRemaining: 60)))
    }
}

final class CrossfadeCurveTests: XCTestCase {
    func testEndpoints() {
        for curve in CrossfadeCurve.allCases {
            XCTAssertEqual(curve.fadeIn(0), 0, accuracy: 1e-9, "\(curve)")
            XCTAssertEqual(curve.fadeIn(1), 1, accuracy: 1e-9, "\(curve)")
            XCTAssertEqual(curve.fadeOut(0), 1, accuracy: 1e-9, "\(curve)")
            XCTAssertEqual(curve.fadeOut(1), 0, accuracy: 1e-9, "\(curve)")
            XCTAssertEqual(curve.fadeIn(-1), 0, accuracy: 1e-9)
            XCTAssertEqual(curve.fadeIn(2), 1, accuracy: 1e-9)
        }
    }

    func testMonotonic() {
        for curve in CrossfadeCurve.allCases {
            var lastIn = -1.0, lastOut = 2.0
            for i in 0...100 {
                let t = Double(i) / 100
                XCTAssertGreaterThanOrEqual(curve.fadeIn(t), lastIn)
                XCTAssertLessThanOrEqual(curve.fadeOut(t), lastOut)
                lastIn = curve.fadeIn(t)
                lastOut = curve.fadeOut(t)
            }
        }
    }

    func testShapes() {
        XCTAssertEqual(CrossfadeCurve.linear.fadeIn(0.25), 0.25, accuracy: 1e-9)
        // Equal power keeps in² + out² = 1 throughout.
        for i in 0...20 {
            let t = Double(i) / 20
            let c = CrossfadeCurve.equalPower
            XCTAssertEqual(c.fadeIn(t) * c.fadeIn(t) + c.fadeOut(t) * c.fadeOut(t), 1, accuracy: 1e-9)
        }
        XCTAssertEqual(CrossfadeCurve.equalPower.fadeIn(0.5), sqrt(0.5), accuracy: 1e-9)
        // S-curve: slow start, symmetric about the middle.
        XCTAssertLessThan(CrossfadeCurve.sCurve.fadeIn(0.1), CrossfadeCurve.linear.fadeIn(0.1))
        XCTAssertEqual(CrossfadeCurve.sCurve.fadeIn(0.5), 0.5, accuracy: 1e-9)
        XCTAssertEqual(CrossfadeCurve.sCurve.fadeIn(0.3) + CrossfadeCurve.sCurve.fadeOut(0.3), 1, accuracy: 1e-9)
    }

    func testRawValuesArePersistable() {
        for curve in CrossfadeCurve.allCases {
            XCTAssertEqual(CrossfadeCurve(rawValue: curve.rawValue), curve)
            XCTAssertFalse(curve.title.isEmpty)
        }
    }
}

final class GaplessPlannerTests: XCTestCase {
    private func target(
        enabled: Bool = true, crossfade: Double = 0, repeatMode: RepeatMode = .off, sleepAtEnd: Bool = false,
        local: Set<Int> = [0, 1, 2], index: Int = 0, count: Int = 3, duration: Double = 200, position: Double = 195
    ) -> Int? {
        GaplessPlanner.targetIndex(
            enabled: enabled, crossfadeDuration: crossfade, repeatMode: repeatMode, sleepAtSongEnd: sleepAtEnd,
            currentIsLocal: local.contains(index), nextIsLocal: { local.contains($0) },
            index: index, queueCount: count, duration: duration, position: position
        )
    }

    func testQueuesNextLocalNearEnd() {
        XCTAssertEqual(target(), 1)
        XCTAssertNil(target(position: 100), "too early")
    }

    func testBlockedCases() {
        XCTAssertNil(target(enabled: false))
        XCTAssertNil(target(crossfade: 4))
        XCTAssertNil(target(repeatMode: .one))
        XCTAssertNil(target(sleepAtEnd: true))
        XCTAssertNil(target(local: [0]), "next is a stream")
        XCTAssertNil(target(local: [1]), "current is a stream")
        XCTAssertNil(target(index: 2), "end of queue")
        XCTAssertNil(target(index: 4), "invalid index")
        XCTAssertNil(target(duration: 0))
    }

    func testRepeatAllWraps() {
        XCTAssertEqual(target(repeatMode: .all, index: 2), 0)
        XCTAssertNil(target(repeatMode: .all, local: [0], index: 0, count: 1))
    }
}

final class ReplayGainTests: XCTestCase {
    func testParseGain() {
        XCTAssertEqual(ReplayGain.parseGain("-6.53 dB"), -6.53)
        XCTAssertEqual(ReplayGain.parseGain("+2.10 dB"), 2.1)
        XCTAssertEqual(ReplayGain.parseGain("  -0.5dB "), -0.5)
        XCTAssertEqual(ReplayGain.parseGain("-6,53 dB"), -6.53)
        XCTAssertEqual(ReplayGain.parseGain("3"), 3)
        XCTAssertEqual(ReplayGain.parseGain("-6.53 DB"), -6.53)
        XCTAssertNil(ReplayGain.parseGain("loud"))
        XCTAssertNil(ReplayGain.parseGain(""))
        XCTAssertNil(ReplayGain.parseGain("nan dB"))
        XCTAssertNil(ReplayGain.parseGain("-500 dB"))
    }

    func testParsePeak() {
        XCTAssertEqual(ReplayGain.parsePeak("0.988"), 0.988)
        XCTAssertEqual(ReplayGain.parsePeak(" 1.023456 "), 1.023456)
        XCTAssertNil(ReplayGain.parsePeak("0"))
        XCTAssertNil(ReplayGain.parsePeak("-1"))
        XCTAssertNil(ReplayGain.parsePeak("peak"))
    }

    func testParseITunNORM() throws {
        // 0x3E8 = 1000 → 0 dB; 0x2710 = 10000 → -10 dB.
        XCTAssertEqual(try XCTUnwrap(ReplayGain.parseITunNORM(" 000003E8 000003E8 00000000 00000000 00000000 00000000 00007FFF 00007FFF 00000000 00000000")), 0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(ReplayGain.parseITunNORM(" 00002710 000003E8 0 0 0 0 0 0 0 0")), -10, accuracy: 1e-9)
        XCTAssertNil(ReplayGain.parseITunNORM("garbage"))
        XCTAssertNil(ReplayGain.parseITunNORM("00000000 00000000"))
    }

    func testInfoFromTagsAcrossFormats() throws {
        let id3 = ReplayGain.info(fromTags: [("TXXX", "x"), ("REPLAYGAIN_TRACK_GAIN", "-6.53 dB"), ("REPLAYGAIN_TRACK_PEAK", "0.988")])
        XCTAssertEqual(id3, ReplayGainInfo(gainDb: -6.53, peak: 0.988, source: "ReplayGain"))

        let itunes = ReplayGain.info(fromTags: [("itlk/com.apple.iTunes:replaygain_track_gain", "-3.00 dB")])
        XCTAssertEqual(itunes?.gainDb, -3)
        XCTAssertNil(itunes?.peak)

        let freeform = ReplayGain.info(fromTags: [("----:com.apple.iTunes:replaygain_track_gain", "+1.5 dB")])
        XCTAssertEqual(freeform?.gainDb, 1.5)

        let norm = try XCTUnwrap(ReplayGain.info(fromTags: [("itlk/com.apple.iTunes:iTunNORM", " 00002710 00002710 0 0 0 0 0 0 0 0")]))
        XCTAssertEqual(norm.source, "iTunNORM")
        XCTAssertEqual(norm.gainDb, -10, accuracy: 1e-9)

        let both = ReplayGain.info(fromTags: [("iTunNORM", " 00002710 00002710"), ("replaygain_track_gain", "-2 dB")])
        XCTAssertEqual(both?.source, "ReplayGain")
        XCTAssertEqual(both?.gainDb, -2)

        XCTAssertNil(ReplayGain.info(fromTags: [("title", "Song"), ("replaygain_album_gain", "-4 dB")]))
    }

    func testLinearFactorClamping() {
        // A cut is a plain conversion.
        XCTAssertEqual(ReplayGainInfo(gainDb: -6).linearFactor(allowBoost: false), pow(10, -6.0 / 20), accuracy: 1e-9)
        // Boost without the engine: never above 1.
        XCTAssertEqual(ReplayGainInfo(gainDb: 6, peak: 0.25).linearFactor(allowBoost: false), 1, accuracy: 1e-9)
        // Boost on the engine: limited by the peak.
        XCTAssertEqual(ReplayGainInfo(gainDb: 12, peak: 0.5).linearFactor(allowBoost: true), 2, accuracy: 1e-9)
        XCTAssertEqual(ReplayGainInfo(gainDb: 3, peak: 0.25).linearFactor(allowBoost: true), pow(10, 3.0 / 20), accuracy: 1e-9)
        // Boost with unknown peak: not allowed.
        XCTAssertEqual(ReplayGainInfo(gainDb: 3).linearFactor(allowBoost: true), 1, accuracy: 1e-9)
        // A peak above full scale pulls even a cut down further.
        XCTAssertEqual(ReplayGainInfo(gainDb: -1, peak: 1.5).linearFactor(allowBoost: false), 1 / 1.5, accuracy: 1e-9)
    }
}

final class SleepFadeTests: XCTestCase {
    func testNormalized() {
        XCTAssertEqual(SleepFade.normalized(nil), 10)
        XCTAssertEqual(SleepFade.normalized(0), 0)
        XCTAssertEqual(SleepFade.normalized(30), 30)
        XCTAssertEqual(SleepFade.normalized(60), 60)
        XCTAssertEqual(SleepFade.normalized(17), 10)
    }

    func testFactor() {
        XCTAssertEqual(SleepFade.factor(remaining: 5, fadeSeconds: 10), 0.5, accuracy: 1e-9)
        XCTAssertEqual(SleepFade.factor(remaining: 50, fadeSeconds: 30), 1, accuracy: 1e-9)
        XCTAssertEqual(SleepFade.factor(remaining: -1, fadeSeconds: 30), 0, accuracy: 1e-9)
        XCTAssertEqual(SleepFade.factor(remaining: 5, fadeSeconds: 0), 1, accuracy: 1e-9)
    }
}
