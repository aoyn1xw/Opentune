import AVFoundation
import Combine
import CoreHaptics
import MediaAccessibility
import OpenTuneCore
import UIKit

public enum MusicHapticsMode: String, Sendable {
    case system
    case audioReactive
    case none
}

public enum MusicHapticsUnavailableReason: String, Sendable {
    case deviceUnsupported
    case appDisabled
    case systemSettingOff
    case noISRCOnTrack
    case noHapticTrackForRecording
    case noLocalAudio
    case backgrounded
}

@MainActor
public final class MusicHapticsManager: ObservableObject {

    public static let systemEnabledKey = "haptics.music.enabled"
    public static let audioReactiveEnabledKey = "haptics.audioReactive.enabled"

    @Published public private(set) var isSupported: Bool
    @Published public var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Self.systemEnabledKey) }
    }
    @Published public private(set) var systemSettingOn: Bool
    @Published public private(set) var currentTrackHasISRC: Bool = false
    @Published public private(set) var systemHapticTrackAvailable: Bool?
    @Published public private(set) var isSystemHapticTrackPlaying: Bool = false
    @Published public var isAudioReactiveEnabled: Bool {
        didSet { UserDefaults.standard.set(isAudioReactiveEnabled, forKey: Self.audioReactiveEnabledKey) }
    }
    @Published public private(set) var isAudioReactiveActive: Bool = false
    @Published public private(set) var activeMode: MusicHapticsMode = .none
    @Published public private(set) var unavailableReason: MusicHapticsUnavailableReason?

    private let player: Player
    private let library: Library
    private var cancellables: Set<AnyCancellable> = []
    private var notificationTokens: [NSObjectProtocol] = []
    private var statusObserverToken: (any NSCopying)?
    private var isForeground: Bool = true

    private var availabilityCache: [String: Bool] = [:]
    private var pendingAvailabilityISRC: String?

    private var fallback: AudioReactiveHaptics?

    init(player: Player, library: Library) {
        self.player = player
        self.library = library
        self.isSupported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
        self.isEnabled = UserDefaults.standard.object(forKey: Self.systemEnabledKey) as? Bool ?? true
        self.isAudioReactiveEnabled = UserDefaults.standard.object(forKey: Self.audioReactiveEnabledKey) as? Bool ?? false
        self.systemSettingOn = MAMusicHapticsManager.shared.isActive

        player.$isPlaying
            .sink { [weak self] _ in Task { @MainActor in self?.reevaluate() } }
            .store(in: &cancellables)
        player.$queueState
            .sink { [weak self] _ in Task { @MainActor in self?.trackDidChange() } }
            .store(in: &cancellables)

        notificationTokens.append(
            NotificationCenter.default.addObserver(
                forName: MAMusicHapticsManager.activeStatusDidChangeNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.systemSettingDidChange() }
            }
        )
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
        notificationTokens.append(
            NotificationCenter.default.addObserver(
                forName: .openTuneMemoryPressure,
                object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.availabilityCache.removeAll()
                }
            }
        )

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
        guard pendingAvailabilityISRC == isrc else { return }
        pendingAvailabilityISRC = nil
        if let videoId = player.current?.videoId {
            if availabilityCache.count >= 256, let firstKey = availabilityCache.keys.first {
                availabilityCache.removeValue(forKey: firstKey)
            }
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

        if systemSettingOn, currentTrackHasISRC {
            if systemHapticTrackAvailable == true {
                stopFallback()
                activeMode = player.isPlaying ? .system : .none
                unavailableReason = nil
                return
            } else if systemHapticTrackAvailable == false {
                tryFallback(reasonIfUnavailable: .noHapticTrackForRecording)
                return
            }
            stopFallback()
            activeMode = .none
            unavailableReason = nil
            return
        }

        if !systemSettingOn {
            tryFallback(reasonIfUnavailable: .systemSettingOff)
        } else {
            tryFallback(reasonIfUnavailable: .noISRCOnTrack)
        }
    }

    private func tryFallback(reasonIfUnavailable: MusicHapticsUnavailableReason) {
        guard isAudioReactiveEnabled, player.isPlaying, isForeground,
              let song = player.current,
              let fileURL = library.offline(song.videoId)?.url else {
            stopFallback()
            activeMode = .none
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

private actor AudioRMSReader {
    private var file: AVAudioFile?
    private var buffer: AVAudioPCMBuffer?
    private let windowFrames: AVAudioFrameCount

    init(url: URL, windowFrames: AVAudioFrameCount) throws {
        let opened = try AVAudioFile(forReading: url)
        self.file = opened
        self.windowFrames = windowFrames
        self.buffer = AVAudioPCMBuffer(pcmFormat: opened.processingFormat, frameCapacity: windowFrames)
    }

    func sampleRMS(at position: Double) -> Double? {
        guard let file, let buffer else { return nil }
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else { return nil }
        let duration = Double(file.length) / sampleRate
        guard position >= 0, position < duration else { return nil }

        file.framePosition = AVAudioFramePosition(position * sampleRate)
        buffer.frameLength = 0
        do {
            try file.read(into: buffer)
        } catch {
            return nil
        }
        guard buffer.frameLength > 0, let floatData = buffer.floatChannelData else { return nil }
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
        guard frames > 0 else { return nil }
        return sqrt(sumSquares / frames)
    }
}

@MainActor
private final class AudioReactiveHaptics {

    private static let onsetThreshold: Double = 0.22
    private static let minimumEventInterval: TimeInterval = 0.12
    private static let windowFrames: AVAudioFrameCount = 2048
    private static let tickInterval: TimeInterval = 0.1

    private let positionProvider: @MainActor () -> Double
    private var engine: CHHapticEngine?
    private var rmsReader: AudioRMSReader?
    private var tickTask: Task<Void, Never>?
    private var envelope: Double = 0
    private var lastEventAt: Date = .distantPast
    private var lastPosition: Double = 0

    init(positionProvider: @escaping @MainActor () -> Double) {
        self.positionProvider = positionProvider
    }

    func start(fileURL: URL) -> Bool {
        stop()
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return false }
        do {
            rmsReader = try AudioRMSReader(url: fileURL, windowFrames: Self.windowFrames)
            let engine = try CHHapticEngine()
            engine.stoppedHandler = { @Sendable [weak self] _ in
                Task { @MainActor in self?.engineStopped() }
            }
            engine.resetHandler = { @Sendable [weak self] in
                Task { @MainActor in self?.engineReset() }
            }
            try engine.start()
            self.engine = engine
        } catch {
            rmsReader = nil
            engine = nil
            return false
        }
        envelope = 0
        lastPosition = positionProvider()
        tickTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.tick()
                try? await Task.sleep(for: .seconds(Self.tickInterval))
            }
        }
        return true
    }

    func stop() {
        tickTask?.cancel()
        tickTask = nil
        rmsReader = nil
        envelope = 0
        engine?.stop()
        engine = nil
    }

    private func engineStopped() {
        stop()
    }

    private func engineReset() {
        guard let engine else { return }
        try? engine.start()
    }

    private func tick() async {
        guard let engine, let reader = rmsReader else { return }
        let position = positionProvider()
        if position < lastPosition - 1 { envelope = 0 }
        lastPosition = position

        guard let rms = await reader.sampleRMS(at: position), !Task.isCancelled else { return }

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
        }
    }
}
