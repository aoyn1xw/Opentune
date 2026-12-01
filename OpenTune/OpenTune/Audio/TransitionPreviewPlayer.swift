import AVFoundation
import OpenTuneCore

@MainActor
final class TransitionPreviewPlayer: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var isPreparing = false
    @Published var message: String?

    private struct Rendered: @unchecked Sendable {
        var buffer: AVAudioPCMBuffer?
    }

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var attached = false
    private var token = 0
    private var resume: (@MainActor () -> Void)?

    func play(outgoing: URL, incoming: URL, plan: TransitionPlan, player: Player) {
        stop()
        token += 1
        let current = token
        message = nil
        isPreparing = true
        if player.isPlaying {
            player.pause()
            resume = { [weak player] in
                guard let player, !player.isPlaying else { return }
                player.toggle()
            }
        }
        Task {
            let rendered = await Task.detached(priority: .userInitiated) {
                Rendered(buffer: TransitionMixBuilder.preview(outgoing: outgoing, incoming: incoming, plan: plan, lead: 4, tail: 4))
            }.value
            guard current == token else { return }
            isPreparing = false
            guard let buffer = rendered.buffer else {
                message = String(localized: "These two files can't be mixed: they use different sample rates or channel layouts, or one is too short.")
                finish(current)
                return
            }
            start(buffer, token: current)
        }
    }

    private func start(_ buffer: AVAudioPCMBuffer, token current: Int) {
        if !attached {
            engine.attach(node)
            attached = true
        }
        engine.disconnectNodeOutput(node)
        engine.connect(node, to: engine.mainMixerNode, format: buffer.format)
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
        } catch {
            message = String(localized: "The preview couldn't start: \(error.localizedDescription)")
            finish(current)
            return
        }
        node.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in self?.finish(current) }
        }
        node.play()
        isPlaying = true
    }

    func stop() {
        guard isPlaying || isPreparing || resume != nil else { return }
        finish(token)
    }

    private func finish(_ finished: Int) {
        guard finished == token else { return }
        token += 1
        if attached { node.stop() }
        if engine.isRunning { engine.stop() }
        isPlaying = false
        isPreparing = false
        let resume = self.resume
        self.resume = nil
        resume?()
    }
}
