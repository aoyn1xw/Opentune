import AVFoundation
import OpenTuneCore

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

@MainActor
final class AudioEnginePlayer {
    static let frequencies: [Float] = AudioEffectsProfile.bandFrequencies

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let sourceMixer = AVAudioMixerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let effects = EngineEffectsChain()

    private let vocalsNode = AVAudioPlayerNode()
    private let instrumentalNode = AVAudioPlayerNode()
    private var singStems: (vocals: AVAudioFile, instrumental: AVAudioFile)?
    private var vocalLevel: Float = 1
    private var singStemsActive: Bool { singStems != nil }
    private var timingNode: AVAudioPlayerNode { singStemsActive ? vocalsNode : playerNode }

    private var audioFile: AVAudioFile?
    private var seekFrameOffset: AVAudioFramePosition = 0
    private var nodeSampleBase: AVAudioFramePosition = 0
    private var generation: Int = 0
    private var segmentCounter: Int = 0
    private var currentSegment: Int = 0
    private var pending: (file: AVAudioFile, segment: Int, transition: EngineTransition?)?
    private var openTail: (file: AVAudioFile, from: AVAudioFramePosition, segment: Int)?
    private var loop: (start: AVAudioFramePosition, end: AVAudioFramePosition)?
    private var graphSampleRate: Double = 0
    nonisolated(unsafe) private var timer: Timer?
    nonisolated(unsafe) private var configObserver: NSObjectProtocol?

    private var rate: Float = 1.0
    private var keepPitch = true
    private var volume: Float = 1.0

    private(set) var isPlaying = false
    private(set) var duration: Double = 0
    private(set) var currentURL: URL?
    private(set) var queuedURL: URL?
    private(set) var queuedTransition: TransitionPlan?
    var transitionReserve: Double = 0

    var onEnded: (() -> Void)?
    var onTimeUpdate: ((Double) -> Void)?
    var onGaplessAdvance: (() -> Void)?
    var onBeforeEngineStart: (() -> Void)?
    var onPlaybackStateChanged: ((Bool) -> Void)?
    var onDiagnosticsEvent: ((PlaybackDiagnosticsEvent) -> Void)?
    private var wantsToPlay = false
    private var engineRestartTask: Task<Void, Never>?

    var currentTime: Double {
        guard let file = audioFile else { return 0 }
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else { return 0 }
        return min(max(0, Double(currentFrame(of: file)) / sampleRate), duration)
    }

    var isLooping: Bool { loop != nil }
    var supportsStageEffects: Bool { effects.supportsStage }

