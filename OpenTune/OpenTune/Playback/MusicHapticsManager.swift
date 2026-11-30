import AVFoundation
import Combine
import CoreHaptics
import MediaAccessibility
import OpenTuneCore
import UIKit

/**
 * Which haptics, if any, are actually playing along with the music.
 *
 * `.system` is Apple's Music Haptics: a haptic track Apple made for the
 * recording, played by the system. `.audioReactive` is OpenTune's own
 * fallback: haptic events generated on-device from the audio samples of a
 * downloaded or imported track. The two are different features with
 * different coverage, and the UI must never present the fallback as
 * Apple Music Haptics.
 */
public enum MusicHapticsMode: String, Sendable {
    case system
    case audioReactive
    case none
}

/** Why no haptics are active right now. */
public enum MusicHapticsUnavailableReason: String, Sendable {
    /** The device has no Taptic Engine (`CHHapticEngine` reports no support). */
    case deviceUnsupported
    /** The app's own Music Haptics toggle is off. */
    case appDisabled
    /** Music Haptics is off in Settings → Accessibility → Music Haptics. */
    case systemSettingOff
    /** The current recording has no ISRC, so Apple can't match a haptic track to it. */
    case noISRCOnTrack
    /** Apple has no haptic track for this recording's ISRC. */
    case noHapticTrackForRecording
    /** The audio-reactive fallback only works for downloaded/imported tracks. */
    case noLocalAudio
    /** The app is backgrounded; the fallback stops (system haptics is unaffected). */
    case backgrounded
}

/**
 * Music Haptics: Apple's system feature plus OpenTune's audio-reactive fallback.
 *
 * How the system path works (Apple's model, not ours): the app declares
 * `MusicHapticsSupported` in its Info.plist and publishes the recording's
 * ISRC in the Now Playing info (`Player` does this in `updateNowPlaying()`
 * whenever `currentSongISRC` is non-nil). The *system* then plays Apple's
 * haptic track for that recording, when the user has Music Haptics on in
 * Settings → Accessibility → Music Haptics. This manager never starts or
 * stops system haptics — it only observes, through `MAMusicHapticsManager`:
 * whether the system setting is on, whether a haptic track exists for the
 * current ISRC, and whether one is playing.
 *
 * Honest coverage today: `Song` carries no ISRC (YouTube Music results
 * carry none), so `currentTrackHasISRC` is false for every catalog track
 * and system haptics cannot identify any of them. That is reported as
 * `.noISRCOnTrack`, never papered over. When an ISRC enrichment lands
 * (the iTunes Search lookup in the provider design is the natural source),
 * it plugs into `Player.currentSongISRC` and this manager lights up with
 * no other change.
 *
 * The fallback is independent: when system haptics can't run, and the
 * listener opted into it, haptic events are generated on-device from the
 * actual PCM samples of a downloaded or imported track, timed to the
 * playhead. It never runs for streamed tracks (no local samples to read),
 * never runs while paused, and stops when the app backgrounds.
 *
 * Wiring: construct with the app's `Player` and `Library` (e.g. in
 * `OpenTuneApp`, next to the `Player`/`Library` state objects) and keep
 * the instance alive for the app's lifetime; the Settings slice embeds
 * `HapticsSettingsSection` and reads the published state here.
 */
@MainActor
public final class MusicHapticsManager: ObservableObject {

    // MARK: - Settings keys

    /** App-level participation in Apple's Music Haptics. Default on: the system setting is the real gate. */
    public static let systemEnabledKey = "haptics.music.enabled"
    /** The audio-reactive fallback. Default off: it is opt-in and clearly not Apple Music Haptics. */
    public static let audioReactiveEnabledKey = "haptics.audioReactive.enabled"

    // MARK: - Published state (the Settings slice's API)

