import Foundation
import Testing
@testable import OpenTuneCore

struct AudioAnalysisTests {
    private static func sine(frequency: Double, amplitude: Float, seconds: Double, sampleRate: Double) -> [Float] {
        (0..<Int(seconds * sampleRate)).map { amplitude * Float(sin(2 * Double.pi * frequency * Double($0) / sampleRate)) }
    }

    private static func clickTrack(bpm: Double, seconds: Double, sampleRate: Double, offset: Double = 0.25) -> [Float] {
        var samples = [Float](repeating: 0, count: Int(seconds * sampleRate))
        let period = 60 / bpm
        var beat = offset
        while beat < seconds - 0.1 {
            let start = Int(beat * sampleRate)
            for i in 0..<Int(0.03 * sampleRate) where start + i < samples.count {
                let t = Double(i) / sampleRate
                samples[start + i] = Float(0.9 * exp(-t * 90) * sin(2 * Double.pi * 90 * t))
                    + Float(0.3 * exp(-t * 200) * sin(2 * Double.pi * 3_000 * t))
            }
            beat += period
        }
        return samples
    }

    @Test func stereoSineAtMinus20dBFSMeasuresMinus20LUFS() {
        let rate = 48_000.0
        let tone = Self.sine(frequency: 997, amplitude: 0.1, seconds: 6, sampleRate: rate)
        var meter = LoudnessMeter(sampleRate: rate, channels: 2)
        meter.append(left: tone, right: tone)
        let loudness = try! #require(meter.integratedLoudness)
        #expect(abs(loudness - (-20.0)) < 0.15)
        #expect(abs(try! #require(meter.peakDb) - (-20.0)) < 0.05)
    }

    @Test func fullScaleSineInOneChannelMeasuresMinus3LUFS() {
        let rate = 44_100.0
        let tone = Self.sine(frequency: 997, amplitude: 1, seconds: 5, sampleRate: rate)
        var meter = LoudnessMeter(sampleRate: rate, channels: 1)
        for chunk in stride(from: 0, to: tone.count, by: 4_096) {
            meter.append(left: Array(tone[chunk..<min(tone.count, chunk + 4_096)]))
        }
        #expect(abs(try! #require(meter.integratedLoudness) - (-3.01)) < 0.15)
    }

    @Test func gatingIgnoresSilence() {
        let rate = 48_000.0
        let tone = Self.sine(frequency: 997, amplitude: 0.1, seconds: 5, sampleRate: rate)
        let silence = [Float](repeating: 0, count: Int(rate * 10))
        var meter = LoudnessMeter(sampleRate: rate, channels: 2)
        meter.append(left: tone + silence, right: tone + silence)
        #expect(abs(try! #require(meter.integratedLoudness) - (-20.0)) < 0.3)
    }

    @Test func silenceHasNoLoudness() {
        var meter = LoudnessMeter(sampleRate: 44_100, channels: 2)
        let silence = [Float](repeating: 0, count: 44_100 * 2)
        meter.append(left: silence, right: silence)
        #expect(meter.integratedLoudness == nil)
        #expect(meter.peakDb == nil)
    }

    @Test(arguments: [90.0, 120.0, 140.0])
    func clickTrackTempoIsRecovered(bpm: Double) {
        let rate = 22_050.0
        let samples = Self.clickTrack(bpm: bpm, seconds: 30, sampleRate: rate)
        var accumulator = AudioAnalysisAccumulator(sampleRate: rate, channels: 1, expectedFrames: samples.count)
        accumulator.append(left: samples)
        let analysis = try! #require(accumulator.finish(videoId: "click"))
        let tempo = try! #require(analysis.tempoBPM)
        #expect(abs(tempo - bpm) < 2)
        #expect(abs(analysis.durationSeconds - 30) < 0.01)
        let period = 60 / bpm
        let interior = analysis.beatTimes.filter { $0 > 2 && $0 < 28 }
        #expect(interior.count >= Int(26 / period) - 2)
        for beat in interior {
            let phase = (beat - 0.25).truncatingRemainder(dividingBy: period)
            #expect(min(phase, period - phase) < 0.06)
        }
    }

    @Test func noiseFreeSilenceHasNoTempo() {
        var accumulator = AudioAnalysisAccumulator(sampleRate: 22_050, channels: 1, expectedFrames: 22_050 * 12)
        accumulator.append(left: [Float](repeating: 0, count: 22_050 * 12))
        let analysis = try! #require(accumulator.finish(videoId: "silence"))
        #expect(analysis.tempoBPM == nil)
        #expect(analysis.beatTimes.isEmpty)
        #expect(analysis.energy == 0)
        #expect(analysis.integratedLoudnessLUFS == nil)
    }

