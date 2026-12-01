import AVFoundation
import Combine
import MediaPlayer
import OpenTuneCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
final class PlaybackProgress: ObservableObject {
    @Published var position: Double = 0
    @Published var duration: Double = 0

    var fraction: Double {
        guard duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }
}

struct ProgressReader<Content: View>: View {
    @EnvironmentObject private var progress: PlaybackProgress
    @ViewBuilder let content: (PlaybackProgress) -> Content

    var body: some View { content(progress) }
}

@MainActor
final class NowPlayingStatus: ObservableObject {
    @Published fileprivate(set) var currentId: String?
    @Published fileprivate(set) var isPlaying = false
}

private struct PlayerHandleKey: EnvironmentKey {
    static let defaultValue: Player? = nil
}

extension EnvironmentValues {
    var playerHandle: Player? {
        get { self[PlayerHandleKey.self] }
        set { self[PlayerHandleKey.self] = newValue }
    }
}

@MainActor
@propertyWrapper
struct PlayerHandle: DynamicProperty {
    @Environment(\.playerHandle) private var player

    var wrappedValue: Player {
        guard let player = player ?? AppPlaybackBridge.shared.player else {
            preconditionFailure("No Player in the environment: set .environment(\\.playerHandle, player) at the root.")
        }
        return player
    }
}

struct AudioDiagnostics: Sendable {
    var codec: String?
    var bitrateKbps: Int?
    var isHLS: Bool
    var isOffline: Bool
    var outputRoute: String
    var isEqualizerActive: Bool
    var isCrossfadeActive: Bool
    var loudnessDb: Double?
    var replayGainDb: Double?
    var replayGainPeak: Double?
    var replayGainSource: String?
    var isGaplessQueued: Bool
    var normalizationGainDb: Double?
    var normalizationBasis: String?
    var effectsPipeline: EffectsPipeline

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
        isGaplessQueued: Bool = false,
        normalizationGainDb: Double? = nil,
        normalizationBasis: String? = nil,
        effectsPipeline: EffectsPipeline = .none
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
        self.normalizationGainDb = normalizationGainDb
        self.normalizationBasis = normalizationBasis
        self.effectsPipeline = effectsPipeline
    }
}

enum EffectsPipeline: String, Sendable {
    case none, engine, streamTap, streamPending, streamUnprocessed, hls

    var processes: Bool { self == .engine || self == .streamTap }
    var supportsReverb: Bool { self == .engine }

    var summary: String {
        switch self {
        case .none: return String(localized: "Nothing is playing")
        case .engine: return String(localized: "Effects apply to this track")
        case .streamTap: return String(localized: "Effects apply to this stream. Reverb needs a downloaded copy.")
        case .streamPending: return String(localized: "Effects attach to this stream when you turn one on.")
        case .streamUnprocessed: return String(localized: "This stream's audio track couldn't be tapped — effects apply to downloaded and progressive streams.")
        case .hls: return String(localized: "This stream can't be processed — effects apply to downloaded and progressive streams.")
        }
    }
}

@MainActor
final class Player: ObservableObject {
    @Published private(set) var queueState = QueueState() {
        didSet {
            let songs = queueState.songs
            if queue != songs { queue = songs }
            if index != queueState.index { index = queueState.index }
            if shuffled != queueState.isShuffled { shuffled = queueState.isShuffled }
        }
    }
    @Published private(set) var queue: [Song] = []
    @Published private(set) var index: Int = 0
    @Published private(set) var shuffled = false
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    private(set) var position: Double = 0 {
        didSet { if progress.position != position { progress.position = position } }
    }
    @Published private(set) var duration: Double = 0 {
        didSet { if progress.duration != duration { progress.duration = duration } }
    }

    private enum DurationSource: Int, Comparable {
        case none = 0
        case catalog = 1
        case streamMetadata = 2
        case media = 3

        static func < (lhs: DurationSource, rhs: DurationSource) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private var durationSource: DurationSource = .none

    private func setDuration(_ seconds: Double, source: DurationSource) {
        guard seconds.isFinite, seconds > 0 else { return }
        guard source >= durationSource else { return }
        durationSource = source
        duration = seconds
    }
    let progress = PlaybackProgress()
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
    @Published var shuffleMode: ShuffleMode = ShuffleMode(rawValue: UserDefaults.standard.string(forKey: "player.shuffleMode") ?? "") ?? .standard {
        didSet {
            guard shuffleMode != oldValue else { return }
            UserDefaults.standard.set(shuffleMode.rawValue, forKey: "player.shuffleMode")
            reshuffleUpcoming()
        }
    }

