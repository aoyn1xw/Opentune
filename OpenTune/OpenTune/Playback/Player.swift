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

/** What happens at the end of the queue, or of the song. */
enum RepeatMode: String {
    case off, all, one

    var next: RepeatMode { self == .off ? .all : self == .all ? .one : .off }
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

    init(
        codec: String? = nil,
        bitrateKbps: Int? = nil,
        isHLS: Bool = false,
        isOffline: Bool = false,
        outputRoute: String = "Speaker",
        isEqualizerActive: Bool = false,
        isCrossfadeActive: Bool = false,
        loudnessDb: Double? = nil
    ) {
        self.codec = codec
        self.bitrateKbps = bitrateKbps
        self.isHLS = isHLS
        self.isOffline = isOffline
        self.outputRoute = outputRoute
        self.isEqualizerActive = isEqualizerActive
        self.isCrossfadeActive = isCrossfadeActive
        self.loudnessDb = loudnessDb
    }
}

/**
 * AVAudioEngine-based playback pipeline for local/offline/imported audio files,
 * providing genuine 10-band parametric EQ, preamp, stereo balance, mono downmix,
 * and time/pitch control.
 */
@MainActor
final class AudioEnginePlayer {
    static let frequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let eq = AVAudioUnitEQ(numberOfBands: 10)
    private let monoMixer = AVAudioMixerNode()

    private var audioFile: AVAudioFile?
    private var seekFrameOffset: AVAudioFramePosition = 0
    private var generation: Int = 0
    private var timer: Timer?
    private var configObserver: NSObjectProtocol?

    private var eqEnabled = false
    private var preampDb: Float = 0
    private var bandGains: [Float] = Array(repeating: 0, count: 10)
    private var monoAudio = false
    private var rate: Float = 1.0
    private var keepPitch = true
    private var volume: Float = 1.0
    private var balance: Float = 0.0

    private(set) var isPlaying = false
    private(set) var duration: Double = 0

    var onEnded: (() -> Void)?
    var onTimeUpdate: ((Double) -> Void)?

    var currentTime: Double {
        guard let file = audioFile else { return 0 }
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else { return 0 }
        if isPlaying,
           let nodeTime = playerNode.lastRenderTime,
           let playerTime = playerNode.playerTime(forNodeTime: nodeTime) {
            let seconds = Double(seekFrameOffset + playerTime.sampleTime) / sampleRate
            return min(max(0, seconds), duration)
        }
        return min(max(0, Double(seekFrameOffset) / sampleRate), duration)
    }

