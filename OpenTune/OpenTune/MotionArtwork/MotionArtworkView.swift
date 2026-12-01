import AVFoundation
import OpenTuneCore
import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var motionArtworkCovered = false
}

extension View {
    func motionArtworkCovered(_ covered: Bool) -> some View {
        environment(\.motionArtworkCovered, covered)
    }
}

struct MotionArtworkView: View {
    private let request: MotionArtworkRequest?
    private let staticURL: String?
    private let size: Int
    private let corner: CGFloat

    @ObservedObject private var manager = MotionArtworkManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.motionArtworkCovered) private var covered
    @AppStorage(MotionArtworkPreference.storageKey) private var storedPreference = MotionArtworkPreference.standard.rawValue
    @State private var presenter = UUID()
    @State private var asset: MotionArtworkAsset?
    @State private var playback: MotionArtworkPlayback?
    @State private var holdsPlayback = false
    @State private var isVisible = false
    @State private var isReady = false

    init(song: Song?, staticURL: String?, size: Int = Art.player, corner: CGFloat = AppRadius.xl) {
        request = song.map(MotionArtworkRequest.init(song:))
        self.staticURL = staticURL
        self.size = size
        self.corner = corner
    }

    init(albumKeys: [String], staticURL: String?, size: Int = Art.header, corner: CGFloat = AppRadius.lg) {
        request = albumKeys.isEmpty ? nil : MotionArtworkRequest(albumKeys: albumKeys)
        self.staticURL = staticURL
        self.size = size
        self.corner = corner
    }

    private enum Phase: Hashable {
        case idle
        case paused(String)
        case playing(String)
    }

    private struct ResolveID: Hashable {
        let request: String?
        let revision: Int
        let enabled: Bool
    }

    private var preference: MotionArtworkPreference { MotionArtworkPreference(stored: storedPreference) }

    private var phase: Phase {
        guard let asset else { return .idle }
        let reason = MotionArtworkPolicy.pauseReason(MotionArtworkEnvironment(
            preference: preference,
            reduceMotion: reduceMotion,
            videoAutoplayEnabled: manager.conditions.videoAutoplayEnabled,
            lowPowerMode: manager.conditions.lowPowerMode,
            thermalStateRaw: manager.conditions.thermalStateRaw,
            memoryPressured: manager.memoryPressured,
            isVisible: isVisible && scenePhase != .background,
            isCovered: covered || manager.activePresenter != presenter,
            isSceneActive: scenePhase == .active
        ))
        if reason == nil { return .playing(asset.id) }
        return MotionArtworkPolicy.keepsPlayerWhilePaused(reason) ? .paused(asset.id) : .idle
    }

    var body: some View {
        ZStack {
            Artwork(url: staticURL, size: size, corner: corner)
            if let playback {
                MotionArtworkLayerView(player: playback.player) { ready in
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { isReady = ready }
                }
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                .opacity(isReady ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .onAppear {
            isVisible = true
            manager.presenterAppeared(presenter)
        }
        .onDisappear {
            isVisible = false
            manager.presenterDisappeared(presenter)
            holdsPlayback = false
            playback = nil
            isReady = false
        }
        .task(id: ResolveID(request: request?.id, revision: manager.revision, enabled: preference.isEnabled)) {
            guard let request, preference.isEnabled else {
                asset = nil
                return
            }
            let resolved = await manager.asset(for: request)
            guard !Task.isCancelled else { return }
            asset = resolved
        }
        .onChange(of: request?.id) {
            asset = nil
        }
        .onChange(of: phase, initial: true) { _, next in
            apply(next)
        }
    }

    private func apply(_ phase: Phase) {
        switch phase {
        case .idle:
            guard holdsPlayback else { return }
            holdsPlayback = false
            manager.releasePlayback(owner: presenter)
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                isReady = false
            } completion: {
                if !holdsPlayback { playback = nil }
            }
        case .paused, .playing:
            guard let asset else { return }
            if !holdsPlayback || playback?.assetID != asset.id {
                let next = manager.acquirePlayback(for: asset, owner: presenter, pixelSide: size)
                if next !== playback {
                    isReady = false
                    playback = next
                }
                holdsPlayback = true
            }
            if case .playing = phase {
                playback?.setPlaying(true)
            } else {
                playback?.setPlaying(false)
            }
        }
    }
}

private struct MotionArtworkLayerView: UIViewRepresentable {
    let player: AVPlayer
    let onReady: @MainActor (Bool) -> Void

    func makeUIView(context: Context) -> MotionArtworkPlayerUIView {
        MotionArtworkPlayerUIView()
    }

    func updateUIView(_ view: MotionArtworkPlayerUIView, context: Context) {
        view.onReady = onReady
        view.attach(player)
    }

    static func dismantleUIView(_ view: MotionArtworkPlayerUIView, coordinator: ()) {
        view.detach()
    }
}

private final class MotionArtworkPlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var onReady: (@MainActor (Bool) -> Void)?
    private var observation: NSKeyValueObservation?

    private var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        playerLayer?.videoGravity = .resizeAspectFill
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func attach(_ player: AVPlayer) {
        guard let playerLayer, playerLayer.player !== player else { return }
        observation?.invalidate()
        playerLayer.player = player
        observation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { @Sendable [weak self] layer, _ in
            let ready = layer.isReadyForDisplay
            Task { @MainActor in self?.onReady?(ready) }
        }
    }

    func detach() {
        observation?.invalidate()
        observation = nil
        playerLayer?.player = nil
        onReady = nil
    }
}
