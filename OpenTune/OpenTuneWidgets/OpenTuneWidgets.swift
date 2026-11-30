import SwiftUI
import UIKit
import WidgetKit

// Snapshot model, deep links, playback intents and Live Activity attributes live in ../Shared.

// MARK: - Timeline

struct OpenTuneWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    /// Placeholder entries render neutral, redacted content — never invented tracks.
    let isPlaceholder: Bool
}

extension WidgetSnapshot {
    /// Neutral shapes for `.redacted(reason: .placeholder)`; the text is never shown unredacted.
    static let redactedPlaceholder: WidgetSnapshot = {
        let row = { (i: Int) in WidgetSongSummary(videoId: "placeholder-\(i)", title: "Song title", artist: "Artist name") }
        return WidgetSnapshot(
            nowPlaying: row(0),
            isPlaying: false,
            recentSongs: (0..<4).map(row),
            favoritePlaylists: (0..<4).map { WidgetPlaylistSummary(id: "placeholder-\($0)", name: "Playlist", trackCount: 0) },
            dailyMix: WidgetMixSummary(id: "placeholder", title: "Mix title", subtitle: "Mix description", songs: (0..<3).map(row)),
            stats: WidgetListeningStats(totalMinutes: 0, totalPlays: 0, topArtist: "Artist", currentStreakDays: 0),
            recentlyAdded: (0..<4).map(row),
            likedCount: 0,
            updatedAt: .distantPast
        )
    }()
}

