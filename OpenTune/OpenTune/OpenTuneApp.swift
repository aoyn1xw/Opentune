import CoreSpotlight
import OpenTuneCore
import SwiftUI
import UIKit

@main
struct OpenTuneApp: App {
    @StateObject private var library: Library
    @StateObject private var player: Player

    init() {
        let library = Library()
        let player = Player(library: library)
        _library = StateObject(wrappedValue: library)
        _player = StateObject(wrappedValue: player)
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
                .tint(Theme.accent)
                .onOpenURL { url in
                    AppPlaybackBridge.shared.handle(url: url)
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
