import AVFoundation
import OpenTuneCore
import SwiftUI

@MainActor
final class PreviewCoordinator: ObservableObject {
    static let previewDuration: TimeInterval = 15
    private static let maxUnavailableCount = 256

    @Published private(set) var playingId: String?
    @Published private(set) var progress: Double = 0
    @Published private(set) var unavailableIds: Set<String> = []

    private var avPlayer: AVPlayer?
    private var timeObserver: Any?
    private var endTask: Task<Void, Never>?
    private var interruptionObserver: NSObjectProtocol?
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var wasPlayingMain = false
    private weak var mainPlayer: Player?
    private var generation = 0

    init() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.stop(restoreMain: false)
            }
        }
    }

    isolated deinit {
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
    }

    func isPreviewing(_ song: Song) -> Bool { playingId == song.videoId }

    func supportsPreview(_ song: Song) -> Bool { !unavailableIds.contains(song.videoId) }

    func preview(_ song: Song, player: Player, localURL: URL? = nil) {
        if playingId == song.videoId {
            stop()
            return
        }
        let hadActivePreview = playingId != nil
        stopPreviewOnly()
        mainPlayer = player
        if !hadActivePreview {
            wasPlayingMain = player.isPlaying
        }
        Task {
            await start(song, player: player, localURL: localURL)
        }
    }

    func stop(restoreMain: Bool = true) {
        stopPreviewOnly()
        let shouldRestore = restoreMain && wasPlayingMain
        wasPlayingMain = false
        if shouldRestore, let mainPlayer, !mainPlayer.isPlaying {
            mainPlayer.toggle()
        }
    }

    private func stopPreviewOnly() {
        generation += 1
        endTask?.cancel()
        endTask = nil
        if let avPlayer, let timeObserver {
            avPlayer.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        endObserver = nil
        failureObserver = nil
        avPlayer?.pause()
        avPlayer = nil
        playingId = nil
        progress = 0
    }

    private func markUnavailable(_ videoId: String) {
        if unavailableIds.count >= Self.maxUnavailableCount, let first = unavailableIds.first {
            unavailableIds.remove(first)
        }
        unavailableIds.insert(videoId)
    }

    private func start(_ song: Song, player: Player, localURL: URL?) async {
        let generation = self.generation
        let url: URL
        var headers: [String: String] = [:]
        if let localURL {
            url = localURL
        } else {
            do {
                let stream = try await Innertube.shared.stream(song.videoId)
                url = stream.url
                headers = stream.headers
            } catch {
                guard generation == self.generation else { return }
                markUnavailable(song.videoId)
                wasPlayingMain = false
                return
            }
        }

        guard generation == self.generation, !Task.isCancelled else { return }

        unavailableIds.remove(song.videoId)

        if player.isPlaying {
            wasPlayingMain = true
            player.pause()
        }

        let asset = AVURLAsset(url: url, options: headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 4
        let avPlayer = AVPlayer(playerItem: item)
        self.avPlayer = avPlayer

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.stop() }
        }
        failureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.markUnavailable(song.videoId)
                self?.stop()
            }
        }
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in
                self?.progress = min(1, time.seconds / Self.previewDuration)
            }
        }

        playingId = song.videoId
        progress = 0
        avPlayer.play()

        endTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(Self.previewDuration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            stop()
        }
    }
}
