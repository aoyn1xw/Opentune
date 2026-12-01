import AVFoundation
import OpenTuneCore
import UIKit

@MainActor
enum AudioBootstrap {
    private static var started = false
    private static var observers: [NSObjectProtocol] = []
    private static var lastRouteKey: String?

    static func start(library: Library, player: Player) {
        guard !started else { return }
        started = true
        GlobalCacheManager.shared.register(AudioAnalysisStore.shared)
        AudioAnalysisCoordinator.shared.onResult = { [weak player] analysis in
            player?.audioAnalysisDidFinish(analysis)
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak player] _ in
            MainActor.assumeIsolated {
                guard let player else { return }
                Task { await applyRouteProfile(to: player) }
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .openTuneMemoryPressure, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { AudioAnalysisCoordinator.shared.purgeMemory() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in
            Task { await AudioAnalysisStore.shared.flush() }
        })
        Task(priority: .utility) { [weak player] in
            try? await Task.sleep(for: .seconds(2))
            await TransitionStore.shared.loadIfNeeded()
            guard let player else { return }
            player.transitionLibraryDidChange()
            await applyRouteProfile(to: player)
        }
    }

    static func applyRouteProfile(to player: Player) async {
        await AudioProfileStore.shared.loadIfNeeded()
        guard let route = AudioOutputRoute.current, route.key != lastRouteKey else { return }
        lastRouteKey = route.key
        guard let profile = AudioProfileStore.shared.library.profile(forRoute: route.key) else { return }
        player.applySavedEffectsProfile(profile)
    }
}
