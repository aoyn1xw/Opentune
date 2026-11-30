import CoreSpotlight
import OpenShare
import OpenTuneCore
import SwiftUI
import UIKit

@main
struct OpenTuneApp: App {
    @StateObject private var library: Library
    @StateObject private var player: Player
    @StateObject private var openShare: OpenShareCenter
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Background download refresh (S3): register the BGProcessingTask so
        // the download queue can drain on background launch.
        DownloadManager.registerBackgroundTasks()
        // App-wide defaults for appearance preferences. Registered defaults win over the
        // @AppStorage fallback values declared in the views, so every reader — RootView,
        // AppReadability, and the Settings pickers — sees the same default: follow the
        // system appearance, and use the regular font weight instead of medium.
        UserDefaults.standard.register(defaults: [
            "appearance.colorScheme": "system",
            "appearance.weight": "regular",
        ])
        let library = Library()
        let player = Player(library: library)
        _library = StateObject(wrappedValue: library)
        _player = StateObject(wrappedValue: player)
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
                .environmentObject(openShare)
                .tint(Theme.accent)
                .onOpenURL { url in
                    // opentune:// links go to the bridge (which routes opentune://transfer… to OpenShare);
                    // files opened in OpenTune and shared playlist links go to OpenShare.
                    if url.scheme?.lowercased() == OpenTuneDeepLink.scheme {
                        AppPlaybackBridge.shared.handle(url: url)
                    } else if url.isFileURL {
                        openShare.open(file: url)
                        removeIfInInbox(url)
                    } else if url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http" {
                        openShare.present(.link(url.absoluteString))
                    }
                }
                .task {
                    await openShare.launch()
                    await PendingTransferPickup.consumeNext(openShare: openShare)
                }
                .onChange(of: scenePhase) { phase in
                    // Becoming active again: pick up anything the share extension left behind.
                    if phase == .active {
                        Task { await PendingTransferPickup.consumeNext(openShare: openShare) }
                    }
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

/** "Open in OpenTune" copies land in Documents/Inbox; once OpenShare has copied the file they aren't needed. */
private func removeIfInInbox(_ url: URL) {
    guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
    let inbox = documents.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.path
    if url.standardizedFileURL.path.hasPrefix(inbox + "/") { try? FileManager.default.removeItem(at: url) }
}
