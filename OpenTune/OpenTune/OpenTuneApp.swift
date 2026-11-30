import CoreSpotlight
import OpenShare
import OpenTuneCore
import SwiftUI
import UIKit

@main
struct OpenTuneApp: App {
    @StateObject private var library: Library
    @StateObject private var player: Player
    @StateObject private var transfer: MusicTransferService
    @StateObject private var openShare: OpenShareCenter
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let library = Library()
        let player = Player(library: library)
        _library = StateObject(wrappedValue: library)
        _player = StateObject(wrappedValue: player)
        _transfer = StateObject(wrappedValue: MusicTransferService(library: library))
        _openShare = StateObject(wrappedValue: OpenShareCenter(library: library))
        AppPlaybackBridge.shared.register(player: player, library: library)
        SpotlightIndexer.shared.indexLibrary(library)
        LiveActivityController.shared.attach(player: player)
        // Settings › General picks the catalogue language and region; the device locale is the default.
        let defaults = UserDefaults.standard
        let lang = defaults.string(forKey: "general.language") ?? Locale.current.language.languageCode?.identifier ?? "en"
        let region = defaults.string(forKey: "general.region") ?? Locale.current.region?.identifier ?? "US"
        Task {
            await Innertube.shared.setLocale(language: lang, region: region)
        }
        // Parsed pages are cheap to fetch again; artwork caches are NSCaches and purge themselves.
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            Task { await MusicRepository.clearCaches() }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .modifier(AppReadability())
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(player.progress)
                .environmentObject(transfer)
                .environmentObject(transfer.spotifyAuth)
                .environmentObject(openShare)
                .tint(Theme.accent)
                .onOpenURL { url in
                    // opentune:// links go to the bridge (which routes opentune://transfer…);
                    // files opened in OpenTune and shared playlist links go to Transfer.
                    if url.scheme?.lowercased() == OpenTuneDeepLink.scheme {
                        AppPlaybackBridge.shared.handle(url: url)
                    } else if OpenShareCenter.handles(url) {
                        openShare.open(file: url)
                    } else {
                        transfer.handleIncoming(url: url)
                    }
                }
                .task { await transfer.launch() }
                .task { await openShare.launch() }
                .onChange(of: scenePhase) { phase in
                    transfer.scenePhaseChanged(phase)
                }
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    SpotlightIndexer.shared.handleUserActivity(activity, player: player, library: library)
                }
                .onContinueUserActivity("com.opentune.ios.playing") { activity in
                    guard let videoId = activity.userInfo?["videoId"] as? String else { return }
                    if player.current?.videoId == videoId {
                        NotificationCenter.default.post(name: .openTuneShowNowPlaying, object: nil)
                        return
                    }
                    if let existing = library.allLibrarySongs.first(where: { $0.videoId == videoId }) {
                        player.play([existing])
                    } else if let title = activity.userInfo?["title"] as? String,
                              let artist = activity.userInfo?["artist"] as? String {
                        player.play([Song(videoId: videoId, title: title, artist: artist)])
                    }
                    NotificationCenter.default.post(name: .openTuneShowNowPlaying, object: nil)
                }
        }
    }
}
