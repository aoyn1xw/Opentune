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
    case preparing
    case streamingOnCellular
    case analysisFailed
    case nothingPlaying
}

public enum MusicHapticsStrength: String, CaseIterable, Identifiable, Sendable {
    case light
    case medium
    case strong

    public var id: String { rawValue }

    var scale: Float {
        switch self {
        case .light: return 0.55
        case .medium: return 0.8
        case .strong: return 1
        }
    }
}

@MainActor
public final class MusicHapticsManager: ObservableObject {

    public static let systemEnabledKey = "haptics.music.enabled"
    public static let audioReactiveEnabledKey = "haptics.audioReactive.enabled"
    public static let streamedSongsKey = "haptics.audioReactive.streamedSongs"
    public static let strengthKey = "haptics.audioReactive.strength"

    @Published public private(set) var isSupported: Bool
    @Published public var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.systemEnabledKey)
            trackDidChange()
        }
    }
    @Published public private(set) var systemSettingOn: Bool
    @Published public private(set) var currentTrackHasISRC: Bool = false
    @Published public private(set) var systemHapticTrackAvailable: Bool?
    @Published public private(set) var isSystemHapticTrackPlaying: Bool = false
    @Published public var isAudioReactiveEnabled: Bool {
        didSet {
            guard isAudioReactiveEnabled != oldValue else { return }
            UserDefaults.standard.set(isAudioReactiveEnabled, forKey: Self.audioReactiveEnabledKey)
            reevaluate()
        }
    }
    @Published public var analyzesStreamedSongs: Bool {
        didSet {
            guard analyzesStreamedSongs != oldValue else { return }
            UserDefaults.standard.set(analyzesStreamedSongs, forKey: Self.streamedSongsKey)
            timelineFailure = nil
            reevaluate()
        }
    }
    @Published public var strength: MusicHapticsStrength {
        didSet {
            UserDefaults.standard.set(strength.rawValue, forKey: Self.strengthKey)
            timelinePlayer.strength = strength.scale
        }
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
    private var isrcTask: Task<Void, Never>?
    private var isrcLookupPending = false
    private var trackedVideoId: String?

    private let timelinePlayer: HapticTimelinePlayer
    private var timelineTask: Task<Void, Never>?
    private var timelineVideoId: String?
    private var timeline: [HapticEvent]?
    private var timelineFailure: MusicHapticsUnavailableReason?

    init(player: Player, library: Library) {
        self.player = player
        self.library = library
        let defaults = UserDefaults.standard
        self.isSupported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
        self.isEnabled = defaults.object(forKey: Self.systemEnabledKey) as? Bool ?? true
        self.isAudioReactiveEnabled = defaults.object(forKey: Self.audioReactiveEnabledKey) as? Bool ?? true
        self.analyzesStreamedSongs = defaults.object(forKey: Self.streamedSongsKey) as? Bool ?? true
        let savedStrength = defaults.string(forKey: Self.strengthKey).flatMap(MusicHapticsStrength.init(rawValue:)) ?? .strong
        self.strength = savedStrength
        self.systemSettingOn = MAMusicHapticsManager.shared.isActive
        self.timelinePlayer = HapticTimelinePlayer(
            positionProvider: { [weak player] in player?.precisePosition ?? 0 },
            rateProvider: { [weak player] in player?.speed ?? 1 }
        )
        timelinePlayer.strength = savedStrength.scale

        player.$isPlaying
            .removeDuplicates()
            .sink { [weak self] _ in Task { @MainActor in self?.reevaluate() } }
            .store(in: &cancellables)
        player.$queueState
            .map { $0.current?.videoId }
            .removeDuplicates()
            .sink { [weak self] _ in Task { @MainActor in self?.trackDidChange() } }
            .store(in: &cancellables)
        library.$downloads
            .map { Set($0.map(\.song.videoId)) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.timeline == nil else { return }
                    self.timelineFailure = nil
                    self.reevaluate()
                }
            }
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
        isrcTask?.cancel()
        timelineTask?.cancel()
        timelinePlayer.stop()
        cancellables.removeAll()
    }

    private var usesSystemHaptics: Bool { isSupported && isEnabled && systemSettingOn }

    private func trackDidChange() {
        let song = player.current
        trackedVideoId = song?.videoId
        isrcTask?.cancel()
        isrcTask = nil
        isrcLookupPending = false
        pendingAvailabilityISRC = nil
        currentTrackHasISRC = false
        systemHapticTrackAvailable = nil
        isSystemHapticTrackPlaying = false
        if timelineVideoId != song?.videoId {
            timelineTask?.cancel()
            timelineTask = nil
            timeline = nil
            timelineFailure = nil
            timelineVideoId = song?.videoId
        }
        stopFallback()

        if let song, usesSystemHaptics, !song.isLocalTrack {
            isrcLookupPending = true
            let videoId = song.videoId
            isrcTask = Task { [weak self] in
                let isrc = await ISRCResolver.shared.isrc(for: song)
                guard !Task.isCancelled, let self, self.trackedVideoId == videoId else { return }
                self.isrcDidResolve(isrc, videoId: videoId)
            }
        }
        reevaluate()
    }

    private func isrcDidResolve(_ isrc: String?, videoId: String) {
        isrcLookupPending = false
        currentTrackHasISRC = isrc != nil
        player.setISRC(isrc, for: videoId)
        guard let isrc else {
            reevaluate()
            return
        }
        if let cached = availabilityCache[videoId] {
            systemHapticTrackAvailable = cached
            reevaluate()
            return
        }
        pendingAvailabilityISRC = isrc
        MAMusicHapticsManager.shared.checkHapticTrackAvailabilityForMedia(matchingCode: isrc) { [weak self] available in
            Task { @MainActor in self?.availabilityDidReturn(isrc: isrc, available: available) }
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
        trackDidChange()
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
        reevaluate()
    }

    private func willEnterForeground() {
        isForeground = true
        reevaluate()
    }

    private var systemDecisionPending: Bool {
        usesSystemHaptics && (isrcLookupPending || pendingAvailabilityISRC != nil)
    }

    private func reevaluate() {
        guard isSupported else {
            finish(.none, reason: .deviceUnsupported)
            return
        }
        guard isEnabled else {
            finish(.none, reason: .appDisabled)
            return
        }
        guard let song = player.current else {
            finish(.none, reason: .nothingPlaying)
            return
        }
        if usesSystemHaptics, systemHapticTrackAvailable == true {
            finish(player.isPlaying ? .system : .none, reason: nil)
            return
        }
        if systemDecisionPending {
            finish(.none, reason: .preparing)
            return
        }

        let systemReason: MusicHapticsUnavailableReason
        if !systemSettingOn {
            systemReason = .systemSettingOff
        } else if !currentTrackHasISRC {
            systemReason = .noISRCOnTrack
        } else {
            systemReason = .noHapticTrackForRecording
        }
        guard isAudioReactiveEnabled else {
            finish(.none, reason: systemReason)
            return
        }
        guard isForeground else {
            finish(.none, reason: .backgrounded)
            return
        }
        guard player.isPlaying else {
            finish(.none, reason: timeline == nil ? timelineFailure : nil)
            return
        }
        guard let timeline else {
            prepareTimeline(for: song)
            finish(.none, reason: timelineFailure ?? .preparing)
            return
        }
        if timelinePlayer.start(events: timeline) {
            isAudioReactiveActive = true
            activeMode = .audioReactive
            unavailableReason = nil
        } else {
            finish(.none, reason: .analysisFailed)
        }
    }

    private func finish(_ mode: MusicHapticsMode, reason: MusicHapticsUnavailableReason?) {
        stopFallback()
        if activeMode != mode { activeMode = mode }
        if unavailableReason != reason { unavailableReason = reason }
    }

    private func prepareTimeline(for song: Song) {
        guard timelineTask == nil, timelineFailure == nil else { return }
        let videoId = song.videoId
        let localFile = library.offline(videoId)?.url
        let allowStream = analyzesStreamedSongs
        timelineTask = Task { [weak self] in
            var failure: MusicHapticsUnavailableReason?
            var events = await HapticTimelineStore.shared.cached(videoId)
            if events == nil {
                if localFile != nil {
                    events = await HapticTimelineStore.shared.timeline(for: videoId, localFile: localFile)
                    if events == nil { failure = .analysisFailed }
                } else if !allowStream || song.isLocalTrack {
                    failure = .noLocalAudio
                } else {
                    let network = await NetworkMonitor.shared.status
                    if network.isCellular || network.isExpensive || network.isConstrained || ProcessInfo.processInfo.isLowPowerModeEnabled {
                        failure = .streamingOnCellular
                    } else {
                        try? await Task.sleep(for: .seconds(3))
                        guard !Task.isCancelled else { return }
                        events = await HapticTimelineStore.shared.timeline(for: videoId, localFile: nil)
                        if events == nil { failure = .analysisFailed }
                    }
                }
            }
            guard !Task.isCancelled, let self, self.timelineVideoId == videoId else { return }
            self.timelineTask = nil
            self.timeline = events
            self.timelineFailure = events == nil ? failure ?? .analysisFailed : nil
            self.reevaluate()
        }
    }

    private func stopFallback() {
        timelinePlayer.stop()
        if isAudioReactiveActive { isAudioReactiveActive = false }
    }
}

