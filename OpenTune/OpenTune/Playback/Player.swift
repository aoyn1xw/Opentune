import AVFoundation
import Combine
import MediaPlayer
import OpenTuneCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/**
 * The playhead and track length, split from `Player` so the four-times-a-second
 * position updates only invalidate views that actually draw progress.
 */
@MainActor
final class PlaybackProgress: ObservableObject {
    @Published var position: Double = 0
    @Published var duration: Double = 0

    var fraction: Double {
        guard duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }
}

/** Re-renders only its content when playback progress changes. */
struct ProgressReader<Content: View>: View {
    @EnvironmentObject private var progress: PlaybackProgress
    @ViewBuilder let content: (PlaybackProgress) -> Content

    var body: some View { content(progress) }
}

/**
 * Which song is current and whether it is playing — all a song row draws
 * from the player. Split from `Player` like `PlaybackProgress`, so the rows
 * of a long list redraw only when one of these two changes, not on every
 * publish of the player's ~40 other properties.
 */
@MainActor
final class NowPlayingStatus: ObservableObject {
    @Published fileprivate(set) var currentId: String?
    @Published fileprivate(set) var isPlaying = false
}

private struct PlayerHandleKey: EnvironmentKey {
    static let defaultValue: Player? = nil
}

extension EnvironmentValues {
    /** The player as a plain reference; set once at the app root. See `PlayerHandle`. */
    var playerHandle: Player? {
        get { self[PlayerHandleKey.self] }
        set { self[PlayerHandleKey.self] = newValue }
    }
}

/**
 * The player, for views that only command it (play, queue, skip) and never
 * draw its state. Unlike `@EnvironmentObject`, reading it does not subscribe
 * the view: a screen full of shelves or a long list is not re-evaluated each
 * time the player publishes. Views that draw player state keep
 * `@EnvironmentObject`, or observe `NowPlayingStatus` / `PlaybackProgress`.
 */
@MainActor
@propertyWrapper
struct PlayerHandle: DynamicProperty {
    @Environment(\.playerHandle) private var player

    var wrappedValue: Player {
        // The bridge holds the same player: it covers content hosted outside
        // the SwiftUI environment (menus, previews) instead of trapping there.
        guard let player = player ?? AppPlaybackBridge.shared.player else {
            preconditionFailure("No Player in the environment: set .environment(\\.playerHandle, player) at the root.")
        }
        return player
    }
}

/** Live audio pipeline diagnostics for the currently loaded track. */
struct AudioDiagnostics: Sendable {
    var codec: String?
    var bitrateKbps: Int?
    var isHLS: Bool
    var isOffline: Bool
    var outputRoute: String
    var isEqualizerActive: Bool
    var isCrossfadeActive: Bool
    var loudnessDb: Double?
    /** The file's ReplayGain (or iTunNORM) track gain, when it is being applied. */
    var replayGainDb: Double?
    /** The file's tagged track peak, when present and the gain is being applied. */
    var replayGainPeak: Double?
    /** Where the applied gain came from ("ReplayGain" or "iTunNORM"). */
    var replayGainSource: String?
    /** The next song is scheduled on the audio engine to follow without a gap. */
    var isGaplessQueued: Bool

    init(
        codec: String? = nil,
        bitrateKbps: Int? = nil,
        isHLS: Bool = false,
        isOffline: Bool = false,
        outputRoute: String = "Speaker",
        isEqualizerActive: Bool = false,
        isCrossfadeActive: Bool = false,
        loudnessDb: Double? = nil,
        replayGainDb: Double? = nil,
        replayGainPeak: Double? = nil,
        replayGainSource: String? = nil,
        isGaplessQueued: Bool = false
    ) {
        self.codec = codec
        self.bitrateKbps = bitrateKbps
        self.isHLS = isHLS
        self.isOffline = isOffline
        self.outputRoute = outputRoute
        self.isEqualizerActive = isEqualizerActive
        self.isCrossfadeActive = isCrossfadeActive
        self.loudnessDb = loudnessDb
        self.replayGainDb = replayGainDb
        self.replayGainPeak = replayGainPeak
        self.replayGainSource = replayGainSource
        self.isGaplessQueued = isGaplessQueued
    }
}

/** Holds what a nonisolated deinit must hand back to the main thread for cleanup. */
private final class MainThreadCleanup: @unchecked Sendable {
    private let timer: Timer?
    private let observer: NSObjectProtocol?

    init(timer: Timer?, observer: NSObjectProtocol?) {
        self.timer = timer
        self.observer = observer
    }

    func run() {
        timer?.invalidate()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func runOnMain() {
        if Thread.isMainThread { run() } else { DispatchQueue.main.async { self.run() } }
    }
}

/**
 * AVAudioEngine-based playback pipeline for local/offline/imported audio files,
 * providing genuine 10-band parametric EQ, preamp, stereo balance, mono downmix,
 * and time/pitch control. A following file with the same processing format can
 * be scheduled on the same player node right after the current one, so the
 * boundary between them plays without a gap.
 */
@MainActor
final class AudioEnginePlayer {
    static let frequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let eq = AVAudioUnitEQ(numberOfBands: 10)
    private let monoMixer = AVAudioMixerNode()

    // MARK: - OpenTune Sing (stem mixing)
    //
    // When separated stems exist for the file playing now, two extra player
    // nodes feed a dedicated mixer into the same timePitch/EQ chain, so the
    // vocals level can move live without restarting playback. The stem
    // nodes replace `playerNode` as the timing source; everything
    // downstream (EQ, balance, mono, rate) is unchanged. Gapless queueing
    // does not combine with stems in v1 (`queueNext` refuses while stems
    // are active and the next track loads normally).

    private let vocalsNode = AVAudioPlayerNode()
    private let instrumentalNode = AVAudioPlayerNode()
    private let singMixer = AVAudioMixerNode()
    /** Separated stems for the file playing now, when Sing is active. */
    private var singStems: (vocals: AVAudioFile, instrumental: AVAudioFile)?
    /** Vocal level 0...1 (0 = instrumental only, 1 = full mix). */
    private var vocalLevel: Float = 1
    private var singStemsActive: Bool { singStems != nil }
    /** The node whose render time is the playhead. */
    private var timingNode: AVAudioPlayerNode { singStemsActive ? vocalsNode : playerNode }

    private var audioFile: AVAudioFile?
    /** Frame in `audioFile` where the node's current schedule started. */
    private var seekFrameOffset: AVAudioFramePosition = 0
    /** Node sample time at which `audioFile` began playing (non-zero after a gapless hand-over). */
    private var nodeSampleBase: AVAudioFramePosition = 0
    private var generation: Int = 0
    /** Identifies scheduled segments so completions can tell the current file from the queued one. */
    private var segmentCounter: Int = 0
    private var currentSegment: Int = 0
    private var pending: (file: AVAudioFile, segment: Int)?
    // Read by the nonisolated deinit only, to hand them to the main thread for cleanup.
    nonisolated(unsafe) private var timer: Timer?
    nonisolated(unsafe) private var configObserver: NSObjectProtocol?

    private var eqEnabled = false
    private var preampDb: Float = 0
    private var bandGains: [Float] = Array(repeating: 0, count: 10)
    /** Positive ReplayGain applied ahead of the output, in dB (the mixer volume can't exceed 1). */
    private var gainBoostDb: Float = 0
    private var monoAudio = false
    private var rate: Float = 1.0
    private var keepPitch = true
    private var volume: Float = 1.0
    private var balance: Float = 0.0

    private(set) var isPlaying = false
    private(set) var duration: Double = 0
    /** The file playing now. */
    private(set) var currentURL: URL?
    /** The file scheduled to follow without a gap, if any. */
    private(set) var queuedURL: URL?

    var onEnded: (() -> Void)?
    var onTimeUpdate: ((Double) -> Void)?
    /** The queued file has taken over from the one that just finished. */
    var onGaplessAdvance: (() -> Void)?
    /** Invoked right before starting `engine` so the owner can ensure `AVAudioSession` is active. */
    var onBeforeEngineStart: (() -> Void)?
    /** Invoked when `isPlaying` changes asynchronously (e.g. configuration change or engine stop). */
    var onPlaybackStateChanged: ((Bool) -> Void)?
    /** A playback-diagnostics event from the engine (start failures, restarts). */
    var onDiagnosticsEvent: ((PlaybackDiagnosticsEvent) -> Void)?
    /** The listener still wants to hear music; cleared by pause/stop. A failed engine start retries while this is true. */
    private var wantsToPlay = false
    /** The in-flight engine-restart retry; at most one runs at a time. */
    private var engineRestartTask: Task<Void, Never>?

    var currentTime: Double {
        guard let file = audioFile else { return 0 }
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else { return 0 }
        return min(max(0, Double(currentFrame(of: file)) / sampleRate), duration)
    }

