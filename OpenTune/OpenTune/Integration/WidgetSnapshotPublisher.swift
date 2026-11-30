import Foundation
import OpenTuneCore
import UIKit
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Builds `WidgetSnapshot` from the live `Player` / `Library`, writes it to the App Group and
/// reloads only the widget timelines whose content changed. Calls are debounced so bursts of
/// state changes (track load, buffering, play/pause, history writes) produce a single write;
/// playback progress is never part of the snapshot.
@MainActor
final class WidgetSnapshotPublisher {
    static let shared = WidgetSnapshotPublisher()

    private weak var player: Player?
    private weak var library: Library?
    private var debounceTask: Task<Void, Never>?
    private var lastWritten: WidgetSnapshot?
    private let artwork = WidgetArtworkCache()
    private var defaultsObserver: NSObjectProtocol?

    private static let debounceNanoseconds: UInt64 = 800_000_000

    private init() {}

    func attach(player: Player, library: Library) {
        self.player = player
        self.library = library
        lastWritten = WidgetSnapshot.load()
        // An accent-preset change doesn't touch Player/Library, so nothing
        // else would re-publish the snapshot — observe defaults changes and
        // let the debounce + hasSameContent gate absorb the noise.
        if defaultsObserver == nil {
            defaultsObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.scheduleUpdate() } }
        }
        scheduleUpdate()
    }

    /// Requests a (debounced) snapshot write.
    func scheduleUpdate() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.debounceNanoseconds)
            guard !Task.isCancelled else { return }
            self?.publishNow()
        }
    }

    /// Builds and writes the snapshot immediately when its content changed.
    func publishNow() {
        guard let player, let library else { return }
        let current = player.current
        var artworkFile: String?
        if let current {
            artworkFile = artwork.cachedFileName(for: current)
            if artworkFile == nil {
                artwork.prepare(for: current) { [weak self] in self?.scheduleUpdate() }
            }
        }
        let snapshot = Self.build(player: player, library: library, artworkFile: artworkFile)
        if let lastWritten, lastWritten.hasSameContent(as: snapshot) { return }
        WidgetSnapshot.save(snapshot)
        reloadTimelines(old: lastWritten, new: snapshot)
        lastWritten = snapshot
        artwork.prune(keeping: artworkFile)
    }

    // MARK: Building

    static func summary(_ song: Song) -> WidgetSongSummary {
        WidgetSongSummary(videoId: song.videoId, title: song.title, artist: song.artist, thumbnailUrl: song.thumbnailUrl)
    }

    static func build(player: Player, library: Library, artworkFile: String?) -> WidgetSnapshot {
        let stats = library.listeningStats
        let dailyMix = library.intelligentMixes.first { $0.type == .dailyMix }.map { mix in
            WidgetMixSummary(id: mix.id, title: mix.title, subtitle: mix.subtitle, songs: mix.songs.prefix(4).map(summary))
        }
        let recentlyAdded = library.automaticCollections.first { $0.type == .recentlyAdded }?.songs ?? []
        return WidgetSnapshot(
            nowPlaying: player.current.map(summary),
            nowPlayingArtworkFile: artworkFile,
            isPlaying: player.isPlaying,
            recentSongs: library.recent.prefix(6).map(summary),
            favoritePlaylists: favoritePlaylists(in: library),
            dailyMix: dailyMix,
            stats: WidgetListeningStats(
                totalMinutes: Int(stats.totalListeningTimeMs / 60_000),
                totalPlays: stats.totalPlays,
                topArtist: stats.topArtists.first?.name,
                currentStreakDays: stats.currentStreakDays
            ),
            recentlyAdded: recentlyAdded.prefix(6).map(summary),
            likedCount: library.liked.count,
            accentRGB: Self.accentRGB(),
            updatedAt: Date()
        )
    }

    /// The user's accent preset as sRGB components for the widget extension
    /// (which can't read the app's `AppTheme`). Nil when the color can't be
    /// resolved — widgets fall back to crimson.
    private static func accentRGB() -> WidgetAccentRGB? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard AppTheme.currentPreset.uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return WidgetAccentRGB(red: Double(r), green: Double(g), blue: Double(b))
    }

    /// Local playlists ranked by how many of their songs were played recently (library order breaks ties).
    static func favoritePlaylists(in library: Library, limit: Int = 4) -> [WidgetPlaylistSummary] {
        let recentIds = Set(library.recent.map(\.videoId))
        struct Ranked {
            let offset: Int
            let playlist: LocalPlaylist
            let recentHits: Int
        }
        var ranked: [Ranked] = []
        for (offset, playlist) in library.playlists.enumerated() {
            let hits = playlist.songs.reduce(0) { $0 + (recentIds.contains($1.videoId) ? 1 : 0) }
            ranked.append(Ranked(offset: offset, playlist: playlist, recentHits: hits))
        }
        ranked.sort { lhs, rhs in
            lhs.recentHits != rhs.recentHits ? lhs.recentHits > rhs.recentHits : lhs.offset < rhs.offset
        }
        return ranked.prefix(limit).map {
            WidgetPlaylistSummary(id: $0.playlist.id, name: $0.playlist.name, trackCount: $0.playlist.songs.count)
        }
    }

    // MARK: Reloading

    private func reloadTimelines(old: WidgetSnapshot?, new: WidgetSnapshot) {
        #if canImport(WidgetKit)
        guard let old else {
            WidgetCenter.shared.reloadAllTimelines()
            return
        }
        // The accent tints every widget kind, so a preset change reloads all
        // of them; hasSameContent already gated the write, so this only fires
        // when the accent actually changed.
        if old.accentRGB != new.accentRGB {
            WidgetCenter.shared.reloadAllTimelines()
            return
        }
        var kinds: [String] = []
        if old.nowPlaying != new.nowPlaying || old.isPlaying != new.isPlaying
            || old.nowPlayingArtworkFile != new.nowPlayingArtworkFile {
            kinds += [OpenTuneWidgetKind.nowPlaying, OpenTuneWidgetKind.quickPlayback]
        }
        if old.recentSongs != new.recentSongs { kinds.append(OpenTuneWidgetKind.recentlyPlayed) }
        if old.stats != new.stats || old.likedCount != new.likedCount { kinds.append(OpenTuneWidgetKind.listeningStats) }
        if old.favoritePlaylists != new.favoritePlaylists { kinds.append(OpenTuneWidgetKind.favoritePlaylists) }
        if old.dailyMix != new.dailyMix { kinds.append(OpenTuneWidgetKind.dailyMix) }
        if old.recentlyAdded != new.recentlyAdded { kinds.append(OpenTuneWidgetKind.recentlyAdded) }
        for kind in kinds {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
        #endif
    }
}

