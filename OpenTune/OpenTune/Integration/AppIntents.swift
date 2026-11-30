import AppIntents
import Combine
import Foundation
import OpenTuneCore

extension Notification.Name {
    static let openTuneShowNowPlaying = Notification.Name("com.opentune.ios.showNowPlaying")
    static let openTuneShowLyrics = Notification.Name("com.opentune.ios.showLyrics")
    /// userInfo may carry `"query": String` to prefill the search field.
    static let openTuneFocusSearch = Notification.Name("com.opentune.ios.focusSearch")
    /// userInfo carries `"playlistId": String`.
    static let openTuneOpenPlaylist = Notification.Name("com.opentune.ios.openPlaylist")
    /** Opens the OpenShare transfer interface; `userInfo["destination"]` is a `TransferDestination` raw value, kept for older links — every destination opens OpenShare. */
    static let openTuneOpenTransfer = Notification.Name("com.opentune.ios.openTransfer")
}

/// Bridges Siri / Shortcuts AppIntents, widget buttons, deep links and UI navigation requests
/// to the live `Player` and `Library`.
@MainActor
final class AppPlaybackBridge: PlaybackControlling {
    static let shared = AppPlaybackBridge()

    private(set) weak var player: Player?
    private(set) weak var library: Library?
    private var cancellables: Set<AnyCancellable> = []

    private init() {}

