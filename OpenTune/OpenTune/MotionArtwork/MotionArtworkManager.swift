import AVFoundation
import MediaPlayer
import OpenTuneCore
import SwiftUI
import UIKit

@MainActor
final class MotionArtworkPlayback {
    let assetID: String
    let player: AVQueuePlayer
    private let looper: AVPlayerLooper

    init(asset: MotionArtworkAsset, pixelSide: Int) {
        assetID = asset.id
        let item = AVPlayerItem(asset: AVURLAsset(url: asset.videoURL))
        item.preferredMaximumResolution = CGSize(width: pixelSide, height: pixelSide)
        item.preferredForwardBufferDuration = 1
        let player = AVQueuePlayer()
        player.isMuted = true
        player.volume = 0
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.automaticallyWaitsToMinimizeStalling = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        self.player = player
        looper = AVPlayerLooper(player: player, templateItem: item)
    }

    func setPlaying(_ playing: Bool) {
        if playing {
            player.play()
        } else {
            player.pause()
        }
    }

    func tearDown() {
        player.pause()
        looper.disableLooping()
        player.removeAllItems()
    }
}

struct MotionArtworkSystemConditions: Equatable {
    var lowPowerMode: Bool
    var thermalStateRaw: Int
    var videoAutoplayEnabled: Bool

    @MainActor static var current: MotionArtworkSystemConditions {
        MotionArtworkSystemConditions(
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            thermalStateRaw: ProcessInfo.processInfo.thermalState.rawValue,
            videoAutoplayEnabled: UIAccessibility.isVideoAutoplayEnabled
        )
    }
}

@MainActor
final class MotionArtworkManager: ObservableObject {
    static let shared = MotionArtworkManager()

    @Published private(set) var revision = 0
    @Published private(set) var activePresenter: UUID?
    @Published private(set) var conditions = MotionArtworkSystemConditions.current
    @Published private(set) var memoryPressured = false

    private enum Resolution {
        case found(MotionArtworkAsset)
        case missing
    }

    private let providers: [any MotionArtworkProvider] = [MotionArtworkUserStore.shared, MotionArtworkEmbeddedProvider()]
    private var presenters: [UUID] = []
    private var resolved: [String: Resolution] = [:]
    private var inFlight: [String: Task<MotionArtworkAsset?, Never>] = [:]
    private var playbacks: [String: (playback: MotionArtworkPlayback, owners: Set<UUID>)] = [:]
    private var nowPlayingSong: Song?
    private var nowPlayingResolving: [String: Int] = [:]
    private var nowPlayingArtwork: (id: String, artwork: MPMediaItemAnimatedArtwork)?
    private var observers: [NSObjectProtocol] = []
    private var pressureTask: Task<Void, Never>?

    var preference: MotionArtworkPreference {
        MotionArtworkPreference(stored: UserDefaults.standard.string(forKey: MotionArtworkPreference.storageKey))
    }