    init() {
        engine.attach(playerNode)
        engine.attach(timePitch)
        engine.attach(eq)
        engine.attach(monoMixer)
        engine.attach(vocalsNode)
        engine.attach(instrumentalNode)
        engine.attach(singMixer)

        for i in 0..<Self.frequencies.count {
            let band = eq.bands[i]
            band.filterType = .parametric
            band.frequency = Self.frequencies[i]
            band.bandwidth = 1.0
            band.gain = 0
            band.bypass = true
        }

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleConfigurationChange()
            }
        }
    }

    deinit {
        MainThreadCleanup(timer: timer, observer: configObserver).runOnMain()
    }

    func load(url: URL, autoplay: Bool) throws {
        stop()
        let file = try AVAudioFile(forReading: url)
        self.audioFile = file
        self.currentURL = url
        let sampleRate = file.processingFormat.sampleRate
        self.duration = sampleRate > 0 ? Double(file.length) / sampleRate : 0
        self.seekFrameOffset = 0

        connectGraph(format: file.processingFormat)
        applyAllParameters()

        if !engine.isRunning {
            try engine.start()
        }

        schedule(fromFrame: 0)
        if autoplay {
            play()
        }
    }

    /**
     * Opens [url] and schedules it to start the moment the current file ends.
     * Only when its processing format matches the current file's (the graph is
     * connected for that format); returns false otherwise, and the caller loads
     * it normally when the current file ends. Also false while Sing stems are
     * active — gapless hand-over and stem mixing do not combine in v1.
     */
    @discardableResult
    func queueNext(url: URL) -> Bool {
        guard singStems == nil else { return false }
        guard let current = audioFile else { return false }
        if queuedURL == url { return true }
        cancelQueued()
        guard let next = try? AVAudioFile(forReading: url),
              next.length > 0,
              next.processingFormat == current.processingFormat else { return false }
        segmentCounter &+= 1
        pending = (next, segmentCounter)
        queuedURL = url
        scheduleSegment(file: next, from: 0, segment: segmentCounter)
        return true
    }

    /** Drops the queued file; the current one keeps playing from where it is. */
    func cancelQueued() {
        guard pending != nil else { return }
        reconcileBoundary()
        guard pending != nil else { return }
        pending = nil
        queuedURL = nil
        // A scheduled buffer can't be unscheduled; reschedule the current file from the playhead.
        guard let file = audioFile else { return }
        let frame = currentFrame(of: file)
        let wasPlaying = isPlaying
        generation &+= 1
        stopPlaybackNodes()
        seekFrameOffset = frame
        schedule(fromFrame: frame)
        if wasPlaying {
            if !engine.isRunning { try? engine.start() }
            playPlaybackNodes()
        }
    }

    func play() {
        guard audioFile != nil else { return }
        wantsToPlay = true
        onBeforeEngineStart?()
        if !engine.isRunning {
            guard startEngineWithRetry() else {
                isPlaying = false
                stopTimer()
                onPlaybackStateChanged?(false)
                return
            }
        }
        playPlaybackNodes()
        isPlaying = engine.isRunning
        if isPlaying {
            startTimer()
        } else {
            stopTimer()
        }
        onPlaybackStateChanged?(isPlaying)
    }

    /**
     * Starts the engine, retrying with backoff when route churn makes the
     * first start fail. A single failed `engine.start()` used to stop offline
     * playback silently; the retry runs asynchronously (up to 3 attempts,
     * 0.5 s / 1 s / 1.5 s) and reports back through `onPlaybackStateChanged`.
     * Returns whether the engine is running now.
     */
    private func startEngineWithRetry() -> Bool {
        if engine.isRunning { return true }
        do {
            try engine.start()
            return true
        } catch {
            logEngineEvent(.engineStartFailed, message: "Audio engine failed to start", detail: "\(error)")
            scheduleEngineRestart()
            return false
        }
    }

    /** Retries a failed engine start while the listener still wants to hear music. At most one retry task runs. */
    private func scheduleEngineRestart() {
        guard wantsToPlay else { return }
        engineRestartTask?.cancel()
        engineRestartTask = Task { [weak self] in
            for attempt in 1...3 {
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 500_000_000)
                guard !Task.isCancelled, let self, self.wantsToPlay, self.audioFile != nil else { return }
                self.onBeforeEngineStart?()
                do {
                    try self.engine.start()
                    self.playPlaybackNodes()
                    self.isPlaying = self.engine.isRunning
                    if self.isPlaying {
                        self.startTimer()
                        self.logEngineEvent(.engineStartRecovered, message: "Audio engine restarted after \(attempt) attempt(s)", detail: nil)
                    }
                    self.onPlaybackStateChanged?(self.isPlaying)
                    return
                } catch {
                    self.logEngineEvent(.engineStartFailed, message: "Audio engine restart attempt \(attempt) failed", detail: "\(error)")
                }
            }
            // Every attempt failed: stay stopped, but say so in diagnostics rather than silently.
            guard let self else { return }
            self.isPlaying = false
            self.stopTimer()
            self.logEngineEvent(.engineStartExhausted, message: "Audio engine could not be restarted", detail: nil)
            self.onPlaybackStateChanged?(false)
        }
    }

    /** Records an engine event to the persisted diagnostics log and to the owner's mirror. */
    private func logEngineEvent(_ kind: PlaybackDiagnosticsEvent.Kind, message: String, detail: String?) {
        let event = PlaybackDiagnosticsEvent(kind: kind, message: message, detail: detail)
        PlaybackDiagnosticsLog.shared.record(event)
        onDiagnosticsEvent?(event)
    }

    func handleMediaServicesReset() {
        let shouldResume = isPlaying
        guard let file = audioFile else {
            stop()
            return
        }
        let resumeFrame = currentFrame(of: file)
        generation &+= 1
        stopPlaybackNodes()
        engine.reset()
        connectGraph(format: file.processingFormat)
        applyAllParameters()
        seekFrameOffset = resumeFrame
        schedule(fromFrame: resumeFrame)
        if shouldResume {
            wantsToPlay = true
            onBeforeEngineStart?()
            if startEngineWithRetry() {
                playPlaybackNodes()
                isPlaying = engine.isRunning
                if isPlaying { startTimer() } else { stopTimer() }
            } else {
                isPlaying = false
                stopTimer()
            }
            onPlaybackStateChanged?(isPlaying)
        }
    }

    private func handleConfigurationChange() {
        let shouldResume = isPlaying
        guard let file = audioFile else {
            if shouldResume {
                isPlaying = false
                stopTimer()
                onPlaybackStateChanged?(false)
            }
            return
        }
        let resumeFrame = currentFrame(of: file)
        generation &+= 1
        stopPlaybackNodes()
        connectGraph(format: file.processingFormat)
        applyAllParameters()
        seekFrameOffset = resumeFrame
        schedule(fromFrame: resumeFrame)
        if shouldResume {
            wantsToPlay = true
            onBeforeEngineStart?()
            if startEngineWithRetry() {
                playPlaybackNodes()
                isPlaying = engine.isRunning
                if !isPlaying { stopTimer() }
            } else {
                isPlaying = false
                stopTimer()
            }
            onPlaybackStateChanged?(isPlaying)
        }
    }

    func pause() {
        // Cancel any engine-restart retry first: a paused listener must not
        // be restarted by a retry that was scheduled before the pause.
        wantsToPlay = false
        engineRestartTask?.cancel()
        engineRestartTask = nil
        guard isPlaying else { return }
        reconcileBoundary()
        // Snapshot current frame before stopping the node so resume continues from here.
        if let file = audioFile {
            seekFrameOffset = currentFrame(of: file)
        }
        generation &+= 1
        stopPlaybackNodes()
        isPlaying = false
        stopTimer()
        if audioFile != nil {
            schedule(fromFrame: seekFrameOffset)
        }
    }

    func stop() {
        wantsToPlay = false
        engineRestartTask?.cancel()
        engineRestartTask = nil
        generation &+= 1
        stopPlaybackNodes()
        isPlaying = false
        stopTimer()
        audioFile = nil
        currentURL = nil
        pending = nil
        queuedURL = nil
        singStems = nil
        seekFrameOffset = 0
        nodeSampleBase = 0
        duration = 0
        if engine.isRunning {
            engine.pause()
        }
    }

    func seek(to seconds: Double) {
        reconcileBoundary()
        guard let file = audioFile else { return }
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else { return }
        let clamped = min(max(0, seconds), duration)
        let targetFrame = min(file.length, max(0, AVAudioFramePosition(clamped * sampleRate)))
        let wasPlaying = isPlaying

        generation &+= 1
        stopPlaybackNodes()
        seekFrameOffset = targetFrame
        schedule(fromFrame: targetFrame)

        if wasPlaying {
            if !engine.isRunning { try? engine.start() }
            playPlaybackNodes()
        }
    }

    func setVolume(_ volume: Float) {
        self.volume = max(0, min(1, volume))
        engine.mainMixerNode.outputVolume = self.volume
    }

    /** Positive gain (dB, 0...12) for ReplayGain boosts, applied through the EQ unit's global gain. */
    func setGainBoost(_ db: Float) {
        gainBoostDb = max(0, min(12, db))
        updateEQ(enabled: eqEnabled, preampDb: preampDb, bands: bandGains)
    }

    func setRate(_ rate: Float, keepPitch: Bool) {
        self.rate = rate
        self.keepPitch = keepPitch
        timePitch.rate = rate
        timePitch.pitch = keepPitch ? 0 : (1200 * log2(max(0.25, rate)))
    }

    func setStereoBalance(_ balance: Float) {
        self.balance = max(-1, min(1, balance))
        playerNode.pan = self.balance
        vocalsNode.pan = self.balance
        instrumentalNode.pan = self.balance
    }

    // MARK: - OpenTune Sing (stem mixing)

    /** Plays whichever source nodes are active: the two stem nodes, or the plain player node. */
    private func playPlaybackNodes() {
        if singStemsActive {
            vocalsNode.play()
            instrumentalNode.play()
        } else {
            playerNode.play()
        }
    }

    /** Stops whichever source nodes are active. */
    private func stopPlaybackNodes() {
        playerNode.stop()
        vocalsNode.stop()
        instrumentalNode.stop()
    }

    /**
     * Live vocal level 0...1 (0 = instrumental only, 1 = full mix).
     * Applies immediately when stems are active; otherwise it is stored
     * and applied by `activateSingStems`.
     */
    func setVocalLevel(_ level: Float) {
        vocalLevel = max(0, min(1, level))
        vocalsNode.volume = vocalLevel
    }

    /**
     * Switches playback to separated stems for the file playing now, at the
     * current frame. The stems must match the base file (same sample rate
     * and channel count, length within half a second) — a mismatched pair
     * is refused and the original file keeps playing. Returns false when
     * the stems could not be used.
     */
    func activateSingStems(vocalsURL: URL, instrumentalURL: URL) -> Bool {
        guard let file = audioFile else { return false }
        guard let vocals = try? AVAudioFile(forReading: vocalsURL),
              let instrumental = try? AVAudioFile(forReading: instrumentalURL),
              vocals.processingFormat.sampleRate == file.processingFormat.sampleRate,
              vocals.processingFormat.channelCount == file.processingFormat.channelCount,
              instrumental.processingFormat.sampleRate == file.processingFormat.sampleRate,
              instrumental.processingFormat.channelCount == file.processingFormat.channelCount else {
            return false
        }
        let tolerance = AVAudioFramePosition(file.processingFormat.sampleRate / 2)
        guard abs(vocals.length - file.length) <= tolerance,
              abs(instrumental.length - file.length) <= tolerance else {
            return false
        }
        reconcileBoundary()
        let frame = currentFrame(of: file)
        let wasPlaying = isPlaying
        generation &+= 1
        stopPlaybackNodes()
        singStems = (vocals, instrumental)
        vocalsNode.volume = vocalLevel
        instrumentalNode.volume = 1
        connectGraph(format: file.processingFormat)
        applyAllParameters()
        seekFrameOffset = frame
        schedule(fromFrame: frame)
        if wasPlaying {
            if !engine.isRunning { try? engine.start() }
            playPlaybackNodes()
        }
        return true
    }

    /**
     * Returns to the original file at the current frame. A no-op when
     * stems are not active.
     */
    func deactivateSingStems() {
        guard singStems != nil, let file = audioFile else {
            singStems = nil
            return
        }
        reconcileBoundary()
        let frame = currentFrame(of: file)
        let wasPlaying = isPlaying
        generation &+= 1
        stopPlaybackNodes()
        singStems = nil
        connectGraph(format: file.processingFormat)
        applyAllParameters()
        seekFrameOffset = frame
        schedule(fromFrame: frame)
        if wasPlaying {
            if !engine.isRunning { try? engine.start() }
            playPlaybackNodes()
        }
    }

    func setMonoAudio(_ mono: Bool) {
        guard mono != monoAudio else { return }
        monoAudio = mono
        reconcileBoundary()
        guard let file = audioFile else { return }

        let resumeFrame = currentFrame(of: file)
        let wasPlaying = isPlaying
        generation &+= 1
        stopPlaybackNodes()
        connectGraph(format: file.processingFormat)
        applyAllParameters()

        seekFrameOffset = resumeFrame
        schedule(fromFrame: resumeFrame)

        if wasPlaying {
            if !engine.isRunning { try? engine.start() }
            playPlaybackNodes()
        }
    }

    func updateEQ(enabled: Bool, preampDb: Float, bands: [Float]) {
        self.eqEnabled = enabled
        self.preampDb = max(-12, min(12, preampDb))
        self.bandGains = Self.normalizeBands(bands)

        eq.globalGain = max(-96, min(24, (enabled ? self.preampDb : 0) + gainBoostDb))
        for i in 0..<Self.frequencies.count {
            let band = eq.bands[i]
            band.gain = enabled ? self.bandGains[i] : 0
            band.bypass = !enabled
        }
    }

    private func connectGraph(format: AVAudioFormat) {
        // The whole chain follows the active source's format: the stem
        // files' format while Sing is active, the base file's otherwise.
        // (Same sample rate by construction — stems are 44.1 kHz — but the
        // sample format may differ, e.g. 16-bit WAV stems vs a float base.)
        let format = singStems?.vocals.processingFormat ?? format
        engine.disconnectNodeInput(timePitch)
        engine.disconnectNodeInput(eq)
        engine.disconnectNodeInput(monoMixer)
        engine.disconnectNodeInput(engine.mainMixerNode)
        engine.disconnectNodeInput(singMixer)
        engine.disconnectNodeOutput(playerNode)
        engine.disconnectNodeOutput(vocalsNode)
        engine.disconnectNodeOutput(instrumentalNode)
        engine.disconnectNodeOutput(singMixer)

        if singStemsActive {
            engine.connect(vocalsNode, to: singMixer, format: format)
            engine.connect(instrumentalNode, to: singMixer, format: format)
            engine.connect(singMixer, to: timePitch, format: format)
        } else {
            engine.connect(playerNode, to: timePitch, format: format)
        }
        engine.connect(timePitch, to: eq, format: format)

        let mixerInputFormat: AVAudioFormat
        if monoAudio, let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) {
            mixerInputFormat = mono
        } else {
            mixerInputFormat = format
        }
        engine.connect(eq, to: monoMixer, format: mixerInputFormat)
        engine.connect(monoMixer, to: engine.mainMixerNode, format: nil)
    }

    private func applyAllParameters() {
        setVolume(volume)
        setRate(rate, keepPitch: keepPitch)
        setStereoBalance(balance)
        updateEQ(enabled: eqEnabled, preampDb: preampDb, bands: bandGains)
    }

    /** Frame within [file] the node is playing now, counting from the file's start. */
    private func currentFrame(of file: AVAudioFile) -> AVAudioFramePosition {
        guard isPlaying,
              let nodeTime = timingNode.lastRenderTime,
              let playerTime = timingNode.playerTime(forNodeTime: nodeTime) else {
            return min(file.length, max(0, seekFrameOffset))
        }
        return min(file.length, max(0, seekFrameOffset + playerTime.sampleTime - nodeSampleBase))
    }

    /** Schedules the current file from [startFrame], then the queued file after it. Resets node time. */
    private func schedule(fromFrame startFrame: AVAudioFramePosition) {
        nodeSampleBase = 0
        guard let file = audioFile else { return }
        let remaining = file.length - startFrame
        segmentCounter &+= 1
        currentSegment = segmentCounter
        guard remaining > 0 else {
            if let pending {
                // At the very end with a song lined up: hand over now.
                audioFile = pending.file
                currentURL = queuedURL
                self.pending = nil
                queuedURL = nil
                seekFrameOffset = 0
                let sampleRate = pending.file.processingFormat.sampleRate
                duration = sampleRate > 0 ? Double(pending.file.length) / sampleRate : 0
                currentSegment = pending.segment
                scheduleSegment(file: pending.file, from: 0, segment: pending.segment)
                let gen = generation
                Task { @MainActor [weak self] in
                    guard let self, gen == self.generation else { return }
                    self.onGaplessAdvance?()
                }
                return
            }
            let gen = generation
            let segment = currentSegment
            Task { @MainActor [weak self] in
                self?.handleSegmentCompleted(gen: gen, segment: segment)
            }
            return
        }
        scheduleSegment(file: file, from: startFrame, segment: currentSegment)
        if let pending {
            scheduleSegment(file: pending.file, from: 0, segment: pending.segment)
        }
    }

    private func scheduleSegment(file: AVAudioFile, from startFrame: AVAudioFramePosition, segment: Int) {
        let remaining = file.length - startFrame
        guard remaining > 0 else { return }
        let gen = generation
        if let stems = singStems {
            // Stem mode: both stems play the same frames as the base file;
            // the vocals node's completion is the segment's completion.
            // Each stem is capped at its own length (stems are validated
            // to within half a second of the base file, not exact).
            let vocalsRemaining = min(remaining, stems.vocals.length - startFrame)
            let instrumentalRemaining = min(remaining, stems.instrumental.length - startFrame)
            if vocalsRemaining > 0 {
                vocalsNode.scheduleSegment(
                    stems.vocals,
                    startingFrame: startFrame,
                    frameCount: AVAudioFrameCount(vocalsRemaining),
                    at: nil,
                    completionCallbackType: .dataPlayedBack
                ) { @Sendable [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.handleSegmentCompleted(gen: gen, segment: segment)
                    }
                }
            }
            if instrumentalRemaining > 0 {
                instrumentalNode.scheduleSegment(
                    stems.instrumental,
                    startingFrame: startFrame,
                    frameCount: AVAudioFrameCount(instrumentalRemaining),
                    at: nil,
                    completionCallbackType: .dataPlayedBack,
                    completionHandler: nil
                )
            }
            return
        }
        playerNode.scheduleSegment(
            file,
            startingFrame: startFrame,
            frameCount: AVAudioFrameCount(remaining),
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSegmentCompleted(gen: gen, segment: segment)
            }
        }
    }

    /**
     * If the playhead has run past the end of the current file into the queued
     * one, make the queued one current. Safe to call any time; idempotent.
     */
    private func reconcileBoundary() {
        guard let file = audioFile, let pending, isPlaying,
              let nodeTime = timingNode.lastRenderTime,
              let playerTime = timingNode.playerTime(forNodeTime: nodeTime) else { return }
        let consumed = seekFrameOffset + playerTime.sampleTime - nodeSampleBase
        guard consumed >= file.length else { return }
        advanceToPending(pending, fileEndNodeSample: nodeSampleBase + (file.length - seekFrameOffset))
    }

    private func advanceToPending(_ next: (file: AVAudioFile, segment: Int), fileEndNodeSample: AVAudioFramePosition) {
        nodeSampleBase = fileEndNodeSample
        seekFrameOffset = 0
        audioFile = next.file
        currentURL = queuedURL
        currentSegment = next.segment
        pending = nil
        queuedURL = nil
        let sampleRate = next.file.processingFormat.sampleRate
        duration = sampleRate > 0 ? Double(next.file.length) / sampleRate : 0
        onGaplessAdvance?()
    }

    private func handleSegmentCompleted(gen: Int, segment: Int) {
        guard gen == generation, isPlaying, segment == currentSegment else { return }
        if let pending, let file = audioFile {
            advanceToPending(pending, fileEndNodeSample: nodeSampleBase + (file.length - seekFrameOffset))
            return
        }
        isPlaying = false
        stopTimer()
        if let file = audioFile {
            seekFrameOffset = file.length
        }
        onEnded?()
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                if !self.engine.isRunning || !self.timingNode.isPlaying {
                    self.onBeforeEngineStart?()
                    if !self.engine.isRunning {
                        guard self.startEngineWithRetry() else {
                            self.isPlaying = false
                            self.stopTimer()
                            self.onPlaybackStateChanged?(false)
                            return
                        }
                    }
                    if self.engine.isRunning {
                        self.playPlaybackNodes()
                    } else {
                        self.isPlaying = false
                        self.stopTimer()
                        self.onPlaybackStateChanged?(false)
                        return
                    }
                }
                self.reconcileBoundary()
                self.onTimeUpdate?(self.currentTime)
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private static func normalizeBands(_ bands: [Float]) -> [Float] {
        var result = Array(repeating: Float(0), count: 10)
        for i in 0..<min(10, bands.count) {
            result[i] = max(-12, min(12, bands[i]))
        }
        return result
    }
}

