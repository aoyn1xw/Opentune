import Foundation
import Testing
@testable import OpenTuneCore

struct LoudnessNormalizationTests {
    @Test func loudTrackIsAttenuatedToTarget() {
        let gain = LoudnessGain.compute(
            settings: LoudnessSettings(targetLUFS: -14), track: LoudnessMeasurement(lufs: -8, peakDb: -0.1, source: .analysis),
            album: nil, pipelineCanBoost: true
        )
        #expect(abs(gain.gainDb - (-6)) < 1e-9)
        #expect(gain.basis == .track)
        #expect(!gain.limitedByPeak)
        #expect(abs(gain.linear - pow(10, -6.0 / 20)) < 1e-9)
    }

    @Test func boostNeverExceedsMeasuredHeadroom() {
        let gain = LoudnessGain.compute(
            settings: LoudnessSettings(targetLUFS: -14), track: LoudnessMeasurement(lufs: -22, peakDb: -3, source: .analysis),
            album: nil, pipelineCanBoost: true
        )
        #expect(abs(gain.gainDb - 3) < 1e-9)
        #expect(gain.limitedByPeak)
    }

    @Test func unknownPeakIsNotBoostedWhilePeakProtectionIsOn() {
        let quietStream = LoudnessMeasurement(streamLoudnessDb: -5)
        #expect(quietStream.lufs == -19)
        let protected = LoudnessGain.compute(settings: LoudnessSettings(), track: quietStream, album: nil, pipelineCanBoost: true)
        #expect(protected.gainDb == 0)
        #expect(protected.limitedByPeak)
        let open = LoudnessGain.compute(
            settings: LoudnessSettings(peakProtection: false), track: quietStream, album: nil, pipelineCanBoost: true
        )
        #expect(abs(open.gainDb - 5) < 1e-9)
    }

    @Test func plainPlayerNeverBoosts() {
        let gain = LoudnessGain.compute(
            settings: LoudnessSettings(peakProtection: false), track: LoudnessMeasurement(lufs: -25, peakDb: -12, source: .analysis),
            album: nil, pipelineCanBoost: false
        )
        #expect(gain.gainDb == 0)
        #expect(gain.limitedByPipeline)
    }

    @Test func legacyStreamBehaviourIsPreservedAtDefaultTarget() {
        let loud = LoudnessGain.compute(settings: LoudnessSettings(), track: LoudnessMeasurement(streamLoudnessDb: 4.5), album: nil, pipelineCanBoost: false)
        #expect(abs(loud.gainDb - (-4.5)) < 1e-9)
        let quiet = LoudnessGain.compute(settings: LoudnessSettings(), track: LoudnessMeasurement(streamLoudnessDb: -2), album: nil, pipelineCanBoost: false)
        #expect(quiet.gainDb == 0)
    }

    @Test func disabledOrUnmeasuredMeansUnityGain() {
        let off = LoudnessGain.compute(
            settings: LoudnessSettings(isEnabled: false), track: LoudnessMeasurement(lufs: -5, source: .analysis), album: nil, pipelineCanBoost: true
        )
        #expect(off == .none)
        let unknown = LoudnessGain.compute(settings: LoudnessSettings(), track: nil, album: nil, pipelineCanBoost: true)
        #expect(unknown.gainDb == 0)
        #expect(unknown.basis == .unmeasured)
    }

    @Test func albumModeUsesAlbumLoudnessAndFallsBackToTrack() {
        let track = LoudnessMeasurement(lufs: -18, peakDb: -6, source: .analysis)
        let album = AlbumLoudness(lufs: -10, peakDb: -0.2, trackCount: 9)
        let settings = LoudnessSettings(mode: .album, targetLUFS: -14)
        let withAlbum = LoudnessGain.compute(settings: settings, track: track, album: album, pipelineCanBoost: true)
        #expect(abs(withAlbum.gainDb - (-4)) < 1e-9)
        #expect(withAlbum.basis == .album)
        let fallback = LoudnessGain.compute(settings: settings, track: track, album: nil, pipelineCanBoost: true)
        #expect(abs(fallback.gainDb - 4) < 1e-9)
        #expect(fallback.basis == .track)
    }

    @Test func albumLoudnessNeedsEnoughMeasurements() {
        let a = LoudnessMeasurement(lufs: -10, peakDb: -1, source: .analysis)
        let b = LoudnessMeasurement(lufs: -10, peakDb: -0.5, source: .analysis)
        let c = LoudnessMeasurement(lufs: -10, peakDb: nil, source: .streamMetadata)
        #expect(AlbumLoudness.derive(from: [a, b]) == nil)
        let album = try! #require(AlbumLoudness.derive(from: [a, b, c]))
        #expect(abs(album.lufs - (-10)) < 1e-9)
        #expect(album.peakDb == nil)
        #expect(album.trackCount == 3)
        let mixed = try! #require(AlbumLoudness.derive(from: [a, b, LoudnessMeasurement(lufs: -20, peakDb: -3, source: .analysis)]))
        #expect(mixed.lufs > -12 && mixed.lufs < -10)
        #expect(mixed.peakDb == -0.5)
    }

    @Test func replayGainMapsToLoudness() {
        let measurement = LoudnessMeasurement(replayGain: ReplayGainInfo(gainDb: -7.5, peak: 0.5))
        #expect(measurement.lufs == -10.5)
        #expect(abs(try! #require(measurement.peakDb) - (-6.0206)) < 0.001)
        #expect(measurement.source == .replayGain)
        #expect(LoudnessMeasurement(replayGain: ReplayGainInfo(gainDb: 1, source: "iTunNORM")).source == .iTunNORM)
        let analysed = LoudnessMeasurement(lufs: -9, source: .analysis)
        #expect(LoudnessMeasurement.best([measurement, nil, analysed, LoudnessMeasurement(streamLoudnessDb: 0)]) == analysed)
    }

    @Test func albumReplayGainTagsAreParsed() {
        let tags = [("REPLAYGAIN_TRACK_GAIN", "-3.0 dB"), ("replaygain_album_gain", "-6.5 dB"), ("replaygain_album_peak", "0.98")]
        let album = try! #require(ReplayGain.albumInfo(fromTags: tags.map { (key: $0.0, value: $0.1) }))
        #expect(album.gainDb == -6.5)
        #expect(album.peak == 0.98)
        #expect(ReplayGain.info(fromTags: tags.map { (key: $0.0, value: $0.1) })?.gainDb == -3)
        #expect(ReplayGain.albumInfo(fromTags: [(key: "replaygain_track_gain", value: "1 dB")]) == nil)
    }

    @Test func settingsClampAndDecodeAdditively() throws {
        #expect(LoudnessSettings(targetLUFS: -40).targetLUFS == -23)
        #expect(LoudnessSettings(targetLUFS: 0).targetLUFS == -11)
        let decoded = try JSONDecoder().decode(LoudnessSettings.self, from: #"{"isEnabled":false}"#.data(using: .utf8)!)
        #expect(!decoded.isEnabled)
        #expect(decoded.mode == .track)
        #expect(decoded.targetLUFS == -14)
        #expect(decoded.peakProtection)
    }
}