struct OpenTuneTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> OpenTuneWidgetEntry {
        OpenTuneWidgetEntry(date: Date(), snapshot: .redactedPlaceholder, isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (OpenTuneWidgetEntry) -> Void) {
        let snapshot = WidgetSnapshot.load()
        if context.isPreview && snapshot.isEmpty {
            completion(placeholder(in: context))
        } else {
            completion(OpenTuneWidgetEntry(date: Date(), snapshot: snapshot, isPlaceholder: false))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OpenTuneWidgetEntry>) -> Void) {
        // The app reloads timelines when the snapshot changes; the periodic refresh only
        // picks up day-boundary changes (e.g. the listening streak).
        let entry = OpenTuneWidgetEntry(date: Date(), snapshot: WidgetSnapshot.load(), isPlaceholder: false)
        let next = Calendar.current.date(byAdding: .hour, value: 1, to: Date()) ?? Date().addingTimeInterval(3600)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

// MARK: - Shared styling

enum WidgetStyle {
    /// The default accent (Crimson) used when the snapshot carries no accent.
    static let accent = Color(red: 1.0, green: 0.353, blue: 0.396)

    /// The accent for a widget entry: the user's preset baked into the snapshot, or the default.
    static func accent(for entry: OpenTuneWidgetEntry) -> Color {
        accent(for: entry.snapshot)
    }

    static func accent(for snapshot: WidgetSnapshot) -> Color {
        guard let rgb = snapshot.accentRGB else { return accent }
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    /// Accent for widget *text* (headers, status labels, counts, small
    /// informational glyphs): the preset darkened 40% in light mode,
    /// mirroring `AppTheme.textAccent` — the vivid preset fails WCAG AA
    /// 4.5:1 as text in light mode for 4 of 6 presets. In dark mode this
    /// is the vivid preset. Fills, progress, and the artwork placeholder
    /// keep the vivid `accent(for:)`.
    static func textAccent(for entry: OpenTuneWidgetEntry) -> Color {
        textAccent(for: entry.snapshot)
    }

    static func textAccent(for snapshot: WidgetSnapshot) -> Color {
        textAccent(for: snapshot.accentRGB)
    }

    /// The default text accent (Crimson, darkened in light mode).
    static var textAccent: Color {
        textAccent(for: WidgetAccentRGB(red: 1.0, green: 0.353, blue: 0.396))
    }

    private static func textAccent(for rgb: WidgetAccentRGB?) -> Color {
        let rgb = rgb ?? WidgetAccentRGB(red: 1.0, green: 0.353, blue: 0.396)
        return Color(uiColor: UIColor { traits in
            guard traits.userInterfaceStyle != .dark else {
                return UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
            }
            let k: CGFloat = 0.6
            return UIColor(red: rgb.red * k, green: rgb.green * k, blue: rgb.blue * k, alpha: 1)
        })
    }
}

private struct WidgetContainer: ViewModifier {
    @Environment(\.widgetFamily) private var family
    let isPlaceholder: Bool
    let accent: Color

    private var isAccessory: Bool {
        switch family {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline: return true
        default: return false
        }
    }

    func body(content: Content) -> some View {
        let base = content.redacted(reason: isPlaceholder ? .placeholder : [])
        if #available(iOS 17.0, *) {
            if isAccessory {
                base.containerBackground(for: .widget) { Color.clear }
            } else {
                base.containerBackground(for: .widget) {
                    LinearGradient(
                        colors: [accent.opacity(0.16), Color(uiColor: .secondarySystemBackground)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
            }
        } else if isAccessory {
            base
        } else {
            base
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .secondarySystemBackground))
        }
    }
}

extension View {
    func openTuneWidgetContainer(_ entry: OpenTuneWidgetEntry) -> some View {
        modifier(WidgetContainer(isPlaceholder: entry.isPlaceholder, accent: WidgetStyle.accent(for: entry)))
    }
}

/// The now-playing cover cached by the app in the App Group container, or a neutral tile.
struct WidgetArtwork: View {
    let fileName: String?
    var size: CGFloat
    var cornerRadius: CGFloat = 12
    /// The entry's accent; defaults to the fallback crimson for previews.
    var accent: Color = WidgetStyle.accent

    var body: some View {
        Group {
            if let url = OpenTuneAppGroup.widgetFileURL(named: fileName),
               let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    accent.opacity(0.18)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.38, weight: .semibold))
                        .foregroundStyle(accent)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct WidgetHeader: View {
    let title: String
    let systemImage: String
    /// The entry's text accent; defaults to the fallback crimson text accent
    /// for previews. Headers are caption-bold text, so they use textAccent.
    var accent: Color = WidgetStyle.textAccent

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
            Text(title)
        }
        .font(.caption.weight(.bold))
        .foregroundStyle(accent)
        .lineLimit(1)
        .unredacted()
    }
}

struct WidgetEmptyState: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// A song row; tappable (via `Link`) in medium widgets.
struct WidgetSongRow: View {
    let song: WidgetSongSummary
    var linkable: Bool

    var body: some View {
        let row = VStack(alignment: .leading, spacing: 1) {
            Text(song.title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            Text(song.artist)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if linkable, !song.videoId.isEmpty {
            Link(destination: OpenTuneDeepLink.play(videoId: song.videoId, title: song.title, artist: song.artist).url) {
                row
            }
        } else {
            row
        }
    }
}

/// A short list of songs under a header, used by several widgets.
struct WidgetSongList: View {
    @Environment(\.widgetFamily) private var family
    let title: String
    let systemImage: String
    let songs: [WidgetSongSummary]
    let emptyMessage: String
    /// The entry's text accent, passed through to the header; defaults to
    /// the fallback crimson text accent for previews.
    var accent: Color = WidgetStyle.textAccent

    var body: some View {
        let rows = Array(songs.prefix(family == .systemMedium ? 3 : 2))
        VStack(alignment: .leading, spacing: 6) {
            WidgetHeader(title: title, systemImage: systemImage, accent: accent)
            if rows.isEmpty {
                WidgetEmptyState(message: emptyMessage)
            } else {
                ForEach(rows) { song in
                    WidgetSongRow(song: song, linkable: family == .systemMedium)
                    if song.id != rows.last?.id {
                        Divider().opacity(0.35)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// iOS 17+ interactive transport controls (intents run in the app's process).
@available(iOS 17.0, *)
struct WidgetTransportControls: View {
    let isPlaying: Bool
    var spacing: CGFloat = 18
    var font: Font = .title3

    var body: some View {
        HStack(spacing: spacing) {
            Button(intent: PreviousTrackIntent()) {
                Image(systemName: "backward.fill")
            }
            Button(intent: PlayPauseIntent()) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
            }
            Button(intent: NextTrackIntent()) {
                Image(systemName: "forward.fill")
            }
        }
        .buttonStyle(.plain)
        .font(font)
        .foregroundStyle(.primary)
    }
}

// MARK: - Now Playing

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: OpenTuneWidgetKind.nowPlaying, provider: OpenTuneTimelineProvider()) { entry in
            NowPlayingWidgetView(entry: entry)
                .openTuneWidgetContainer(entry)
                .widgetURL(OpenTuneDeepLink.nowPlaying.url)
        }
        .configurationDisplayName("Now Playing")
        .description("See the current track in OpenTune.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}

struct NowPlayingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: OpenTuneWidgetEntry

    var body: some View {
        let snapshot = entry.snapshot
        let song = snapshot.nowPlaying
        let status = song == nil ? "NOT PLAYING" : (snapshot.isPlaying ? "NOW PLAYING" : "PAUSED")
        switch family {
        case .accessoryInline:
            if let song {
                Label("\(song.title) — \(song.artist)", systemImage: snapshot.isPlaying ? "waveform" : "pause.fill")
            } else {
                Label("OpenTune", systemImage: "music.note")
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label(status.capitalized, systemImage: snapshot.isPlaying ? "waveform" : "music.note")
                    .font(.caption2.weight(.semibold))
                Text(song?.title ?? "Nothing playing")
                    .font(.headline)
                    .lineLimit(1)
                Text(song?.artist ?? "Open OpenTune")
                    .font(.caption)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            HStack(spacing: 14) {
                WidgetArtwork(fileName: snapshot.nowPlayingArtworkFile, size: 96, cornerRadius: 16, accent: WidgetStyle.accent(for: snapshot))
                VStack(alignment: .leading, spacing: 4) {
                    Text(status)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(WidgetStyle.textAccent(for: snapshot))
                    Text(song?.title ?? "Nothing Playing")
                        .font(.headline)
                        .lineLimit(2)
                    Text(song?.artist ?? "Open OpenTune to start listening")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if #available(iOS 17.0, *), song != nil {
                        WidgetTransportControls(isPlaying: snapshot.isPlaying)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    WidgetArtwork(fileName: snapshot.nowPlayingArtworkFile, size: 52, accent: WidgetStyle.accent(for: snapshot))
                    Spacer()
                    Image(systemName: snapshot.isPlaying ? "waveform" : "pause.fill")
                        .font(.headline)
                        .foregroundStyle(WidgetStyle.textAccent(for: snapshot))
                        .opacity(song == nil ? 0 : 1)
                }
                Spacer(minLength: 0)
                Text(song?.title ?? "Nothing Playing")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(song?.artist ?? "OpenTune")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Quick Playback (interactive, iOS 17+)

@available(iOS 17.0, *)
struct QuickPlaybackWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: OpenTuneWidgetKind.quickPlayback, provider: OpenTuneTimelineProvider()) { entry in
            QuickPlaybackWidgetView(entry: entry)
                .openTuneWidgetContainer(entry)
                .widgetURL(OpenTuneDeepLink.nowPlaying.url)
        }
        .configurationDisplayName("Quick Playback")
        .description("Play, pause and skip without opening OpenTune.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular])
    }
}

@available(iOS 17.0, *)
struct QuickPlaybackWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: OpenTuneWidgetEntry

    var body: some View {
        let snapshot = entry.snapshot
        let song = snapshot.nowPlaying
        switch family {
        case .accessoryCircular:
            Button(intent: PlayPauseIntent()) {
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2.weight(.semibold))
                }
            }
            .buttonStyle(.plain)
            .disabled(song == nil)
        case .systemMedium:
            HStack(spacing: 14) {
                WidgetArtwork(fileName: snapshot.nowPlayingArtworkFile, size: 72, cornerRadius: 14, accent: WidgetStyle.accent(for: snapshot))
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song?.title ?? "Nothing Playing")
                            .font(.headline)
                            .lineLimit(1)
                        Text(song?.artist ?? "Start something in OpenTune")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if song != nil {
                        WidgetTransportControls(isPlaying: snapshot.isPlaying, spacing: 28, font: .title2)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: 6) {
                Text(song?.title ?? "Nothing Playing")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(song?.artist ?? "OpenTune")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if song != nil {
                    WidgetTransportControls(isPlaying: snapshot.isPlaying, spacing: 14, font: .title3)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Recently Played

struct RecentlyPlayedWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: OpenTuneWidgetKind.recentlyPlayed, provider: OpenTuneTimelineProvider()) { entry in
            RecentlyPlayedWidgetView(entry: entry)
                .openTuneWidgetContainer(entry)
                .widgetURL(Self.url(for: entry))
        }
        .configurationDisplayName("Recently Played")
        .description("Jump back into tracks you played recently.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }

    static func url(for entry: OpenTuneWidgetEntry) -> URL {
        guard let first = entry.snapshot.recentSongs.first, !entry.isPlaceholder else { return OpenTuneDeepLink.library.url }
        return OpenTuneDeepLink.play(videoId: first.videoId, title: first.title, artist: first.artist).url
    }
}

struct RecentlyPlayedWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: OpenTuneWidgetEntry

    var body: some View {
        if family == .accessoryRectangular {
            let song = entry.snapshot.recentSongs.first
            VStack(alignment: .leading, spacing: 1) {
                Label("Last Played", systemImage: "clock.arrow.circlepath")
                    .font(.caption2.weight(.semibold))
                Text(song?.title ?? "No recent tracks")
                    .font(.headline)
                    .lineLimit(1)
                if let song {
                    Text(song.artist).font(.caption).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            WidgetSongList(
                title: "Recently Played",
                systemImage: "clock.arrow.circlepath",
                songs: entry.snapshot.recentSongs,
                emptyMessage: "No recent tracks yet",
                accent: WidgetStyle.textAccent(for: entry.snapshot)
            )
        }
    }
}

// MARK: - Recently Added

struct RecentlyAddedWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: OpenTuneWidgetKind.recentlyAdded, provider: OpenTuneTimelineProvider()) { entry in
            WidgetSongList(
                title: "Recently Added",
                systemImage: "plus.circle",
                songs: entry.snapshot.recentlyAdded,
                emptyMessage: "Songs you add to your library show up here",
                accent: WidgetStyle.textAccent(for: entry.snapshot)
            )
            .openTuneWidgetContainer(entry)
            .widgetURL(Self.url(for: entry))
        }
        .configurationDisplayName("Recently Added")
        .description("The latest songs added to your OpenTune library.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }

    static func url(for entry: OpenTuneWidgetEntry) -> URL {
        guard let first = entry.snapshot.recentlyAdded.first, !entry.isPlaceholder else { return OpenTuneDeepLink.library.url }
        return OpenTuneDeepLink.play(videoId: first.videoId, title: first.title, artist: first.artist).url
    }
}

// MARK: - Daily Mix

struct DailyMixWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: OpenTuneWidgetKind.dailyMix, provider: OpenTuneTimelineProvider()) { entry in
            DailyMixWidgetView(entry: entry)
                .openTuneWidgetContainer(entry)
                .widgetURL(Self.url(for: entry))
        }
        .configurationDisplayName("Daily Mix")
        .description("Your Daily Mix, built from your own listening history.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }

    static func url(for entry: OpenTuneWidgetEntry) -> URL {
        guard let mix = entry.snapshot.dailyMix, !entry.isPlaceholder else { return OpenTuneDeepLink.library.url }
        return OpenTuneDeepLink.mix(id: mix.id).url
    }
}

struct DailyMixWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: OpenTuneWidgetEntry

    var body: some View {
        if let mix = entry.snapshot.dailyMix {
            if family == .systemMedium {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        WidgetHeader(title: "Daily Mix", systemImage: "sparkles", accent: WidgetStyle.textAccent(for: entry.snapshot))
                        Text(mix.title)
                            .font(.headline)
                            .lineLimit(2)
                        Text(mix.subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                        Spacer(minLength: 0)
                        Label("Play", systemImage: "play.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(WidgetStyle.textAccent(for: entry.snapshot))
                    }
                    .frame(maxWidth: 120, alignment: .leading)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(mix.songs.prefix(3))) { song in
                            WidgetSongRow(song: song, linkable: true)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    WidgetHeader(title: "Daily Mix", systemImage: "sparkles", accent: WidgetStyle.textAccent(for: entry.snapshot))
                    Spacer(minLength: 0)
                    Text(mix.title)
                        .font(.headline)
                        .lineLimit(2)
                    if let first = mix.songs.first {
                        Text("\(first.title) · \(first.artist)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                WidgetHeader(title: "Daily Mix", systemImage: "sparkles", accent: WidgetStyle.textAccent(for: entry.snapshot))
                WidgetEmptyState(message: "Listen to more music in OpenTune to build your Daily Mix")
            }
        }
    }
}

// MARK: - Favorite Playlists

struct FavoritePlaylistsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: OpenTuneWidgetKind.favoritePlaylists, provider: OpenTuneTimelineProvider()) { entry in
            FavoritePlaylistsWidgetView(entry: entry)
                .openTuneWidgetContainer(entry)
                .widgetURL(Self.url(for: entry))
        }
        .configurationDisplayName("Favorite Playlists")
        .description("Your most-played OpenTune playlists, one tap away.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }

    static func url(for entry: OpenTuneWidgetEntry) -> URL {
        guard let first = entry.snapshot.favoritePlaylists.first, !entry.isPlaceholder else { return OpenTuneDeepLink.library.url }
        return OpenTuneDeepLink.playlist(id: first.id).url
    }
}

struct FavoritePlaylistsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: OpenTuneWidgetEntry

    var body: some View {
        let playlists = entry.snapshot.favoritePlaylists
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeader(title: "Playlists", systemImage: "music.note.list", accent: WidgetStyle.textAccent(for: entry.snapshot))
            if playlists.isEmpty {
                WidgetEmptyState(message: "Create a playlist in OpenTune to see it here")
            } else if family == .systemMedium {
                let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    ForEach(Array(playlists.prefix(4))) { playlist in
                        Link(destination: OpenTuneDeepLink.playlist(id: playlist.id).url) {
                            tile(playlist)
                        }
                    }
                }
                Spacer(minLength: 0)
            } else if let first = playlists.first {
                Spacer(minLength: 0)
                Image(systemName: "music.note.list")
                    .font(.title2)
                    .foregroundStyle(WidgetStyle.accent(for: entry.snapshot))
                Text(first.name)
                    .font(.headline)
                    .lineLimit(2)
                Text(Self.countText(first.trackCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func tile(_ playlist: WidgetPlaylistSummary) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(WidgetStyle.accent(for: entry.snapshot).opacity(0.2))
                .frame(width: 32, height: 32)
                .overlay {
                    Image(systemName: "music.note.list")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WidgetStyle.textAccent(for: entry.snapshot))
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(playlist.name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(Self.countText(playlist.trackCount))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    static func countText(_ count: Int) -> String {
        "\(count) \(count == 1 ? "song" : "songs")"
    }
}

// MARK: - Listening Stats

struct ListeningStatsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: OpenTuneWidgetKind.listeningStats, provider: OpenTuneTimelineProvider()) { entry in
            ListeningStatsWidgetView(entry: entry)
                .openTuneWidgetContainer(entry)
                .widgetURL(OpenTuneDeepLink.library.url)
        }
        .configurationDisplayName("Listening Stats")
        .description("Listening time, top artist and streak, from your OpenTune history.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular])
    }
}

struct ListeningStatsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: OpenTuneWidgetEntry

    var body: some View {
        let stats = entry.snapshot.stats
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: "flame.fill").font(.caption)
                    Text("\(stats.currentStreakDays)").font(.headline)
                }
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label("Listening", systemImage: "headphones")
                    .font(.caption2.weight(.semibold))
                Text(Self.minutesText(stats.totalMinutes))
                    .font(.headline)
                Text("\(stats.currentStreakDays)-day streak")
                    .font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            VStack(alignment: .leading, spacing: 10) {
                WidgetHeader(title: "Listening Stats", systemImage: "chart.bar.fill", accent: WidgetStyle.textAccent(for: entry.snapshot))
                HStack(spacing: 12) {
                    statBlock(icon: "headphones", value: Self.minutesText(stats.totalMinutes), label: "Listened")
                    statBlock(icon: "flame.fill", value: "\(stats.currentStreakDays)d", label: "Streak")
                    statBlock(icon: "heart.fill", value: "\(entry.snapshot.likedCount)", label: "Liked")
                }
                if let artist = stats.topArtist {
                    Label("Top artist: \(artist)", systemImage: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        default:
            VStack(alignment: .leading, spacing: 6) {
                WidgetHeader(title: "Stats", systemImage: "chart.bar.fill", accent: WidgetStyle.textAccent(for: entry.snapshot))
                Spacer(minLength: 0)
                Text(Self.minutesText(stats.totalMinutes))
                    .font(.title3.weight(.bold))
                Text("\(stats.currentStreakDays)-day streak")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let artist = stats.topArtist {
                    Text(artist)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    static func minutesText(_ minutes: Int) -> String {
        minutes >= 120 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes) min"
    }

    private func statBlock(icon: String, value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(WidgetStyle.textAccent(for: entry.snapshot))
            Text(value)
                .font(.headline.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Widget Bundle

@main
struct OpenTuneWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        RecentlyPlayedWidget()
        ListeningStatsWidget()
        FavoritePlaylistsWidget()
        DailyMixWidget()
        RecentlyAddedWidget()
        if #available(iOS 17.0, *) {
            QuickPlaybackWidget()
        }
        if #available(iOS 16.2, *) {
            SleepTimerLiveActivity()
        }
    }
}