    init() {
        engine.attach(playerNode)
        engine.attach(sourceMixer)
        engine.attach(timePitch)
        effects.attach(to: engine)
        engine.attach(vocalsNode)
        engine.attach(instrumentalNode)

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

    @discardableResult
    func queueNext(url: URL, transition: EngineTransition? = nil) -> Bool {
        guard singStems == nil, loop == nil else { return false }
        guard let current = audioFile else { return false }
        if queuedURL == url, queuedTransition == transition?.plan { return true }
        guard let next = try? AVAudioFile(forReading: url),
              next.length > 0,
              next.processingFormat == current.processingFormat else { return false }
        cancelQueued()
        guard let file = audioFile, file === current else { return false }
        let sampleRate = file.processingFormat.sampleRate
        let frame = currentFrame(of: file)
        let usable = transition
        if let candidate = usable {
            let margin = AVAudioFramePosition(sampleRate * 0.4)
            let fits = candidate.overlap.format == file.processingFormat
                && candidate.handoverFrame <= file.length
                && candidate.resumeFrame < next.length
                && frame < candidate.mixStartFrame - margin
            guard fits else { return false }
        }
        segmentCounter &+= 1
        let segment = segmentCounter
        if let tail = openTail, tail.file === file {
            if let usable, usable.mixStartFrame < tail.from {
                restartQueueing(next: next, segment: segment, transition: usable, url: url, from: frame)
                return true
            }
            openTail = nil
            pending = (next, segment, usable)
            queuedURL = url
            queuedTransition = usable?.plan
            schedulePieces(of: file, from: tail.from, segment: tail.segment)
            return true
        }
        if let usable {
            restartQueueing(next: next, segment: segment, transition: usable, url: url, from: frame)
            return true
        }
        pending = (next, segment, nil)
        queuedURL = url
        queuedTransition = nil
        scheduleDeferringTail(next, from: 0, segment: segment)
        return true
    }

    private func restartQueueing(next: AVAudioFile, segment: Int, transition: EngineTransition, url: URL, from frame: AVAudioFramePosition) {
        let wasPlaying = isPlaying
        generation &+= 1
        stopPlaybackNodes()
        pending = (next, segment, transition)
        queuedURL = url
        queuedTransition = transition.plan
        seekFrameOffset = frame
        schedule(fromFrame: frame)
        if wasPlaying {
            if !engine.isRunning { try? engine.start() }
            playPlaybackNodes()
        }
    }

    func cancelQueued() {
        guard pending != nil else { return }
        reconcileBoundary()
        guard pending != nil else { return }
        pending = nil
        queuedURL = nil
        queuedTransition = nil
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

    func setLoop(_ range: ClosedRange<Double>?) {
        reconcileBoundary()
        guard let file = audioFile else {
            loop = nil
            return
        }
        let sampleRate = file.processingFormat.sampleRate
        var wanted: (start: AVAudioFramePosition, end: AVAudioFramePosition)?
        if let range, sampleRate > 0 {
            let start = max(0, AVAudioFramePosition(range.lowerBound * sampleRate))
            let end = min(file.length, AVAudioFramePosition(range.upperBound * sampleRate))
            if end - start >= AVAudioFramePosition(sampleRate * 0.5) { wanted = (start, end) }
        }
        if wanted == nil, loop == nil { return }
        if let wanted, let loop, wanted == loop { return }
        let frame = currentFrame(of: file)
        let wasPlaying = isPlaying
        generation &+= 1
        stopPlaybackNodes()
        pending = nil
        queuedURL = nil
        queuedTransition = nil
        loop = wanted
        let target = wanted.map { frame >= $0.end ? $0.start : frame } ?? frame
        seekFrameOffset = target
        schedule(fromFrame: target)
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
            guard let self else { return }
            self.isPlaying = false
            self.stopTimer()
            self.logEngineEvent(.engineStartExhausted, message: "Audio engine could not be restarted", detail: nil)
            self.onPlaybackStateChanged?(false)
        }
    }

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
        wantsToPlay = false
        engineRestartTask?.cancel()
        engineRestartTask = nil
        guard isPlaying else { return }
        reconcileBoundary()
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
        openTail = nil
        loop = nil
        queuedURL = nil
        queuedTransition = nil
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

    func setTrackGain(_ db: Float) {
        effects.setTrackGain(db)
    }

    func applyEffects(_ profile: AudioEffectsProfile, bypassed: Bool) {
        effects.apply(profile: profile, bypassed: bypassed)
    }

    func setRate(_ rate: Float, keepPitch: Bool) {
        self.rate = rate
        self.keepPitch = keepPitch
        timePitch.rate = rate
        timePitch.pitch = keepPitch ? 0 : (1200 * log2(max(0.25, rate)))
    }

    private func playPlaybackNodes() {
        if singStemsActive {
            vocalsNode.play()
            instrumentalNode.play()
        } else {
            playerNode.play()
        }
    }

    private func stopPlaybackNodes() {
        playerNode.stop()
        vocalsNode.stop()
        instrumentalNode.stop()
    }

    func setVocalLevel(_ level: Float) {
        vocalLevel = max(0, min(1, level))
        vocalsNode.volume = vocalLevel
    }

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
        pending = nil
        queuedURL = nil
        queuedTransition = nil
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

    private func connectGraph(format: AVAudioFormat) {
        let format = singStems?.vocals.processingFormat ?? format
        let stereo = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 2) ?? format
        if graphSampleRate != 0, graphSampleRate != format.sampleRate {
            engine.stop()
            engine.reset()
        }
        graphSampleRate = format.sampleRate
        engine.disconnectNodeInput(sourceMixer)
        engine.disconnectNodeInput(timePitch)
        effects.disconnect(from: engine)
        engine.disconnectNodeInput(engine.mainMixerNode)
        engine.disconnectNodeOutput(playerNode)
        engine.disconnectNodeOutput(vocalsNode)
        engine.disconnectNodeOutput(instrumentalNode)

        if singStemsActive {
            engine.connect(vocalsNode, to: sourceMixer, format: format)
            engine.connect(instrumentalNode, to: sourceMixer, format: format)
        } else {
            engine.connect(playerNode, to: sourceMixer, format: format)
        }
        engine.connect(sourceMixer, to: timePitch, format: stereo)
        effects.connect(in: engine, from: timePitch, to: engine.mainMixerNode, format: stereo)
    }