    @Test func waveformEnvelopeFollowsAmplitude() {
        let rate = 16_000.0
        let quiet = Self.sine(frequency: 440, amplitude: 0.2, seconds: 5, sampleRate: rate)
        let silent = [Float](repeating: 0, count: Int(rate * 2))
        let loud = Self.sine(frequency: 440, amplitude: 0.8, seconds: 5, sampleRate: rate)
        let samples = silent + quiet + loud + silent
        var accumulator = AudioAnalysisAccumulator(sampleRate: rate, channels: 2, expectedFrames: samples.count)
        accumulator.append(left: samples, right: samples)
        let analysis = try! #require(accumulator.finish(videoId: "shape"))
        #expect(analysis.waveform.count == TrackAudioAnalysis.waveformBuckets)
        #expect(analysis.waveform.allSatisfy { $0 >= 0 && $0 <= 1 })
        #expect(abs(analysis.level(at: 4.5) - 0.2) < 0.02)
        #expect(abs(analysis.level(at: 9.5) - 0.8) < 0.02)
        #expect(analysis.level(at: 1) < 0.01)
        #expect(abs(analysis.leadingSilence - 2) < 0.1)
        #expect(abs(analysis.trailingSilence - 2) < 0.1)
        #expect(abs(try! #require(analysis.peakDb) - 20 * log10(0.8)) < 0.1)
        let ratio = try! #require(analysis.relativeEnergy(from: 2.5, to: 6.5))
        #expect(ratio < 0.6)
        #expect(analysis.waveformSlice(from: 7.5, to: 11.5, buckets: 8).allSatisfy { abs($0 - 0.8) < 0.02 })
    }

    @Test func envelopeResamplesShortAndLongInputs() {
        #expect(AudioAnalysisAccumulator.envelope([0.5, 1], buckets: 4) == [0.5, 0.5, 1, 1])
        #expect(AudioAnalysisAccumulator.envelope([0.1, 0.9, 0.2, 0.4], buckets: 2) == [0.9, 0.4])
        #expect(AudioAnalysisAccumulator.envelope([], buckets: 4).isEmpty)
    }

    @Test func nearestBeatRespectsTolerance() {
        let analysis = TrackAudioAnalysis(videoId: "a", durationSeconds: 10, tempoBPM: 120, beatTimes: [0.5, 1, 1.5, 2])
        #expect(analysis.nearestBeat(to: 1.2, within: 0.25) == 1)
        #expect(analysis.nearestBeat(to: 1.3, within: 0.25) == 1.5)
        #expect(analysis.nearestBeat(to: 5, within: 0.25) == nil)
    }

    @Test func storePersistsAndNeverAnalyses() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("analysis-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AudioAnalysisStore(directory: directory)
        #expect(await store.cached("missing") == nil)
        let analysis = TrackAudioAnalysis(
            videoId: "abc/def", durationSeconds: 200, tempoBPM: 128, beatTimes: [1, 2], energy: 0.6,
            integratedLoudnessLUFS: -9.5, peakDb: -0.4, waveform: [0.1, 0.9]
        )
        await store.store(analysis, albumKey: "album")
        await store.flush()
        let reopened = AudioAnalysisStore(directory: directory)
        let loaded = await reopened.cached("abc/def")
        #expect(loaded?.tempoBPM == 128)
        #expect(loaded?.waveform == [0.1, 0.9])
        #expect(await reopened.loudness(for: "abc/def") == LoudnessMeasurement(lufs: -9.5, peakDb: -0.4, source: .analysis))
        #expect(await reopened.albumLoudness("album") == nil)
        await reopened.recordLoudness(LoudnessMeasurement(streamLoudnessDb: 3), for: "abc/def", albumKey: "album")
        #expect(await reopened.loudness(for: "abc/def")?.source == .analysis)
        await reopened.recordLoudness(LoudnessMeasurement(lufs: -10, peakDb: -1, source: .analysis), for: "b", albumKey: "album")
        await reopened.recordLoudness(LoudnessMeasurement(lufs: -11, peakDb: -2, source: .analysis), for: "c", albumKey: "album")
        let album = await reopened.albumLoudness("album")
        #expect(album?.trackCount == 3)
        #expect(album?.peakDb == -0.4)
        let metrics = await reopened.cacheMetrics()
        #expect(metrics.diskEntries >= 1)
        await reopened.clearCache()
        #expect(await reopened.cached("abc/def") == nil)
        #expect(await reopened.loudness(for: "abc/def") == nil)
    }

    @Test func analysisDecodesAdditively() throws {
        let json = #"{"videoId":"x"}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(TrackAudioAnalysis.self, from: json)
        #expect(decoded.videoId == "x")
        #expect(decoded.beatTimes.isEmpty)
        #expect(decoded.waveform.isEmpty)
    }
}