/// Downloads (or copies, for imported tracks) the now-playing cover, downscales it, and stores
/// it in the App Group container where the widget extension can read it (widgets can't fetch
/// network images themselves).
@MainActor
final class WidgetArtworkCache {
    private var inFlight: Set<String> = []
    nonisolated private static let pixelSize: CGFloat = 200

    static func fileName(for videoId: String) -> String {
        let safe = videoId.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return "artwork-\(safe).jpg"
    }

    func cachedFileName(for song: Song) -> String? {
        let name = Self.fileName(for: song.videoId)
        return OpenTuneAppGroup.widgetFileURL(named: name) != nil ? name : nil
    }

    func prepare(for song: Song, completion: @escaping @MainActor () -> Void) {
        guard let directory = OpenTuneAppGroup.widgetFilesURL,
              let source = song.thumbnailUrl.artworkAt(Art.row),
              !inFlight.contains(song.videoId) else { return }
        inFlight.insert(song.videoId)
        let destination = directory.appendingPathComponent(Self.fileName(for: song.videoId))
        let videoId = song.videoId
        Task { [weak self] in
            let ok = await Self.store(from: source, to: destination)
            self?.inFlight.remove(videoId)
            if ok { completion() }
        }
    }

    /// Removes cached covers other than the one in use.
    func prune(keeping keep: String?) {
        guard let directory = OpenTuneAppGroup.widgetFilesURL,
              let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for file in files where file.hasPrefix("artwork-") && file != keep {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
        }
    }

    nonisolated private static func store(from source: URL, to destination: URL) async -> Bool {
        let data: Data?
        if source.isFileURL {
            data = try? Data(contentsOf: source)
        } else {
            data = try? await URLSession.shared.data(from: source).0
        }
        guard let data, let image = UIImage(data: data) else { return false }
        let scale = min(1, pixelSize / max(image.size.width, image.size.height, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let jpeg = resized.jpegData(compressionQuality: 0.8) else { return false }
        return (try? jpeg.write(to: destination, options: .atomic)) != nil
    }
}