    /** The device can produce haptics at all (`CHHapticEngine` hardware support). */
    @Published public private(set) var isSupported: Bool
    /** The app's own Music Haptics toggle (persisted). */
    @Published public var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Self.systemEnabledKey) }
    }
    /** The system Music Haptics setting (Settings → Accessibility → Music Haptics) is on. */
    @Published public private(set) var systemSettingOn: Bool
    /** The current recording has an ISRC Apple could match a haptic track to. */
    @Published public private(set) var currentTrackHasISRC: Bool = false
    /** Apple has a haptic track for the current recording. nil while unknown (no ISRC, or the check hasn't returned). */
    @Published public private(set) var systemHapticTrackAvailable: Bool?
    /** The system is currently playing a haptic track for the Now Playing song. */
    @Published public private(set) var isSystemHapticTrackPlaying: Bool = false
    /** The audio-reactive fallback toggle (persisted, off by default). */
    @Published public var isAudioReactiveEnabled: Bool {
        didSet { UserDefaults.standard.set(isAudioReactiveEnabled, forKey: Self.audioReactiveEnabledKey) }
    }
    /** The audio-reactive fallback engine is running right now. */
    @Published public private(set) var isAudioReactiveActive: Bool = false
    /** Which haptics, if any, are actually playing. */
    @Published public private(set) var activeMode: MusicHapticsMode = .none
    /** Why nothing is active, when `activeMode == .none`. */
    @Published public private(set) var unavailableReason: MusicHapticsUnavailableReason?

    // MARK: - Private state

    private let player: Player
    private let library: Library
    private var cancellables: Set<AnyCancellable> = []
    private var notificationTokens: [NSObjectProtocol] = []
    private var statusObserverToken: (any NSCopying)?
    private var isForeground: Bool = true

    /** videoId → whether Apple has a haptic track for that recording's ISRC. */
    private var availabilityCache: [String: Bool] = [:]
    /** The ISRC the in-flight availability check is for; stale results are dropped. */
    private var pendingAvailabilityISRC: String?

    /** The fallback engine; created lazily, only when the fallback is enabled. */
    private var fallback: AudioReactiveHaptics?

    // MARK: - Init

    init(player: Player, library: Library) {
        self.player = player
        self.library = library
        self.isSupported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
        self.isEnabled = UserDefaults.standard.object(forKey: Self.systemEnabledKey) as? Bool ?? true
        self.isAudioReactiveEnabled = UserDefaults.standard.object(forKey: Self.audioReactiveEnabledKey) as? Bool ?? false
        self.systemSettingOn = MAMusicHapticsManager.shared.isActive

        // Track changes and play/pause drive everything else.
        player.$isPlaying
            .sink { [weak self] _ in Task { @MainActor in self?.reevaluate() } }
            .store(in: &cancellables)
        player.$queueState
            .sink { [weak self] _ in Task { @MainActor in self?.trackDidChange() } }
            .store(in: &cancellables)

        // The system Music Haptics setting can change while the app is running.
        notificationTokens.append(
            NotificationCenter.default.addObserver(
                forName: MAMusicHapticsManager.activeStatusDidChangeNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.systemSettingDidChange() }
            }
        )
        // The fallback stops in the background and resumes on return.
        notificationTokens.append(
            NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.didEnterBackground() }
            }
        )
        notificationTokens.append(
            NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.willEnterForeground() }
            }
        )

        // Observe whether the system is playing a haptic track for the Now Playing song.
        // The callback reports (matching code, is playing); the code is matched against
        // the current ISRC so a stale report for a previous song is ignored.
        statusObserverToken = MAMusicHapticsManager.shared.addStatusObserver { [weak self] code, playing in
            Task { @MainActor in self?.systemPlaybackStatusChanged(code: code, playing: playing) }
        }

        trackDidChange()
    }

    isolated deinit {
        if let token = statusObserverToken {
            MAMusicHapticsManager.shared.removeStatusObserver(token)
        }
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        fallback?.stop()
        cancellables.removeAll()
    }

    // MARK: - Evaluation

    private func trackDidChange() {
        let isrc = player.currentSongISRC
        currentTrackHasISRC = isrc != nil
        systemHapticTrackAvailable = nil
        isSystemHapticTrackPlaying = false
        stopFallback()

        if let isrc, let videoId = player.current?.videoId {
            if let cached = availabilityCache[videoId] {
                systemHapticTrackAvailable = cached
            } else {
                pendingAvailabilityISRC = isrc
                MAMusicHapticsManager.shared.checkHapticTrackAvailabilityForMedia(matchingCode: isrc) { [weak self] available in
                    Task { @MainActor in self?.availabilityDidReturn(isrc: isrc, available: available) }
                }
            }
        }
        reevaluate()
    }

    private func availabilityDidReturn(isrc: String, available: Bool) {
        guard pendingAvailabilityISRC == isrc else { return } // stale: the track changed
        pendingAvailabilityISRC = nil
        if let videoId = player.current?.videoId {
            availabilityCache[videoId] = available
        }
        systemHapticTrackAvailable = available
        reevaluate()
    }

    private func systemSettingDidChange() {
        systemSettingOn = MAMusicHapticsManager.shared.isActive
        reevaluate()
    }

    private func systemPlaybackStatusChanged(code: String, playing: Bool) {
        // With no ISRC the system can't be playing a track for our song.
        guard let isrc = player.currentSongISRC, code == isrc else {
            if playing == false { isSystemHapticTrackPlaying = false }
            return
        }
        isSystemHapticTrackPlaying = playing
        reevaluate()
    }

    private func didEnterBackground() {
        isForeground = false
        stopFallback()
        reevaluate()
    }

    private func willEnterForeground() {
        isForeground = true
        reevaluate()
    }

    /**
     * The single decision point. System haptics wins whenever it can run;
     * the fallback only runs when the system path can't. Neither ever runs
     * while paused — `player.isPlaying` is the gate for the fallback, and
     * the system stops its own track when playback pauses.
     */
    private func reevaluate() {
        guard isSupported else {
            stopFallback()
            activeMode = .none
            unavailableReason = .deviceUnsupported
            return
        }
        guard isEnabled else {
            stopFallback()
            activeMode = .none
            unavailableReason = .appDisabled
            return
        }

        // System path: setting on + ISRC + a haptic track that exists.
        // The system owns playback: once a haptic track is available for the
        // Now Playing song, the system plays it in sync with the audio, so
        // the mode is `.system` while the song plays. The status observer
        // refines this into `isSystemHapticTrackPlaying` as ground truth.
        // The fallback never runs alongside the system path.
        if systemSettingOn, currentTrackHasISRC {
            if systemHapticTrackAvailable == true {
                stopFallback()
                activeMode = player.isPlaying ? .system : .none
                unavailableReason = nil
                return
            } else if systemHapticTrackAvailable == false {
                // No Apple track for this recording — the fallback may run.
                tryFallback(reasonIfUnavailable: .noHapticTrackForRecording)
                return
            }
            // Availability unknown (check in flight): wait, don't guess.
            stopFallback()
            activeMode = .none
            unavailableReason = nil
            return
        }

        if !systemSettingOn {
            tryFallback(reasonIfUnavailable: .systemSettingOff)
        } else {
            // Setting is on but the recording has no ISRC to match.
            tryFallback(reasonIfUnavailable: .noISRCOnTrack)
        }
    }

    private func tryFallback(reasonIfUnavailable: MusicHapticsUnavailableReason) {
        guard isAudioReactiveEnabled, player.isPlaying, isForeground,
              let song = player.current,
              let fileURL = library.offline(song.videoId)?.url else {
            stopFallback()
            activeMode = .none
            // Prefer the specific reason: streamed tracks can't use the fallback.
            if isAudioReactiveEnabled, player.isPlaying, isForeground, player.current != nil {
                unavailableReason = .noLocalAudio
            } else if !isForeground {
                unavailableReason = .backgrounded
            } else {
                unavailableReason = reasonIfUnavailable
            }
            return
        }
        if startFallback(fileURL: fileURL) {
            activeMode = .audioReactive
            unavailableReason = nil
        } else {
            activeMode = .none
            unavailableReason = reasonIfUnavailable
        }
    }

    // MARK: - Fallback engine lifecycle

    private func startFallback(fileURL: URL) -> Bool {
        if fallback == nil {
            fallback = AudioReactiveHaptics(positionProvider: { [weak self] in
                self?.player.position ?? 0
            })
        }
        guard let fallback, fallback.start(fileURL: fileURL) else {
            isAudioReactiveActive = false
            return false
        }
        isAudioReactiveActive = true
        return true
    }

    private func stopFallback() {
        fallback?.stop()
        isAudioReactiveActive = false
    }
}