@MainActor
private final class HapticTimelinePlayer {
    private static let tickInterval: TimeInterval = 0.2
    private static let window: Double = 0.45
    private static let leadTime: Double = 0.012

    var strength: Float = 1

    private let positionProvider: @MainActor () -> Double
    private let rateProvider: @MainActor () -> Float
    private var engine: CHHapticEngine?
    private var events: [HapticEvent] = []
    private var cursor = 0
    private var scheduledThrough: Double = 0
    private var tickTask: Task<Void, Never>?
    private var activePlayers: [any CHHapticPatternPlayer] = []

    init(positionProvider: @escaping @MainActor () -> Double, rateProvider: @escaping @MainActor () -> Float) {
        self.positionProvider = positionProvider
        self.rateProvider = rateProvider
    }

    var isRunning: Bool { tickTask != nil }

    func start(events: [HapticEvent]) -> Bool {
        if isRunning, self.events == events { return true }
        stop()
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return false }
        do {
            let engine = try CHHapticEngine()
            engine.playsHapticsOnly = true
            engine.isAutoShutdownEnabled = false
            engine.stoppedHandler = { @Sendable [weak self] _ in
                Task { @MainActor in self?.engineStopped() }
            }
            engine.resetHandler = { @Sendable [weak self] in
                Task { @MainActor in self?.engineReset() }
            }
            try engine.start()
            self.engine = engine
        } catch {
            engine = nil
            return false
        }
        self.events = events
        resync(to: positionProvider())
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
        for player in activePlayers { try? player.stop(atTime: CHHapticTimeImmediate) }
        activePlayers.removeAll()
        engine?.stop()
        engine = nil
        events = []
        cursor = 0
    }

    private func engineStopped() {
        guard engine != nil else { return }
        activePlayers.removeAll()
        try? engine?.start()
        resync(to: positionProvider())
    }

    private func engineReset() {
        guard let engine else { return }
        activePlayers.removeAll()
        try? engine.start()
        resync(to: positionProvider())
    }

    private func resync(to position: Double) {
        var low = 0
        var high = events.count
        let target = Float(position + Self.leadTime)
        while low < high {
            let mid = (low + high) / 2
            if events[mid].time < target { low = mid + 1 } else { high = mid }
        }
        cursor = low
        scheduledThrough = position
    }

    private func tick() {
        guard let engine else { return }
        let position = positionProvider()
        let rate = Double(max(0.25, rateProvider()))
        if position < scheduledThrough - Self.window * rate - 0.25 || position > scheduledThrough + 0.25 {
            for player in activePlayers { try? player.stop(atTime: CHHapticTimeImmediate) }
            activePlayers.removeAll()
            resync(to: position)
        }
        let horizon = position + Self.window * rate
        var pattern: [CHHapticEvent] = []
        while cursor < events.count, Double(events[cursor].time) < horizon {
            let event = events[cursor]
            cursor += 1
            let delay = (Double(event.time) - position) / rate
            guard delay >= 0 else { continue }
            pattern.append(CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: min(1, event.intensity * strength)),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: event.sharpness),
                ],
                relativeTime: delay
            ))
        }
        scheduledThrough = horizon
        if activePlayers.count > 4 { activePlayers.removeFirst(activePlayers.count - 4) }
        guard !pattern.isEmpty else { return }
        do {
            let player = try engine.makePlayer(with: try CHHapticPattern(events: pattern, parameters: []))
            try player.start(atTime: CHHapticTimeImmediate)
            activePlayers.append(player)
        } catch {
            try? engine.start()
        }
    }
}