/**
 * What's playing and what's next. Uses AVAudioEngine for local/offline files
 * (enabling genuine 10-band EQ, preamp, balance, and mono downmix) and AVPlayer
 * for remote streams (with overlapping crossfade support). When the queue runs
 * out it carries on with YouTube Music's radio for the last song.
 */
@MainActor
final class Player: ObservableObject {
    /** The queue with its bookkeeping (hand-queued songs, unshuffled order). */
    @Published private(set) var queueState = QueueState() {
        didSet {
            // Published mirrors, so `$queue`/`$index`/`$shuffled` subscribers keep working.
            let songs = queueState.songs
            if queue != songs { queue = songs }
            if index != queueState.index { index = queueState.index }
            if shuffled != queueState.isShuffled { shuffled = queueState.isShuffled }
        }
    }
    /** Mirror of `queueState.songs`. */
    @Published private(set) var queue: [Song] = []
    /** Mirror of `queueState.index`. */
    @Published private(set) var index: Int = 0
    /** Mirror of `queueState.isShuffled`. */
    @Published private(set) var shuffled = false
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    /** Playhead, mirrored into `progress`; not published so ticks don't redraw every observer of the player. */
    private(set) var position: Double = 0 {
        didSet { if progress.position != position { progress.position = position } }
    }
    @Published private(set) var duration: Double = 0 {
        didSet { if progress.duration != duration { progress.duration = duration } }
    }

    /**
     * Where the current `duration` came from. The scrubber, the queue's
     * Currently Playing row, and the system media controls all read the one
     * `duration` above, so it has exactly one writer — `setDuration` — and a
     * strict ordering: the catalog value is only the starting estimate, stream
     * metadata may refine it, and the actual media duration (local file,
     * engine, or `AVPlayerItem`) wins once known and is never overwritten by
     * a weaker source arriving later. `durationSource` resets on every new
     * track load or hand-over.
     */
    private enum DurationSource: Int, Comparable {
        case none = 0
        case catalog = 1
        case streamMetadata = 2
        case media = 3

        static func < (lhs: DurationSource, rhs: DurationSource) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private var durationSource: DurationSource = .none

    /** The single funnel for `duration` writes; see `DurationSource`. */
    private func setDuration(_ seconds: Double, source: DurationSource) {
        guard seconds.isFinite, seconds > 0 else { return }
        guard source >= durationSource else { return }
        durationSource = source
        duration = seconds
    }
    /** High-frequency playback progress, observed only by views that draw the playhead. */
    let progress = PlaybackProgress()
    /** The current song's id and play state, observed by song rows instead of the whole player. */
    let status = NowPlayingStatus()
    private var statusCancellables: Set<AnyCancellable> = []
    @Published private(set) var error: String?
    @Published private(set) var lyrics: Lyrics?
    @Published private(set) var lyricsLoading = false
    @Published private(set) var diagnostics = AudioDiagnostics()
    @Published private(set) var queueHistory: [Song] = []
    @Published private(set) var canUndoQueue = false