/**
 * Audio-reactive haptics (OpenTune's fallback — not Apple Music Haptics).
 *
 * Reads the actual PCM samples of a downloaded or imported file at the
 * playhead, derives a loudness envelope, and fires `CHHapticEngine`
 * transient events on rising edges. The haptics follow the audio because
 * they are computed from the audio, at the position the listener is
 * hearing. It works only for local files: streamed tracks have no local
 * samples to read, and this engine never synthesizes a beat from a clock.
 *
 * MainActor-isolated: it reads the playhead through a `@MainActor`
 * position provider, so the provider and the tick loop run on the main
 * actor (the manager guarantees this).
 */
@MainActor
private final class AudioReactiveHaptics {

    /** Minimum loudness (0...1 RMS) that produces a haptic event. */
    private static let onsetThreshold: Double = 0.22
    /** Minimum gap between events, so a loud passage doesn't become a buzz. */
    private static let minimumEventInterval: TimeInterval = 0.12
    /** Frames read per tick. */
    private static let windowFrames: AVAudioFrameCount = 2048
    /** Tick rate; 10 Hz is frequent enough to track the envelope. */
    private static let tickInterval: TimeInterval = 0.1

    private let positionProvider: @MainActor () -> Double
    private var engine: CHHapticEngine?
    private var audioFile: AVAudioFile?
    private var tickTask: Task<Void, Never>?
    private var envelope: Double = 0
    private var lastEventAt: Date = .distantPast
    private var lastPosition: Double = 0

