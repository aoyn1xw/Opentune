import CoreSpotlight
import OpenShare
import OpenTuneCore
import SwiftUI
import UIKit

#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

@main
struct OpenTuneApp: App {
    @StateObject private var library: Library
    @StateObject private var player: Player
    @StateObject private var openShare: OpenShareCenter
    @StateObject private var haptics: MusicHapticsManager
    @StateObject private var playlistSuggestions: PlaylistSuggestionStore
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
        // Music Haptics (W3b): constructed here with the Player and Library
        // and kept alive for the app's lifetime, as the manager's own docs
        // instruct; Settings reads its published state.
        _haptics = StateObject(wrappedValue: MusicHapticsManager(player: player, library: library))
        // "Add to {playlist}" suggestions: the cache file is read here, so a
        // playlist opened right after launch already has its suggestions.
        _playlistSuggestions = StateObject(wrappedValue: PlaylistSuggestionStore(library: library))
        // Lyrics translation refresh (W2c): register the BGProcessingTask so
        // translations for downloaded and recently played songs can be
        // prepared in the background. The identifier must also be listed in
        // BGTaskSchedulerPermittedIdentifiers in project.yml.
        registerLyricsBackgroundRefresh(library: library)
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
                .environmentObject(player.status)
                .environment(\.playerHandle, player)
                .environmentObject(playlistSuggestions)
                .environmentObject(openShare)
                .environmentObject(haptics)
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
                .task(priority: .utility) {
                    // Generate playlist suggestions in the background at launch.
                    await playlistSuggestions.prewarm()
                }
                .onChange(of: scenePhase) { _, phase in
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

/** A `BGProcessingTask` handed to a `Task`. The task object is only ever touched from the one background task that owns it; the box just carries it across the Sendable boundary. */
private final class LyricsBackgroundTaskBox: @unchecked Sendable {
    let task: BGProcessingTask
    init(_ task: BGProcessingTask) { self.task = task }
}

/**
 * Registers the lyrics-translation background refresh (W2c/W3d), mirroring
 * `DownloadManager.registerBackgroundTasks()`: on a background launch the
 * handler asks the translation manager to prepare translations for the
 * listener's downloaded songs first (their lyrics are already local) and
 * then recent plays, and re-schedules itself. The durable guarantee is
 * still the persisted translation cache plus re-request on lyrics load —
 * the background pass only warms it.
 */
private func registerLyricsBackgroundRefresh(library: Library) {
    #if canImport(BackgroundTasks)
    BGTaskScheduler.shared.register(forTaskWithIdentifier: LyricsTranslationManager.backgroundTaskIdentifier, using: nil) { task in
        guard let processingTask = task as? BGProcessingTask else {
            task.setTaskCompleted(success: false)
            return
        }
        let box = LyricsBackgroundTaskBox(processingTask)
        processingTask.expirationHandler = {
            LyricsTranslationManager.shared.cancelAllTranslations()
        }
        // Library is @MainActor, so the whole pass runs as a @MainActor
        // task: the snapshot reads library state, and the translation
        // manager's enqueue calls are cheap and non-blocking.
        Task { @MainActor in
            var seen: Set<String> = []
            var songs: [(Song, LyricsTranslationPriority)] = []
            for downloaded in library.downloads.prefix(10) {
                seen.insert(downloaded.song.videoId)
                songs.append((downloaded.song, .downloaded))
            }
            for record in library.history.prefix(10) where !seen.contains(record.song.videoId) {
                songs.append((record.song, .recent))
            }
            let manager = LyricsTranslationManager.shared
            let target = manager.effectiveTargetLanguage()
            for (song, priority) in songs {
                await manager.requestTranslation(for: song, target: target, priority: priority)
            }
            box.task.setTaskCompleted(success: true)
            scheduleLyricsBackgroundRefresh()
        }
    }
    scheduleLyricsBackgroundRefresh()
    #endif
}

/** Asks the system to run the lyrics refresh later; best-effort, may be refused. */
private func scheduleLyricsBackgroundRefresh() {
    #if canImport(BackgroundTasks)
    let request = BGProcessingTaskRequest(identifier: LyricsTranslationManager.backgroundTaskIdentifier)
    request.requiresNetworkConnectivity = true
    request.requiresExternalPower = false
    try? BGTaskScheduler.shared.submit(request)
    #endif
}