    private func applyAllParameters() {
        setVolume(volume)
        setRate(rate, keepPitch: keepPitch)
        effects.refresh()
    }

    private func currentFrame(of file: AVAudioFile) -> AVAudioFramePosition {
        guard isPlaying,
              let nodeTime = timingNode.lastRenderTime,
              let playerTime = timingNode.playerTime(forNodeTime: nodeTime) else {
            return min(file.length, max(0, seekFrameOffset))
        }
        var frame = seekFrameOffset + playerTime.sampleTime - nodeSampleBase
        if let loop {
            frame = SectionRepeat.wrapped(frame: frame, start: seekFrameOffset, loopStart: loop.start, loopEnd: loop.end)
        }
        return min(file.length, max(0, frame))
    }

    private func handoverFrame(of file: AVAudioFile) -> AVAudioFramePosition {
        pending?.transition?.handoverFrame ?? file.length
    }

    private func schedule(fromFrame startFrame: AVAudioFramePosition) {
        nodeSampleBase = 0
        openTail = nil
        guard let file = audioFile else { return }
        segmentCounter &+= 1
        currentSegment = segmentCounter
        guard startFrame < handoverFrame(of: file) else {
            if let pending {
                audioFile = pending.file
                currentURL = queuedURL
                self.pending = nil
                queuedURL = nil
                queuedTransition = nil
                seekFrameOffset = 0
                let sampleRate = pending.file.processingFormat.sampleRate
                duration = sampleRate > 0 ? Double(pending.file.length) / sampleRate : 0
                currentSegment = pending.segment
                scheduleDeferringTail(pending.file, from: 0, segment: pending.segment)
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
        if let loop, pending == nil, startFrame < loop.end {
            scheduleRange(file, from: startFrame, count: loop.end - startFrame)
            let gen = generation
            for _ in 0..<3 { scheduleLoopPass(gen: gen) }
            return
        }
        if pending != nil {
            schedulePieces(of: file, from: startFrame, segment: currentSegment)
        } else {
            scheduleDeferringTail(file, from: startFrame, segment: currentSegment)
        }
    }

    private func scheduleLoopPass(gen: Int) {
        guard gen == generation, let loop, let file = audioFile else { return }
        scheduleRange(file, from: loop.start, count: loop.end - loop.start, callback: .dataRendered) { [weak self] in
            self?.scheduleLoopPass(gen: gen)
        }
    }

    private func schedulePieces(of file: AVAudioFile, from startFrame: AVAudioFramePosition, segment: Int) {
        let gen = generation
        guard let pending else {
            scheduleRange(file, from: startFrame, count: file.length - startFrame) { [weak self] in
                self?.handleSegmentCompleted(gen: gen, segment: segment)
            }
            return
        }
        if let transition = pending.transition, startFrame < transition.handoverFrame {
            if startFrame < transition.mixStartFrame {
                scheduleRange(file, from: startFrame, count: transition.mixStartFrame - startFrame)
            }
            let offset = AVAudioFrameCount(max(0, startFrame - transition.mixStartFrame))
            if let buffer = offset == 0 ? transition.overlap : TransitionMixBuilder.slice(transition.overlap, from: offset) {
                playerNode.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.handleSegmentCompleted(gen: gen, segment: segment)
                    }
                }
            }
            if let fadeIn = transition.fadeIn {
                playerNode.scheduleBuffer(fadeIn, at: nil, options: [], completionCallbackType: .dataRendered, completionHandler: nil)
            }
            scheduleDeferringTail(pending.file, from: transition.resumeFrame, segment: pending.segment)
        } else {
            scheduleRange(file, from: startFrame, count: file.length - startFrame) { [weak self] in
                self?.handleSegmentCompleted(gen: gen, segment: segment)
            }
            scheduleDeferringTail(pending.file, from: 0, segment: pending.segment)
        }
    }

    private func scheduleDeferringTail(_ file: AVAudioFile, from startFrame: AVAudioFramePosition, segment: Int) {
        let gen = generation
        let sampleRate = file.processingFormat.sampleRate
        let reserve = AVAudioFramePosition(transitionReserve * sampleRate)
        if reserve > 0, !singStemsActive, loop == nil, file.length - startFrame > reserve + AVAudioFramePosition(sampleRate) {
            let through = file.length - reserve
            let identity = ObjectIdentifier(file)
            scheduleRange(file, from: startFrame, count: through - startFrame, callback: .dataRendered) { [weak self] in
                self?.closeTail(gen: gen, file: identity)
            }
            openTail = (file, through, segment)
        } else {
            scheduleRange(file, from: startFrame, count: file.length - startFrame) { [weak self] in
                self?.handleSegmentCompleted(gen: gen, segment: segment)
            }
        }
    }