    func register(player: Player, library: Library) {
        self.player = player
        self.library = library
        PlaybackControlRegistry.controller = self
        WidgetSnapshotPublisher.shared.attach(player: player, library: library)

        // Keep Siri's playlist parameter vocabulary in sync with the real library.
        cancellables.removeAll()
        library.$playlists
            .map { $0.map { "\($0.id)|\($0.name)" } }
            .removeDuplicates()
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { _ in
                if #available(iOS 16.0, *) {
                    OpenTuneShortcuts.updateAppShortcutParameters()
                }
            }
            .store(in: &cancellables)
    }

    /// Called by `Player` and `Library` on meaningful changes; writes are debounced.
    func syncWidgetSnapshot() {
        WidgetSnapshotPublisher.shared.scheduleUpdate()
    }

    // MARK: PlaybackControlling

    func togglePlayback() -> Bool {
        guard let player, player.current != nil else { return false }
        player.toggle()
        return true
    }

    func pausePlayback() -> Bool {
        guard let player else { return false }
        player.pause()
        return true
    }

    func resumePlayback() -> Bool {
        guard let player, player.current != nil else { return false }
        if !player.isPlaying {
            player.toggle()
        }
        return true
    }

    func nextTrack() -> Bool {
        guard let player, player.current != nil else { return false }
        player.next()
        return true
    }

    func previousTrack() -> Bool {
        guard let player, player.current != nil else { return false }
        player.previous()
        return true
    }

    // MARK: Library playback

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

    func playPlaylist(id: String, shuffle: Bool = false) -> Bool {
        guard let player, let playlist = library?.playlist(id), !playlist.songs.isEmpty else { return false }
        player.play(shuffle ? playlist.songs.shuffled() : playlist.songs)
        return true
    }

    /// Plays one of the intelligent mixes the library computed from listening history.
    func playMix(id: String) -> Bool {
        guard let player, let mix = library?.intelligentMixes.first(where: { $0.id == id }), !mix.songs.isEmpty else {
            return false
        }
        player.play(mix.songs)
        return true
    }

    /// Plays a single song; `Player` follows a lone song with YouTube Music radio.
    func playSong(videoId: String, fallbackTitle: String? = nil, fallbackArtist: String? = nil) -> Bool {
        guard let player else { return false }
        if player.current?.videoId == videoId {
            if !player.isPlaying { player.toggle() }
            return true
        }
        if let song = findSong(videoId: videoId) {
            player.play([song])
            return true
        }
        if let fallbackTitle, let fallbackArtist, !videoId.isEmpty {
            player.play([Song(videoId: videoId, title: fallbackTitle, artist: fallbackArtist)])
            return true
        }
        return false
    }

    /// Replaces what's coming up after the current song with YouTube Music radio for it.
    func startRadioFromCurrent() async -> Bool {
        guard let player, let seed = player.current else { return false }
        guard let more = try? await MusicRepository.radio(after: seed) else { return false }
        guard player.current?.videoId == seed.videoId else { return false }
        let fresh = more.filter { $0.videoId != seed.videoId }
        guard !fresh.isEmpty else { return false }
        guard player.replaceUpcomingWithRadio(fresh) > 0 else { return false }
        if !player.isPlaying { player.toggle() }
        return true
    }

    func setSleepTimer(minutes: Int) -> Bool {
        guard let player else { return false }
        player.sleep(inMinutes: minutes > 0 ? minutes : nil)
        return true
    }

    // MARK: Lookup

    /// Every song the app knows locally: library, history, computed mixes and collections.
    var knownSongs: [Song] {
        guard let library else { return [] }
        var seen = Set<String>()
        var result: [Song] = []
        let sources: [[Song]] = [library.allLibrarySongs, library.recent]
            + library.intelligentMixes.map(\.songs)
            + library.automaticCollections.map(\.songs)
        for songs in sources {
            for song in songs where seen.insert(song.videoId).inserted {
                result.append(song)
            }
        }
        return result
    }

    func findSong(videoId: String) -> Song? {
        knownSongs.first { $0.videoId == videoId }
    }

    // MARK: Navigation

    func openNowPlaying() {
        NotificationCenter.default.post(name: .openTuneShowNowPlaying, object: nil)
    }

    func openLyrics() {
        NotificationCenter.default.post(name: .openTuneShowLyrics, object: nil)
    }

    func openSearch(query: String?) {
        var info: [String: Any] = [:]
        if let query, !query.isEmpty { info["query"] = query }
        NotificationCenter.default.post(name: .openTuneFocusSearch, object: nil, userInfo: info.isEmpty ? nil : info)
    }

    func openPlaylist(id: String) {
        NotificationCenter.default.post(name: .openTuneOpenPlaylist, object: nil, userInfo: ["playlistId": id])
    }

    // MARK: Deep links

    /// Routes an `opentune://` URL. Returns false for URLs it doesn't understand.
    @discardableResult
    func handle(url: URL) -> Bool {
        guard let link = OpenTuneDeepLink(url: url) else { return false }
        switch link {
        case .nowPlaying:
            openNowPlaying()
        case .lyrics:
            openLyrics()
        case .library:
            break // Opening the app is the whole action.
        case .search(let query):
            openSearch(query: query)
        case .playlist(let id):
            if playPlaylist(id: id) {
                openNowPlaying()
            } else {
                openPlaylist(id: id)
            }
        case .mix(let id):
            if playMix(id: id) { openNowPlaying() }
        case .play(let videoId, let title, let artist):
            if playSong(videoId: videoId, fallbackTitle: title, fallbackArtist: artist) { openNowPlaying() }
        case .transfer(let destination):
            NotificationCenter.default.post(
                name: .openTuneOpenTransfer, object: nil, userInfo: ["destination": destination.rawValue]
            )
        }
        return true
    }
}

// MARK: - Entities

@available(iOS 16.0, *)
struct PlaylistEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
    static let defaultQuery = PlaylistEntityQuery()

    let id: String
    let name: String
    let trackCount: Int

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: "\(trackCount) \(trackCount == 1 ? "song" : "songs")"
        )
    }

    init(_ playlist: LocalPlaylist) {
        id = playlist.id
        name = playlist.name
        trackCount = playlist.songs.count
    }
}

@available(iOS 16.0, *)
struct PlaylistEntityQuery: EntityStringQuery {
    @MainActor
    private var playlists: [LocalPlaylist] { AppPlaybackBridge.shared.library?.playlists ?? [] }

