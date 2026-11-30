import AVFoundation
import OpenTuneCore
import SwiftUI

/**
 * A 15-second preview of one song at a time, on its own AVPlayer — never the
 * main player's queue.
 *
 * Starting a preview pauses main playback (remembering whether it was playing)
 * and restores it when the preview ends, is stopped, or hits the 15-second
 * cap. Starting another preview stops the first. A preview plays the song's
 * resolved stream (or the local file for an imported track) from the start;
 * it is a short listen, not a queue. If the stream can't be resolved the song
 * is remembered as unavailable and no preview control is offered for it —
 * until a later resolution succeeds, which clears the flag, so a transient
 * network failure never hides the control for the whole session.
 *
 * There is no separate preview-only audio source in the catalogue: a preview
 * is the same authorized stream the player uses, stopped after 15 seconds.
 */
@MainActor
final class PreviewCoordinator: ObservableObject {
    /** How long a preview runs before it stops itself. */
    static let previewDuration: TimeInterval = 15

    /** The song currently previewing, if any. */
    @Published private(set) var playingId: String?
    /** 0...1 of the preview cap, for the progress indicator. */
    @Published private(set) var progress: Double = 0
    /** Songs whose stream couldn't be resolved; the UI hides their preview control. */
    @Published private(set) var unavailableIds: Set<String> = []

    private var avPlayer: AVPlayer?
    private var timeObserver: Any?
    private var endTask: Task<Void, Never>?
    private var interruptionObserver: NSObjectProtocol?
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var wasPlayingMain = false
    private weak var mainPlayer: Player?
    /** Bumps on every stop: a stream that resolves after a newer preview started is discarded. */
    private var generation = 0

    init() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // An interruption (call, alarm) ends the preview and does NOT
                // resume main playback — the user resumes when they're ready.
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

    /** No preview control for a song whose stream already failed to resolve. */
    func supportsPreview(_ song: Song) -> Bool { !unavailableIds.contains(song.videoId) }

    /**
     * Toggles a preview of [song]: stops it if it's the one playing, else
     * stops any other preview and starts this one. [localURL] is the
     * imported file's URL when the song is a local track; catalogue songs
     * resolve their stream here.
     */
    func preview(_ song: Song, player: Player, localURL: URL? = nil) {
        if playingId == song.videoId {
            stop()
            return
        }
        // Switching previews: stop the player but keep the remembered main
        // playback intent — the new preview pauses main again if needed, and
        // ending it must still resume main.
        stopPreviewOnly()
        mainPlayer = player
        Task {
            await start(song, player: player, localURL: localURL)
        }
    }

    /** Stops the preview and, by default, resumes main playback if it was playing. */
    func stop(restoreMain: Bool = true) {
        stopPreviewOnly()
        let wasPlaying = wasPlayingMain
        wasPlayingMain = false
        if restoreMain, wasPlaying, let mainPlayer, !mainPlayer.isPlaying {
            mainPlayer.toggle()
        }
    }

    /** Stops the preview player without touching main playback state (for switching previews). */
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
                unavailableIds.insert(song.videoId)
                return
            }
        }

        // A newer preview may have started while the stream resolved.
        guard generation == self.generation, !Task.isCancelled else { return }

        // The stream resolved: a previous transient failure for this song no
        // longer applies, so the preview control comes back.
        unavailableIds.remove(song.videoId)

        // Preserve the intent from a preview we just switched away from:
        // main was already paused for it, so isPlaying is false now.
        wasPlayingMain = player.isPlaying || wasPlayingMain
        if player.isPlaying {
            player.pause()
        }

        let asset = AVURLAsset(url: url, options: headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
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
                self?.unavailableIds.insert(song.videoId)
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