    private init() {
        GlobalCacheManager.shared.register(MotionArtworkCache.shared)
        let center = NotificationCenter.default
        let systemChanges: [Notification.Name] = [
            .NSProcessInfoPowerStateDidChange,
            ProcessInfo.thermalStateDidChangeNotification,
            UIAccessibility.videoAutoplayStatusDidChangeNotification
        ]
        for name in systemChanges {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.systemConditionsChanged() }
            })
        }
        observers.append(center.addObserver(forName: .openTuneMemoryPressure, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleMemoryPressure() }
        })
        observers.append(center.addObserver(forName: .motionArtworkCacheCleared, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.assetsChanged() }
        })
    }

    func asset(for request: MotionArtworkRequest) async -> MotionArtworkAsset? {
        let preference = preference
        guard preference.isEnabled, !request.keys.isEmpty || request.localFileName != nil else { return nil }
        let id = request.id
        switch resolved[id] {
        case .found(let asset): return asset
        case .missing: return nil
        case nil: break
        }
        let generation = revision
        if let running = inFlight[id] {
            let asset = await running.value
            return generation == revision ? asset : nil
        }
        let providers = providers
        let task = Task<MotionArtworkAsset?, Never> {
            let network = await NetworkMonitor.shared.status
            for provider in providers
            where MotionArtworkPolicy.canDiscover(preference: preference, requiresNetwork: provider.requiresNetwork, network: network) {
                if let asset = await provider.asset(for: request) { return asset }
            }
            return nil
        }
        inFlight[id] = task
        let asset = await task.value
        guard generation == revision else { return nil }
        inFlight[id] = nil
        if resolved.count >= 128 { resolved.removeAll(keepingCapacity: true) }
        resolved[id] = asset.map(Resolution.found) ?? .missing
        return asset
    }

    func hasUserArtwork(keys: [String]) async -> Bool {
        await MotionArtworkUserStore.shared.hasArtwork(keys: keys)
    }

    func addUserArtwork(from source: URL, keys: [String], title: String) async throws {
        let rendition = try await BackgroundWorkCoordinator.shared.run(lane: .artwork, priority: .userRequested) {
            try await MotionArtworkProcessor.makeRendition(from: source)
        }
        if Task.isCancelled {
            rendition.discard()
            throw CancellationError()
        }
        try await MotionArtworkUserStore.shared.install(rendition, keys: keys, title: title)
        assetsChanged()
    }

    func removeUserArtwork(keys: [String]) async throws {
        guard try await MotionArtworkUserStore.shared.remove(keys: keys) else { return }
        assetsChanged()
    }

    func preferenceChanged() {
        assetsChanged()
    }

    func presenterAppeared(_ id: UUID) {
        presenters.removeAll { $0 == id }
        presenters.append(id)
        activePresenter = id
    }

    func presenterDisappeared(_ id: UUID) {
        presenters.removeAll { $0 == id }
        releasePlayback(owner: id)
        if activePresenter != presenters.last { activePresenter = presenters.last }
    }

    func acquirePlayback(for asset: MotionArtworkAsset, owner: UUID, pixelSide: Int) -> MotionArtworkPlayback {
        releasePlayback(owner: owner, except: asset.id)
        if var entry = playbacks[asset.id] {
            entry.owners.insert(owner)
            playbacks[asset.id] = entry
            return entry.playback
        }
        let playback = MotionArtworkPlayback(asset: asset, pixelSide: min(pixelSide, MotionArtworkPolicy.maximumRenderSide))
        playbacks[asset.id] = (playback, [owner])
        return playback
    }

    func releasePlayback(owner: UUID, except keep: String? = nil) {
        for (id, entry) in playbacks where id != keep && entry.owners.contains(owner) {
            var next = entry
            next.owners.remove(owner)
            if next.owners.isEmpty {
                entry.playback.tearDown()
                playbacks[id] = nil
            } else {
                playbacks[id] = next
            }
        }
    }

    func nowPlayingAnimatedArtworkInfo(for song: Song) -> [String: Any] {
        nowPlayingSong = song
        let key = MPNowPlayingInfoProperty1x1AnimatedArtwork
        guard preference.isEnabled, MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys.contains(key) else { return [:] }
        let request = MotionArtworkRequest(song: song)
        switch resolved[request.id] {
        case .found(let asset):
            guard let artwork = animatedArtwork(for: asset) else { return [:] }
            return [key: artwork]
        case .missing:
            return [:]
        case nil:
            resolveForNowPlaying(song, request)
            return [:]
        }
    }

    private func resolveForNowPlaying(_ song: Song, _ request: MotionArtworkRequest) {
        let generation = revision
        guard nowPlayingResolving[request.id] != generation else { return }
        nowPlayingResolving[request.id] = generation
        Task {
            let asset = await asset(for: request)
            guard generation == revision else { return }
            nowPlayingResolving[request.id] = nil
            guard let asset, nowPlayingSong?.videoId == song.videoId, let artwork = animatedArtwork(for: asset),
                  var info = MPNowPlayingInfoCenter.default().nowPlayingInfo,
                  info[MPMediaItemPropertyTitle] as? String == song.title else { return }
            info[MPNowPlayingInfoProperty1x1AnimatedArtwork] = artwork
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }

    private func animatedArtwork(for asset: MotionArtworkAsset) -> MPMediaItemAnimatedArtwork? {
        guard let preview = asset.previewURL else { return nil }
        if let cached = nowPlayingArtwork, cached.id == asset.artworkID { return cached.artwork }
        let artwork = Self.makeAnimatedArtwork(id: asset.artworkID, video: asset.videoURL, preview: preview)
        nowPlayingArtwork = (asset.artworkID, artwork)
        if asset.source == .embedded {
            let pinned: Set<String> = [asset.id]
            Task { await MotionArtworkCache.shared.setPinned(pinned) }
        }
        return artwork
    }

    private nonisolated static func makeAnimatedArtwork(id: String, video: URL, preview: URL) -> MPMediaItemAnimatedArtwork {
        MPMediaItemAnimatedArtwork(
            artworkID: id,
            previewImageRequestHandler: { size in
                guard let image = UIImage(contentsOfFile: preview.path) else { return nil }
                let side = min(size.width, size.height)
                guard side > 0, side < image.size.width * image.scale else { return image }
                return await image.byPreparingThumbnail(ofSize: CGSize(width: side, height: side)) ?? image
            },
            videoAssetFileURLRequestHandler: { _ in
                FileManager.default.fileExists(atPath: video.path) ? video : nil
            }
        )
    }

    private func assetsChanged() {
        inFlight.values.forEach { $0.cancel() }
        inFlight.removeAll()
        nowPlayingResolving.removeAll()
        resolved.removeAll()
        nowPlayingArtwork = nil
        revision &+= 1
        refreshNowPlaying()
    }

    private func refreshNowPlaying() {
        guard let song = nowPlayingSong, var info = MPNowPlayingInfoCenter.default().nowPlayingInfo,
              info[MPMediaItemPropertyTitle] as? String == song.title else { return }
        if info.removeValue(forKey: MPNowPlayingInfoProperty1x1AnimatedArtwork) != nil {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
        _ = nowPlayingAnimatedArtworkInfo(for: song)
    }

    private func systemConditionsChanged() {
        let next = MotionArtworkSystemConditions.current
        guard next != conditions else { return }
        conditions = next
        assetsChanged()
    }

    private func handleMemoryPressure() {
        playbacks.values.forEach { $0.playback.tearDown() }
        playbacks.removeAll()
        memoryPressured = true
        pressureTask?.cancel()
        pressureTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.memoryPressured = false
        }
    }
}