    init() {
        engine.attach(playerNode)
        engine.attach(timePitch)
        engine.attach(eq)
        engine.attach(monoMixer)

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
                guard let self, self.isPlaying else { return }
                try? self.engine.start()
            }
        }
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        timer?.invalidate()
    }

    func load(url: URL, autoplay: Bool) throws {
        stop()
        let file = try AVAudioFile(forReading: url)
        self.audioFile = file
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

    func play() {
        guard audioFile != nil else { return }
        if !engine.isRunning {
            try? engine.start()
        }
        playerNode.play()
        isPlaying = true
        startTimer()
    }

    func pause() {
        guard isPlaying else { return }
        // Snapshot current frame before stopping the node so resume continues from here.
        if let file = audioFile {
            let sampleRate = file.processingFormat.sampleRate
            if sampleRate > 0,
               let nodeTime = playerNode.lastRenderTime,
               let playerTime = playerNode.playerTime(forNodeTime: nodeTime) {
                seekFrameOffset = min(file.length, max(0, seekFrameOffset + playerTime.sampleTime))
            }
        }
        generation &+= 1
        playerNode.stop()
        isPlaying = false
        stopTimer()
        if audioFile != nil {
            schedule(fromFrame: seekFrameOffset)
        }
    }

    func stop() {
        generation &+= 1
        playerNode.stop()
        isPlaying = false
        stopTimer()
        audioFile = nil
        seekFrameOffset = 0
        duration = 0
        if engine.isRunning {
            engine.pause()
        }
    }

    func seek(to seconds: Double) {
        guard let file = audioFile else { return }
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else { return }
        let clamped = min(max(0, seconds), duration)
        let targetFrame = min(file.length, max(0, AVAudioFramePosition(clamped * sampleRate)))
        let wasPlaying = isPlaying

        generation &+= 1
        playerNode.stop()
        seekFrameOffset = targetFrame
        schedule(fromFrame: targetFrame)

        if wasPlaying {
            if !engine.isRunning { try? engine.start() }
            playerNode.play()
        }
    }

    func setVolume(_ volume: Float) {
        self.volume = max(0, min(1, volume))
        engine.mainMixerNode.outputVolume = self.volume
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
    }

    func setMonoAudio(_ mono: Bool) {
        guard mono != monoAudio else { return }
        monoAudio = mono
        guard let file = audioFile else { return }

        let resumeTime = currentTime
        let wasPlaying = isPlaying
        generation &+= 1
        playerNode.stop()
        connectGraph(format: file.processingFormat)
        applyAllParameters()

        let sampleRate = file.processingFormat.sampleRate
        let frame = sampleRate > 0 ? min(file.length, max(0, AVAudioFramePosition(resumeTime * sampleRate))) : 0
        seekFrameOffset = frame
        schedule(fromFrame: frame)

        if wasPlaying {
            if !engine.isRunning { try? engine.start() }
            playerNode.play()
        }
    }

    func updateEQ(enabled: Bool, preampDb: Float, bands: [Float]) {
        self.eqEnabled = enabled
        self.preampDb = max(-12, min(12, preampDb))
        self.bandGains = Self.normalizeBands(bands)

        eq.globalGain = enabled ? self.preampDb : 0
        for i in 0..<Self.frequencies.count {
            let band = eq.bands[i]
            band.gain = enabled ? self.bandGains[i] : 0
            band.bypass = !enabled
        }
    }

    private func connectGraph(format: AVAudioFormat) {
        engine.disconnectNodeInput(timePitch)
        engine.disconnectNodeInput(eq)
        engine.disconnectNodeInput(monoMixer)
        engine.disconnectNodeInput(engine.mainMixerNode)

        engine.connect(playerNode, to: timePitch, format: format)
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

    private func schedule(fromFrame startFrame: AVAudioFramePosition) {
        guard let file = audioFile else { return }
        let remaining = file.length - startFrame
        guard remaining > 0 else {
            let gen = generation
            Task { @MainActor [weak self] in
                self?.handleSegmentCompleted(gen: gen)
            }
            return
        }
        let gen = generation
        playerNode.scheduleSegment(
            file,
            startingFrame: startFrame,
            frameCount: AVAudioFrameCount(remaining),
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSegmentCompleted(gen: gen)
            }
        }
    }

    private func handleSegmentCompleted(gen: Int) {
        guard gen == generation, isPlaying else { return }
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
    @Published private(set) var queue: [Song] = []
    @Published private(set) var index: Int = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    /** Playhead, mirrored into `progress`; not published so ticks don't redraw every observer of the player. */
    private(set) var position: Double = 0 {
        didSet { if progress.position != position { progress.position = position } }
    }
    @Published private(set) var duration: Double = 0 {
        didSet { if progress.duration != duration { progress.duration = duration } }
    }
    /** High-frequency playback progress, observed only by views that draw the playhead. */
    let progress = PlaybackProgress()
    @Published private(set) var error: String?
    @Published private(set) var lyrics: Lyrics?
    @Published private(set) var lyricsLoading = false
    @Published private(set) var diagnostics = AudioDiagnostics()
    @Published private(set) var queueHistory: [Song] = []
    @Published private(set) var canUndoQueue = false

    @Published var repeatMode: RepeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "player.repeat") ?? "") ?? .off {
        didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: "player.repeat") }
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
    @Published var autoplay = true
    @Published private(set) var shuffled = false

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
        }
    }
    @Published var loudnessNormalization: Bool = UserDefaults.standard.object(forKey: "player.loudnessNormalization") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(loudnessNormalization, forKey: "player.loudnessNormalization")
            setLoudness(currentLoudnessDb)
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

    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }
    var upNext: ArraySlice<Song> { queue.indices.contains(index + 1) ? queue[(index + 1)...] : [] }

    private var player = AVPlayer()
    private let audioEnginePlayer = AudioEnginePlayer()
    private var isUsingAudioEngine = false
    private let library: Library

    private var timeObserver: Any?
    private var timeControlCancellable: AnyCancellable?
    private var itemObservers: [NSKeyValueObservation] = []
    private var endObserver: NSObjectProtocol?
    private var loadTask: Task<Void, Never>?
    private var radioTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var resourceLoader: StreamResourceLoader?
    private var countedPlay = false
    private var artworkFor: String?
    private var unshuffled: [Song]?

    // Crossfade state
    private var crossfadePlayer: AVPlayer?
    private var crossfadeResourceLoader: StreamResourceLoader?
    private var crossfadeTask: Task<Void, Never>?
    private var isCrossfading = false

    // Queue tracking & undo
    private var manualIds: Set<String> = []
    private var queueUndoSnapshot: (queue: [Song], index: Int, shuffled: Bool, unshuffled: [Song]?, manualIds: Set<String>)?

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

    init(library: Library) {
        self.library = library
        configureAVPlayer(player)
        configureAudioEngine()
        configureSession()
        configureRemoteCommands()
        updateDiagnostics()
    }

    private func configureAVPlayer(_ target: AVPlayer) {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        timeControlCancellable?.cancel()

        target.automaticallyWaitsToMinimizeStalling = true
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
        audioEnginePlayer.setMonoAudio(monoAudio)
        audioEnginePlayer.setRate(speed, keepPitch: keepPitch)
        audioEnginePlayer.onTimeUpdate = { [weak self] seconds in
            self?.tick(seconds)
        }
        audioEnginePlayer.onEnded = { [weak self] in
            self?.handleCurrentTrackEnded()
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
        manualIds.contains(song.videoId)
    }

    /** Plays [songs] from [start]; a lone song gets a radio queue after it. */
    func play(_ songs: [Song], from start: Int = 0) {
        guard songs.indices.contains(start) else { return }
        cancelCrossfade()
        radioTask?.cancel()
        manualIds.removeAll()
        queue = songs
        index = start
        unshuffled = nil
        shuffled = false
        load()
        if songs.count == 1 { extendWithRadio() }
    }

    func playNext(_ song: Song) {
        guard current != nil else { return play([song]) }
        manualIds.insert(song.videoId)
        queue.removeAll { $0.videoId == song.videoId && $0.videoId != current?.videoId }
        queue.insert(song, at: min(index + 1, queue.count))
        saveSession()
    }

    func addToQueue(_ song: Song) {
        guard current != nil else { return play([song]) }
        manualIds.insert(song.videoId)
        queue.append(song)
        saveSession()
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        cancelCrossfade()
        recordSkipIfEarly()
        if let cur = current { recordQueueHistory(cur) }
        index = i
        load()
    }

    func remove(at offsets: IndexSet) {
        saveUndoSnapshot()
        // Offsets are within upNext.
        let absolute = IndexSet(offsets.map { $0 + index + 1 })
        for idx in absolute where queue.indices.contains(idx) {
            manualIds.remove(queue[idx].videoId)
        }
        queue.remove(atOffsets: absolute)
        saveSession()
    }

    func move(from source: IndexSet, to destination: Int) {
        saveUndoSnapshot()
        let base = index + 1
        guard base <= queue.count else { return }
        var tail = Array(queue[base...])
        tail.move(fromOffsets: source, toOffset: destination)
        queue.replaceSubrange(base..., with: tail)
        saveSession()
    }

    func clearUpcoming() {
        guard index + 1 < queue.count else { return }
        saveUndoSnapshot()
        let removed = queue[(index + 1)...]
        for song in removed { manualIds.remove(song.videoId) }
        queue.removeSubrange((index + 1)...)
        saveSession()
    }

    func undoQueueChange() {
        guard let snapshot = queueUndoSnapshot else { return }
        queue = snapshot.queue
        index = snapshot.index
        shuffled = snapshot.shuffled
        unshuffled = snapshot.unshuffled
        manualIds = snapshot.manualIds
        queueUndoSnapshot = nil
        canUndoQueue = false
        saveSession()
    }

    func toggleShuffle() {
        guard let cur = current else { return }
        if shuffled, let original = unshuffled {
            queue = original
            index = original.firstIndex { $0.videoId == cur.videoId } ?? 0
            unshuffled = nil
            shuffled = false
        } else {
            unshuffled = queue
            var rest = queue.enumerated().filter { $0.offset != index }.map(\.element)
            rest.shuffle()
            queue = [cur] + rest
            index = 0
            shuffled = true
        }
        saveSession()
    }

    func saveSession() {
        guard !queue.isEmpty else { return }
        let state = PlaybackSessionState(
            queue: queue,
            index: index,
            position: position,
            shuffled: shuffled,
            repeatMode: repeatMode.rawValue
        )
        library.saveSession(state)
    }

    func restoreSession() {
        guard let state = library.loadSession(),
              !state.queue.isEmpty,
              state.queue.indices.contains(state.index) else { return }
        cancelCrossfade()
        queue = state.queue
        index = state.index
        shuffled = state.shuffled
        if let mode = RepeatMode(rawValue: state.repeatMode) {
            repeatMode = mode
        }
        load(autoplay: false, seekTo: state.position)
    }

    private func saveUndoSnapshot() {
        queueUndoSnapshot = (queue, index, shuffled, unshuffled, manualIds)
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
        if index + 1 < queue.count {
            if let cur = current { recordQueueHistory(cur) }
            index += 1
            load()
        } else if repeatMode == .all, !queue.isEmpty {
            if let cur = current { recordQueueHistory(cur) }
            index = 0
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
            if let cur = current { recordQueueHistory(cur) }
            index -= 1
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
            player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in self?.updateNowPlaying() }
            }
        }
    }

    // MARK: Loading

    private func load(autoplay play: Bool = true, seekTo initialPosition: Double? = nil) {
        guard let song = current else { return }
        cancelCrossfade()
        loadTask?.cancel()
        error = nil
        countedPlay = false
        position = max(0, initialPosition ?? 0)
        duration = Double(song.durationMs) / 1000
        isBuffering = true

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
            setLoudness(offline.loudnessDb)
            do {
                try audioEnginePlayer.load(url: offline.url, autoplay: play)
                isUsingAudioEngine = true
                if audioEnginePlayer.duration > 0 {
                    duration = audioEnginePlayer.duration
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
                updateNowPlaying()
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
                start(item, playing: play, seekTo: initialPosition)
                return
            }
        }

        updateDiagnostics(codec: nil, bitrateKbps: nil, isHLS: false, isOffline: false, loudnessDb: nil)

        loadTask = Task { [weak self] in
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
                if let ms = stream.durationMs, ms > 0 { self.duration = Double(ms) / 1000 }
                self.updateDiagnostics(
                    codec: Self.parseCodec(from: stream.mimeType, isHLS: stream.isHLS),
                    bitrateKbps: stream.bitrate.map { max(1, $0 / 1000) },
                    isHLS: stream.isHLS,
                    isOffline: false,
                    loudnessDb: stream.loudnessDb
                )
                self.start(item, playing: play, seekTo: initialPosition)
            } catch {
                guard !Task.isCancelled, let self, self.current?.videoId == song.videoId else { return }
                self.isBuffering = false
                self.error = "\(error)"
                // Skip what can't be played rather than stopping the music.
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if self.current?.videoId == song.videoId, self.index + 1 < self.queue.count { self.next() }
            }
        }
    }

    private func start(_ item: AVPlayerItem, playing: Bool, seekTo initialPosition: Double? = nil) {
        item.audioTimePitchAlgorithm = pitchAlgorithm
        observe(item)
        player.replaceCurrentItem(with: item)
        if let initialPosition, initialPosition > 0 {
            let t = CMTime(seconds: initialPosition, preferredTimescale: 600)
            player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if playing { player.play() } else { isBuffering = false }
    }

    /** YouTube's loudness measure: loud masters come down when normalization is enabled. */
    private func setLoudness(_ db: Double?) {
        currentLoudnessDb = db
        if loudnessNormalization {
            baseVolume = Self.volumeFactor(forLoudnessDb: db)
        } else {
            baseVolume = 1
        }
        applyVolume()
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
        guard crossfadeDuration > 0,
              !isUsingAudioEngine,
              repeatMode != .one,
              !sleepAtSongEnd,
              crossfadeTask == nil,
              isPlaying,
              duration > crossfadeDuration + 1,
              duration - seconds <= crossfadeDuration,
              let outgoingSong = current else { return }

        let targetIndex: Int
        if index + 1 < queue.count {
            targetIndex = index + 1
        } else if repeatMode == .all, !queue.isEmpty {
            targetIndex = 0
        } else {
            return
        }

        let incomingSong = queue[targetIndex]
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
                incomingPlayer.defaultRate = self.speed
                incomingPlayer.volume = 0
                prepared.item.audioTimePitchAlgorithm = self.pitchAlgorithm

                self.crossfadePlayer = incomingPlayer
                self.crossfadeResourceLoader = prepared.loader
                incomingPlayer.play()

                let incomingBaseVolume = self.loudnessNormalization ? Self.volumeFactor(forLoudnessDb: prepared.loudnessDb) : Float(1)
                let fadeSeconds = max(0.5, min(self.crossfadeDuration, self.duration - self.position))
                let steps = max(10, Int(fadeSeconds * 20))
                let stepNs = UInt64((fadeSeconds / Double(steps)) * 1_000_000_000)

                for step in 1...steps {
                    try await Task.sleep(nanoseconds: stepNs)
                    guard !Task.isCancelled, self.current?.videoId == outgoingSong.videoId else { return }
                    let progress = Float(step) / Float(steps)
                    self.player.volume = self.baseVolume * self.fade * (1 - progress)
                    incomingPlayer.volume = incomingBaseVolume * self.fade * progress
                }

                guard !Task.isCancelled, self.current?.videoId == outgoingSong.videoId else { return }

                // Hand over cleanly to incomingPlayer as the primary player.
                let oldPlayer = self.player
                self.recordQueueHistory(outgoingSong)
                self.index = targetIndex
                self.countedPlay = false
                self.currentLoudnessDb = prepared.loudnessDb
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
                self.duration = prepared.durationMs.map { Double($0) / 1000 } ?? (Double(incomingSong.durationMs) / 1000)
                if prepared.item.duration.isNumeric {
                    self.duration = prepared.item.duration.seconds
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
        isOffline: Bool
    ) {
        if let offline = library.offline(song.videoId) {
            let item = AVPlayerItem(url: offline.url)
            let dur = Double(song.durationMs) / 1000
            return (
                item,
                nil,
                offline.loudnessDb,
                song.durationMs,
                Self.inferLocalCodec(from: offline.url),
                Self.inferLocalBitrateKbps(url: offline.url, duration: dur),
                false,
                true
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
            false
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

    // MARK: Sleep timer

    /** Stops the music in [minutes], with the last seconds faded out; nil turns the timer off. */
    func sleep(inMinutes minutes: Int?) {
        sleepAtSongEnd = false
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
    }

    private func sleepNow() {
        sleepAt = nil
        sleepAtSongEnd = false
        pause()
        fade = 1
        applyVolume()
    }

    private func observe(_ item: AVPlayerItem) {
        itemObservers = [
            item.observe(\.status) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self else { return }
                    if item.status == .failed { self.error = Self.describe(item.error) }
                    if item.status == .readyToPlay, item.duration.isNumeric { self.duration = item.duration.seconds }
                }
            },
        ]
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleCurrentTrackEnded()
            }
        }
    }

    private func handleCurrentTrackEnded() {
        if sleepAtSongEnd {
            sleepAtSongEnd = false
            // Ready on the next song for the morning, but quiet.
            if index + 1 < queue.count {
                if let cur = current { recordQueueHistory(cur) }
                index += 1
                load(autoplay: false)
            } else {
                seek(to: 0)
            }
        } else if repeatMode == .one {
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
        // The sleep timer: the last ten seconds fade out, then the music stops.
        if let sleepAt {
            let left = sleepAt.timeIntervalSinceNow
            if left <= 0 { sleepNow() } else if left < 10 { fade = Float(left / 10); applyVolume() }
        }
        // Near the end of the queue, have the radio's next songs ready.
        if autoplay, repeatMode != .all, index == queue.count - 1, duration > 0, duration - seconds < 25, radioTask == nil {
            extendWithRadio()
        }
        // Overlapping crossfade for AVPlayer streams.
        startCrossfadeIfNeeded(at: seconds)
    }

    private func extendWithRadio(thenAdvance: Bool = false) {
        guard let seed = queue.last, radioTask == nil else { return }
        radioTask = Task { [weak self] in
            defer { Task { @MainActor in self?.radioTask = nil } }
            guard let more = try? await MusicRepository.radio(after: seed), let self, !Task.isCancelled else { return }
            let known = Set(self.queue.map(\.videoId))
            let fresh = more.filter { !known.contains($0.videoId) }
            guard !fresh.isEmpty else { return }
            self.queue.append(contentsOf: fresh)
            if thenAdvance { self.next() }
        }
    }

    // MARK: Lyrics & Offset

    func setLyricOffset(_ ms: Int64) {
        lyricOffsetMs = ms
        if let song = current {
            library.setLyricOffset(ms, for: song.videoId)
        }
        lyrics = rawLyrics?.applyingOffset(ms)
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
            loudnessDb: loudnessDb ?? diagnostics.loudnessDb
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

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? session.setActive(true)
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                switch type {
                case .began:
                    if self.isPlaying { self.pause() }
                case .ended:
                    if let opts = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
                       AVAudioSession.InterruptionOptions(rawValue: opts).contains(.shouldResume) {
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
        let existing = MPNowPlayingInfoCenter.default().nowPlayingInfo
        if artworkFor == song.videoId, let art = existing?[MPMediaItemPropertyArtwork] { info[MPMediaItemPropertyArtwork] = art }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        if artworkFor != song.videoId, let url = song.thumbnailUrl.artworkAt(Art.player) {
            artworkFor = song.videoId
            Task {
                guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) else { return }
                await MainActor.run {
                    guard self.current?.videoId == song.videoId else { return }
                    var now = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? info
                    now[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = now
                }
            }
        }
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
                    let (data, response) = try await URLSession.shared.data(for: req)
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
}
