import AppIntents
import Foundation
import OpenTuneCore

extension Notification.Name {
    static let openTuneShowNowPlaying = Notification.Name("com.opentune.ios.showNowPlaying")
    static let openTuneShowLyrics = Notification.Name("com.opentune.ios.showLyrics")
    static let openTuneFocusSearch = Notification.Name("com.opentune.ios.focusSearch")
    static let openTuneOpenPlaylist = Notification.Name("com.opentune.ios.openPlaylist")
}

/// Bridges Siri / Shortcuts AppIntents and UI navigation requests to the live `Player` and `Library`.
@MainActor
final class AppPlaybackBridge {
    static let shared = AppPlaybackBridge()

    private(set) weak var player: Player?
    private(set) weak var library: Library?

    private init() {}

    func register(player: Player, library: Library) {
        self.player = player
        self.library = library
        syncWidgetSnapshot()
    }

    func syncWidgetSnapshot() {
        guard let player, let library else { return }
        let snapshot = WidgetSnapshot(
            nowPlayingTitle: player.current?.title,
            nowPlayingArtist: player.current?.artist,
            isPlaying: player.isPlaying,
            recentSongs: library.recent.prefix(5).map {
                WidgetSongSummary(videoId: $0.videoId, title: $0.title, artist: $0.artist)
            },
            likedCount: library.liked.count,
            totalListeningMinutes: Int(library.listeningStats.totalListeningTimeMs / 60_000),
            dailyMixTitle: library.intelligentMixes.first?.title,
            updatedAt: Date()
        )
        WidgetSnapshot.save(snapshot)
    }

    func togglePlayback() -> Bool {
        guard let player else { return false }
        player.toggle()
        return true
    }

    func pausePlayback() -> Bool {
        guard let player else { return false }
        player.pause()
        return true
    }

    func resumePlayback() -> Bool {
        guard let player else { return false }
        if !player.isPlaying {
            player.toggle()
        }
        return true
    }

    func nextTrack() -> Bool {
        guard let player else { return false }
        player.next()
        return true
    }

    func previousTrack() -> Bool {
        guard let player else { return false }
        player.previous()
        return true
    }

    func playFavorites() -> Bool {
        guard let player, let library, !library.liked.isEmpty else { return false }
        player.play(library.liked)
        return true
    }

    func startShuffle() -> Bool {
        guard let player, let library else { return false }
        if !player.queue.isEmpty {
            if !player.shuffled {
                player.toggleShuffle()
            }
            if !player.isPlaying {
                player.toggle()
            }
            return true
        }
        let pool = library.allLibrarySongs.isEmpty ? library.liked : library.allLibrarySongs
        guard !pool.isEmpty else { return false }
        player.play(pool.shuffled())
        return true
    }

    func setSleepTimer(minutes: Int) -> Bool {
        guard let player else { return false }
        player.sleep(inMinutes: minutes > 0 ? minutes : nil)
        return true
    }

    func openNowPlaying() {
        NotificationCenter.default.post(name: .openTuneShowNowPlaying, object: nil)
    }

    func openLyrics() {
        NotificationCenter.default.post(name: .openTuneShowLyrics, object: nil)
    }
}

// MARK: - App Intents

@available(iOS 16.0, *)
struct PlayPauseIntent: AppIntent {
    static var title: LocalizedStringResource = "Play or Pause"
    static var description = IntentDescription("Toggles music playback in OpenTune.")

    func perform() async throws -> some IntentResult {
        _ = await MainActor.run {
            AppPlaybackBridge.shared.togglePlayback()
        }
        return .result()
    }
}

@available(iOS 16.0, *)
struct PausePlaybackIntent: AppIntent {
    static var title: LocalizedStringResource = "Pause Playback"
    static var description = IntentDescription("Pauses the currently playing track in OpenTune.")

    func perform() async throws -> some IntentResult {
        _ = await MainActor.run {
            AppPlaybackBridge.shared.pausePlayback()
        }
        return .result()
    }
}

@available(iOS 16.0, *)
struct ResumePlaybackIntent: AppIntent {
    static var title: LocalizedStringResource = "Resume Playback"
    static var description = IntentDescription("Resumes playback in OpenTune.")

    func perform() async throws -> some IntentResult {
        _ = await MainActor.run {
            AppPlaybackBridge.shared.resumePlayback()
        }
        return .result()
    }
}

@available(iOS 16.0, *)
struct NextTrackIntent: AppIntent {
    static var title: LocalizedStringResource = "Next Track"
    static var description = IntentDescription("Skips to the next track in the OpenTune queue.")