    @MainActor
    func entities(for identifiers: [String]) async throws -> [PlaylistEntity] {
        let wanted = Set(identifiers)
        return playlists.filter { wanted.contains($0.id) }.map(PlaylistEntity.init)
    }

    @MainActor
    func entities(matching string: String) async throws -> [PlaylistEntity] {
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return playlists.map(PlaylistEntity.init) }
        return playlists
            .filter { $0.name.localizedCaseInsensitiveContains(needle) }
            .map(PlaylistEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [PlaylistEntity] {
        playlists.map(PlaylistEntity.init)
    }
}

@available(iOS 16.0, *)
struct SongEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Song"
    static let defaultQuery = SongEntityQuery()

    let id: String
    let title: String
    let artist: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(artist)")
    }

    init(_ song: Song) {
        id = song.videoId
        title = song.title
        artist = song.artist
    }
}

@available(iOS 16.0, *)
struct SongEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [SongEntity] {
        let wanted = Set(identifiers)
        return AppPlaybackBridge.shared.knownSongs.filter { wanted.contains($0.videoId) }.map(SongEntity.init)
    }

    @MainActor
    func entities(matching string: String) async throws -> [SongEntity] {
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let songs = AppPlaybackBridge.shared.library?.allLibrarySongs ?? []
        guard !needle.isEmpty else { return Array(songs.prefix(50)).map(SongEntity.init) }
        return songs
            .filter {
                $0.title.localizedCaseInsensitiveContains(needle)
                    || $0.artist.localizedCaseInsensitiveContains(needle)
                    || ($0.albumName?.localizedCaseInsensitiveContains(needle) ?? false)
            }
            .prefix(50)
            .map(SongEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [SongEntity] {
        guard let library = AppPlaybackBridge.shared.library else { return [] }
        var seen = Set<String>()
        return (library.recent + library.liked)
            .filter { seen.insert($0.videoId).inserted }
            .prefix(30)
            .map(SongEntity.init)
    }
}

// MARK: - App Intents (app-only; playback controls live in Shared/PlaybackControlIntents.swift)

@available(iOS 16.0, *)
struct PlayFavoritesIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Favorites"
    static let description = IntentDescription("Plays your liked songs in OpenTune.")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if AppPlaybackBridge.shared.playFavorites() {
            return .result(dialog: "Playing your liked songs in OpenTune.")
        }
        return .result(dialog: "Your liked songs library is empty.")
    }
}

@available(iOS 16.0, *)
struct StartShuffleIntent: AppIntent {
    static let title: LocalizedStringResource = "Shuffle Library"
    static let description = IntentDescription("Shuffles your queue or library in OpenTune.")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if AppPlaybackBridge.shared.startShuffle() {
            return .result(dialog: "Shuffling music in OpenTune.")
        }
        return .result(dialog: "No songs available to shuffle.")
    }
}

@available(iOS 16.0, *)
struct PlayPlaylistIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Playlist"
    static let description = IntentDescription("Plays one of your OpenTune playlists.")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Playlist")
    var playlist: PlaylistEntity

    @Parameter(title: "Shuffle", default: false)
    var shuffle: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$playlist)") {
            \.$shuffle
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if AppPlaybackBridge.shared.playPlaylist(id: playlist.id, shuffle: shuffle) {
            return .result(dialog: "Playing \(playlist.name).")
        }
        return .result(dialog: "\(playlist.name) has no songs to play.")
    }
}

@available(iOS 16.0, *)
struct PlaySongIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Song"
    static let description = IntentDescription("Plays a song from your OpenTune library, followed by its radio.")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Song")
    var song: SongEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$song)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if AppPlaybackBridge.shared.playSong(videoId: song.id, fallbackTitle: song.title, fallbackArtist: song.artist) {
            return .result(dialog: "Playing \(song.title) by \(song.artist).")
        }
        return .result(dialog: "OpenTune couldn't play that song.")
    }
}