    init(positionProvider: @escaping @MainActor () -> Double) {
        self.positionProvider = positionProvider
    }

    /** Opens the file and starts the engine. False when haptics can't start. */
    func start(fileURL: URL) -> Bool {
        stop()
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return false }
        do {
            audioFile = try AVAudioFile(forReading: fileURL)
            let engine = try CHHapticEngine()
            // CoreHaptics calls these on its own queue. Without @Sendable the
            // closures inherit this type's MainActor isolation and Swift 6
            // traps on entry off the main thread.
            engine.stoppedHandler = { @Sendable [weak self] _ in
                Task { @MainActor in self?.engineStopped() }
            }
            engine.resetHandler = { @Sendable [weak self] in
                Task { @MainActor in self?.engineReset() }
            }
            try engine.start()
            self.engine = engine
        } catch {
            audioFile = nil
            engine = nil
            return false
        }
        envelope = 0
        lastPosition = positionProvider()
        tickTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                self.tick()
                try? await Task.sleep(for: .seconds(Self.tickInterval))
            }
        }
        return true
    }

    func stop() {
        tickTask?.cancel()
        tickTask = nil
        audioFile = nil
        envelope = 0
        // `CHHapticEngine.stop()` is synchronous; the engine is released after.
        engine?.stop()
        engine = nil
    }

    private func engineStopped() {
        // The system stopped the engine (e.g. an interruption). Stay stopped;
        // the manager re-evaluates on the next track or play/pause change.
        stop()
    }

    private func engineReset() {
        // The engine reset itself (e.g. after an interruption); try to resume.
        guard let engine else { return }
        try? engine.start()
    }

    private func tick() {
        guard let engine, let file = audioFile else { return }
        let position = positionProvider()
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else { return }
        let duration = Double(file.length) / sampleRate
        guard position >= 0, position < duration else { return }

        // A seek backwards (or a new file) resets the envelope; the reader
        // follows the playhead, it doesn't stream sequentially.
        if position < lastPosition - 1 { envelope = 0 }
        lastPosition = position

        file.framePosition = AVAudioFramePosition(position * sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: Self.windowFrames) else { return }
        do {
            try file.read(into: buffer)
        } catch {
            return
        }
        guard buffer.frameLength > 0, let floatData = buffer.floatChannelData else { return }
        let channels = Int(buffer.format.channelCount)
        var sumSquares: Double = 0
        for channel in 0..<channels {
            let samples = floatData[channel]
            for i in 0..<Int(buffer.frameLength) {
                let s = Double(samples[i])
                sumSquares += s * s
            }
        }
        let frames = Double(buffer.frameLength * AVAudioFrameCount(channels))
        guard frames > 0 else { return }
        let rms = sqrt(sumSquares / frames)

        // Fast attack, slow release: the envelope tracks onsets, then decays.
        envelope = max(rms, envelope * 0.92)
        guard envelope > Self.onsetThreshold else { return }
        let now = Date()
        guard now.timeIntervalSince(lastEventAt) >= Self.minimumEventInterval else { return }
        lastEventAt = now

        let intensity = Float(min(1, envelope * 1.3))
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.55),
            ],
            relativeTime: 0
        )
        do {
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // A failed event is dropped, not retried; the next tick tries again.
        }
    }
}
