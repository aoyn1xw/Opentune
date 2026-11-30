import CoreSpotlight
import OpenTuneCore
import SwiftUI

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
        Task {
            let lang = Locale.current.language.languageCode?.identifier ?? "en"
            let region = Locale.current.region?.identifier ?? "US"
            await Innertube.shared.setLocale(language: lang, region: region)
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