@available(iOS 16.0, *)
struct StartRadioIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Radio"
    static let description = IntentDescription(
        "Starts a radio station from a song, or from the song playing now when none is chosen."
    )
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Song")
    var song: SongEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Start radio from \(\.$song)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let bridge = AppPlaybackBridge.shared
        if let song {
            // A lone song is followed by YouTube Music radio for it.
            if bridge.playSong(videoId: song.id, fallbackTitle: song.title, fallbackArtist: song.artist) {
                return .result(dialog: "Starting radio from \(song.title).")
            }
            return .result(dialog: "OpenTune couldn't start that radio.")
        }
        guard let current = bridge.player?.current else {
            return .result(dialog: "Nothing is playing. Pick a song to start a radio.")
        }
        if await bridge.startRadioFromCurrent() {
            return .result(dialog: "Radio from \(current.title) is up next.")
        }
        return .result(dialog: "OpenTune couldn't load a radio for \(current.title).")
    }
}

@available(iOS 16.0, *)
struct SearchLibraryIntent: AppIntent {
    static let title: LocalizedStringResource = "Search in OpenTune"
    static let description = IntentDescription("Opens OpenTune's search with your query.")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Query", requestValueDialog: "What do you want to search for?")
    var query: String

    static var parameterSummary: some ParameterSummary {
        Summary("Search OpenTune for \(\.$query)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppPlaybackBridge.shared.openSearch(query: query)
        return .result()
    }
}

@available(iOS 16.0, *)
struct SetSleepTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Sleep Timer"
    static let description = IntentDescription("Sets a sleep timer to pause OpenTune after a number of minutes.")

    @Parameter(title: "Minutes")
    var minutes: Int

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let clamped = max(0, minutes)
        guard AppPlaybackBridge.shared.setSleepTimer(minutes: clamped) else {
            return .result(dialog: "OpenTune isn't ready yet.")
        }
        if clamped == 0 {
            return .result(dialog: "Sleep timer turned off.")
        }
        return .result(dialog: "Sleep timer set for \(clamped) minutes.")
    }
}

@available(iOS 16.0, *)
struct OpenNowPlayingIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Now Playing"
    static let description = IntentDescription("Opens the Now Playing screen in OpenTune.")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppPlaybackBridge.shared.openNowPlaying()
        return .result()
    }
}

@available(iOS 16.0, *)
struct OpenLyricsIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Lyrics"
    static let description = IntentDescription("Opens lyrics for the current track in OpenTune.")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppPlaybackBridge.shared.openLyrics()
        return .result()
    }
}

// MARK: - App Shortcuts
// The system allows at most 10 App Shortcuts. Previous Track, Pause, Resume and Open Now Playing
// remain available as actions in the Shortcuts app.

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
            intent: PlayPlaylistIntent(),
            phrases: [
                "Play \(\.$playlist) in \(.applicationName)",
                "Play my \(\.$playlist) playlist in \(.applicationName)",
                "Play a playlist in \(.applicationName)"
            ],
            shortTitle: "Play Playlist",
            systemImageName: "music.note.list"
        )
        AppShortcut(
            intent: PlaySongIntent(),
            phrases: [
                "Play a song in \(.applicationName)"
            ],
            shortTitle: "Play Song",
            systemImageName: "music.note"
        )
        AppShortcut(
            intent: StartRadioIntent(),
            phrases: [
                "Start radio in \(.applicationName)",
                "Play radio in \(.applicationName)"
            ],
            shortTitle: "Start Radio",
            systemImageName: "dot.radiowaves.left.and.right"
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
            intent: SearchLibraryIntent(),
            phrases: [
                "Search in \(.applicationName)",
                "Search \(.applicationName)"
            ],
            shortTitle: "Search",
            systemImageName: "magnifyingglass"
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