    @Published var speed: Float = Player.savedSpeed {
        didSet {
            UserDefaults.standard.set(speed, forKey: "player.speed")
            applyRate()
        }
    }
    @Published var keepPitch: Bool = UserDefaults.standard.object(forKey: "player.keepPitch") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(keepPitch, forKey: "player.keepPitch")
            player.currentItem?.audioTimePitchAlgorithm = pitchAlgorithm
            audioEnginePlayer.setRate(speed, keepPitch: keepPitch)
        }
    }
    @Published private(set) var sleepAt: Date?
    @Published private(set) var sleepAtSongEnd = false
    @Published var autoplay: Bool = UserDefaults.standard.object(forKey: "player.autoplay") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoplay, forKey: "player.autoplay") }
    }
    @Published var sleepFadeSeconds: Int = SleepFade.normalized(UserDefaults.standard.object(forKey: "player.sleepFadeSeconds") as? Int) {
        didSet {
            let normalized = SleepFade.normalized(sleepFadeSeconds)
            if normalized != sleepFadeSeconds { sleepFadeSeconds = normalized; return }
            UserDefaults.standard.set(sleepFadeSeconds, forKey: "player.sleepFadeSeconds")
        }
    }

    var singEligibility: SingEligibility {
        guard let song = current else { return .noSong }
        guard let offline = library.offline(song.videoId) else { return .streamOnly }
        return FileManager.default.fileExists(atPath: offline.url.path) ? .eligible : .localFileUnavailable
    }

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

    private func activateSingStems(_ stems: SingSeparatedStems, for song: Song) {
        guard isUsingAudioEngine, !singBypassed, current?.videoId == song.videoId else { return }
        if audioEnginePlayer.activateSingStems(vocalsURL: stems.vocalsURL, instrumentalURL: stems.instrumentalURL) {
            singStemsActive = true
            singState = .ready
        } else {
            singState = .failed(.undecodableFile("The separated stems could not be loaded."))
        }
    }

    private func activateCachedSingStems(for song: Song) async {
        guard isUsingAudioEngine, !singBypassed, current?.videoId == song.videoId,
              let offline = library.offline(song.videoId),
              let stems = await SingStemCache.shared.stems(for: song.videoId, sourceURL: offline.url),
              current?.videoId == song.videoId else { return }
        activateSingStems(stems, for: song)
    }

    func setSingVocalLevel(_ level: Double) {
        singVocalLevel = level
    }

    func disableSingForCurrentSong() {
        singBypassed = true
        singStemsActive = false
        audioEnginePlayer.deactivateSingStems()
        VocalSeparationEngine.shared.unloadModels()
    }

    private func reportSingProgress(_ progress: Double, for videoId: String) {
        guard current?.videoId == videoId else { return }
        singState = .separating(progress: progress)
    }

    @Published var audioEffects: AudioEffectsProfile = Player.savedAudioEffects {
        didSet {
            let clamped = audioEffects.clamped()
            if clamped != audioEffects { audioEffects = clamped; return }
            guard audioEffects != oldValue else { return }
            if let data = try? JSONEncoder().encode(audioEffects) { UserDefaults.standard.set(data, forKey: "player.audioEffects") }
            syncEffects()
        }
    }
    @Published var effectsBypassed: Bool = UserDefaults.standard.bool(forKey: "player.effectsBypassed") {
        didSet {
            guard effectsBypassed != oldValue else { return }
            UserDefaults.standard.set(effectsBypassed, forKey: "player.effectsBypassed")
            syncEffects()
        }
    }
    @Published private(set) var effectsPipeline: EffectsPipeline = .none
    @Published private(set) var loudnessGain: LoudnessGain = .none

    var eqEnabled: Bool {
        get { audioEffects.equalizerEnabled }
        set { audioEffects.equalizerEnabled = newValue }
    }
    var eqPreampDb: Float {
        get { audioEffects.preampDb }
        set { audioEffects.preampDb = newValue }
    }
    var eqBands: [Float] {
        get { audioEffects.bands }
        set { audioEffects.bands = newValue }
    }
    var selectedPresetId: String {
        get { audioEffects.equalizerPresetId }
        set { audioEffects.equalizerPresetId = newValue }
    }
    var stereoBalance: Float {
        get { audioEffects.balance }
        set { audioEffects.balance = newValue }
    }
    var monoAudio: Bool {
        get { audioEffects.monoAudio }
        set { audioEffects.monoAudio = newValue }
    }

    @Published var transitionProfile: TransitionProfile = Player.savedTransitionProfile {
        didSet {
            let clamped = transitionProfile.clamped()
            if clamped != transitionProfile { transitionProfile = clamped; return }
            guard transitionProfile != oldValue else { return }
            if let data = try? JSONEncoder().encode(transitionProfile) { UserDefaults.standard.set(data, forKey: "player.transitionProfile") }
            UserDefaults.standard.set(transitionProfile.crossfadeDuration, forKey: "player.crossfadeDuration")
            UserDefaults.standard.set(transitionProfile.fadeOutCurve.rawValue, forKey: "player.crossfadeCurve")
            UserDefaults.standard.set(transitionProfile.gapless, forKey: "player.gapless")
            transitionSettingsChanged()
        }
    }
    var crossfadeDuration: Double {
        get { transitionProfile.crossfadeDuration }
        set {
            var profile = transitionProfile
            let followsDuration = profile.overlapSeconds >= profile.crossfadeDuration
            let ratio = profile.crossfadeDuration > 0 ? profile.overlapSeconds / profile.crossfadeDuration : 1
            profile.crossfadeDuration = max(0, min(12, newValue))
            profile.overlapSeconds = followsDuration ? profile.crossfadeDuration : profile.crossfadeDuration * ratio
            transitionProfile = profile
        }
    }
    var crossfadeCurve: CrossfadeCurve {
        get { transitionProfile.fadeOutCurve }
        set {
            transitionProfile.fadeOutCurve = newValue
            transitionProfile.fadeInCurve = newValue
        }
    }
    var gaplessEnabled: Bool {
        get { transitionProfile.gapless }
        set { transitionProfile.gapless = newValue }
    }
    @Published var loudness: LoudnessSettings = Player.savedLoudness {
        didSet {
            guard loudness != oldValue else { return }
            if let data = try? JSONEncoder().encode(loudness) { UserDefaults.standard.set(data, forKey: "player.loudness") }
            UserDefaults.standard.set(loudness.isEnabled, forKey: "player.loudnessNormalization")
            applyNormalization()
            ensureStreamTapIfNeeded()
        }
    }
    var loudnessNormalization: Bool {
        get { loudness.isEnabled }
        set { loudness.isEnabled = newValue }
    }

    @Published private(set) var repeatSection: ClosedRange<Double>?
    @Published private(set) var repeatSectionEnabled = false
    @Published private(set) var savedRepeatSections = SavedRepeatSections()
    @Published private(set) var activeSavedSectionId: String?
    @Published private(set) var activeTransitionPlan: TransitionPlan?
    var isSectionLooping: Bool { repeatSectionEnabled && repeatSection != nil }
    @Published var wifiOnlyQuality: String = UserDefaults.standard.string(forKey: "player.wifiOnlyQuality") ?? "high" {
        didSet { UserDefaults.standard.set(wifiOnlyQuality, forKey: "player.wifiOnlyQuality") }
    }
    @Published var cellularQuality: String = UserDefaults.standard.string(forKey: "player.cellularQuality") ?? "medium" {
        didSet { UserDefaults.standard.set(cellularQuality, forKey: "player.cellularQuality") }
    }

    @Published var lyricOffsetMs: Int64 = 0

    var isEqualizerActive: Bool { audioEffects.equalizerIsShaping && effectsAreProcessing }
    var effectsAreProcessing: Bool { !effectsBypassed && !audioEffects.isNeutral && effectsPipeline.processes }
    var currentLocalURL: URL? { current.flatMap { library.offline($0.videoId)?.url } }
    var nextTransitionSong: Song? {
        nextTransitionIndex.flatMap { queueState.entries.indices.contains($0) ? queueState.entries[$0].song : nil }
    }
    func localURL(for song: Song) -> URL? { library.offline(song.videoId)?.url }

    var current: Song? { queueState.current }
    @Published private(set) var currentISRC: String?
    var currentSongISRC: String? { currentISRC }

    var precisePosition: Double {
        if isUsingAudioEngine { return audioEnginePlayer.currentTime }
        let seconds = player.currentTime().seconds
        return seconds.isFinite && player.currentItem != nil ? max(0, seconds) : position
    }

    func setISRC(_ isrc: String?, for videoId: String) {
        guard current?.videoId == videoId, currentISRC != isrc else { return }
        currentISRC = isrc
        updateNowPlaying()
    }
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
    private var prefetchTask: Task<Void, Never>?
    private var prefetchedVideoId: String?
    private var memoryPressureObserver: NSObjectProtocol?
    private var resourceLoader: StreamResourceLoader?
    private var countedPlay = false
    private var artworkFor: String?

    private struct ListenTracker {
        var song: Song
        var startedAt: Date
        var startPosition: Double
        var lastTick: Double
        var listened: Double = 0
        var wasShuffled: Bool
        var isOffline: Bool
    }

    private var listenTracker: ListenTracker?
    var intelligentShuffleOrder: (@MainActor (_ upcoming: [Song], _ current: Song?) -> [Song])?

    private var wasInterruptedWhilePlaying = false
    private var streamRecoveryAttempts = 0
    private var streamNeedsReload = false
    private var stallRecoveryTask: Task<Void, Never>?
    private var loadBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var playbackIntent = false
    private var radioAdvancePending = false
    private var pendingRadioSeedVideoId: String?
    private var pendingRadioSeedPosition: Double = 0
    private var lastFailureRecoveryItem: ObjectIdentifier?
    @Published private(set) var playbackDiagnosticsEvents: [PlaybackDiagnosticsEvent] = []

    @Published var singVocalLevel: Double = Player.savedSingVocalLevel {
        didSet {
            singVocalLevel = max(0, min(1, singVocalLevel))
            UserDefaults.standard.set(singVocalLevel, forKey: "sing.vocalLevel")
            audioEnginePlayer.setVocalLevel(Float(singVocalLevel))
        }
    }
    @Published private(set) var singState: SingSeparationState = .notSeparated
    @Published private(set) var singStemsActive = false
    private var singBypassed = false
    private var singTask: Task<Void, Never>?

    private static var savedSingVocalLevel: Double {
        guard let value = UserDefaults.standard.object(forKey: "sing.vocalLevel") as? NSNumber else { return 1 }
        return max(0, min(1, value.doubleValue))
    }

    private var crossfadePlayer: AVPlayer?
    private var crossfadeResourceLoader: StreamResourceLoader?
    private var crossfadeTask: Task<Void, Never>?
    private var isCrossfading = false
    private var activeCrossfade: ActiveCrossfade?
    private var crossfadeRejectedEntryId: Int?
    private var handoverFade: Float = 1
    private var engineCrossfadeActive = false
    private var transitionBuildTask: Task<Void, Never>?
    private var transitionBuildEntryId: Int?

    private var streamTap: StreamEffectsTap?
    private var streamTapTask: Task<Void, Never>?
    private var streamTapFailed = false

    private var sectionSongId: String?
    private var sectionObserver: Any?
    private weak var sectionObserverPlayer: AVPlayer?
    private var sectionLoadTask: Task<Void, Never>?

    private var storedLoudness: LoudnessMeasurement?
    private var albumLoudness: AlbumLoudness?
    private var albumGainByURL: [URL: ReplayGainInfo] = [:]
    private var loudnessTask: Task<Void, Never>?

    private var queueUndoSnapshot: QueueState?

    private var gaplessEntryId: Int?
    private var gaplessRejectedEntryId: Int?

    private var replayGainCache: [URL: ReplayGainInfo?] = [:]
    private var replayGainTask: Task<Void, Never>?
    private var currentReplayGain: ReplayGainInfo?

    private var rawLyrics: Lyrics?
    private var customLyricsByVideoId: [String: Lyrics] = [:]

    private var currentLoudnessDb: Double?
    private var normalizationRamp: Task<Void, Never>?
    private var baseVolume: Float = 1
    private var fade: Float = 1

    nonisolated private static var savedSpeed: Float {
        let v = UserDefaults.standard.float(forKey: "player.speed")
        return v >= 0.5 && v <= 2 ? v : 1
    }

    nonisolated private static var savedAudioEffects: AudioEffectsProfile {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "player.audioEffects"),
           let profile = try? JSONDecoder().decode(AudioEffectsProfile.self, from: data) {
            return profile
        }
        let bands = (defaults.array(forKey: "player.eqBands") as? [NSNumber])?.map(\.floatValue)
        return AudioEffectsProfile.migrated(
            eqEnabled: defaults.object(forKey: "player.eqEnabled") as? Bool,
            preampDb: (defaults.object(forKey: "player.eqPreampDb") as? NSNumber)?.floatValue,
            bands: bands,
            presetId: defaults.string(forKey: "player.eqPresetId"),
            balance: (defaults.object(forKey: "player.stereoBalance") as? NSNumber)?.floatValue,
            mono: defaults.object(forKey: "player.monoAudio") as? Bool
        )
    }

    nonisolated private static var savedTransitionProfile: TransitionProfile {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "player.transitionProfile"),
           let profile = try? JSONDecoder().decode(TransitionProfile.self, from: data) {
            return profile
        }
        return TransitionProfile.migrated(
            crossfadeDuration: (defaults.object(forKey: "player.crossfadeDuration") as? NSNumber)?.doubleValue,
            curve: CrossfadeCurve(rawValue: defaults.string(forKey: "player.crossfadeCurve") ?? ""),
            gapless: defaults.object(forKey: "player.gapless") as? Bool
        )
    }

    nonisolated private static var savedLoudness: LoudnessSettings {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "player.loudness"),
           let settings = try? JSONDecoder().decode(LoudnessSettings.self, from: data) {
            return settings
        }
        return LoudnessSettings(isEnabled: defaults.object(forKey: "player.loudnessNormalization") as? Bool ?? true)
    }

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
        memoryPressureObserver = NotificationCenter.default.addObserver(
            forName: .openTuneMemoryPressure,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.prefetchTask?.cancel()
                self?.prefetchTask = nil
                self?.replayGainCache.removeAll()
                self?.albumGainByURL.removeAll()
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
            let playing = status == .playing || (status == .waitingToPlayAtSpecifiedRate && self.player.rate > 0)
            self.isPlaying = playing
            self.isBuffering = status == .waitingToPlayAtSpecifiedRate
            if status == .playing {
                self.player.currentItem?.preferredForwardBufferDuration = 20
                Task { await BackgroundWorkCoordinator.shared.setPlaybackState(active: true, starting: false) }
                self.scheduleNextStreamPrefetch(afterDelay: .milliseconds(2500))
            } else if status == .paused {
                Task { await BackgroundWorkCoordinator.shared.setPlaybackState(active: false, starting: false) }
            }
            self.updateNowPlaying()
        }
    }

    private func configureAudioEngine() {
        audioEnginePlayer.applyEffects(audioEffects, bypassed: effectsBypassed)
        audioEnginePlayer.setVocalLevel(Float(singVocalLevel))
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

    func applyEqualizerPreset(_ preset: EqualizerPreset) {
        audioEffects = audioEffects.applying(preset)
    }

    func resetEqualizer() {
        let flat = EqualizerPreset.builtInPresets.first { $0.id == "eq-flat" }
            ?? EqualizerPreset(id: "eq-flat", name: "Flat", isBuiltIn: true, bands: [])
        applyEqualizerPreset(flat)
    }

    func resetAllEffects() {
        audioEffects = audioEffects.resettingEffects()
        effectsBypassed = false
    }

    func applySavedEffectsProfile(_ profile: AudioEffectsProfile) {
        var applied = profile.clamped()
        applied.id = profile.id
        applied.name = profile.name
        audioEffects = applied
    }

    private var streamProcessingWanted: Bool {
        (!effectsBypassed && !audioEffects.isNeutral) || (loudness.isEnabled && !loudness.peakProtection)
    }

    private var tapParameters: [Float] {
        EffectsKernelParameter.values(
            profile: audioEffects,
            bypassed: effectsBypassed,
            fullChain: true,
            trackGainDb: Float(loudnessGain.gainDb),
            limiter: audioEffects.clippingProtection
        )
    }

    private func syncEffects() {
        audioEnginePlayer.applyEffects(audioEffects, bypassed: effectsBypassed)
        streamTap?.relay.submit(tapParameters)
        ensureStreamTapIfNeeded()
        updateDiagnostics()
    }

    private func refreshEffectsPipeline(isHLS: Bool? = nil) {
        let pipeline: EffectsPipeline
        if current == nil {
            pipeline = .none
        } else if isUsingAudioEngine {
            pipeline = .engine
        } else if streamTap != nil {
            pipeline = .streamTap
        } else if isHLS ?? diagnostics.isHLS {
            pipeline = .hls
        } else if player.currentItem == nil {
            pipeline = .none
        } else {
            pipeline = streamTapFailed ? .streamUnprocessed : .streamPending
        }
        if effectsPipeline != pipeline { effectsPipeline = pipeline }
    }

    private static func makeTap(for item: AVPlayerItem) async -> StreamEffectsTap? {
        guard let made = await StreamEffectsTap.make(for: StreamEffectsTap.Source(asset: item.asset)) else { return nil }
        item.audioMix = made.mix
        return made.tap
    }

    private func ensureStreamTapIfNeeded() {
        guard !isUsingAudioEngine, streamProcessingWanted, streamTap == nil, streamTapTask == nil, !streamTapFailed,
              !diagnostics.isHLS, let item = player.currentItem else {
            refreshEffectsPipeline()
            return
        }
        streamTapTask = Task { [weak self] in
            let tap = await Self.makeTap(for: item)
            guard let self else { return }
            self.streamTapTask = nil
            guard !Task.isCancelled, self.player.currentItem === item, !self.isUsingAudioEngine else { return }
            if let tap {
                self.adoptStreamTap(tap)
            } else {
                self.streamTapFailed = true
                self.refreshEffectsPipeline()
                self.updateDiagnostics()
            }
        }
    }

    private func adoptStreamTap(_ tap: StreamEffectsTap?) {
        streamTap = tap
        applyNormalization()
        refreshEffectsPipeline()
    }

    private func dropStreamTap() {
        streamTapTask?.cancel()
        streamTapTask = nil
        streamTap = nil
        streamTapFailed = false
    }

    private var nextTransitionIndex: Int? {
        if index + 1 < queueState.entries.count { return index + 1 }
        return repeatMode == .all && queueState.entries.count > 1 ? 0 : nil
    }

    private var effectiveTransitionProfile: TransitionProfile {
        guard let song = current else { return transitionProfile }
        return TransitionStore.shared.profile(outgoing: song.videoId, incoming: nextTransitionSong?.videoId, default: transitionProfile)
    }

    private func updateTransitionReserve() {
        let profile = effectiveTransitionProfile
        audioEnginePlayer.transitionReserve = profile.crossfades && !isSectionLooping
            ? TransitionPlanner.leadTime(profile: profile, preroll: 2)
            : 0
    }

    private func transitionSettingsChanged() {
        updateTransitionReserve()
        if isUsingAudioEngine, gaplessEntryId != nil || transitionBuildTask != nil {
            transitionBuildTask?.cancel()
            transitionBuildTask = nil
            transitionBuildEntryId = nil
            audioEnginePlayer.cancelQueued()
            gaplessEntryId = nil
            gaplessRejectedEntryId = nil
        }
        crossfadeRejectedEntryId = nil
        refreshGapless()
    }

    func transitionLibraryDidChange() {
        transitionSettingsChanged()
    }

    func audioAnalysisDidFinish(_ analysis: TrackAudioAnalysis) {
        guard current?.videoId == analysis.videoId else { return }
        refreshLoudnessFacts()
    }

    private func requestAnalysisForLocalTracks() {
        guard isUsingAudioEngine, let song = current, let url = library.offline(song.videoId)?.url else { return }
        var requests = [AudioAnalysisCoordinator.Request(videoId: song.videoId, url: url, albumKey: AudioAnalysisCoordinator.albumKey(for: song))]
        if let next = nextTransitionSong, let nextURL = library.offline(next.videoId)?.url {
            requests.append(.init(videoId: next.videoId, url: nextURL, albumKey: AudioAnalysisCoordinator.albumKey(for: next)))
        }
        AudioAnalysisCoordinator.shared.requestAutomatic(requests)
    }

    private func refreshLoudnessFacts() {
        loudnessTask?.cancel()
        guard let song = current else { return }
        let albumKey = AudioAnalysisCoordinator.albumKey(for: song)
        let known = LoudnessMeasurement.best([
            currentReplayGain.map { LoudnessMeasurement(replayGain: $0) },
            currentLoudnessDb.map { LoudnessMeasurement(streamLoudnessDb: $0) },
        ])
        loudnessTask = Task { [weak self] in
            let store = AudioAnalysisStore.shared
            if let known { await store.recordLoudness(known, for: song.videoId, albumKey: albumKey) }
            let stored = await store.loudness(for: song.videoId)
            let album: AlbumLoudness? = if let albumKey { await store.albumLoudness(albumKey) } else { nil }
            guard !Task.isCancelled, let self, self.current?.videoId == song.videoId else { return }
            self.storedLoudness = stored
            self.albumLoudness = album
            self.applyNormalization()
        }
    }

    func setRepeatSectionStart(at seconds: Double) {
        guard let range = SectionRepeat.settingStart(seconds, current: repeatSection, duration: duration) else { return }
        setRepeatSection(range, enabled: repeatSectionEnabled)
    }

    func setRepeatSectionEnd(at seconds: Double) {
        guard let range = SectionRepeat.settingEnd(seconds, current: repeatSection, duration: duration) else { return }
        setRepeatSection(range, enabled: true)
    }

    func setRepeatSection(_ range: ClosedRange<Double>, enabled: Bool, savedId: String? = nil) {
        guard let song = current,
              let normalized = SectionRepeat.normalized(start: range.lowerBound, end: range.upperBound, duration: duration) else { return }
        sectionSongId = song.videoId
        if let savedId { activeSavedSectionId = savedId }
        repeatSection = normalized
        repeatSectionEnabled = enabled
        applySectionLoop()
    }

    func setRepeatSectionEnabled(_ enabled: Bool) {
        guard repeatSection != nil, repeatSectionEnabled != enabled else { return }
        repeatSectionEnabled = enabled
        applySectionLoop()
    }

    func clearRepeatSection() {
        guard repeatSection != nil || repeatSectionEnabled else { return }
        repeatSection = nil
        repeatSectionEnabled = false
        activeSavedSectionId = nil
        applySectionLoop()
    }

    func saveRepeatSection(named name: String) {
        guard let song = current, let range = repeatSection else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var saved = savedRepeatSections
        let existing = saved.sections.first { $0.id == activeSavedSectionId }
        let section = RepeatSection(
            id: existing?.id ?? UUID().uuidString,
            name: trimmed.isEmpty ? (existing?.name ?? String(localized: "Section \(saved.sections.count + 1)")) : trimmed,
            start: range.lowerBound,
            end: range.upperBound,
            createdAt: existing?.createdAt ?? Date()
        )
        saved.save(section)
        savedRepeatSections = saved
        activeSavedSectionId = section.id
        Task { await SectionRepeatStore.shared.set(saved, for: song.videoId) }
    }

    func deleteSavedRepeatSection(_ id: String) {
        guard let song = current else { return }
        var saved = savedRepeatSections
        saved.remove(id)
        savedRepeatSections = saved
        if activeSavedSectionId == id { activeSavedSectionId = nil }
        Task { await SectionRepeatStore.shared.set(saved, for: song.videoId) }
    }

    func applySavedRepeatSection(_ section: RepeatSection, enabled: Bool = true) {
        guard let song = current else { return }
        activeSavedSectionId = section.id
        setRepeatSection(section.start...section.end, enabled: enabled, savedId: section.id)
        var saved = savedRepeatSections
        if saved.lastUsedId != section.id, saved.sections.contains(where: { $0.id == section.id }) {
            saved.lastUsedId = section.id
            savedRepeatSections = saved
            Task { await SectionRepeatStore.shared.set(saved, for: song.videoId) }
        }
    }

    private func resetSectionState(for song: Song?) {
        removeSectionObserver()
        sectionLoadTask?.cancel()
        sectionLoadTask = nil
        sectionSongId = song?.videoId
        if repeatSection != nil { repeatSection = nil }
        if repeatSectionEnabled { repeatSectionEnabled = false }
        if activeSavedSectionId != nil { activeSavedSectionId = nil }
        if !savedRepeatSections.sections.isEmpty || savedRepeatSections.lastUsedId != nil { savedRepeatSections = SavedRepeatSections() }
        guard let song else { return }
        sectionLoadTask = Task { [weak self] in
            let saved = await SectionRepeatStore.shared.sections(for: song.videoId)
            guard !Task.isCancelled, let self, self.current?.videoId == song.videoId, !saved.sections.isEmpty else { return }
            self.savedRepeatSections = saved
            if self.repeatSection == nil, let last = saved.lastUsed {
                self.repeatSection = last.start...last.end
                self.activeSavedSectionId = last.id
            }
        }
    }

    private func removeSectionObserver() {
        if let sectionObserver, let owner = sectionObserverPlayer { owner.removeTimeObserver(sectionObserver) }
        sectionObserver = nil
        sectionObserverPlayer = nil
    }

    private func applySectionLoop() {
        removeSectionObserver()
        updateTransitionReserve()
        guard isSectionLooping, let range = repeatSection else {
            if isUsingAudioEngine { audioEnginePlayer.setLoop(nil) }
            refreshGapless()
            return
        }
        cancelCrossfade()
        transitionBuildTask?.cancel()
        transitionBuildTask = nil
        transitionBuildEntryId = nil
        if isUsingAudioEngine {
            gaplessEntryId = nil
            audioEnginePlayer.setLoop(range)
            position = audioEnginePlayer.currentTime
            updateDiagnostics()
            updateNowPlaying()
            return
        }
        guard player.currentItem != nil else { return }
        let end = CMTime(seconds: range.upperBound, preferredTimescale: 600)
        sectionObserverPlayer = player
        sectionObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: end)], queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.loopSectionOnPlayer() }
        }
        if position >= range.upperBound { loopSectionOnPlayer() }
    }

    private func loopSectionOnPlayer() {
        guard isSectionLooping, let range = repeatSection, !isUsingAudioEngine else { return }
        position = range.lowerBound
        let start = CMTime(seconds: range.lowerBound, preferredTimescale: 600)
        player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero) { @Sendable [weak self] _ in
            Task { @MainActor in self?.updateNowPlaying() }
        }
    }

    private func restartSectionAfterTrackEnd() -> Bool {
        guard isSectionLooping, let range = repeatSection else { return false }
        ensureAudioSessionActive()
        if isUsingAudioEngine {
            audioEnginePlayer.seek(to: range.lowerBound)
            position = range.lowerBound
            audioEnginePlayer.play()
            isPlaying = audioEnginePlayer.isPlaying
            updateNowPlaying()
        } else {
            loopSectionOnPlayer()
            player.play()
        }
        return true
    }

    func isManuallyQueued(_ song: Song) -> Bool {
        queueState.isManual(song)
    }

    func play(_ songs: [Song], from start: Int = 0) {
        guard songs.indices.contains(start) else { return }
        cancelCrossfade()
        radioTask?.cancel()
        radioTask = nil
        radioAdvancePending = false
        pendingRadioSeedVideoId = nil
        pendingRadioSeedPosition = 0
        finishListening(.replaced)
        queueState.replace(songs, start: start)
        load()
        if songs.count == 1 { extendWithRadio() }
        applyDefaultSleepTimerIfNeeded()
    }

    private func applyDefaultSleepTimerIfNeeded() {
        let minutes = UserDefaults.standard.integer(forKey: "player.defaultSleepMinutes")
        guard minutes > 0, sleepAt == nil, !sleepAtSongEnd else { return }
        sleep(inMinutes: minutes)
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

    func addToQueue(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        guard current != nil else { return play(songs) }
        for song in songs {
            queueState.append(song)
        }
        queueChanged()
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        cancelCrossfade()
        recordSkipIfEarly()
        if let cur = current { recordQueueHistory(cur) }
        recordPlaybackEvent(.queueTransition, song: current, message: "Jumped to track \(i + 1) of \(queue.count)", detail: queue[i].title)
        finishListening(.replaced)
        queueState.jump(to: i)
        load()
    }

    func remove(at offsets: IndexSet) {
        guard !offsets.isEmpty, index + 1 < queue.count else { return }
        saveUndoSnapshot()
        queueState.removeUpcoming(at: offsets)
        queueChanged()
    }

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

    @discardableResult
    func appendAutomatic(_ songs: [Song]) -> Int {
        guard current != nil else { return 0 }
        let added = queueState.appendAutoplay(songs)
        if added > 0 { queueChanged() }
        return added
    }

    func undoQueueChange() {
        guard let snapshot = queueUndoSnapshot else { return }
        let playingId = queueState.currentEntry?.id
        let currentChanged = snapshot.currentEntry?.id != playingId
        if currentChanged {
            finishListening(.replaced)
        }
        queueUndoSnapshot = nil
        canUndoQueue = false
        queueState = snapshot
        if currentChanged {
            load()
        } else {
            queueChanged()
        }
    }

    func toggleShuffle() {
        guard current != nil else { return }
        if !queueState.isShuffled, shuffleMode == .intelligent, let order = intelligentShuffleOrder {
            queueState.shuffleUpcoming(ordered: order(automaticUpcoming, current))
        } else {
            queueState.toggleShuffle()
        }
        queueChanged()
    }

    func reshuffleUpcoming() {
        guard current != nil, queueState.isShuffled else { return }
        if shuffleMode == .intelligent, let order = intelligentShuffleOrder {
            queueState.shuffleUpcoming(ordered: order(automaticUpcoming, current))
        } else {
            queueState.shuffleUpcoming(ordered: automaticUpcoming.shuffled())
        }
        queueChanged()
    }

    private var automaticUpcoming: [Song] {
        let playingId = queueState.currentEntry?.id
        let index = queueState.index
        return queueState.entries.enumerated().compactMap { offset, entry in
            if entry.id == playingId { return nil }
            if offset > index && entry.isManual { return nil }
            return entry.song
        }
    }

    private func trackListening(at seconds: Double) {
        guard let song = current else { return }
        if var tracker = listenTracker, tracker.song.videoId == song.videoId {
            let delta = seconds - tracker.lastTick
            if isPlaying, delta > 0, delta <= 2.5 {
                tracker.listened += delta / Double(max(speed, 0.5))
            }
            tracker.lastTick = seconds
            listenTracker = tracker
        } else {
            finishListening(.replaced)
            guard isPlaying else { return }
            listenTracker = ListenTracker(
                song: song,
                startedAt: Date(),
                startPosition: seconds,
                lastTick: seconds,
                wasShuffled: shuffled,
                isOffline: library.offline(song.videoId) != nil
            )
        }
    }

    private func finishListening(_ reason: ListeningSession.EndReason) {
        guard let tracker = listenTracker else { return }
        listenTracker = nil
        guard tracker.listened >= 1, library.isRecordingHistory else { return }
        let trackMs = tracker.song.videoId == current?.videoId && duration > 0
            ? Int64(duration * 1000)
            : tracker.song.durationMs
        ListeningEventBus.shared.publish(.session(ListeningSession(
            song: tracker.song,
            startedAt: tracker.startedAt,
            listenedMs: Int64(tracker.listened * 1000),
            trackDurationMs: trackMs,
            startPositionMs: Int64(tracker.startPosition * 1000),
            endReason: reason,
            wasShuffled: tracker.wasShuffled,
            isOffline: tracker.isOffline
        )))
    }

    func flushListeningSessionIfIdle() {
        guard !isPlaying else { return }
        finishListening(.stopped)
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

    func resume() {
        guard !isPlaying else { return }
        toggle()
    }

    func toggle() {
        if isPlaying {
            pause()
        } else {
            if let sleepAt, sleepAt.timeIntervalSinceNow <= 0 { sleep(inMinutes: nil) }
            ensureAudioSessionActive()
            playbackIntent = true
            if isUsingAudioEngine {
                audioEnginePlayer.play()
                isPlaying = audioEnginePlayer.isPlaying
                updateNowPlaying()
            } else if player.currentItem == nil {
                load(seekTo: position > 1 ? position : nil)
            } else if player.currentItem?.status == .failed || streamNeedsReload {
                load(seekTo: position)
            } else {
                player.play()
            }
        }
    }

    func pause() {
        playbackIntent = false
        pausePlayers()
    }

    private func pausePreservingIntent() {
        pausePlayers()
    }

    private func pausePlayers() {
        cancelCrossfade()
        Task { await BackgroundWorkCoordinator.shared.setPlaybackState(active: false, starting: false) }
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
        if queueState.nextIndex(repeatMode: repeatMode) != nil {
            finishListening(.skippedNext)
            _ = queueState.advance(repeatMode: repeatMode)
            if let outgoing { recordQueueHistory(outgoing) }
            recordPlaybackEvent(.queueTransition, song: outgoing, message: "Advanced to next track", detail: current.map { "now playing: \($0.title)" })
            load()
        } else if autoplay {
            extendWithRadio(thenAdvance: true)
        }
    }

    func previous() {
        cancelCrossfade()
        if position > 3 || index == 0 {
            seek(to: 0)
        } else {
            let outgoing = current
            guard index > 0, !queueState.isEmpty else { return seek(to: 0) }
            finishListening(.skippedPrevious)
            _ = queueState.retreat()
            if let outgoing { recordQueueHistory(outgoing) }
            recordPlaybackEvent(.queueTransition, song: outgoing, message: "Went to previous track", detail: current.map { "now playing: \($0.title)" })
            load()
        }
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        cancelCrossfade()
        var target = duration > 0 ? min(duration, max(0, seconds)) : max(0, seconds)
        if isSectionLooping, let range = repeatSection, target >= range.upperBound {
            target = range.lowerBound
        }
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

    private func scheduleNextStreamPrefetch(afterDelay delay: Duration = .zero) {
        guard let nextSong = upNext.first,
              !nextSong.isLocalTrack,
              !nextSong.videoId.isEmpty,
              prefetchedVideoId != nextSong.videoId,
              library.offline(nextSong.videoId) == nil else {
            return
        }
        prefetchTask?.cancel()
        prefetchTask = Task(priority: .utility) { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else { return }
            await MusicRepository.prefetchStream(for: nextSong)
            guard !Task.isCancelled else { return }
            self?.prefetchedVideoId = nextSong.videoId
        }
    }

    private func load(autoplay play: Bool = true, seekTo initialPosition: Double? = nil, resetRecovery: Bool = true) {
        guard let song = current else { return }
        if listenTracker?.song.videoId != song.videoId || initialPosition == nil { finishListening(.replaced) }
        cancelCrossfade()
        loadTask?.cancel()
        prefetchTask?.cancel()
        stallRecoveryTask?.cancel()
        stallRecoveryTask = nil
        endLoadBackgroundTask()
        if resetRecovery { streamRecoveryAttempts = 0 }
        streamNeedsReload = false
        currentISRC = nil
        playbackIntent = play
        Task { await BackgroundWorkCoordinator.shared.setPlaybackState(active: play, starting: play) }
        replayGainTask?.cancel()
        currentReplayGain = nil
        loudnessTask?.cancel()
        storedLoudness = nil
        albumLoudness = nil
        gaplessEntryId = nil
        gaplessRejectedEntryId = nil
        crossfadeRejectedEntryId = nil
        transitionBuildTask?.cancel()
        transitionBuildTask = nil
        transitionBuildEntryId = nil
        engineCrossfadeActive = false
        activeTransitionPlan = nil
        dropStreamTap()
        if sectionSongId != song.videoId {
            resetSectionState(for: song)
        } else {
            removeSectionObserver()
        }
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

        if let offline = library.offline(song.videoId) {
            setLoudness(offline.loudnessDb, replayGain: cachedReplayGain(offline.url))
            do {
                updateTransitionReserve()
                isUsingAudioEngine = true
                applyNormalization()
                do {
                    try audioEnginePlayer.load(url: offline.url, autoplay: play)
                } catch {
                    isUsingAudioEngine = false
                    throw error
                }
                refreshEffectsPipeline()
                readReplayGainIfNeeded(offline.url, for: song.videoId)
                refreshLoudnessFacts()
                requestAnalysisForLocalTracks()
                if audioEnginePlayer.duration > 0 {
                    setDuration(audioEnginePlayer.duration, source: .media)
                }
                if let initialPosition, initialPosition > 0 {
                    audioEnginePlayer.seek(to: initialPosition)
                    position = initialPosition
                }
                if isSectionLooping { applySectionLoop() }
                isBuffering = false
                let nowPlayingLocal = play && audioEnginePlayer.isPlaying
                isPlaying = nowPlayingLocal
                Task { await BackgroundWorkCoordinator.shared.setPlaybackState(active: nowPlayingLocal, starting: false) }
                if nowPlayingLocal {
                    scheduleNextStreamPrefetch(afterDelay: .seconds(2))
                }
                updateDiagnostics(
                    codec: Self.inferLocalCodec(from: offline.url),
                    bitrateKbps: Self.inferLocalBitrateKbps(url: offline.url, duration: duration),
                    isHLS: false,
                    isOffline: true,
                    loudnessDb: offline.loudnessDb
                )
                recordPlaybackEvent(.trackLoaded, song: song, message: "Local track loaded", detail: offline.url.lastPathComponent)
                updateNowPlaying()
                Task { [weak self] in await self?.activateCachedSingStems(for: song) }
                return
            } catch {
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
                refreshLoudnessFacts()
                start(item, playing: play, seekTo: initialPosition)
                return
            }
        }

        updateDiagnostics(codec: nil, bitrateKbps: nil, isHLS: false, isOffline: false, loudnessDb: nil)

        beginLoadBackgroundTask()
        loadTask = Task { [weak self] in
            defer { Task { @MainActor [weak self] in self?.endLoadBackgroundTask() } }
            var lastError: Error?
            for attempt in 0..<Self.streamLoadMaxAttempts {
                if attempt > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
                    guard !Task.isCancelled, let self, self.current?.videoId == song.videoId else { return }
                }
                do {
                    let stream = try await Innertube.shared.stream(song.videoId, forceRefresh: attempt > 0)
                    guard !Task.isCancelled, let self, self.current?.videoId == song.videoId else { return }
                    let netStatus = await NetworkMonitor.shared.status
                    guard !Task.isCancelled, self.current?.videoId == song.videoId else { return }

                    let asset: AVURLAsset
                    if stream.isHLS {
                        self.resourceLoader = nil
                        asset = AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers])
                    } else {
                        let loader = StreamResourceLoader(
                            videoId: song.videoId,
                            url: stream.url,
                            headers: stream.headers,
                            contentLength: stream.contentLength
                        )
                        self.resourceLoader = loader
                        asset = AVURLAsset(url: StreamResourceLoader.proxyURL(for: stream.url))
                        asset.resourceLoader.setDelegate(loader, queue: .global(qos: .userInitiated))
                    }
                    let item = AVPlayerItem(asset: asset)
                    item.preferredForwardBufferDuration = 6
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
                    if self.streamProcessingWanted, !stream.isHLS {
                        let tap = await Self.makeTap(for: item)
                        guard !Task.isCancelled, self.current?.videoId == song.videoId else { return }
                        self.streamTapFailed = tap == nil
                        self.streamTap = tap
                        self.applyNormalization()
                    }
                    self.refreshLoudnessFacts()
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
                    if !Self.isRetryableStreamError(error) { break }
                }
            }
            guard !Task.isCancelled, let self, self.current?.videoId == song.videoId else { return }
            self.isBuffering = false
            self.isPlaying = false
            self.streamNeedsReload = true
            self.error = lastError.map { "\($0)" } ?? "Couldn't play this song"
            self.updateNowPlaying()
            Task { await BackgroundWorkCoordinator.shared.setPlaybackState(active: false, starting: false) }
            self.recordPlaybackEvent(
                .streamLoadExhausted,
                song: song,
                message: "Stream lookup failed after \(Self.streamLoadMaxAttempts) attempts",
                detail: lastError.map { "\($0)" }
            )
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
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
        ensureStreamTapIfNeeded()
        refreshEffectsPipeline()
        updateDiagnostics()
        if isSectionLooping { applySectionLoop() }
    }

    private func setLoudness(_ db: Double?, replayGain: ReplayGainInfo? = nil) {
        currentLoudnessDb = db
        currentReplayGain = replayGain
        applyNormalization()
    }

    private var currentLoudnessMeasurement: LoudnessMeasurement? {
        LoudnessMeasurement.best([
            storedLoudness,
            currentReplayGain.map { LoudnessMeasurement(replayGain: $0) },
            currentLoudnessDb.map { LoudnessMeasurement(streamLoudnessDb: $0) },
        ])
    }

    private var currentAlbumLoudness: AlbumLoudness? {
        if let url = currentLocalURL, let tag = albumGainByURL[url] {
            let measurement = LoudnessMeasurement(replayGain: tag)
            return AlbumLoudness(lufs: measurement.lufs, peakDb: measurement.peakDb, trackCount: 0)
        }
        return albumLoudness
    }

    private func applyNormalization() {
        let processed = isUsingAudioEngine || streamTap != nil
        let gain = LoudnessGain.compute(
            settings: loudness,
            track: currentLoudnessMeasurement,
            album: currentAlbumLoudness,
            pipelineCanBoost: processed
        )
        if loudnessGain != gain { loudnessGain = gain }
        normalizationRamp?.cancel()
        normalizationRamp = nil
        if isUsingAudioEngine {
            baseVolume = 1
            audioEnginePlayer.setTrackGain(Float(gain.gainDb))
        } else if let streamTap {
            baseVolume = 1
            streamTap.relay.submit(tapParameters)
        } else {
            let target = Float(min(1, gain.linear))
            if player.rate > 0, baseVolume != target {
                let initial = baseVolume
                normalizationRamp = Task { [weak self] in
                    for step in 1...12 {
                        try? await Task.sleep(for: .milliseconds(20))
                        guard !Task.isCancelled, let self else { return }
                        self.baseVolume = initial + (target - initial) * Float(step) / 12
                        self.applyVolume()
                    }
                }
            } else {
                baseVolume = target
            }
        }
        applyVolume()
        updateDiagnostics()
    }

    private func incomingGain(loudnessDb: Double?, replayGain: ReplayGainInfo?, albumGain: ReplayGainInfo?, tap: StreamEffectsTap?) -> Float {
        let track = LoudnessMeasurement.best([
            replayGain.map { LoudnessMeasurement(replayGain: $0) },
            loudnessDb.map { LoudnessMeasurement(streamLoudnessDb: $0) },
        ])
        let album = albumGain.map { tag -> AlbumLoudness in
            let measurement = LoudnessMeasurement(replayGain: tag)
            return AlbumLoudness(lufs: measurement.lufs, peakDb: measurement.peakDb, trackCount: 0)
        }
        let gain = LoudnessGain.compute(settings: loudness, track: track, album: album, pipelineCanBoost: tap != nil)
        guard let tap else { return Float(min(1, gain.linear)) }
        tap.relay.submit(EffectsKernelParameter.values(
            profile: audioEffects,
            bypassed: effectsBypassed,
            fullChain: true,
            trackGainDb: Float(gain.gainDb),
            limiter: audioEffects.clippingProtection
        ))
        return 1
    }

    private func cachedReplayGain(_ url: URL) -> ReplayGainInfo? {
        replayGainCache[url] ?? nil
    }

    private func readReplayGainIfNeeded(_ url: URL, for videoId: String) {
        guard replayGainCache[url] == nil else { return }
        replayGainTask = Task { [weak self] in
            guard let self else { return }
            let info = await self.replayGain(for: url)
            guard !Task.isCancelled, self.current?.videoId == videoId else { return }
            if let info { self.currentReplayGain = info }
            self.applyNormalization()
            if info != nil { self.refreshLoudnessFacts() }
        }
    }

    private func replayGain(for url: URL) async -> ReplayGainInfo? {
        if let cached = replayGainCache[url] { return cached }
        let tags = await Self.readReplayGain(url)
        if replayGainCache.count >= 256, let firstKey = replayGainCache.keys.first {
            replayGainCache.removeValue(forKey: firstKey)
            albumGainByURL.removeValue(forKey: firstKey)
        }
        replayGainCache[url] = .some(tags.track)
        if let album = tags.album { albumGainByURL[url] = album }
        return tags.track
    }

    nonisolated private static func readReplayGain(_ url: URL) async -> (track: ReplayGainInfo?, album: ReplayGainInfo?) {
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
            if let extra = try? await item.load(.extraAttributes), let info = extra[.info] as? String { keys.append(info) }
            for key in keys { tags.append((key, value)) }
        }
        return (ReplayGain.info(fromTags: tags), ReplayGain.albumInfo(fromTags: tags))
    }

    private func applyVolume() {
        guard !isCrossfading else { return }
        player.volume = baseVolume * fade * handoverFade
        audioEnginePlayer.setVolume(fade)
    }

    private var pitchAlgorithm: AVAudioTimePitchAlgorithm { keepPitch ? .spectral : .varispeed }

    private func applyRate() {
        player.defaultRate = speed
        if player.rate > 0 { player.rate = speed }
        audioEnginePlayer.setRate(speed, keepPitch: keepPitch)
        updateNowPlaying()
    }

    private struct PreparedItem {
        var item: AVPlayerItem
        var loader: StreamResourceLoader?
        var loudnessDb: Double?
        var durationMs: Int64?
        var codec: String?
        var bitrateKbps: Int?
        var isHLS: Bool
        var isOffline: Bool
        var replayGain: ReplayGainInfo?
        var albumGain: ReplayGainInfo?
        var tap: StreamEffectsTap?
    }

    private struct ActiveCrossfade {
        var plan: TransitionPlan
        var incomingPlayer: AVPlayer
        var prepared: PreparedItem
        var incomingEntryId: Int
        var incomingSong: Song
        var outgoingSong: Song
        var incomingBase: Float
        var started = false
    }

    private var crossfadeHandedOver = false

    private func startCrossfadeIfNeeded(at seconds: Double) {
        guard crossfadeTask == nil, !isSectionLooping, let outgoingSong = current, let targetIndex = nextTransitionIndex,
              queueState.entries.indices.contains(targetIndex) else { return }
        let incomingEntry = queueState.entries[targetIndex]
        guard incomingEntry.id != crossfadeRejectedEntryId else { return }
        let profile = effectiveTransitionProfile
        guard profile.crossfades else { return }
        let incomingSong = incomingEntry.song
        let incomingEntryId = incomingEntry.id
        let incomingIsLocal = library.offline(incomingSong.videoId) != nil
        let outgoingOnEngine = isUsingAudioEngine
        let lead = outgoingOnEngine
            ? TransitionPlanner.leadTime(profile: profile, preroll: 4)
            : profile.crossfadeDuration + profile.outgoingEndOffset + 4
        let input = CrossfadePlanner.Input(
            crossfadeDuration: min(lead, max(0, duration - 2)),
            pipelineSupportsCrossfade: !outgoingOnEngine || !incomingIsLocal || gaplessRejectedEntryId == incomingEntryId,
            repeatMode: repeatMode,
            sleepAtSongEnd: sleepAtSongEnd,
            sleepTimerRemaining: sleepAt?.timeIntervalSinceNow,
            alreadyCrossfading: false,
            isPlaying: isPlaying,
            duration: duration,
            position: seconds,
            index: index,
            queueCount: queue.count
        )
        guard let trigger = CrossfadePlanner.plan(input), trigger.targetIndex == targetIndex else { return }

        crossfadeHandedOver = false
        crossfadeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let outgoingAnalysis = outgoingOnEngine ? await AudioAnalysisStore.shared.cached(outgoingSong.videoId) : nil
                let incomingAnalysis = incomingIsLocal ? await AudioAnalysisStore.shared.cached(incomingSong.videoId) : nil
                guard !Task.isCancelled, self.current?.videoId == outgoingSong.videoId,
                      let plan = TransitionPlanner.plan(
                          profile: profile,
                          outgoing: .init(duration: self.duration, analysis: outgoingAnalysis),
                          incoming: .init(duration: Double(incomingSong.durationMs) / 1000, analysis: incomingAnalysis)
                      ),
                      self.precisePosition < plan.outgoingFadeStart + plan.incomingEntryDelay else {
                    self.rejectCrossfade(incomingEntryId)
                    return
                }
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
                if plan.incomingStart > 0 {
                    _ = await incomingPlayer.seek(
                        to: CMTime(seconds: plan.incomingStart, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero
                    )
                }
                let incomingBase = self.incomingGain(
                    loudnessDb: prepared.loudnessDb, replayGain: prepared.replayGain, albumGain: prepared.albumGain, tap: prepared.tap
                )
                guard !Task.isCancelled, self.current?.videoId == outgoingSong.videoId else {
                    self.cancelCrossfade()
                    return
                }
                self.activeCrossfade = ActiveCrossfade(
                    plan: plan,
                    incomingPlayer: incomingPlayer,
                    prepared: prepared,
                    incomingEntryId: incomingEntryId,
                    incomingSong: incomingSong,
                    outgoingSong: outgoingSong,
                    incomingBase: incomingBase
                )

                while true {
                    try await Task.sleep(for: .milliseconds(40))
                    if self.crossfadeHandedOver {
                        let elapsed = incomingPlayer.currentTime().seconds
                        guard elapsed.isFinite else { continue }
                        let time = elapsed - plan.incomingStart + plan.incomingEntryDelay
                        self.handoverFade = Float(plan.incomingGain(at: time))
                        self.applyVolume()
                        if time >= plan.totalDuration { break }
                        continue
                    }
                    guard self.current?.videoId == outgoingSong.videoId, self.activeCrossfade != nil,
                          prepared.item.status != .failed else {
                        self.cancelCrossfade()
                        return
                    }
                    let time = self.precisePosition - plan.outgoingFadeStart
                    guard time.isFinite, time >= 0 else { continue }
                    if !self.isCrossfading {
                        self.isCrossfading = true
                        self.activeTransitionPlan = plan
                        self.updateDiagnostics()
                    }
                    let outgoingGain = Float(plan.outgoingGain(at: time))
                    if self.isUsingAudioEngine {
                        self.audioEnginePlayer.setVolume(self.fade * outgoingGain)
                    } else {
                        self.player.volume = self.baseVolume * self.fade * outgoingGain
                    }
                    if time >= plan.incomingEntryDelay {
                        if self.activeCrossfade?.started == false {
                            self.activeCrossfade?.started = true
                            self.ensureAudioSessionActive()
                            incomingPlayer.play()
                        }
                        incomingPlayer.volume = incomingBase * self.fade * Float(plan.incomingGain(at: time))
                    }
                    if time >= plan.fadeDuration - 0.12, !self.completeCrossfadeHandover() {
                        self.cancelCrossfade()
                        return
                    }
                }
                self.handoverFade = 1
                self.crossfadeHandedOver = false
                self.crossfadeTask = nil
                self.activeTransitionPlan = nil
                self.applyVolume()
            } catch {
                self.cancelCrossfade()
            }
        }
    }

    private func rejectCrossfade(_ entryId: Int) {
        crossfadeRejectedEntryId = entryId
        cancelCrossfade()
    }

    @discardableResult
    private func completeCrossfadeHandover() -> Bool {
        guard let active = activeCrossfade, active.started,
              active.prepared.item.status != .failed,
              current?.videoId == active.outgoingSong.videoId,
              let targetIndex = queueState.entries.firstIndex(where: { $0.id == active.incomingEntryId }) else { return false }
        let prepared = active.prepared
        let incomingPlayer = active.incomingPlayer
        let incomingSong = active.incomingSong
        let oldPlayer = player
        let wasUsingEngine = isUsingAudioEngine

        streamRecoveryAttempts = 0
        stallRecoveryTask?.cancel()
        stallRecoveryTask = nil
        recordQueueHistory(active.outgoingSong)
        finishListening(.finished)
        queueState.jump(to: targetIndex)
        countedPlay = false
        if wasUsingEngine {
            audioEnginePlayer.stop()
            isUsingAudioEngine = false
            gaplessEntryId = nil
            gaplessRejectedEntryId = nil
            singTask?.cancel()
            singTask = nil
            singBypassed = false
            singStemsActive = false
            singState = .notSeparated
        }
        transitionBuildTask?.cancel()
        transitionBuildTask = nil
        transitionBuildEntryId = nil
        loudnessTask?.cancel()
        storedLoudness = nil
        albumLoudness = nil
        currentLoudnessDb = prepared.loudnessDb
        currentReplayGain = prepared.replayGain
        dropStreamTap()
        streamTap = prepared.tap
        streamTapFailed = prepared.tap == nil && streamProcessingWanted && !prepared.isHLS
        activeCrossfade = nil
        isCrossfading = false
        crossfadeHandedOver = true
        handoverFade = Float(active.plan.incomingGain(at: active.plan.fadeDuration))
        normalizationRamp?.cancel()
        baseVolume = active.incomingBase
        configureAVPlayer(incomingPlayer)
        resourceLoader = prepared.loader
        observe(prepared.item)
        applyVolume()

        oldPlayer.pause()
        oldPlayer.replaceCurrentItem(with: nil)
        crossfadePlayer = nil
        crossfadeResourceLoader = nil
        resetSectionState(for: incomingSong)

        let elapsed = incomingPlayer.currentTime().seconds
        position = elapsed.isFinite ? max(0, elapsed) : 0
        duration = 0
        durationSource = .none
        setDuration(
            prepared.durationMs.map { Double($0) / 1000 } ?? (Double(incomingSong.durationMs) / 1000),
            source: prepared.isOffline ? .catalog : .streamMetadata
        )
        if prepared.item.duration.isNumeric {
            setDuration(prepared.item.duration.seconds, source: .media)
        }
        updateDiagnostics(
            codec: prepared.codec,
            bitrateKbps: prepared.bitrateKbps,
            isHLS: prepared.isHLS,
            isOffline: prepared.isOffline,
            loudnessDb: prepared.loudnessDb
        )
        diagnostics.loudnessDb = prepared.loudnessDb
        applyNormalization()
        refreshLoudnessFacts()
        refreshEffectsPipeline()
        if incomingPlayer.timeControlStatus == .paused { incomingPlayer.play() }
        loadLyrics(for: incomingSong)
        updateNowPlaying()
        saveSession()
        return true
    }

    private func prepareItem(for song: Song) async throws -> PreparedItem {
        if let offline = library.offline(song.videoId) {
            let item = AVPlayerItem(url: offline.url)
            let dur = Double(song.durationMs) / 1000
            let gain = await replayGain(for: offline.url)
            let tap = streamProcessingWanted ? await Self.makeTap(for: item) : nil
            return PreparedItem(
                item: item,
                loader: nil,
                loudnessDb: offline.loudnessDb,
                durationMs: song.durationMs,
                codec: Self.inferLocalCodec(from: offline.url),
                bitrateKbps: Self.inferLocalBitrateKbps(url: offline.url, duration: dur),
                isHLS: false,
                isOffline: true,
                replayGain: gain,
                albumGain: albumGainByURL[offline.url],
                tap: tap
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
            let resource = StreamResourceLoader(
                videoId: song.videoId,
                url: stream.url,
                headers: stream.headers,
                contentLength: stream.contentLength
            )
            loader = resource
            asset = AVURLAsset(url: StreamResourceLoader.proxyURL(for: stream.url))
            asset.resourceLoader.setDelegate(resource, queue: .global(qos: .userInitiated))
        }
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 10
        let quality = netStatus.isCellular ? cellularQuality : wifiOnlyQuality
        if let peak = Self.peakBitrate(for: quality) {
            item.preferredPeakBitRate = peak
        }
        let tap = streamProcessingWanted && !stream.isHLS ? await Self.makeTap(for: item) : nil
        return PreparedItem(
            item: item,
            loader: loader,
            loudnessDb: stream.loudnessDb,
            durationMs: stream.durationMs,
            codec: Self.parseCodec(from: stream.mimeType, isHLS: stream.isHLS),
            bitrateKbps: stream.bitrate.map { max(1, $0 / 1000) },
            isHLS: stream.isHLS,
            isOffline: false,
            replayGain: nil,
            albumGain: nil,
            tap: tap
        )
    }

    private func cancelCrossfade() {
        crossfadeTask?.cancel()
        crossfadeTask = nil
        crossfadePlayer?.pause()
        crossfadePlayer?.replaceCurrentItem(with: nil)
        crossfadePlayer = nil
        crossfadeResourceLoader = nil
        activeCrossfade = nil
        crossfadeHandedOver = false
        let wasFading = isCrossfading || handoverFade != 1
        isCrossfading = false
        handoverFade = 1
        if !engineCrossfadeActive, activeTransitionPlan != nil { activeTransitionPlan = nil }
        if wasFading {
            applyVolume()
            updateDiagnostics()
        }
    }

    private func refreshGapless() {
        guard isUsingAudioEngine, !isSectionLooping else {
            transitionBuildTask?.cancel()
            transitionBuildTask = nil
            transitionBuildEntryId = nil
            if isUsingAudioEngine, gaplessEntryId != nil || audioEnginePlayer.queuedURL != nil {
                audioEnginePlayer.cancelQueued()
                updateDiagnostics()
            }
            gaplessEntryId = nil
            return
        }
        let entries = queueState.entries
        let profile = effectiveTransitionProfile
        let target = GaplessPlanner.targetIndex(
            enabled: profile.gapless || profile.crossfades,
            crossfadeDuration: 0,
            repeatMode: repeatMode,
            sleepAtSongEnd: sleepAtSongEnd,
            currentIsLocal: true,
            nextIsLocal: { [library] i in
                entries.indices.contains(i) && library.offline(entries[i].song.videoId) != nil
            },
            index: index,
            queueCount: entries.count,
            duration: duration,
            position: position,
            lookahead: profile.crossfades
                ? TransitionPlanner.leadTime(profile: profile, preroll: 2) + 8
                : GaplessPlanner.defaultLookahead
        )
        let targetEntry = target.map { entries[$0] }
        if let gaplessEntryId, gaplessEntryId == targetEntry?.id, audioEnginePlayer.queuedURL != nil { return }
        if let transitionBuildEntryId, transitionBuildEntryId == targetEntry?.id, transitionBuildTask != nil { return }
        transitionBuildTask?.cancel()
        transitionBuildTask = nil
        transitionBuildEntryId = nil

        let wasQueued = gaplessEntryId != nil || audioEnginePlayer.queuedURL != nil
        if wasQueued {
            let playingId = queueState.currentEntry?.id
            audioEnginePlayer.cancelQueued()
            gaplessEntryId = nil
            if queueState.currentEntry?.id != playingId {
                updateDiagnostics()
                return
            }
        }
        if let targetEntry, targetEntry.id != gaplessRejectedEntryId,
           let offline = library.offline(targetEntry.song.videoId) {
            if profile.crossfades, let outgoing = current, let outgoingURL = library.offline(outgoing.videoId)?.url {
                queueEngineTransition(profile: profile, outgoing: outgoing, outgoingURL: outgoingURL, entry: targetEntry, incomingURL: offline.url)
            } else if audioEnginePlayer.queueNext(url: offline.url) {
                gaplessEntryId = targetEntry.id
                let url = offline.url
                Task { [weak self] in _ = await self?.replayGain(for: url) }
            } else {
                gaplessRejectedEntryId = targetEntry.id
            }
        }
        if wasQueued || gaplessEntryId != nil { updateDiagnostics() }
    }

    private func queueEngineTransition(
        profile: TransitionProfile, outgoing: Song, outgoingURL: URL, entry: QueueState.Entry, incomingURL: URL
    ) {
        let entryId = entry.id
        let incoming = entry.song
        let outgoingEntryId = queueState.currentEntry?.id
        let outgoingDuration = audioEnginePlayer.duration
        transitionBuildEntryId = entryId
        transitionBuildTask = Task { [weak self] in
            let store = AudioAnalysisStore.shared
            let outgoingAnalysis = await store.cached(outgoing.videoId)
            let incomingAnalysis = await store.cached(incoming.videoId)
            let plan = TransitionPlanner.plan(
                profile: profile,
                outgoing: .init(duration: outgoingDuration, analysis: outgoingAnalysis),
                incoming: .init(duration: incomingAnalysis?.durationSeconds ?? Double(incoming.durationMs) / 1000, analysis: incomingAnalysis)
            )
            var transition: EngineTransition?
            if let plan {
                transition = await Task.detached(priority: .userInitiated) {
                    TransitionMixBuilder.build(outgoing: outgoingURL, incoming: incomingURL, plan: plan)
                }.value
            }
            guard !Task.isCancelled, let self else { return }
            self.transitionBuildTask = nil
            self.transitionBuildEntryId = nil
            guard self.isUsingAudioEngine, !self.isSectionLooping, self.queueState.currentEntry?.id == outgoingEntryId,
                  let next = self.nextTransitionIndex, self.queueState.entries[next].id == entryId else { return }
            if let transition, self.audioEnginePlayer.queueNext(url: incomingURL, transition: transition) {
                self.gaplessEntryId = entryId
                _ = await self.replayGain(for: incomingURL)
            } else {
                self.gaplessRejectedEntryId = entryId
            }
            self.updateDiagnostics()
        }
    }

    private func handleGaplessAdvance() {
        let outgoing = current
        guard let entryId = gaplessEntryId,
              let newIndex = queueState.entries.firstIndex(where: { $0.id == entryId }) else {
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
        finishListening(.finished)
        gaplessEntryId = nil
        gaplessRejectedEntryId = nil
        crossfadeRejectedEntryId = nil
        engineCrossfadeActive = false
        activeTransitionPlan = nil
        loudnessTask?.cancel()
        storedLoudness = nil
        albumLoudness = nil
        queueState.jump(to: newIndex)
        guard let song = current else { return }
        resetSectionState(for: song)
        updateTransitionReserve()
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
        refreshLoudnessFacts()
        requestAnalysisForLocalTracks()
        loadLyrics(for: song)
        updateNowPlaying()
        saveSession()
    }

    func sleep(inMinutes minutes: Int?) {
        let wasAtSongEnd = sleepAtSongEnd
        sleepAtSongEnd = false
        defer { if wasAtSongEnd { refreshGapless() } }
        sleepAt = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
        fade = 1
        applyVolume()
    }

    func sleepAtEndOfSong() {
        sleepAt = nil
        sleepAtSongEnd = true
        fade = 1
        applyVolume()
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
        if library.offline(song.videoId) != nil, !song.isLocalTrack {
            OpenTuneLog.playback.error("Corrupted local download detected for active track; removing record and recovering via stream")
            library.removeDownload(song.videoId)
        }
        if library.offline(song.videoId) == nil, streamRecoveryAttempts < 2 {
            streamRecoveryAttempts += 1
            let resumeAt = position
            recordPlaybackEvent(
                .recoveryAttempt,
                song: song,
                message: "Re-resolving stream (attempt \(streamRecoveryAttempts)/2)",
                detail: "resuming at \(String(format: "%.1f", resumeAt))s, will resume: \(playbackIntent)"
            )
            reloadFromFreshStream(song, resumeAt: resumeAt, autoplay: playbackIntent)
            return
        }
        Task { await BackgroundWorkCoordinator.shared.setPlaybackState(active: false, starting: false) }
        streamNeedsReload = true
        player.pause()
        isBuffering = false
        isPlaying = false
        error = Self.describe(err)
        recordPlaybackEvent(.unexpectedStop, song: song, message: "Playback stopped after recovery was exhausted", detail: Self.describe(err))
        updateNowPlaying()
    }

    private func reloadFromFreshStream(_ song: Song, resumeAt: Double, autoplay: Bool) {
        loadTask?.cancel()
        isBuffering = true
        loadTask = Task { [weak self] in
            await Innertube.shared.reportStreamBlocked(song.videoId)
            guard !Task.isCancelled, let self, self.current?.videoId == song.videoId else { return }
            self.load(autoplay: autoplay, seekTo: resumeAt, resetRecovery: false)
        }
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
                        if let song = self.current {
                            self.reloadFromFreshStream(song, resumeAt: self.position, autoplay: true)
                        }
                    } else {
                        self.recordPlaybackEvent(
                            .unexpectedStop,
                            song: self.current,
                            message: "Stall persisted after recovery was exhausted",
                            detail: nil
                        )
                        self.streamNeedsReload = true
                        self.player.pause()
                        self.isBuffering = false
                        self.isPlaying = false
                        self.error = "Playback stopped because the stream stopped responding. Tap play to reconnect."
                        self.updateNowPlaying()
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
        if restartSectionAfterTrackEnd() { return }
        if activeCrossfade?.started == true, completeCrossfadeHandover() { return }
        finishListening(.finished)
        recordPlaybackEvent(
            .trackEnded,
            song: current,
            message: "Track ended",
            detail: "repeat: \(repeatMode), sleep at song end: \(sleepAtSongEnd)"
        )
        if sleepAtSongEnd {
            sleepAtSongEnd = false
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
        trackListening(at: seconds)
        if !countedPlay, let song = current, seconds >= min(30, max(duration, 1) / 2) {
            countedPlay = true
            library.recordPlay(song)
        }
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
        if duration > 0, (duration - seconds) < 25 {
            scheduleNextStreamPrefetch()
        }
        guard !isSectionLooping else { return }
        if isUsingAudioEngine, gaplessEntryId == nil, transitionBuildTask == nil, duration > 0,
           (duration - seconds) <= max(15, audioEnginePlayer.transitionReserve + 8) {
            refreshGapless()
        }
        if isUsingAudioEngine {
            let plan = audioEnginePlayer.queuedTransition
            let active = plan.map { seconds >= $0.outgoingFadeStart } ?? false
            if active != engineCrossfadeActive {
                engineCrossfadeActive = active
                activeTransitionPlan = active ? plan : nil
                updateDiagnostics()
            }
        }
        if autoplay, repeatMode != .all, index == queue.count - 1, duration > 0, duration - seconds < 25, radioTask == nil {
            extendWithRadio()
        }
        startCrossfadeIfNeeded(at: seconds)
    }

    private func extendWithRadio(thenAdvance: Bool = false) {
        guard let seed = queue.last else { return }
        if thenAdvance {
            radioAdvancePending = true
            pendingRadioSeedVideoId = current?.videoId
            pendingRadioSeedPosition = position
        }
        guard radioTask == nil else { return }
        radioTask = Task { [weak self] in
            defer { Task { @MainActor in self?.radioTask = nil } }
            guard let self else { return }
            guard await NetworkMonitor.shared.status.isConnected else {
                self.recordPlaybackEvent(.radioAdvanceSkipped, song: seed, message: "Radio skipped while offline", detail: nil)
                self.endPendingRadioAdvanceOffline()
                return
            }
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
                self.firePendingRadioAdvanceIfNeeded(addedCount: added)
            } catch {
                guard !Task.isCancelled else { return }
                self.recordPlaybackEvent(.radioFailed, song: seed, message: "Radio fetch failed", detail: "\(error)")
                self.failPendingRadioAdvance(reason: "Couldn't load more songs")
            }
        }
    }

    private func firePendingRadioAdvanceIfNeeded(addedCount: Int) {
        guard radioAdvancePending else { return }
        radioAdvancePending = false
        let seedVideoId = pendingRadioSeedVideoId
        pendingRadioSeedVideoId = nil
        let seedPosition = pendingRadioSeedPosition
        pendingRadioSeedPosition = 0
        guard let seedVideoId, current?.videoId == seedVideoId, index + addedCount == queue.count - 1,
              position >= seedPosition - 1 else {
            recordPlaybackEvent(.radioAdvanceSkipped, song: current, message: "Pending radio advance dropped: listener moved on", detail: seedVideoId)
            return
        }
        cancelCrossfade()
        recordSkipIfEarly()
        let outgoing = current
        if queueState.nextIndex(repeatMode: repeatMode) != nil {
            finishListening(.skippedNext)
            _ = queueState.advance(repeatMode: repeatMode)
            if let outgoing { recordQueueHistory(outgoing) }
            recordPlaybackEvent(.queueTransition, song: outgoing, message: "Radio landed; advanced to the next song", detail: current.map { "now playing: \($0.title)" })
            load(autoplay: isPlaying || position >= max(0, duration - 1))
        } else {
            recordPlaybackEvent(.unexpectedStop, song: current, message: "Radio landed but the queue is still empty", detail: nil)
            error = "Couldn't load more songs"
            isBuffering = false
            isPlaying = false
            updateNowPlaying()
        }
    }

    private func endPendingRadioAdvanceOffline() {
        guard radioAdvancePending else { return }
        radioAdvancePending = false
        pendingRadioSeedVideoId = nil
        pendingRadioSeedPosition = 0
        isBuffering = false
        isPlaying = false
        updateNowPlaying()
    }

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

    func setLyricOffset(_ ms: Int64) {
        lyricOffsetMs = ms
        if let song = current {
            library.setLyricOffset(ms, for: song.videoId)
        }
        lyrics = rawLyrics?.applyingOffset(ms)
    }

    func applyLyrics(_ text: String, source: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let song = current else { return }
        let parsed = LrcParser.parse(trimmed, durationMs: Int64(duration * 1000))
        let chosen: Lyrics = parsed.isEmpty ? .plain(trimmed, source: source) : .synced(parsed, source: source)
        rawLyrics = chosen
        lyrics = chosen.applyingOffset(lyricOffsetMs)
        lyricsLoading = false
        customLyricsByVideoId[song.videoId] = chosen
        Task { await AuthoritativeLyricsStore.shared.save(chosen, for: song.videoId) }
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
            Task { await AuthoritativeLyricsStore.shared.save(imported, for: song.videoId) }
        }
    }

    func refreshLyrics() {
        guard let song = current else { return }
        customLyricsByVideoId.removeValue(forKey: song.videoId)
        Task {
            await AuthoritativeLyricsStore.shared.remove(for: song.videoId)
            await LyricsCache.shared.remove(videoId: song.videoId)
            guard self.current?.videoId == song.videoId else { return }
            self.loadLyrics(for: song)
        }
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

        lyricsLoading = true
        lyricsTask = Task { [weak self] in
            if let persistedCustom = await AuthoritativeLyricsStore.shared.lyrics(for: song.videoId) {
                guard !Task.isCancelled, let self, self.current?.videoId == song.videoId else { return }
                self.customLyricsByVideoId[song.videoId] = persistedCustom
                self.rawLyrics = persistedCustom
                self.lyrics = persistedCustom.applyingOffset(self.lyricOffsetMs)
                self.lyricsLoading = false
                return
            }
            if let cached = await LyricsCache.shared.get(videoId: song.videoId) {
                guard !Task.isCancelled, let self, self.current?.videoId == song.videoId else { return }
                self.rawLyrics = cached
                self.lyrics = cached.applyingOffset(self.lyricOffsetMs)
                self.lyricsLoading = false
                return
            }
            guard !Task.isCancelled, let self, self.current?.videoId == song.videoId else { return }
            self.rawLyrics = nil
            self.lyrics = nil
            if song.isLocalTrack {
                self.lyricsLoading = false
                return
            }
            let found = try? await LyricsCache.shared.fetch(
                videoId: song.videoId,
                title: song.title,
                artist: song.artist,
                durationMs: song.durationMs
            )
            guard !Task.isCancelled, self.current?.videoId == song.videoId else { return }
            self.rawLyrics = found
            self.lyrics = found?.applyingOffset(self.lyricOffsetMs)
            self.lyricsLoading = false
        }
    }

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

    private static func errorLogSummary(for item: AVPlayerItem?) -> String? {
        guard let events = item?.errorLog()?.events, !events.isEmpty else { return nil }
        let lines = events.suffix(3).compactMap { event -> String? in
            guard let uri = event.uri else { return nil }
            return "\(uri) [\(event.errorStatusCode)]\(event.errorComment.map { " \($0)" } ?? "")"
        }
        return lines.isEmpty ? nil : lines.joined(separator: "; ")
    }

    private static func accessLogSummary(for item: AVPlayerItem?) -> String? {
        guard let event = item?.accessLog()?.events.last else { return nil }
        return "last segment: \(event.uri ?? "?"), \(event.numberOfBytesTransferred) bytes, \(Int(event.observedBitrate)) bps"
    }

    private static let streamLoadMaxAttempts = 3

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
        refreshEffectsPipeline(isHLS: isHLS ?? diagnostics.isHLS)
        diagnostics = AudioDiagnostics(
            codec: codec ?? diagnostics.codec,
            bitrateKbps: bitrateKbps ?? diagnostics.bitrateKbps,
            isHLS: isHLS ?? diagnostics.isHLS,
            isOffline: isOffline ?? diagnostics.isOffline,
            outputRoute: route,
            isEqualizerActive: isEqualizerActive,
            isCrossfadeActive: isCrossfading || engineCrossfadeActive,
            loudnessDb: loudnessDb ?? diagnostics.loudnessDb,
            replayGainDb: loudnessNormalization ? currentReplayGain?.gainDb : nil,
            replayGainPeak: loudnessNormalization ? currentReplayGain?.peak : nil,
            replayGainSource: loudnessNormalization ? currentReplayGain?.source : nil,
            isGaplessQueued: isUsingAudioEngine && gaplessEntryId != nil,
            normalizationGainDb: loudnessGain.basis == .off || loudnessGain.basis == .unmeasured ? nil : loudnessGain.gainDb,
            normalizationBasis: loudnessGain.basis.rawValue,
            effectsPipeline: effectsPipeline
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
                    if self.isPlaying { self.pausePreservingIntent() }
                case .ended:
                    let systemSaysResume = opts.map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
                    let wasPlaying = self.wasInterruptedWhilePlaying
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
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.verifyPlaybackAfterForeground()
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
                    let shouldPlay = self.playbackIntent
                    let resumeAt = self.position
                    self.configureAVPlayer(AVPlayer())
                    self.load(autoplay: shouldPlay, seekTo: resumeAt)
                }
            }
        }
    }

    private func verifyPlaybackAfterForeground() {
        guard playbackIntent, !wasInterruptedWhilePlaying, !isUsingAudioEngine, let song = current, player.currentItem != nil else { return }
        let before = position
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.playbackIntent, !self.wasInterruptedWhilePlaying, !self.isUsingAudioEngine,
                  self.current?.videoId == song.videoId, abs(self.position - before) < 0.25 else { return }
            self.recordPlaybackEvent(
                .recoveryAttempt,
                song: song,
                message: "Playback wasn't advancing after returning to the app; reloading the stream",
                detail: Self.accessLogSummary(for: self.player.currentItem)
            )
            self.reloadFromFreshStream(song, resumeAt: self.position, autoplay: true)
        }
    }

    private func configureRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.resume() }; return .success }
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
        if let isrc = currentSongISRC { info[MPNowPlayingInfoPropertyInternationalStandardRecordingCode] = isrc }
        info.merge(MotionArtworkManager.shared.nowPlayingAnimatedArtworkInfo(for: song)) { _, new in new }
        let existing = MPNowPlayingInfoCenter.default().nowPlayingInfo
        if artworkFor == song.videoId, let art = existing?[MPMediaItemPropertyArtwork] { info[MPMediaItemPropertyArtwork] = art }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        if artworkFor != song.videoId, let url = song.thumbnailUrl.artworkAt(Art.header) {
            artworkFor = song.videoId
            Task { [weak self] in
                guard let image = await ArtworkCache.shared.image(for: url, maxPixelSize: Art.header, priority: .activePlayback) else { return }
                let artwork = Self.makeArtwork(image)
                await MainActor.run {
                    guard let self, self.current?.videoId == song.videoId else { return }
                    var now = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? info
                    now[MPMediaItemPropertyArtwork] = artwork
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = now
                }
            }
        }
    }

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