    private func closeTail(gen: Int? = nil, file: ObjectIdentifier? = nil) {
        guard let tail = openTail else { return }
        if let gen, gen != generation { return }
        if let file, file != ObjectIdentifier(tail.file) { return }
        openTail = nil
        let current = generation
        let segment = tail.segment
        scheduleRange(tail.file, from: tail.from, count: tail.file.length - tail.from) { [weak self] in
            self?.handleSegmentCompleted(gen: current, segment: segment)
        }
    }

    private func scheduleRange(
        _ file: AVAudioFile,
        from startFrame: AVAudioFramePosition,
        count: AVAudioFramePosition,
        callback: AVAudioPlayerNodeCompletionCallbackType = .dataPlayedBack,
        completion: (@MainActor @Sendable () -> Void)? = nil
    ) {
        guard count > 0 else { return }
        let handler: (@Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void)? = completion.map { completion in
            { @Sendable _ in Task { @MainActor in completion() } }
        }
        if let stems = singStems {
            let vocalsCount = min(count, stems.vocals.length - startFrame)
            let instrumentalCount = min(count, stems.instrumental.length - startFrame)
            if vocalsCount > 0 {
                vocalsNode.scheduleSegment(
                    stems.vocals,
                    startingFrame: startFrame,
                    frameCount: AVAudioFrameCount(vocalsCount),
                    at: nil,
                    completionCallbackType: callback,
                    completionHandler: handler
                )
            }
            if instrumentalCount > 0 {
                instrumentalNode.scheduleSegment(
                    stems.instrumental,
                    startingFrame: startFrame,
                    frameCount: AVAudioFrameCount(instrumentalCount),
                    at: nil,
                    completionCallbackType: callback,
                    completionHandler: nil
                )
            }
            return
        }
        playerNode.scheduleSegment(
            file,
            startingFrame: startFrame,
            frameCount: AVAudioFrameCount(count),
            at: nil,
            completionCallbackType: callback,
            completionHandler: handler
        )
    }

    private func reconcileBoundary() {
        guard let file = audioFile, let pending, isPlaying,
              let nodeTime = timingNode.lastRenderTime,
              let playerTime = timingNode.playerTime(forNodeTime: nodeTime) else { return }
        let handover = handoverFrame(of: file)
        let consumed = seekFrameOffset + playerTime.sampleTime - nodeSampleBase
        guard consumed >= handover else { return }
        advanceToPending(pending, fileEndNodeSample: nodeSampleBase + (handover - seekFrameOffset))
    }

    private func advanceToPending(
        _ next: (file: AVAudioFile, segment: Int, transition: EngineTransition?),
        fileEndNodeSample: AVAudioFramePosition
    ) {
        nodeSampleBase = fileEndNodeSample
        seekFrameOffset = next.transition?.entryFrame ?? 0
        audioFile = next.file
        currentURL = queuedURL
        currentSegment = next.segment
        pending = nil
        queuedURL = nil
        queuedTransition = nil
        let sampleRate = next.file.processingFormat.sampleRate
        duration = sampleRate > 0 ? Double(next.file.length) / sampleRate : 0
        onGaplessAdvance?()
    }

    private func handleSegmentCompleted(gen: Int, segment: Int) {
        guard gen == generation, isPlaying, segment == currentSegment else { return }
        if let pending, let file = audioFile {
            advanceToPending(pending, fileEndNodeSample: nodeSampleBase + (handoverFrame(of: file) - seekFrameOffset))
            return
        }
        isPlaying = false
        stopTimer()
        if let file = audioFile {
            seekFrameOffset = file.length
        }
        onEnded?()
    }

    private func closeTailIfDue() {
        guard pending == nil, let tail = openTail, let file = audioFile, tail.file === file else { return }
        let margin = AVAudioFramePosition(file.processingFormat.sampleRate * 2 * Double(max(1, rate)))
        if currentFrame(of: file) >= tail.from - margin { closeTail() }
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
                self.closeTailIfDue()
                self.onTimeUpdate?(self.currentTime)
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
