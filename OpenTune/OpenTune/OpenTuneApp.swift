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
    @StateObject private var cacheManager = GlobalCacheManager.shared
    @StateObject private var downloadObserver = DownloadProgressObserver.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        DownloadManager.registerBackgroundTasks()
        MetricKitSubscriber.shared.start()
        UserDefaults.standard.register(defaults: [
            "appearance.colorScheme": "system",
            "appearance.weight": "regular",
        ])
        let library = Library()
        let player = Player(library: library)
        let suggestions = PlaylistSuggestionStore(library: library)
        _library = StateObject(wrappedValue: library)
        _player = StateObject(wrappedValue: player)
        _openShare = StateObject(wrappedValue: OpenShareCenter(library: library))
        _haptics = StateObject(wrappedValue: MusicHapticsManager(player: player, library: library))
        _playlistSuggestions = StateObject(wrappedValue: suggestions)
        GlobalCacheManager.shared.playlistSuggestionStore = suggestions
        registerLyricsBackgroundRefresh(library: library)
        AppPlaybackBridge.shared.register(player: player, library: library)
        IntelligenceBootstrap.start(library: library, player: player)
        AudioBootstrap.start(library: library, player: player)
        ListeningStatisticsManager.shared.start(library: library)
        IntelligentDownloadCoordinator.shared.start(library: library)
        LiveActivityController.shared.attach(player: player)
        let defaults = UserDefaults.standard
        let lang = defaults.string(forKey: "general.language") ?? Locale.current.language.languageCode?.identifier ?? "en"
        let region = defaults.string(forKey: "general.region") ?? Locale.current.region?.identifier ?? "US"
        Task {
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
                .environmentObject(player.status)
                .environment(\.playerHandle, player)
                .environmentObject(playlistSuggestions)
                .environmentObject(openShare)
                .environmentObject(haptics)
                .environmentObject(cacheManager)
                .environmentObject(downloadObserver)
                .modifier(AppAccentTint())
                .onOpenURL { url in
                    if url.scheme?.lowercased() == OpenTuneDeepLink.scheme {
                        AppPlaybackBridge.shared.handle(url: url)
                    } else if url.isFileURL {
                        if openShare.open(file: url) { removeIfInInbox(url) }
                    } else if url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http" {
                        openShare.present(.link(url.absoluteString))
                    }
                }
                .task {
                    await openShare.launch()
                    await PendingTransferPickup.consumeNext(openShare: openShare)
                    cacheManager.scheduleStartupWarmup(library: library, player: player)
                    SpotlightIndexer.shared.indexLibrary(library)
                }
                .task(priority: .utility) {
                    await playlistSuggestions.prewarm()
                    await cacheManager.performMaintenance()
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        Task { await PendingTransferPickup.consumeNext(openShare: openShare) }
                    case .background:
                        player.flushListeningSessionIfIdle()
                        library.flushPersistence()
                        IntelligenceBootstrap.handleAppBackground()
                        ListeningStatisticsManager.shared.flush()
                        IntelligentDownloadCoordinator.shared.handleAppBackground()
                        openShare.scheduleBackgroundSync()
                        DownloadManager.scheduleBackgroundRefresh()
                        scheduleLyricsBackgroundRefresh()
                    default:
                        break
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

private func removeIfInInbox(_ url: URL) {
    guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
    let inbox = documents.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.path
    if url.standardizedFileURL.path.hasPrefix(inbox + "/") { try? FileManager.default.removeItem(at: url) }
}

private final class LyricsBackgroundTaskBox: @unchecked Sendable {
    let task: BGProcessingTask
    init(_ task: BGProcessingTask) { self.task = task }
}

private func registerLyricsBackgroundRefresh(library: Library) {
    #if canImport(BackgroundTasks)
    BGTaskScheduler.shared.register(forTaskWithIdentifier: LyricsTranslationManager.backgroundTaskIdentifier, using: nil) { task in
        guard let processingTask = task as? BGProcessingTask else {
            task.setTaskCompleted(success: false)
            return
        }
        let box = LyricsBackgroundTaskBox(processingTask)
        processingTask.expirationHandler = {
            Task { LyricsTranslationManager.shared.cancelAllTranslations() }
        }
        Task { @MainActor in
            guard !ProcessInfo.processInfo.isLowPowerModeEnabled else {
                box.task.setTaskCompleted(success: true)
                return
            }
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
                if Task.isCancelled { break }
                await manager.requestTranslation(for: song, target: target, priority: priority)
            }
            box.task.setTaskCompleted(success: true)
            scheduleLyricsBackgroundRefresh()
        }
    }
    scheduleLyricsBackgroundRefresh()
    #endif
}

private func scheduleLyricsBackgroundRefresh() {
    #if canImport(BackgroundTasks)
    guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
    let request = BGProcessingTaskRequest(identifier: LyricsTranslationManager.backgroundTaskIdentifier)
    request.requiresNetworkConnectivity = true
    request.requiresExternalPower = false
    request.earliestBeginDate = Date(timeIntervalSinceNow: 1800)
    try? BGTaskScheduler.shared.submit(request)
    #endif
}