    @Published var repeatMode: RepeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "player.repeat") ?? "") ?? .off {
        didSet {
            UserDefaults.standard.set(repeatMode.rawValue, forKey: "player.repeat")
            refreshGapless()
        }
    }
    /** How fast songs play, 0.5 to 2. */
    @Published var speed: Float = Player.savedSpeed {
        didSet {
            UserDefaults.standard.set(speed, forKey: "player.speed")
            applyRate()
        }
    }
    /** Off, a faster song also sounds higher, as a record does; on, it keeps its key. */
    @Published var keepPitch: Bool = UserDefaults.standard.object(forKey: "player.keepPitch") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(keepPitch, forKey: "player.keepPitch")
            player.currentItem?.audioTimePitchAlgorithm = pitchAlgorithm
            audioEnginePlayer.setRate(speed, keepPitch: keepPitch)
        }
    }
    /** When the sleep timer stops the music; nil when it's off or waiting for the song's end. */
    @Published private(set) var sleepAt: Date?
    /** The sleep timer stops the music when this song ends. */
    @Published private(set) var sleepAtSongEnd = false
    /** Keep playing similar songs once the queue runs out. */
    @Published var autoplay: Bool = UserDefaults.standard.object(forKey: "player.autoplay") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoplay, forKey: "player.autoplay") }
    }
    /** How long the sleep timer fades the music out before stopping: 0, 10, 30 or 60 seconds. */
    @Published var sleepFadeSeconds: Int = SleepFade.normalized(UserDefaults.standard.object(forKey: "player.sleepFadeSeconds") as? Int) {
        didSet {
            let normalized = SleepFade.normalized(sleepFadeSeconds)
            if normalized != sleepFadeSeconds { sleepFadeSeconds = normalized; return }
            UserDefaults.standard.set(sleepFadeSeconds, forKey: "player.sleepFadeSeconds")
        }
    }

    // MARK: - OpenTune Sing

    /** Why Sing can or cannot separate the current song. Source eligibility only — model readiness is `singState`. */
    var singEligibility: SingEligibility {
        guard let song = current else { return .noSong }
        guard let offline = library.offline(song.videoId) else { return .streamOnly }
        return FileManager.default.fileExists(atPath: offline.url.path) ? .eligible : .localFileUnavailable
    }

    /** Starts separation for the current song (downloaded songs only). A previous separation is cancelled. */
    func separateVocalsForCurrentSong() {
        guard let song = current else { return }
        guard singEligibility == .eligible, let offline = library.offline(song.videoId) else {
            singState = .failed(.noLocalFile)
            return
        }
        singTask?.cancel()
        singState = .separating(progress: 0)
        let videoId = song.videoId
        let box = WeakPlayerBox(self)
        singTask = Task { [weak self] in
            guard let self else { return }
            guard let model = SingModelManager.shared.preferredReadyModel() else {
                self.singState = .failed(.modelNotReady)
                return
            }
            // @Sendable progress: the engine runs detached, off the main
            // actor, so the closure hops back via a weak handle instead of
            // capturing this @MainActor Player.
            let progress: @Sendable (Double) -> Void = { p in
                Task { @MainActor in box.player?.reportSingProgress(p, for: videoId) }
            }
            do {
                let stems = try await VocalSeparationEngine.shared.separate(
                    sourceURL: offline.url, videoId: videoId, model: model, progress: progress
                )
                guard !Task.isCancelled, self.current?.videoId == videoId else { return }
                self.activateSingStems(stems, for: song)
            } catch is CancellationError {
                self.singState = .notSeparated
            } catch let error as SingError {
                self.singState = .failed(error)
            } catch {
                self.singState = .failed(.downloadFailed(error.localizedDescription))
            }
        }
    }

    /** Activates validated cached stems for the current song, when they exist. Used by the lyrics-pane control ("Use Separated Vocals"). */
    func activateSingStemsForCurrentSong() {
        guard let song = current, let offline = library.offline(song.videoId) else { return }
        Task { [weak self] in
            guard let self else { return }
            guard let stems = await SingStemCache.shared.stems(for: song.videoId, sourceURL: offline.url) else {
                self.singState = .failed(.staleStems)
                return
            }
            guard self.current?.videoId == song.videoId else { return }
            self.activateSingStems(stems, for: song)
        }
    }

    /** Switches the engine to [stems] for [song], when this song is still current and playing through the engine. */
    private func activateSingStems(_ stems: SingSeparatedStems, for song: Song) {
        guard isUsingAudioEngine, !singBypassed, current?.videoId == song.videoId else { return }
        if audioEnginePlayer.activateSingStems(vocalsURL: stems.vocalsURL, instrumentalURL: stems.instrumentalURL) {
            singStemsActive = true
            singState = .ready
        } else {
            singState = .failed(.undecodableFile("The separated stems could not be loaded."))
        }
    }

    /** Activates validated cached stems for [song] after an offline load, at the current position. A miss is silent. */
    private func activateCachedSingStems(for song: Song) async {
        guard isUsingAudioEngine, !singBypassed, current?.videoId == song.videoId,
              let offline = library.offline(song.videoId),
              let stems = await SingStemCache.shared.stems(for: song.videoId, sourceURL: offline.url),
              current?.videoId == song.videoId else { return }
        activateSingStems(stems, for: song)
    }

    /** Live vocal level 0...1; persists. */
    func setSingVocalLevel(_ level: Double) {
        singVocalLevel = level
    }

    /** Plays the original mix for this track. Resets on the next track load. */
    func disableSingForCurrentSong() {
        singBypassed = true
        singStemsActive = false
        audioEnginePlayer.deactivateSingStems()
    }

    /** Progress from the engine (called on the main actor). Ignored for a song that is no longer current. */
    private func reportSingProgress(_ progress: Double, for videoId: String) {
        guard current?.videoId == videoId else { return }
        singState = .separating(progress: progress)
    }

    // MARK: Equalizer & Audio Preferences

    @Published var eqEnabled: Bool = UserDefaults.standard.object(forKey: "player.eqEnabled") as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(eqEnabled, forKey: "player.eqEnabled")
            syncEqualizer()
        }
    }
    @Published var eqPreampDb: Float = UserDefaults.standard.object(forKey: "player.eqPreampDb") as? Float ?? 0 {
        didSet {
            let clamped = max(-12, min(12, eqPreampDb))
            if clamped != eqPreampDb { eqPreampDb = clamped; return }
            UserDefaults.standard.set(eqPreampDb, forKey: "player.eqPreampDb")
            syncEqualizer()
        }
    }
    @Published var eqBands: [Float] = Player.savedEqBands {
        didSet {
            let normalized = Player.normalizeEqBands(eqBands)
            if normalized != eqBands { eqBands = normalized; return }
            UserDefaults.standard.set(eqBands, forKey: "player.eqBands")
            syncEqualizer()
        }
    }
    @Published var selectedPresetId: String = UserDefaults.standard.string(forKey: "player.eqPresetId") ?? "eq-flat" {
        didSet { UserDefaults.standard.set(selectedPresetId, forKey: "player.eqPresetId") }
    }
    @Published var stereoBalance: Float = Player.savedStereoBalance {
        didSet {
            let clamped = max(-1, min(1, stereoBalance))
            if clamped != stereoBalance { stereoBalance = clamped; return }
            UserDefaults.standard.set(stereoBalance, forKey: "player.stereoBalance")
            audioEnginePlayer.setStereoBalance(stereoBalance)
        }
    }
    @Published var monoAudio: Bool = UserDefaults.standard.object(forKey: "player.monoAudio") as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(monoAudio, forKey: "player.monoAudio")
            audioEnginePlayer.setMonoAudio(monoAudio)
        }
    }

    @Published var crossfadeDuration: Double = Player.savedCrossfadeDuration {
        didSet {
            let clamped = max(0, min(12, crossfadeDuration))
            if clamped != crossfadeDuration { crossfadeDuration = clamped; return }
            UserDefaults.standard.set(crossfadeDuration, forKey: "player.crossfadeDuration")
            refreshGapless()
        }
    }
    /** The shape of the crossfade's fade-in and fade-out ramps. */
    @Published var crossfadeCurve: CrossfadeCurve = CrossfadeCurve(rawValue: UserDefaults.standard.string(forKey: "player.crossfadeCurve") ?? "") ?? .equalPower {
        didSet { UserDefaults.standard.set(crossfadeCurve.rawValue, forKey: "player.crossfadeCurve") }
    }
    /** Local files that follow each other play without a gap (when crossfade is off). */
    @Published var gaplessEnabled: Bool = UserDefaults.standard.object(forKey: "player.gapless") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(gaplessEnabled, forKey: "player.gapless")
            refreshGapless()
        }
    }
    @Published var loudnessNormalization: Bool = UserDefaults.standard.object(forKey: "player.loudnessNormalization") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(loudnessNormalization, forKey: "player.loudnessNormalization")
            applyNormalization()
        }
    }
    @Published var wifiOnlyQuality: String = UserDefaults.standard.string(forKey: "player.wifiOnlyQuality") ?? "high" {
        didSet { UserDefaults.standard.set(wifiOnlyQuality, forKey: "player.wifiOnlyQuality") }
    }
    @Published var cellularQuality: String = UserDefaults.standard.string(forKey: "player.cellularQuality") ?? "medium" {
        didSet { UserDefaults.standard.set(cellularQuality, forKey: "player.cellularQuality") }
    }

    @Published var lyricOffsetMs: Int64 = 0

    /** True ONLY when EQ is enabled and the current track is playing through AVAudioEngine (local/offline file). */
    var isEqualizerActive: Bool { eqEnabled && isUsingAudioEngine }

    var current: Song? { queueState.current }
    /**
     * The ISRC of the current song, when the catalogue carries one.
     *
     * Music Haptics identifies the recording through the ISRC published in
     * the Now Playing info (`MPNowPlayingInfoPropertyInternationalStandardRecordingCode`).
     * `Song` has no ISRC field today — YouTube Music results carry none —
     * so this is nil for every catalog track until an ISRC enrichment lands
     * (the iTunes Search lookup in the provider design is the natural
     * source). This property is the seam that enrichment plugs into;
     * `updateNowPlaying()` writes it whenever it is non-nil, and
     * `MusicHapticsManager` reads it to report honestly whether system
     * haptics can identify the current track.
     */
    var currentSongISRC: String? { nil }
    var upNext: ArraySlice<Song> { queueState.upNext }

    private var player = AVPlayer()
    private let audioEnginePlayer = AudioEnginePlayer()
    private var isUsingAudioEngine = false
    private let library: Library

    private var timeObserver: Any?
    private var timeControlCancellable: AnyCancellable?
    private var itemObservers: [NSKeyValueObservation] = []
    private var endObserver: NSObjectProtocol?
    private var failedObserver: NSObjectProtocol?
    private var stalledObserver: NSObjectProtocol?
    private var loadTask: Task<Void, Never>?
    private var radioTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var resourceLoader: StreamResourceLoader?
    private var countedPlay = false
    private var artworkFor: String?

    // Background / interruption / recovery state
    private var wasInterruptedWhilePlaying = false
    private var streamRecoveryAttempts = 0
    private var stallRecoveryTask: Task<Void, Never>?
    private var loadBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    /**
     * What the listener last asked for: true when playback was started and not
     * since paused. Recovery paths resume from this, never from post-failure
     * player state (`isPlaying` / `rate` are already false by the time a
     * failure handler runs). Set by `load(autoplay:)`, `toggle()` and
     * interruption resumes; cleared by `pause()`.
     */
    private var playbackIntent = false
    /** The radio prefetch an end-of-queue advance is waiting on, if any. */
    private var radioAdvancePending = false
    /** The song the pending radio advance belongs to; stale advances are dropped when the listener moved on. */
    private var pendingRadioSeedVideoId: String?
    /** Playhead when the pending radio advance was requested; an advance only fires while the playhead hasn't gone backward (replay / seek-back). */
    private var pendingRadioSeedPosition: Double = 0
    /** The item a failure recovery already ran for; KVO and the failure notification can report the same failure twice. */
    private var lastFailureRecoveryItem: ObjectIdentifier?
    /** In-memory mirror of the persisted playback-diagnostics log, for the Diagnostics destination. */
    @Published private(set) var playbackDiagnosticsEvents: [PlaybackDiagnosticsEvent] = []

    // MARK: - OpenTune Sing (state)

    /** Persisted vocal level 0...1 (0 = instrumental only, 1 = full mix). */
    @Published var singVocalLevel: Double = Player.savedSingVocalLevel {
        didSet {
            singVocalLevel = max(0, min(1, singVocalLevel))
            UserDefaults.standard.set(singVocalLevel, forKey: "sing.vocalLevel")
            audioEnginePlayer.setVocalLevel(Float(singVocalLevel))
        }
    }
    @Published private(set) var singState: SingSeparationState = .notSeparated
    @Published private(set) var singStemsActive = false
    /** Sing is bypassed for this track (user chose the original mix). Resets on every track load. */
    private var singBypassed = false
    private var singTask: Task<Void, Never>?

    private static var savedSingVocalLevel: Double {
        guard let value = UserDefaults.standard.object(forKey: "sing.vocalLevel") as? NSNumber else { return 1 }
        return max(0, min(1, value.doubleValue))
    }

    // Crossfade state
    private var crossfadePlayer: AVPlayer?
    private var crossfadeResourceLoader: StreamResourceLoader?
    private var crossfadeTask: Task<Void, Never>?
    private var isCrossfading = false

    // Queue undo
    private var queueUndoSnapshot: QueueState?

    // Gapless: the queue entry lined up on the audio engine after the current one.
    private var gaplessEntryId: Int?
    /** A next entry whose file couldn't be lined up (format mismatch); not retried until the next load. */
    private var gaplessRejectedEntryId: Int?

    // ReplayGain read from local files' tags, by file URL (nil = read, none found).
    private var replayGainCache: [URL: ReplayGainInfo?] = [:]
    private var replayGainTask: Task<Void, Never>?
    private var currentReplayGain: ReplayGainInfo?

    // Lyrics state
    private var rawLyrics: Lyrics?
    private var customLyricsByVideoId: [String: Lyrics] = [:]

    /** The song's loudness level, and the sleep timer's fade on top of it. */
    private var currentLoudnessDb: Double?
    private var baseVolume: Float = 1
    private var fade: Float = 1

    nonisolated private static var savedSpeed: Float {
        let v = UserDefaults.standard.float(forKey: "player.speed")
        return v >= 0.5 && v <= 2 ? v : 1
    }

    nonisolated private static var savedEqBands: [Float] {
        let raw = UserDefaults.standard.array(forKey: "player.eqBands") as? [Double]
            ?? (UserDefaults.standard.array(forKey: "player.eqBands") as? [NSNumber])?.map(\.doubleValue)
            ?? []
        return normalizeEqBands(raw.map { Float($0) })
    }

    nonisolated private static func normalizeEqBands(_ bands: [Float]) -> [Float] {
        var result = Array(repeating: Float(0), count: 10)
        for i in 0..<min(10, bands.count) {
            result[i] = max(-12, min(12, bands[i]))
        }
        return result
    }

    nonisolated private static var savedStereoBalance: Float {
        guard let v = UserDefaults.standard.object(forKey: "player.stereoBalance") as? NSNumber else { return 0 }
        return max(-1, min(1, v.floatValue))
    }

    nonisolated private static var savedCrossfadeDuration: Double {
        guard let v = UserDefaults.standard.object(forKey: "player.crossfadeDuration") as? NSNumber else { return 0 }
        return max(0, min(12, v.doubleValue))
    }

    /** Edits to imported tracks, mirrored into the queue so titles and artwork stay current. */
    private var libraryCancellable: AnyCancellable?

    init(library: Library) {
        self.library = library
        configureAVPlayer(player)
        configureAudioEngine()
        configureSession()
        configureRemoteCommands()
        updateDiagnostics()
        $queueState
            .map { $0.current?.videoId }
            .removeDuplicates()
            .sink { [status] in status.currentId = $0 }
            .store(in: &statusCancellables)
        $isPlaying
            .removeDuplicates()
            .sink { [status] in status.isPlaying = $0 }
            .store(in: &statusCancellables)
        libraryCancellable = library.$importedTracks
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] tracks in
                guard let self else { return }
                let before = self.current
                if self.queueState.updateSongs(tracks) {
                    if before != self.current { self.artworkFor = nil }
                    self.updateNowPlaying()
                    self.saveSession()
                }
            }
    }

    private func configureAVPlayer(_ target: AVPlayer) {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        timeControlCancellable?.cancel()

        target.automaticallyWaitsToMinimizeStalling = true
        target.allowsExternalPlayback = false
        target.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        target.defaultRate = speed
        player = target

        timeObserver = target.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        timeControlCancellable = target.publisher(for: \.timeControlStatus).receive(on: RunLoop.main).sink { [weak self] status in
            guard let self, !self.isUsingAudioEngine else { return }
            self.isPlaying = status == .playing || (status == .waitingToPlayAtSpecifiedRate && self.player.rate > 0)
            self.isBuffering = status == .waitingToPlayAtSpecifiedRate
            self.updateNowPlaying()
        }
    }

    private func configureAudioEngine() {
        audioEnginePlayer.updateEQ(enabled: eqEnabled, preampDb: eqPreampDb, bands: eqBands)
        audioEnginePlayer.setStereoBalance(stereoBalance)
        audioEnginePlayer.setVocalLevel(Float(singVocalLevel))
        audioEnginePlayer.setMonoAudio(monoAudio)
        audioEnginePlayer.setRate(speed, keepPitch: keepPitch)
        audioEnginePlayer.onTimeUpdate = { [weak self] seconds in
            self?.tick(seconds)
        }
        audioEnginePlayer.onEnded = { [weak self] in
            self?.handleCurrentTrackEnded()
        }
        audioEnginePlayer.onGaplessAdvance = { [weak self] in
            self?.handleGaplessAdvance()
        }
        audioEnginePlayer.onBeforeEngineStart = { [weak self] in
            self?.ensureAudioSessionActive()
        }
        audioEnginePlayer.onPlaybackStateChanged = { [weak self] playing in
            guard let self, self.isUsingAudioEngine else { return }
            if self.isPlaying != playing {
                self.isPlaying = playing
                self.updateNowPlaying()
            }
        }
        audioEnginePlayer.onDiagnosticsEvent = { [weak self] event in
            guard let self else { return }
            self.playbackDiagnosticsEvents.append(event)
            if self.playbackDiagnosticsEvents.count > 100 {
                self.playbackDiagnosticsEvents.removeFirst(self.playbackDiagnosticsEvents.count - 100)
            }
        }
    }

    // MARK: Equalizer

    func applyEqualizerPreset(_ preset: EqualizerPreset) {
        selectedPresetId = preset.id
        eqPreampDb = max(-12, min(12, preset.preampDb))
        eqBands = Self.normalizeEqBands(preset.bands)
        syncEqualizer()
    }

    func resetEqualizer() {
        if let flat = EqualizerPreset.builtInPresets.first(where: { $0.id == "eq-flat" }) {
            applyEqualizerPreset(flat)
        } else {
            selectedPresetId = "eq-flat"
            eqPreampDb = 0
            eqBands = Array(repeating: 0, count: 10)
            syncEqualizer()
        }
    }

    private func syncEqualizer() {
        audioEnginePlayer.updateEQ(enabled: eqEnabled, preampDb: eqPreampDb, bands: eqBands)
        updateDiagnostics()
    }

    // MARK: Queue

    func isManuallyQueued(_ song: Song) -> Bool {
        queueState.isManual(song)
    }

    /** Plays [songs] from [start]; a lone song gets a radio queue after it. */
    func play(_ songs: [Song], from start: Int = 0) {
        guard songs.indices.contains(start) else { return }
        cancelCrossfade()
        radioTask?.cancel()
        radioTask = nil
        radioAdvancePending = false
        pendingRadioSeedVideoId = nil
        pendingRadioSeedPosition = 0
        queueState.replace(songs, start: start)
        load()
        if songs.count == 1 { extendWithRadio() }
        applyDefaultSleepTimerIfNeeded()
    }

    /** Settings › Playback › Default sleep timer: starts a timer with each new listening session. */
    private func applyDefaultSleepTimerIfNeeded() {
        let minutes = UserDefaults.standard.integer(forKey: "player.defaultSleepMinutes")
        guard minutes > 0, sleepAt == nil, !sleepAtSongEnd else { return }
        sleep(inMinutes: minutes)
        // This only ever fires when the listener set a default in Settings
        // (the key defaults to 0 and nothing else writes it), but a timer
        // that stops the music "after some time" is otherwise invisible —
        // record it so the stop is diagnosable.
        recordPlaybackEvent(
            .sleepTimerApplied,
            song: current,
            message: "Default sleep timer started (\(minutes) min)",
            detail: "Settings › Playback › Default sleep timer"
        )
    }

    func playNext(_ song: Song) {
        guard current != nil else { return play([song]) }
        queueState.playNext(song)
        queueChanged()
    }

    func addToQueue(_ song: Song) {
        guard current != nil else { return play([song]) }
        queueState.append(song)
        queueChanged()
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        cancelCrossfade()
        recordSkipIfEarly()
        if let cur = current { recordQueueHistory(cur) }
        recordPlaybackEvent(.queueTransition, song: current, message: "Jumped to track \(i + 1) of \(queue.count)", detail: queue[i].title)
        queueState.jump(to: i)
        load()
    }

    /** Removes songs from up next; [offsets] count from the song after the current one. */
    func remove(at offsets: IndexSet) {
        guard !offsets.isEmpty, index + 1 < queue.count else { return }
        saveUndoSnapshot()
        queueState.removeUpcoming(at: offsets)
        queueChanged()
    }

    /** Reorders up next; [source] and [destination] count from the song after the current one. */
    func move(from source: IndexSet, to destination: Int) {
        guard index + 1 < queue.count else { return }
        saveUndoSnapshot()
        queueState.moveUpcoming(from: source, to: destination)
        queueChanged()
    }

    func clearUpcoming() {
        guard index + 1 < queue.count else { return }
        saveUndoSnapshot()
        queueState.clearUpcoming()
        queueChanged()
    }

    /**
     * Replaces up next with [songs] as autoplay (not hand-queued) tracks, e.g. a radio
     * started from Shortcuts. Undoable. Returns how many songs were added.
     */
    @discardableResult
    func replaceUpcomingWithRadio(_ songs: [Song]) -> Int {
        guard current != nil else { return 0 }
        radioTask?.cancel()
        radioTask = nil
        radioAdvancePending = false
        pendingRadioSeedVideoId = nil
        pendingRadioSeedPosition = 0
        saveUndoSnapshot()
        queueState.clearUpcoming()
        let added = queueState.appendAutoplay(songs)
        queueChanged()
        return added
    }

    func undoQueueChange() {
        guard let snapshot = queueUndoSnapshot else { return }
        let playingId = queueState.currentEntry?.id
        queueUndoSnapshot = nil
        canUndoQueue = false
        queueState = snapshot
        // Undo restores the queue around what's playing; if the playing song changed since, load it.
        if queueState.currentEntry?.id != playingId {
            load()
        } else {
            queueChanged()
        }
    }

    func toggleShuffle() {
        guard current != nil else { return }
        queueState.toggleShuffle()
        queueChanged()
    }

    func saveSession() {
        guard !queueState.isEmpty else { return }
        let state = PlaybackSessionState(
            queue: queue,
            index: index,
            position: position,
            shuffled: shuffled,
            repeatMode: repeatMode.rawValue,
            queueState: queueState
        )
        library.saveSession(state)
    }

    func restoreSession() {
        guard let state = library.loadSession(),
              !state.queue.isEmpty,
              state.queue.indices.contains(state.index) else { return }
        cancelCrossfade()
        queueState = state.restoredQueue
        if let mode = RepeatMode(rawValue: state.repeatMode) {
            repeatMode = mode
        }
        load(autoplay: false, seekTo: state.position)
    }

    /** After a change to what's upcoming: re-check the gapless hand-over and persist. */
    private func queueChanged() {
        refreshGapless()
        saveSession()
    }

    private func saveUndoSnapshot() {
        queueUndoSnapshot = queueState
        canUndoQueue = true
    }

    private func recordQueueHistory(_ song: Song) {
        queueHistory.append(song)
        if queueHistory.count > 50 {
            queueHistory.removeFirst(queueHistory.count - 50)
        }
    }

    private func recordSkipIfEarly() {
        guard let song = current, !countedPlay, position > 0 else { return }
        let isUnder30s = position < 30
        let isUnderHalf = duration <= 0 || position < duration * 0.5
        if isUnder30s && isUnderHalf {
            library.recordSkip(song, at: Int64(position * 1000))
        }
    }

    // MARK: Transport

    func toggle() {
        if isPlaying {
            pause()
        } else {
            // A timer that ran out while paused doesn't stop the music the moment it starts again.
            if let sleepAt, sleepAt.timeIntervalSinceNow <= 0 { sleep(inMinutes: nil) }
            ensureAudioSessionActive()
            playbackIntent = true
            if isUsingAudioEngine {
                audioEnginePlayer.play()
                isPlaying = audioEnginePlayer.isPlaying
                updateNowPlaying()
            } else if player.currentItem == nil {
                load()
            } else {
                player.play()
            }
        }
    }

    func pause() {
        playbackIntent = false
        pausePlayers()
    }

    /** Pauses the players without clearing `playbackIntent` (system pauses: interruptions). */
    private func pausePreservingIntent() {
        pausePlayers()
    }

    private func pausePlayers() {
        cancelCrossfade()
        if isUsingAudioEngine {
            audioEnginePlayer.pause()
            isPlaying = false
            updateNowPlaying()
        } else {
            player.pause()
        }
    }

    func next() {
        cancelCrossfade()
        recordSkipIfEarly()
        let outgoing = current
        if queueState.advance(repeatMode: repeatMode) {
            if let outgoing { recordQueueHistory(outgoing) }
            recordPlaybackEvent(.queueTransition, song: outgoing, message: "Advanced to next track", detail: current.map { "now playing: \($0.title)" })
            load()
        } else if autoplay {
            extendWithRadio(thenAdvance: true)
        }
    }

    func previous() {
        cancelCrossfade()
        // Past the opening seconds, back to the start of this song first.
        if position > 3 || index == 0 {
            seek(to: 0)
        } else {
            let outgoing = current
            guard queueState.retreat() else { return seek(to: 0) }
            if let outgoing { recordQueueHistory(outgoing) }
            recordPlaybackEvent(.queueTransition, song: outgoing, message: "Went to previous track", detail: current.map { "now playing: \($0.title)" })
            load()
        }
    }

    func seek(to seconds: Double) {
        cancelCrossfade()
        let target = max(0, seconds)
        position = target
        if isUsingAudioEngine {
            audioEnginePlayer.seek(to: target)
            updateNowPlaying()
        } else {
            let t = CMTime(seconds: target, preferredTimescale: 600)
            player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { @Sendable [weak self] _ in
                Task { @MainActor in self?.updateNowPlaying() }
            }
        }
    }

    // MARK: Loading

    private func beginLoadBackgroundTask() {
        endLoadBackgroundTask()
        loadBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "OpenTuneTrackTransition") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endLoadBackgroundTask()
            }
        }
    }

    private func endLoadBackgroundTask() {
        if loadBackgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(loadBackgroundTaskID)
            loadBackgroundTaskID = .invalid
        }
    }

    private func load(autoplay play: Bool = true, seekTo initialPosition: Double? = nil, resetRecovery: Bool = true) {
        guard let song = current else { return }
        cancelCrossfade()
        loadTask?.cancel()
        stallRecoveryTask?.cancel()
        stallRecoveryTask = nil
        endLoadBackgroundTask()
        if resetRecovery { streamRecoveryAttempts = 0 }
        // Recovery resumes from the intent captured here, not from player
        // state read after a failure; a fresh load starts a fresh item.
        playbackIntent = play
        replayGainTask?.cancel()
        currentReplayGain = nil
        gaplessEntryId = nil
        gaplessRejectedEntryId = nil
        // Sing: a new track starts with no stems active; a cached pair
        // activates asynchronously from the offline branch below.
        singTask?.cancel()
        singTask = nil
        singBypassed = false
        singStemsActive = false
        singState = .notSeparated
        error = nil
        countedPlay = false
        position = max(0, initialPosition ?? 0)
        duration = 0
        durationSource = .none
        setDuration(Double(song.durationMs) / 1000, source: .catalog)
        isBuffering = true
        if play { ensureAudioSessionActive() }

        audioEnginePlayer.stop()
        isUsingAudioEngine = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        resourceLoader = nil
        updateNowPlaying()
        loadLyrics(for: song)
        saveSession()

        // A saved song plays from its local file via AVAudioEngine (with real 10-band EQ).
        if let offline = library.offline(song.videoId) {
            setLoudness(offline.loudnessDb, replayGain: cachedReplayGain(offline.url))
            do {
                try audioEnginePlayer.load(url: offline.url, autoplay: play)
                isUsingAudioEngine = true
                applyNormalization()
                readReplayGainIfNeeded(offline.url, for: song.videoId)
                if audioEnginePlayer.duration > 0 {
                    setDuration(audioEnginePlayer.duration, source: .media)
                }
                if let initialPosition, initialPosition > 0 {
                    audioEnginePlayer.seek(to: initialPosition)
                    position = initialPosition
                }
                isBuffering = false
                isPlaying = play && audioEnginePlayer.isPlaying
                updateDiagnostics(
                    codec: Self.inferLocalCodec(from: offline.url),
                    bitrateKbps: Self.inferLocalBitrateKbps(url: offline.url, duration: duration),
                    isHLS: false,
                    isOffline: true,
                    loudnessDb: offline.loudnessDb
                )
                recordPlaybackEvent(.trackLoaded, song: song, message: "Local track loaded", detail: offline.url.lastPathComponent)
                updateNowPlaying()
                // Sing: cached stems for this song activate at the current position.
                Task { [weak self] in await self?.activateCachedSingStems(for: song) }
                return
            } catch {
                // Fall back to AVPlayer for local files AVAudioFile cannot decode directly.
                isUsingAudioEngine = false
                let item = AVPlayerItem(url: offline.url)
                updateDiagnostics(
                    codec: Self.inferLocalCodec(from: offline.url),
                    bitrateKbps: Self.inferLocalBitrateKbps(url: offline.url, duration: duration),
                    isHLS: false,
                    isOffline: true,
                    loudnessDb: offline.loudnessDb
                )
                applyNormalization()
                readReplayGainIfNeeded(offline.url, for: song.videoId)
                start(item, playing: play, seekTo: initialPosition)
                return
            }
        }

        updateDiagnostics(codec: nil, bitrateKbps: nil, isHLS: false, isOffline: false, loudnessDb: nil)

        beginLoadBackgroundTask()
        loadTask = Task { [weak self] in
            defer { Task { @MainActor [weak self] in self?.endLoadBackgroundTask() } }
            // A transient stream failure at a track boundary (e.g. a 429)
            // retries the SAME song with backoff instead of skipping it or
            // stopping; only after every attempt is exhausted does playback
            // move on — and only when another track exists.
            var lastError: Error?
            for attempt in 0..<Self.streamLoadMaxAttempts {
                if attempt > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
                    guard !Task.isCancelled, let self, self.current?.videoId == song.videoId else { return }
                }
                do {
                    let stream = try await Innertube.shared.stream(song.videoId)
                    guard !Task.isCancelled, let self, self.current?.videoId == song.videoId else { return }
                    let netStatus = await NetworkMonitor.shared.status
                    guard !Task.isCancelled, self.current?.videoId == song.videoId else { return }

                    let asset: AVURLAsset
                    if stream.isHLS {
                        self.resourceLoader = nil
                        asset = AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers])
                    } else {
                        let loader = StreamResourceLoader(url: stream.url, headers: stream.headers, contentLength: stream.contentLength)
                        self.resourceLoader = loader
                        asset = AVURLAsset(url: StreamResourceLoader.proxyURL(for: stream.url))
                        asset.resourceLoader.setDelegate(loader, queue: .global(qos: .userInitiated))
                    }
                    let item = AVPlayerItem(asset: asset)
                    item.preferredForwardBufferDuration = 30
                    let quality = netStatus.isCellular ? self.cellularQuality : self.wifiOnlyQuality
                    if let peak = Self.peakBitrate(for: quality) {
                        item.preferredPeakBitRate = peak
                    }

                    self.setLoudness(stream.loudnessDb)
                    if let ms = stream.durationMs { self.setDuration(Double(ms) / 1000, source: .streamMetadata) }
                    self.updateDiagnostics(
                        codec: Self.parseCodec(from: stream.mimeType, isHLS: stream.isHLS),
                        bitrateKbps: stream.bitrate.map { max(1, $0 / 1000) },
                        isHLS: stream.isHLS,
                        isOffline: false,
                        loudnessDb: stream.loudnessDb
                    )
                    self.start(item, playing: play, seekTo: initialPosition)
                    return
                } catch {
                    guard !Task.isCancelled, let self, self.current?.videoId == song.videoId else { return }
                    lastError = error
                    self.recordPlaybackEvent(
                        .streamLoadFailed,
                        song: song,
                        message: "Stream lookup failed (attempt \(attempt + 1)/\(Self.streamLoadMaxAttempts))",
                        detail: "\(error)"
                    )
                    // A removed video or an unplayable format will not
                    // recover; fail fast instead of burning the retry budget.
                    if !Self.isRetryableStreamError(error) { break }
                }
            }
            guard let self, self.current?.videoId == song.videoId else { return }
            self.isBuffering = false
            self.error = lastError.map { "\($0)" } ?? "Couldn't play this song"
            self.recordPlaybackEvent(
                .streamLoadExhausted,
                song: song,
                message: "Stream lookup failed after \(Self.streamLoadMaxAttempts) attempts",
                detail: lastError.map { "\($0)" }
            )
            // Skip what can't be played rather than stopping the music.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if self.current?.videoId == song.videoId, self.index + 1 < self.queue.count { self.next() }
        }
    }

    private func start(_ item: AVPlayerItem, playing: Bool, seekTo initialPosition: Double? = nil) {
        item.audioTimePitchAlgorithm = pitchAlgorithm
        observe(item)
        player.replaceCurrentItem(with: item)
        let source = current.map { library.offline($0.videoId) != nil ? "Local track started (AVPlayer fallback)" : "Stream track started" } ?? "Track started"
        recordPlaybackEvent(.trackLoaded, song: current, message: source, detail: playing ? "playing" : "paused")
        if let initialPosition, initialPosition > 0 {
            let t = CMTime(seconds: initialPosition, preferredTimescale: 600)
            player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if playing {
            ensureAudioSessionActive()
            player.play()
        } else {
            isBuffering = false
        }
    }

    /** YouTube's loudness measure: loud masters come down when normalization is enabled. */
    private func setLoudness(_ db: Double?, replayGain: ReplayGainInfo? = nil) {
        currentLoudnessDb = db
        currentReplayGain = replayGain
        applyNormalization()
    }

    /**
     * The song's level with normalization on: a file's ReplayGain tag wins
     * over YouTube's loudness figure. Cuts go to the player volume; a boost is
     * only possible on the audio engine (AVPlayer's volume stops at 1) and only
     * as far as the tagged peak allows.
     */
    private func applyNormalization() {
        var boostDb: Float = 0
        if loudnessNormalization, let gain = currentReplayGain {
            let factor = gain.linearFactor(allowBoost: isUsingAudioEngine)
            if factor > 1 {
                baseVolume = 1
                boostDb = Float(20 * log10(factor))
            } else {
                baseVolume = Float(factor)
            }
        } else if loudnessNormalization {
            baseVolume = Self.volumeFactor(forLoudnessDb: currentLoudnessDb)
        } else {
            baseVolume = 1
        }
        audioEnginePlayer.setGainBoost(isUsingAudioEngine ? boostDb : 0)
        applyVolume()
        updateDiagnostics()
    }

    private func volumeFactor(loudnessDb: Double?, replayGain: ReplayGainInfo?) -> Float {
        guard loudnessNormalization else { return 1 }
        if let replayGain { return Float(min(1, replayGain.linearFactor(allowBoost: false))) }
        return Self.volumeFactor(forLoudnessDb: loudnessDb)
    }

    // MARK: ReplayGain

    /** The file's ReplayGain if its tags were read already (nil when unread or untagged). */
    private func cachedReplayGain(_ url: URL) -> ReplayGainInfo? {
        replayGainCache[url] ?? nil
    }

    /** Reads [url]'s ReplayGain tags in the background and applies them if [videoId] is still playing. */
    private func readReplayGainIfNeeded(_ url: URL, for videoId: String) {
        guard replayGainCache[url] == nil else { return }
        replayGainTask = Task { [weak self] in
            guard let self else { return }
            let info = await self.replayGain(for: url)
            guard !Task.isCancelled, self.current?.videoId == videoId, let info else { return }
            self.currentReplayGain = info
            self.applyNormalization()
        }
    }

    private func replayGain(for url: URL) async -> ReplayGainInfo? {
        if let cached = replayGainCache[url] { return cached }
        let info = await Self.readReplayGain(url)
        replayGainCache[url] = .some(info)
        return info
    }

    /** ReplayGain/iTunNORM from ID3 TXXX, iTunes freeform and other tag formats AVFoundation exposes. */
    nonisolated private static func readReplayGain(_ url: URL) async -> ReplayGainInfo? {
        let asset = AVURLAsset(url: url)
        var items = (try? await asset.load(.metadata)) ?? []
        if let formats = try? await asset.load(.availableMetadataFormats) {
            for format in formats {
                if let more = try? await asset.loadMetadata(for: format) { items.append(contentsOf: more) }
            }
        }
        var tags: [(key: String, value: String)] = []
        for item in items {
            guard let value = try? await item.load(.stringValue), !value.isEmpty else { continue }
            var keys: [String] = []
            if let id = item.identifier?.rawValue { keys.append(id) }
            if let key = item.key as? String { keys.append(key) }
            // ID3 TXXX frames carry their description ("REPLAYGAIN_TRACK_GAIN") here.
            if let extra = try? await item.load(.extraAttributes), let info = extra[.info] as? String { keys.append(info) }
            for key in keys { tags.append((key, value)) }
        }
        return ReplayGain.info(fromTags: tags)
    }

    private static func volumeFactor(forLoudnessDb db: Double?) -> Float {
        db.map { Float(min(1, pow(10, -max(0, $0) / 20))) } ?? 1
    }

    private func applyVolume() {
        let v = baseVolume * fade
        player.volume = v
        audioEnginePlayer.setVolume(v)
    }

    private var pitchAlgorithm: AVAudioTimePitchAlgorithm { keepPitch ? .spectral : .varispeed }

    private func applyRate() {
        player.defaultRate = speed
        if player.rate > 0 { player.rate = speed }
        audioEnginePlayer.setRate(speed, keepPitch: keepPitch)
        updateNowPlaying()
    }

    // MARK: Crossfade

    private func startCrossfadeIfNeeded(at seconds: Double) {
        let input = CrossfadePlanner.Input(
            crossfadeDuration: crossfadeDuration,
            pipelineSupportsCrossfade: !isUsingAudioEngine,
            repeatMode: repeatMode,
            sleepAtSongEnd: sleepAtSongEnd,
            sleepTimerRemaining: sleepAt?.timeIntervalSinceNow,
            alreadyCrossfading: crossfadeTask != nil,
            isPlaying: isPlaying,
            duration: duration,
            position: seconds,
            index: index,
            queueCount: queue.count
        )
        guard let plan = CrossfadePlanner.plan(input),
              let outgoingSong = current,
              queueState.entries.indices.contains(plan.targetIndex) else { return }

        let incomingEntryId = queueState.entries[plan.targetIndex].id
        let incomingSong = queueState.entries[plan.targetIndex].song
        let curve = crossfadeCurve
        isCrossfading = true
        updateDiagnostics()

        crossfadeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let prepared = try await self.prepareItem(for: incomingSong)
                guard !Task.isCancelled, self.current?.videoId == outgoingSong.videoId else {
                    self.cancelCrossfade()
                    return
                }

                let incomingPlayer = AVPlayer(playerItem: prepared.item)
                incomingPlayer.automaticallyWaitsToMinimizeStalling = true
                incomingPlayer.allowsExternalPlayback = false
                incomingPlayer.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
                incomingPlayer.defaultRate = self.speed
                incomingPlayer.volume = 0
                prepared.item.audioTimePitchAlgorithm = self.pitchAlgorithm

                self.crossfadePlayer = incomingPlayer
                self.crossfadeResourceLoader = prepared.loader
                self.ensureAudioSessionActive()
                incomingPlayer.play()

                let incomingBaseVolume = self.volumeFactor(loudnessDb: prepared.loudnessDb, replayGain: prepared.replayGain)
                // The stream took time to prepare; fade over what's left of the outgoing song.
                let fadeSeconds = max(CrossfadePlanner.minimumFade, min(plan.fadeSeconds, self.duration - self.position))
                let steps = max(10, Int(fadeSeconds * 20))
                let stepNs = UInt64((fadeSeconds / Double(steps)) * 1_000_000_000)

                for step in 1...steps {
                    try await Task.sleep(nanoseconds: stepNs)
                    guard !Task.isCancelled else { return }
                    guard self.current?.videoId == outgoingSong.videoId else {
                        self.cancelCrossfade()
                        return
                    }
                    let progress = Double(step) / Double(steps)
                    self.player.volume = self.baseVolume * self.fade * Float(curve.fadeOut(progress))
                    incomingPlayer.volume = incomingBaseVolume * self.fade * Float(curve.fadeIn(progress))
                }

                guard !Task.isCancelled else { return }
                guard self.current?.videoId == outgoingSong.videoId,
                      prepared.item.status != .failed else {
                    self.cancelCrossfade()
                    return
                }
                // The incoming song may have been removed from the queue during the fade.
                guard let targetIndex = self.queueState.entries.firstIndex(where: { $0.id == incomingEntryId }) else {
                    self.cancelCrossfade()
                    return
                }

                // Hand over cleanly to incomingPlayer as the primary player.
                let oldPlayer = self.player
                self.streamRecoveryAttempts = 0
                self.stallRecoveryTask?.cancel()
                self.stallRecoveryTask = nil
                self.recordQueueHistory(outgoingSong)
                self.queueState.jump(to: targetIndex)
                self.countedPlay = false
                self.currentLoudnessDb = prepared.loudnessDb
                self.currentReplayGain = self.loudnessNormalization ? prepared.replayGain : nil
                self.baseVolume = incomingBaseVolume
                self.configureAVPlayer(incomingPlayer)
                self.resourceLoader = prepared.loader
                self.observe(prepared.item)
                self.applyVolume()

                oldPlayer.pause()
                oldPlayer.replaceCurrentItem(with: nil)

                self.crossfadePlayer = nil
                self.crossfadeResourceLoader = nil
                self.crossfadeTask = nil
                self.isCrossfading = false

                let elapsed = incomingPlayer.currentTime().seconds
                self.position = elapsed.isFinite ? max(0, elapsed) : 0
                self.duration = 0
                self.durationSource = .none
                self.setDuration(
                    prepared.durationMs.map { Double($0) / 1000 } ?? (Double(incomingSong.durationMs) / 1000),
                    source: prepared.isOffline ? .catalog : .streamMetadata
                )
                if prepared.item.duration.isNumeric {
                    self.setDuration(prepared.item.duration.seconds, source: .media)
                }
                self.updateDiagnostics(
                    codec: prepared.codec,
                    bitrateKbps: prepared.bitrateKbps,
                    isHLS: prepared.isHLS,
                    isOffline: prepared.isOffline,
                    loudnessDb: prepared.loudnessDb
                )
                self.loadLyrics(for: incomingSong)
                self.updateNowPlaying()
                self.saveSession()
            } catch {
                self.cancelCrossfade()
            }
        }
    }

    private func prepareItem(for song: Song) async throws -> (
        item: AVPlayerItem,
        loader: StreamResourceLoader?,
        loudnessDb: Double?,
        durationMs: Int64?,
        codec: String?,
        bitrateKbps: Int?,
        isHLS: Bool,
        isOffline: Bool,
        replayGain: ReplayGainInfo?
    ) {
        if let offline = library.offline(song.videoId) {
            let item = AVPlayerItem(url: offline.url)
            let dur = Double(song.durationMs) / 1000
            let gain = await replayGain(for: offline.url)
            return (
                item,
                nil,
                offline.loudnessDb,
                song.durationMs,
                Self.inferLocalCodec(from: offline.url),
                Self.inferLocalBitrateKbps(url: offline.url, duration: dur),
                false,
                true,
                gain
            )
        }

        let stream = try await Innertube.shared.stream(song.videoId)
        let netStatus = await NetworkMonitor.shared.status
        let asset: AVURLAsset
        let loader: StreamResourceLoader?
        if stream.isHLS {
            loader = nil
            asset = AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers])
        } else {
            let resource = StreamResourceLoader(url: stream.url, headers: stream.headers, contentLength: stream.contentLength)
            loader = resource
            asset = AVURLAsset(url: StreamResourceLoader.proxyURL(for: stream.url))
            asset.resourceLoader.setDelegate(resource, queue: .global(qos: .userInitiated))
        }
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 30
        let quality = netStatus.isCellular ? cellularQuality : wifiOnlyQuality
        if let peak = Self.peakBitrate(for: quality) {
            item.preferredPeakBitRate = peak
        }
        return (
            item,
            loader,
            stream.loudnessDb,
            stream.durationMs,
            Self.parseCodec(from: stream.mimeType, isHLS: stream.isHLS),
            stream.bitrate.map { max(1, $0 / 1000) },
            stream.isHLS,
            false,
            nil
        )
    }

    private func cancelCrossfade() {
        crossfadeTask?.cancel()
        crossfadeTask = nil
        crossfadePlayer?.pause()
        crossfadePlayer?.replaceCurrentItem(with: nil)
        crossfadePlayer = nil
        crossfadeResourceLoader = nil
        if isCrossfading {
            isCrossfading = false
            applyVolume()
            updateDiagnostics()
        }
    }

    // MARK: Gapless

    /**
     * Keeps the engine's lined-up next file in step with the queue and the
     * settings: queues the next local file near the end of this one, and
     * withdraws it when the next song, repeat, crossfade or sleep timer change.
     */
    private func refreshGapless() {
        guard isUsingAudioEngine else {
            gaplessEntryId = nil
            return
        }
        let entries = queueState.entries
        let target = GaplessPlanner.targetIndex(
            enabled: gaplessEnabled,
            crossfadeDuration: crossfadeDuration,
            repeatMode: repeatMode,
            sleepAtSongEnd: sleepAtSongEnd,
            currentIsLocal: true,
            nextIsLocal: { [library] i in
                entries.indices.contains(i) && library.offline(entries[i].song.videoId) != nil
            },
            index: index,
            queueCount: entries.count,
            duration: duration,
            position: position
        )
        let targetEntry = target.map { entries[$0] }
        if let gaplessEntryId, gaplessEntryId == targetEntry?.id, audioEnginePlayer.queuedURL != nil { return }

        let wasQueued = gaplessEntryId != nil || audioEnginePlayer.queuedURL != nil
        if wasQueued {
            let playingId = queueState.currentEntry?.id
            // Withdrawing may find the boundary already passed, which hands over to the queued song.
            audioEnginePlayer.cancelQueued()
            gaplessEntryId = nil
            if queueState.currentEntry?.id != playingId {
                updateDiagnostics()
                return
            }
        }
        if let targetEntry, targetEntry.id != gaplessRejectedEntryId,
           let offline = library.offline(targetEntry.song.videoId) {
            if audioEnginePlayer.queueNext(url: offline.url) {
                gaplessEntryId = targetEntry.id
                // Have its ReplayGain ready for the hand-over.
                let url = offline.url
                Task { [weak self] in _ = await self?.replayGain(for: url) }
            } else {
                gaplessRejectedEntryId = targetEntry.id
            }
        }
        if wasQueued || gaplessEntryId != nil { updateDiagnostics() }
    }

    /** The engine moved on to the lined-up file: the queue, playhead, level, lyrics and now-playing follow. */
    private func handleGaplessAdvance() {
        let outgoing = current
        guard let entryId = gaplessEntryId,
              let newIndex = queueState.entries.firstIndex(where: { $0.id == entryId }) else {
            // The engine played on into a file the queue no longer expects; load what the queue says is next.
            gaplessEntryId = nil
            if queueState.advance(repeatMode: repeatMode) {
                if let outgoing { recordQueueHistory(outgoing) }
                load()
            } else {
                pause()
            }
            return
        }
        if let outgoing { recordQueueHistory(outgoing) }
        gaplessEntryId = nil
        gaplessRejectedEntryId = nil
        queueState.jump(to: newIndex)
        guard let song = current else { return }
        recordPlaybackEvent(.queueTransition, song: outgoing, message: "Gapless hand-over to next track", detail: "now playing: \(song.title)")
        countedPlay = false
        error = nil
        duration = 0
        durationSource = .none
        setDuration(Double(song.durationMs) / 1000, source: .catalog)
        setDuration(audioEnginePlayer.duration, source: .media)
        position = audioEnginePlayer.currentTime
        let offline = library.offline(song.videoId)
        setLoudness(offline?.loudnessDb, replayGain: offline.flatMap { cachedReplayGain($0.url) })
        if let offline { readReplayGainIfNeeded(offline.url, for: song.videoId) }
        updateDiagnostics(
            codec: offline.flatMap { Self.inferLocalCodec(from: $0.url) },
            bitrateKbps: offline.flatMap { Self.inferLocalBitrateKbps(url: $0.url, duration: duration) },
            isHLS: false,
            isOffline: true
        )
        diagnostics.loudnessDb = offline?.loudnessDb
        loadLyrics(for: song)
        updateNowPlaying()
        saveSession()
    }

    // MARK: Sleep timer

    /** Stops the music in [minutes], with the last seconds faded out; nil turns the timer off. */
    func sleep(inMinutes minutes: Int?) {
        let wasAtSongEnd = sleepAtSongEnd
        sleepAtSongEnd = false
        defer { if wasAtSongEnd { refreshGapless() } }
        sleepAt = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
        fade = 1
        applyVolume()
    }

    /** Stops the music when the song playing now ends. */
    func sleepAtEndOfSong() {
        sleepAt = nil
        sleepAtSongEnd = true
        fade = 1
        applyVolume()
        // The music stops at this song's end, so nothing may follow it gaplessly.
        refreshGapless()
    }

    private func sleepNow() {
        recordPlaybackEvent(.sleepTimerFired, song: current, message: "Sleep timer fired; stopping playback", detail: nil)
        sleepAt = nil
        sleepAtSongEnd = false
        pause()
        fade = 1
        applyVolume()
    }

    private func observe(_ item: AVPlayerItem) {
        // A new item starts a fresh failure identity.
        lastFailureRecoveryItem = nil
        itemObservers = [
            item.observe(\.status) { @Sendable [weak self] item, _ in
                Task { @MainActor in
                    guard let self else { return }
                    if item.status == .failed {
                        self.handleAVPlayerFailure(item.error, item: item)
                    }
                    if item.status == .readyToPlay, item.duration.isNumeric {
                        self.setDuration(item.duration.seconds, source: .media)
                    }
                }
            },
        ]
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleCurrentTrackEnded()
            }
        }
        if let failedObserver { NotificationCenter.default.removeObserver(failedObserver) }
        failedObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self, weak item] note in
            let err = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            MainActor.assumeIsolated {
                self?.handleAVPlayerFailure(err, item: item)
            }
        }
        if let stalledObserver { NotificationCenter.default.removeObserver(stalledObserver) }
        stalledObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleAVPlayerStall()
            }
        }
    }

    private func handleAVPlayerFailure(_ err: Error?, item: AVPlayerItem? = nil) {
        guard !isUsingAudioEngine, let song = current else { return }
        // KVO and the failure notification can report the same failed item
        // twice, and a late report can arrive after recovery already replaced
        // the item; recover once per item, and only for the item still loaded.
        if let item {
            guard player.currentItem === item else { return }
            let id = ObjectIdentifier(item)
            guard id != lastFailureRecoveryItem else { return }
            lastFailureRecoveryItem = id
        }
        recordPlaybackEvent(
            .streamFailed,
            song: song,
            message: "Playback failed: \(Self.describe(err))",
            detail: Self.errorLogSummary(for: item)
        )
        if library.offline(song.videoId) == nil, streamRecoveryAttempts < 2 {
            streamRecoveryAttempts += 1
            let resumeAt = position
            // Resume from the intent captured when playback started, not
            // from `isPlaying` / `player.rate`: both are already false by
            // the time this handler runs, so reading them here reloaded the
            // track paused. A listener who paused stays paused — `pause()`
            // clears the intent.
            recordPlaybackEvent(
                .recoveryAttempt,
                song: song,
                message: "Re-resolving stream (attempt \(streamRecoveryAttempts)/2)",
                detail: "resuming at \(String(format: "%.1f", resumeAt))s, will resume: \(playbackIntent)"
            )
            load(autoplay: playbackIntent, seekTo: resumeAt, resetRecovery: false)
            return
        }
        isBuffering = false
        isPlaying = false
        error = Self.describe(err)
        recordPlaybackEvent(.unexpectedStop, song: song, message: "Playback stopped after recovery was exhausted", detail: Self.describe(err))
        updateNowPlaying()
    }

    private func handleAVPlayerStall() {
        guard !isUsingAudioEngine, isPlaying, let song = current else { return }
        recordPlaybackEvent(
            .buffering,
            song: song,
            message: "Playback stalled waiting for data",
            detail: Self.accessLogSummary(for: player.currentItem)
        )
        stallRecoveryTask?.cancel()
        let stalledPosition = position
        let videoId = song.videoId
        stallRecoveryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, let self,
                  !self.isUsingAudioEngine,
                  self.current?.videoId == videoId,
                  self.isPlaying else { return }
            if self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
               abs(self.position - stalledPosition) < 0.5 {
                self.recordPlaybackEvent(
                    .recoveryAttempt,
                    song: self.current,
                    message: "Still stalled after 5s; nudging playback",
                    detail: Self.accessLogSummary(for: self.player.currentItem)
                )
                self.ensureAudioSessionActive()
                self.player.play()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                let stillStuck = !Task.isCancelled
                    && !self.isUsingAudioEngine
                    && self.current?.videoId == videoId
                    && self.isPlaying
                    && self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                    && abs(self.position - stalledPosition) < 0.5
                if stillStuck {
                    if self.library.offline(videoId) == nil, self.streamRecoveryAttempts < 2 {
                        self.streamRecoveryAttempts += 1
                        self.recordPlaybackEvent(
                            .recoveryAttempt,
                            song: self.current,
                            message: "Stall persisted; re-resolving stream (attempt \(self.streamRecoveryAttempts)/2)",
                            detail: nil
                        )
                        self.load(autoplay: true, seekTo: self.position, resetRecovery: false)
                    } else {
                        self.recordPlaybackEvent(
                            .unexpectedStop,
                            song: self.current,
                            message: "Stall persisted after recovery was exhausted",
                            detail: nil
                        )
                    }
                } else if self.current?.videoId == videoId, self.isPlaying {
                    self.recordPlaybackEvent(.stallRecovered, song: self.current, message: "Stall cleared", detail: nil)
                }
            } else {
                self.recordPlaybackEvent(.stallRecovered, song: self.current, message: "Stall cleared within 5s", detail: nil)
            }
        }
    }

    private func handleCurrentTrackEnded() {
        recordPlaybackEvent(
            .trackEnded,
            song: current,
            message: "Track ended",
            detail: "repeat: \(repeatMode), sleep at song end: \(sleepAtSongEnd)"
        )
        if sleepAtSongEnd {
            sleepAtSongEnd = false
            // Ready on the next song for the morning, but quiet.
            if index + 1 < queue.count {
                if let cur = current { recordQueueHistory(cur) }
                queueState.jump(to: index + 1)
                load(autoplay: false)
            } else {
                seek(to: 0)
            }
        } else if repeatMode == .one {
            ensureAudioSessionActive()
            seek(to: 0)
            if isUsingAudioEngine {
                audioEnginePlayer.play()
                isPlaying = audioEnginePlayer.isPlaying
            } else {
                player.play()
            }
        } else {
            next()
        }
    }

    private func tick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        position = seconds
        // A listen counts after 30 seconds, or half of a short song.
        if !countedPlay, let song = current, seconds >= min(30, max(duration, 1) / 2) {
            countedPlay = true
            library.recordPlay(song)
        }
        // The sleep timer: the last seconds (per `sleepFadeSeconds`) fade out, then the music stops.
        if let sleepAt {
            let left = sleepAt.timeIntervalSinceNow
            if left <= 0 {
                sleepNow()
            } else if sleepFadeSeconds > 0, left < Double(sleepFadeSeconds) {
                fade = Float(SleepFade.factor(remaining: left, fadeSeconds: sleepFadeSeconds))
                applyVolume()
            } else if fade != 1 {
                fade = 1
                applyVolume()
            }
        }
        // Line the next local file up on the engine so it follows without a gap.
        if isUsingAudioEngine { refreshGapless() }
        // Near the end of the queue, have the radio's next songs ready.
        if autoplay, repeatMode != .all, index == queue.count - 1, duration > 0, duration - seconds < 25, radioTask == nil {
            extendWithRadio()
        }
        // Overlapping crossfade for AVPlayer streams.
        startCrossfadeIfNeeded(at: seconds)
    }

    /**
     * Extends the queue with radio for the last song. When [thenAdvance] is
     * true, the end-of-track advance waits on the fetch: if a prefetch is
     * already in flight, the advance fires when it lands instead of being
     * dropped, and if the fetch fails or adds no new songs, playback stops
     * with a reason in diagnostics instead of silently. Advancing happens
     * exactly once per request.
     */
    private func extendWithRadio(thenAdvance: Bool = false) {
        guard let seed = queue.last else { return }
        if thenAdvance {
            radioAdvancePending = true
            pendingRadioSeedVideoId = current?.videoId
            pendingRadioSeedPosition = position
        }
        // A prefetch already in flight carries the pending advance when it lands.
        guard radioTask == nil else { return }
        radioTask = Task { [weak self] in
            defer { Task { @MainActor in self?.radioTask = nil } }
            guard let self else { return }
            do {
                let more = try await MusicRepository.radio(after: seed)
                guard !Task.isCancelled else { return }
                let added = self.queueState.appendAutoplay(more)
                guard added > 0 else {
                    self.recordPlaybackEvent(.radioEmpty, song: seed, message: "Radio returned no new songs", detail: nil)
                    self.failPendingRadioAdvance(reason: "Couldn't load more songs")
                    return
                }
                self.queueChanged()
                self.recordPlaybackEvent(.radioAppended, song: seed, message: "Radio added \(added) song\(added == 1 ? "" : "s")", detail: nil)
                self.firePendingRadioAdvanceIfNeeded()
            } catch {
                guard !Task.isCancelled else { return }
                self.recordPlaybackEvent(.radioFailed, song: seed, message: "Radio fetch failed", detail: "\(error)")
                self.failPendingRadioAdvance(reason: "Couldn't load more songs")
            }
        }
    }

    /** Advances exactly once when a radio prefetch lands, if the end-of-track advance was waiting on it. */
    private func firePendingRadioAdvanceIfNeeded() {
        guard radioAdvancePending else { return }
        radioAdvancePending = false
        let seedVideoId = pendingRadioSeedVideoId
        pendingRadioSeedVideoId = nil
        let seedPosition = pendingRadioSeedPosition
        pendingRadioSeedPosition = 0
        // Only advance if the listener is still on the song the advance was
        // requested for, still at the end of the queue, and the playhead
        // hasn't gone backward since (replay / seek-back means they changed
        // their mind). A listener who pressed Next mid-song still advances
        // when the songs land; one who paused mid-song advances paused.
        guard let seedVideoId, current?.videoId == seedVideoId, index == queue.count - 1,
              position >= seedPosition - 1 else {
            recordPlaybackEvent(.radioAdvanceSkipped, song: current, message: "Pending radio advance dropped: listener moved on", detail: seedVideoId)
            return
        }
        // Advance inline: calling next() here could re-enter extendWithRadio
        // while this fetch is still the in-flight task and strand a new
        // pending advance with no task to fire it.
        cancelCrossfade()
        recordSkipIfEarly()
        let outgoing = current
        if queueState.advance(repeatMode: repeatMode) {
            if let outgoing { recordQueueHistory(outgoing) }
            recordPlaybackEvent(.queueTransition, song: outgoing, message: "Radio landed; advanced to the next song", detail: current.map { "now playing: \($0.title)" })
            load(autoplay: isPlaying || position >= max(0, duration - 1))
        } else {
            // Radio delivered songs but the queue is still exhausted (the
            // listener removed them while the fetch was in flight).
            recordPlaybackEvent(.unexpectedStop, song: current, message: "Radio landed but the queue is still empty", detail: nil)
            error = "Couldn't load more songs"
            isBuffering = false
            isPlaying = false
            updateNowPlaying()
        }
    }

    /** The radio couldn't extend the queue while an advance was waiting: stop with a reason instead of silently. */
    private func failPendingRadioAdvance(reason: String) {
        guard radioAdvancePending else { return }
        radioAdvancePending = false
        pendingRadioSeedVideoId = nil
        pendingRadioSeedPosition = 0
        recordPlaybackEvent(.unexpectedStop, song: current, message: "Playback stopped: radio could not extend the queue", detail: reason)
        error = reason
        isBuffering = false
        isPlaying = false
        updateNowPlaying()
    }

    // MARK: Lyrics & Offset

    func setLyricOffset(_ ms: Int64) {
        lyricOffsetMs = ms
        if let song = current {
            library.setLyricOffset(ms, for: song.videoId)
        }
        lyrics = rawLyrics?.applyingOffset(ms)
    }

    /** Shows lyrics the listener picked (e.g. another LRCLIB version), keeping their real source. */
    func applyLyrics(_ text: String, source: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let song = current else { return }
        let parsed = LrcParser.parse(trimmed, durationMs: Int64(duration * 1000))
        let chosen: Lyrics = parsed.isEmpty ? .plain(trimmed, source: source) : .synced(parsed, source: source)
        rawLyrics = chosen
        lyrics = chosen.applyingOffset(lyricOffsetMs)
        lyricsLoading = false
        customLyricsByVideoId[song.videoId] = chosen
    }

    func importCustomLyrics(_ lrcText: String) {
        let trimmed = lrcText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let parsed = LrcParser.parse(trimmed, durationMs: Int64(duration * 1000))
        let imported: Lyrics = parsed.isEmpty
            ? .plain(trimmed, source: "Custom")
            : .synced(parsed, source: "Custom LRC")

        rawLyrics = imported
        lyrics = imported.applyingOffset(lyricOffsetMs)
        lyricsLoading = false
        if let song = current {
            customLyricsByVideoId[song.videoId] = imported
        }
    }

    func refreshLyrics() {
        guard let song = current else { return }
        customLyricsByVideoId.removeValue(forKey: song.videoId)
        loadLyrics(for: song)
    }

    private func loadLyrics(for song: Song) {
        lyricsTask?.cancel()
        lyricOffsetMs = library.lyricOffset(for: song.videoId)

        if let custom = customLyricsByVideoId[song.videoId] {
            rawLyrics = custom
            lyrics = custom.applyingOffset(lyricOffsetMs)
            lyricsLoading = false
            return
        }

        rawLyrics = nil
        lyrics = nil
        lyricsLoading = true
        lyricsTask = Task { [weak self] in
            let found = try? await Lrclib.lookup(title: song.title, artist: song.artist, durationMs: song.durationMs)
            guard !Task.isCancelled, let self, self.current?.videoId == song.videoId else { return }
            let resolved = found ?? nil
            self.rawLyrics = resolved
            self.lyrics = resolved?.applyingOffset(self.lyricOffsetMs)
            self.lyricsLoading = false
        }
    }

    // MARK: Diagnostics

    /**
     * Records a playback event to the persisted diagnostics log
     * (`PlaybackDiagnosticsLog.shared`, Application Support/OpenTune) and to
     * the `@Published` mirror the Diagnostics destination reads. Cheap and
     * infallible by design: logging must never take playback down with it.
     */
    private func recordPlaybackEvent(
        _ kind: PlaybackDiagnosticsEvent.Kind,
        song: Song? = nil,
        message: String,
        detail: String? = nil
    ) {
        let event = PlaybackDiagnosticsEvent(
            kind: kind,
            songTitle: song?.title,
            songArtist: song?.artist,
            videoId: song?.videoId,
            message: message,
            detail: detail
        )
        PlaybackDiagnosticsLog.shared.record(event)
        playbackDiagnosticsEvents.append(event)
        if playbackDiagnosticsEvents.count > 100 {
            playbackDiagnosticsEvents.removeFirst(playbackDiagnosticsEvents.count - 100)
        }
    }

    /** The last lines of the failed item's error log, for diagnostics; nil when the item kept no log. */
    private static func errorLogSummary(for item: AVPlayerItem?) -> String? {
        guard let events = item?.errorLog()?.events, !events.isEmpty else { return nil }
        let lines = events.suffix(3).compactMap { event -> String? in
            guard let uri = event.uri else { return nil }
            return "\(uri) [\(event.errorStatusCode)]\(event.errorComment.map { " \($0)" } ?? "")"
        }
        return lines.isEmpty ? nil : lines.joined(separator: "; ")
    }

    /** The last segment the player was fetching, for stall diagnostics; nil when the item kept no log. */
    private static func accessLogSummary(for item: AVPlayerItem?) -> String? {
        guard let event = item?.accessLog()?.events.last else { return nil }
        return "last segment: \(event.uri ?? "?"), \(event.numberOfBytesTransferred) bytes, \(Int(event.observedBitrate)) bps"
    }

    /** Stream-lookup attempts for one song before giving up and moving on. */
    private static let streamLoadMaxAttempts = 3

    /** Stream lookups worth retrying: rate limits, server errors, and transport failures. A removed video or an unplayable format will not recover. */
    private static func isRetryableStreamError(_ error: Error) -> Bool {
        if let failure = error as? Innertube.Failure {
            switch failure {
            case .rateLimited: return true
            case let .badResponse(code): return code == 429 || code == 408 || (500..<600).contains(code)
            case .unplayable, .noStream: return false
            }
        }
        if error is CancellationError { return false }
        return (error as NSError).domain == NSURLErrorDomain
    }

    private func updateDiagnostics(
        codec: String? = nil,
        bitrateKbps: Int? = nil,
        isHLS: Bool? = nil,
        isOffline: Bool? = nil,
        loudnessDb: Double? = nil
    ) {
        let route = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "Speaker"
        diagnostics = AudioDiagnostics(
            codec: codec ?? diagnostics.codec,
            bitrateKbps: bitrateKbps ?? diagnostics.bitrateKbps,
            isHLS: isHLS ?? diagnostics.isHLS,
            isOffline: isOffline ?? diagnostics.isOffline,
            outputRoute: route,
            isEqualizerActive: isEqualizerActive,
            isCrossfadeActive: isCrossfading,
            loudnessDb: loudnessDb ?? diagnostics.loudnessDb,
            replayGainDb: loudnessNormalization ? currentReplayGain?.gainDb : nil,
            replayGainPeak: loudnessNormalization ? currentReplayGain?.peak : nil,
            replayGainSource: loudnessNormalization ? currentReplayGain?.source : nil,
            isGaplessQueued: isUsingAudioEngine && gaplessEntryId != nil
        )
    }

    private static func parseCodec(from mimeType: String?, isHLS: Bool) -> String? {
        if let mime = mimeType?.lowercased() {
            if mime.contains("opus") { return "Opus" }
            if mime.contains("flac") { return "FLAC" }
            if mime.contains("mp4a") || mime.contains("mp4") || mime.contains("aac") { return "AAC" }
            if mime.contains("mpeg") || mime.contains("mp3") { return "MP3" }
        }
        return isHLS ? "HLS" : nil
    }

    private static func inferLocalCodec(from url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "m4a", "aac", "mp4": return "AAC"
        case "mp3": return "MP3"
        case "flac": return "FLAC"
        case "wav": return "PCM"
        case "aiff", "aif": return "AIFF"
        case "opus": return "Opus"
        default: return nil
        }
    }

    private static func inferLocalBitrateKbps(url: URL, duration: Double) -> Int? {
        guard duration > 0,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = (attrs[.size] as? NSNumber)?.doubleValue, bytes > 0 else { return nil }
        return max(1, Int((bytes * 8.0 / duration) / 1000.0))
    }

    private static func peakBitrate(for quality: String) -> Double? {
        switch quality.lowercased() {
        case "low": return 64_000
        case "medium": return 128_000
        default: return nil
        }
    }

    // MARK: System

    /**
     * Activates the playback audio session. Failures used to be swallowed
     * with `try?`, so a session that never activated left `play()` silently
     * doing nothing; they are now recorded in diagnostics. Returns whether
     * the session is active. Callers ignore the result (playback still
     * attempts to start) — the log is the point.
     */
    @discardableResult
    private func ensureAudioSessionActive() -> Bool {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback || session.mode != .default || session.routeSharingPolicy != .longFormAudio {
            do {
                try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
            } catch {
                recordPlaybackEvent(.sessionActivationFailed, message: "Could not set the playback audio session category", detail: "\(error)")
                return false
            }
        }
        do {
            try session.setActive(true)
        } catch {
            recordPlaybackEvent(.sessionActivationFailed, message: "Could not activate the audio session", detail: "\(error)")
            return false
        }
        return true
    }

    private func configureSession() {
        ensureAudioSessionActive()
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            // Read everything from the notification here; only Sendable values cross into the main actor.
            let opts = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            MainActor.assumeIsolated {
                guard let self else { return }
                switch type {
                case .began:
                    self.wasInterruptedWhilePlaying = self.isPlaying
                    self.recordPlaybackEvent(
                        .interruptionBegan,
                        song: self.current,
                        message: "Audio interruption began",
                        detail: "was playing: \(self.isPlaying)"
                    )
                    // A system pause, not a listener pause: keep `playbackIntent`
                    // so the end of the interruption can resume from it.
                    if self.isPlaying { self.pausePreservingIntent() }
                case .ended:
                    let systemSaysResume = opts.map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
                    let wasPlaying = self.wasInterruptedWhilePlaying
                    // Resume only from the stored pre-interruption intent: the
                    // listener may have paused during the interruption (via
                    // Control Center or the app), which clears `playbackIntent`.
                    let shouldResume = wasPlaying && self.playbackIntent && systemSaysResume
                    self.wasInterruptedWhilePlaying = false
                    self.recordPlaybackEvent(
                        .interruptionEnded,
                        song: self.current,
                        message: "Audio interruption ended",
                        detail: "resume: \(shouldResume) (was playing: \(wasPlaying), intent: \(self.playbackIntent), system shouldResume: \(systemSaysResume))"
                    )
                    if shouldResume {
                        self.playbackIntent = true
                        self.ensureAudioSessionActive()
                        if self.isUsingAudioEngine {
                            self.audioEnginePlayer.play()
                            self.isPlaying = self.audioEnginePlayer.isPlaying
                            self.updateNowPlaying()
                        } else {
                            self.player.play()
                        }
                    }
                @unknown default:
                    break
                }
            }
        }
        // Headphones out: pause, as every music app does; also keep outputRoute diagnostics fresh.
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let self else { return }
                if let raw, AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable {
                    self.pause()
                }
                self.updateDiagnostics()
            }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.recordPlaybackEvent(.mediaServicesReset, song: self.current, message: "Media services were reset; rebuilding the pipeline", detail: "will resume: \(self.playbackIntent)")
                self.ensureAudioSessionActive()
                if self.isUsingAudioEngine {
                    self.audioEnginePlayer.handleMediaServicesReset()
                    self.isPlaying = self.audioEnginePlayer.isPlaying
                    self.updateNowPlaying()
                } else if self.current != nil {
                    // Resume from the stored intent, not from `isPlaying`,
                    // which the reset itself may already have cleared.
                    let shouldPlay = self.playbackIntent
                    let resumeAt = self.position
                    self.configureAVPlayer(AVPlayer())
                    self.load(autoplay: shouldPlay, seekTo: resumeAt)
                }
            }
        }
    }

    private func configureRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.toggle() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.toggle() }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.previous() }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(to: e.positionTime) }
            return .success
        }
    }

    private func updateNowPlaying() {
        defer { AppPlaybackBridge.shared.syncWidgetSnapshot() }
        guard let song = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(speed) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(speed),
        ]
        if let album = song.albumName { info[MPMediaItemPropertyAlbumTitle] = album }
        // Music Haptics matches the recording by ISRC; nil today (see `currentSongISRC`).
        if let isrc = currentSongISRC { info[MPNowPlayingInfoPropertyInternationalStandardRecordingCode] = isrc }
        let existing = MPNowPlayingInfoCenter.default().nowPlayingInfo
        if artworkFor == song.videoId, let art = existing?[MPMediaItemPropertyArtwork] { info[MPMediaItemPropertyArtwork] = art }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        if artworkFor != song.videoId, let url = song.thumbnailUrl.artworkAt(Art.player) {
            artworkFor = song.videoId
            Task {
                guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) else { return }
                let artwork = Self.makeArtwork(image)
                await MainActor.run {
                    guard self.current?.videoId == song.videoId else { return }
                    var now = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? info
                    now[MPMediaItemPropertyArtwork] = artwork
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = now
                }
            }
        }
    }

    /** Built off-MainActor so MediaPlayer's background queue can invoke the handler without tripping Swift 6 isolation checks. */
    private nonisolated static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private static func describe(_ error: Error?) -> String {
        guard let ns = error as NSError? else { return "Couldn't play this song" }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            let reason = underlying.localizedFailureReason ?? underlying.localizedDescription
            if !reason.isEmpty { return reason }
        }
        return ns.localizedDescription
    }
}