private final class StreamResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private static let scheme = "opentune-stream"
    private let videoId: String
    private var currentURL: URL
    private var currentHeaders: [String: String]
    private var knownLength: Int64?
    private let lock = NSLock()
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var refreshTask: Task<URL?, Never>?

    static func proxyURL(for url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.scheme = scheme
        return components.url ?? url
    }

    init(videoId: String, url: URL, headers: [String: String], contentLength: Int64?) {
        self.videoId = videoId
        self.currentURL = url
        self.currentHeaders = headers
        self.knownLength = contentLength
    }

    private func snapshotStreamState() -> (url: URL, headers: [String: String], length: Int64?) {
        lock.withLock { (currentURL, currentHeaders, knownLength) }
    }

    private func refreshExpiredStreamURL() async -> Bool {
        let task: Task<URL?, Never> = lock.withLock {
            if let existing = refreshTask { return existing }
            let created = Task<URL?, Never> { [weak self, videoId] in
                await Innertube.shared.reportStreamBlocked(videoId)
                guard let fresh = try? await Innertube.shared.stream(videoId, forceRefresh: true), !fresh.isHLS else {
                    return nil
                }
                let known = self?.lock.withLock { self?.knownLength }
                if let known, let length = fresh.contentLength, known != length { return nil }
                self?.lock.withLock {
                    self?.currentURL = fresh.url
                    self?.currentHeaders = fresh.headers
                    if let cl = fresh.contentLength { self?.knownLength = cl }
                }
                return fresh.url
            }
            refreshTask = created
            return created
        }
        let refreshedURL = await task.value
        lock.withLock { refreshTask = nil }
        return refreshedURL != nil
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
                var refreshes = 0

                while remaining > 0 {
                    try Task.checkCancellation()
                    let step = min(chunkSize, remaining)
                    let end = offset + step - 1
                    let snapshot = snapshotStreamState()
                    var req = URLRequest(url: snapshot.url, timeoutInterval: 25)
                    for (k, v) in snapshot.headers { req.setValue(v, forHTTPHeaderField: k) }
                    req.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
                    let (data, response) = try await fetchWithTransientRetry(req)
                    let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                    if (code == 403 || code == 410), refreshes < 2 {
                        refreshes += 1
                        if await refreshExpiredStreamURL() {
                            continue
                        }
                    }
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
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
                        } else if let known = snapshot.length {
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

    private func fetchWithTransientRetry(_ request: URLRequest) async throws -> (Data, URLResponse) {
        var lastError: Error?
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do {
                let (data, response) = try await OpenTuneNetwork.mediaSession.data(for: request)
                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 429 && attempt < 2 {
                        let wait = min(5.0, RetryPolicy.parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After")) ?? Double(attempt + 1))
                        try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                        continue
                    }
                    if (500..<600).contains(http.statusCode), attempt < 2 {
                        try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 500_000_000)
                        continue
                    }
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

private final class WeakPlayerBox: @unchecked Sendable {
    weak var player: Player?
    init(_ player: Player) { self.player = player }
}