    func perform() async throws -> some IntentResult {
        _ = await MainActor.run {
            AppPlaybackBridge.shared.nextTrack()
        }
        return .result()
    }
}

@available(iOS 16.0, *)
struct PreviousTrackIntent: AppIntent {
    static var title: LocalizedStringResource = "Previous Track"
    static var description = IntentDescription("Returns to the previous track in OpenTune.")

    func perform() async throws -> some IntentResult {
        _ = await MainActor.run {
            AppPlaybackBridge.shared.previousTrack()
        }
        return .result()
    }
}

@available(iOS 16.0, *)
struct PlayFavoritesIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Favorites"
    static var description = IntentDescription("Plays your liked songs in OpenTune.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let played = await MainActor.run {
            AppPlaybackBridge.shared.playFavorites()
        }
        if played {
            return .result(dialog: "Playing your liked songs in OpenTune.")
        }
        return .result(dialog: "Your liked songs library is empty.")
    }
}

@available(iOS 16.0, *)
struct StartShuffleIntent: AppIntent {
    static var title: LocalizedStringResource = "Shuffle Library"
    static var description = IntentDescription("Shuffles your queue or library in OpenTune.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let started = await MainActor.run {
            AppPlaybackBridge.shared.startShuffle()
        }
        if started {
            return .result(dialog: "Shuffling music in OpenTune.")
        }
        return .result(dialog: "No songs available to shuffle.")
    }
}

@available(iOS 16.0, *)
struct SetSleepTimerIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Sleep Timer"
    static var description = IntentDescription("Sets a sleep timer to pause OpenTune after a number of minutes.")

    @Parameter(title: "Minutes")
    var minutes: Int

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let clamped = max(0, minutes)
        _ = await MainActor.run {
            AppPlaybackBridge.shared.setSleepTimer(minutes: clamped)
        }
        if clamped == 0 {
            return .result(dialog: "Sleep timer turned off.")
        }
        return .result(dialog: "Sleep timer set for \(clamped) minutes.")
    }
}

@available(iOS 16.0, *)
struct OpenNowPlayingIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Now Playing"
    static var description = IntentDescription("Opens the Now Playing screen in OpenTune.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            AppPlaybackBridge.shared.openNowPlaying()
        }
        return .result()
    }
}

@available(iOS 16.0, *)
struct OpenLyricsIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Lyrics"
    static var description = IntentDescription("Opens lyrics for the current track in OpenTune.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            AppPlaybackBridge.shared.openLyrics()
        }
        return .result()
    }
}

// MARK: - App Shortcuts

@available(iOS 16.0, *)
struct OpenTuneShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayPauseIntent(),
            phrases: [
                "Play or pause \(.applicationName)",
                "Toggle playback in \(.applicationName)"
            ],
            shortTitle: "Play or Pause",
            systemImageName: "playpause.fill"
        )
        AppShortcut(
            intent: NextTrackIntent(),
            phrases: [
                "Next track in \(.applicationName)",
                "Skip song in \(.applicationName)"
            ],
            shortTitle: "Next Track",
            systemImageName: "forward.fill"
        )
        AppShortcut(
            intent: PreviousTrackIntent(),
            phrases: [
                "Previous track in \(.applicationName)"
            ],
            shortTitle: "Previous Track",
            systemImageName: "backward.fill"
        )
        AppShortcut(
            intent: PlayFavoritesIntent(),
            phrases: [
                "Play my favorites in \(.applicationName)",
                "Play liked songs in \(.applicationName)"
            ],
            shortTitle: "Play Favorites",
            systemImageName: "heart.fill"
        )
        AppShortcut(
            intent: StartShuffleIntent(),
            phrases: [
                "Shuffle my music in \(.applicationName)",
                "Shuffle library in \(.applicationName)"
            ],
            shortTitle: "Shuffle Music",
            systemImageName: "shuffle"
        )
        AppShortcut(
            intent: SetSleepTimerIntent(),
            phrases: [
                "Set sleep timer in \(.applicationName)"
            ],
            shortTitle: "Sleep Timer",
            systemImageName: "moon.zzz.fill"
        )
        AppShortcut(
            intent: OpenNowPlayingIntent(),
            phrases: [
                "Open now playing in \(.applicationName)"
            ],
            shortTitle: "Now Playing",
            systemImageName: "music.note"
        )
        AppShortcut(
            intent: OpenLyricsIntent(),
            phrases: [
                "Show lyrics in \(.applicationName)",
                "Open lyrics in \(.applicationName)"
            ],
            shortTitle: "Open Lyrics",
            systemImageName: "quote.bubble"
        )
    }
}