/**
 * Feeds byte-range chunks of an adaptive audio stream to AVURLAsset.
 * googlevideo.com rejects un-ranged or full-file GETs with HTTP 403, which
 * AVPlayer surfaces as "unknown error" when loading the URL directly.
 */
private final class StreamResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private static let scheme = "opentune-stream"
    private let originalURL: URL
    private let headers: [String: String]
    private let knownLength: Int64?
    private let lock = NSLock()
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    static func proxyURL(for url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.scheme = scheme
        return components.url ?? url
    }

    init(url: URL, headers: [String: String], contentLength: Int64?) {
        self.originalURL = url
        self.headers = headers
        self.knownLength = contentLength
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        let key = ObjectIdentifier(loadingRequest)
        let task = Task {
            defer { self.lock.withLock { _ = self.tasks.removeValue(forKey: key) } }
            do {
                let infoReq = loadingRequest.contentInformationRequest
                let dataReq = loadingRequest.dataRequest
                var offset = dataReq?.requestedOffset ?? 0
                var remaining = Int64(dataReq?.requestedLength ?? 2)
                if infoReq != nil && dataReq == nil { remaining = 2 }
                let chunkSize: Int64 = 512 * 1024

                while remaining > 0 {
                    try Task.checkCancellation()
                    let step = min(chunkSize, remaining)
                    let end = offset + step - 1
                    var req = URLRequest(url: originalURL, timeoutInterval: 30)
                    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                    req.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
                    let (data, response) = try await fetchWithTransientRetry(req)
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                        throw NSError(
                            domain: "StreamResourceLoader",
                            code: code,
                            userInfo: [NSLocalizedDescriptionKey: "Stream returned HTTP \(code)"]
                        )
                    }
                    if let infoReq {
                        infoReq.isByteRangeAccessSupported = true
                        infoReq.contentType = UTType.mpeg4Audio.identifier
                        if let cr = http.value(forHTTPHeaderField: "Content-Range"),
                           let total = cr.split(separator: "/").last.flatMap({ Int64($0) }) {
                            infoReq.contentLength = total
                        } else if let known = knownLength {
                            infoReq.contentLength = known
                        }
                    }
                    dataReq?.respond(with: data)
                    offset += Int64(data.count)
                    remaining -= Int64(data.count)
                    if Int64(data.count) < step { break }
                }
                loadingRequest.finishLoading()
            } catch is CancellationError {
            } catch {
                loadingRequest.finishLoading(with: error)
            }
        }
        lock.withLock { tasks[key] = task }
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        let key = ObjectIdentifier(loadingRequest)
        lock.withLock { tasks.removeValue(forKey: key) }?.cancel()
    }

    /** Retries transient network drops/timeouts and 5xx responses; fails fast on 403/404 or cancellation. */
    private func fetchWithTransientRetry(_ request: URLRequest) async throws -> (Data, URLResponse) {
        var lastError: Error?
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, (500..<600).contains(http.statusCode), attempt < 2 {
                    try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 500_000_000)
                    continue
                }
                return (data, response)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if attempt < 2 {
                    try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 500_000_000)
                    continue
                }
            }
        }
        throw lastError ?? URLError(.unknown)
    }
}

/**
 * Sendable weak handle so the Sing engine (which runs detached, off the
 * main actor) can report progress back to the @MainActor `Player`: the
 * progress closure cannot capture the Player itself, so it captures this
 * box and hops back with `Task { @MainActor in ... }`.
 */
private final class WeakPlayerBox: @unchecked Sendable {
    weak var player: Player?
    init(_ player: Player) { self.player = player }
}
