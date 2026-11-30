import SwiftUI
import WidgetKit

// MARK: - Shared Snapshot Reader

private struct WidgetSongSummary: Codable, Equatable, Identifiable {
    let videoId: String
    let title: String
    let artist: String

    var id: String { videoId }
}

private struct WidgetSnapshotPayload: Codable, Equatable {
    var nowPlayingTitle: String?
    var nowPlayingArtist: String?
    var isPlaying: Bool
    var recentSongs: [WidgetSongSummary]
    var likedCount: Int
    var totalListeningMinutes: Int
    var dailyMixTitle: String?
    var updatedAt: Date

    static let appGroupID = "group.com.opentune.ios"
    private static let storageKey = "opentune.widget.snapshot.v1"

    static let empty = WidgetSnapshotPayload(
        nowPlayingTitle: nil,
        nowPlayingArtist: nil,
        isPlaying: false,
        recentSongs: [],
        likedCount: 0,
        totalListeningMinutes: 0,
        dailyMixTitle: nil,
        updatedAt: Date()
    )

    static let preview = WidgetSnapshotPayload(
        nowPlayingTitle: "Midnight City",
        nowPlayingArtist: "M83",
        isPlaying: true,
        recentSongs: [
            WidgetSongSummary(videoId: "1", title: "Midnight City", artist: "M83"),
            WidgetSongSummary(videoId: "2", title: "Instant Crush", artist: "Daft Punk"),
            WidgetSongSummary(videoId: "3", title: "Let It Happen", artist: "Tame Impala")
        ],
        likedCount: 42,
        totalListeningMinutes: 315,
        dailyMixTitle: "Late Night Synth",
        updatedAt: Date()
    )

    static func load() -> WidgetSnapshotPayload {
        let decoder = JSONDecoder()
        if let groupDefaults = UserDefaults(suiteName: appGroupID),
           let data = groupDefaults.data(forKey: storageKey),
           let snapshot = try? decoder.decode(WidgetSnapshotPayload.self, from: data) {
            return snapshot
        }
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let snapshot = try? decoder.decode(WidgetSnapshotPayload.self, from: data) {
            return snapshot
        }
        return .empty
    }
}

// MARK: - Timeline

private struct OpenTuneWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshotPayload
}

private struct OpenTuneTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> OpenTuneWidgetEntry {
        OpenTuneWidgetEntry(date: Date(), snapshot: .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (OpenTuneWidgetEntry) -> Void) {
        let payload = context.isPreview ? .preview : WidgetSnapshotPayload.load()
        completion(OpenTuneWidgetEntry(date: Date(), snapshot: payload))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OpenTuneWidgetEntry>) -> Void) {
        let entry = OpenTuneWidgetEntry(date: Date(), snapshot: WidgetSnapshotPayload.load())
        let nextUpdate = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date().addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(nextUpdate)))
    }
}

// MARK: - Liquid Glass Widget Surface

private struct WidgetGlassBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.containerBackground(.fill.tertiary, for: .widget)
        } else {
            content
                .padding()
                .background(.ultraThinMaterial)
        }
    }
}

private extension View {
    func widgetGlassContainer() -> some View {
        modifier(WidgetGlassBackground())
    }
}

// MARK: - Now Playing Widget

struct NowPlayingWidget: Widget {
    let kind: String = "com.opentune.ios.widget.nowPlaying"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OpenTuneTimelineProvider()) { entry in
            NowPlayingWidgetView(entry: entry)
                .widgetGlassContainer()
        }
        .configurationDisplayName("Now Playing")
        .description("See the current track and playback status in OpenTune.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct NowPlayingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: OpenTuneWidgetEntry

    private var accentColor: Color {
        Color(red: 1.0, green: 0.353, blue: 0.396)
    }

    var body: some View {
        let snapshot = entry.snapshot
        if family == .systemMedium {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(accentColor.opacity(0.18))
                    .frame(width: 64, height: 64)
                    .overlay {
                        Image(systemName: snapshot.isPlaying ? "waveform" : "music.note")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(accentColor)
                    }

                VStack(alignment: .leading, spacing: 4) {
                    Text(snapshot.isPlaying ? "NOW PLAYING" : "PAUSED")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accentColor)

                    Text(snapshot.nowPlayingTitle ?? "Nothing Playing")
                        .font(.headline)
                        .lineLimit(1)

                    Text(snapshot.nowPlayingArtist ?? "Open OpenTune to start listening")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if let mix = snapshot.dailyMixTitle {
                        Text("Mix: \(mix)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: snapshot.isPlaying ? "waveform" : "music.note")
                        .font(.headline)
                        .foregroundStyle(accentColor)
                    Spacer()
                    Image(systemName: snapshot.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                Text(snapshot.nowPlayingTitle ?? "Nothing Playing")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)

                Text(snapshot.nowPlayingArtist ?? "OpenTune")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Recently Played Widget

struct RecentlyPlayedWidget: Widget {
    let kind: String = "com.opentune.ios.widget.recentlyPlayed"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OpenTuneTimelineProvider()) { entry in
            RecentlyPlayedWidgetView(entry: entry)
                .widgetGlassContainer()
        }
        .configurationDisplayName("Recently Played")
        .description("Quickly view your recently played tracks.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct RecentlyPlayedWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: OpenTuneWidgetEntry

    var body: some View {
        let songs = Array(entry.snapshot.recentSongs.prefix(family == .systemMedium ? 3 : 2))
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("Recently Played")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }

            if songs.isEmpty {
                Spacer(minLength: 0)
                Text("No recent tracks yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                ForEach(songs) { song in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(song.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Text(song.artist)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if song.id != songs.last?.id {
                        Divider().opacity(0.35)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Listening Stats Widget

struct ListeningStatsWidget: Widget {
    let kind: String = "com.opentune.ios.widget.listeningStats"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OpenTuneTimelineProvider()) { entry in
            ListeningStatsWidgetView(entry: entry)
                .widgetGlassContainer()
        }
        .configurationDisplayName("Listening Stats")
        .description("Track your liked songs, listening minutes, and daily mix.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct ListeningStatsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: OpenTuneWidgetEntry

    private var accentColor: Color {
        Color(red: 1.0, green: 0.353, blue: 0.396)
    }

    var body: some View {
        let snapshot = entry.snapshot
        if family == .systemMedium {
            HStack(spacing: 16) {
                statBlock(
                    icon: "heart.fill",
                    value: "\(snapshot.likedCount)",
                    label: "Liked Songs"
                )
                Divider().opacity(0.35)
                statBlock(
                    icon: "headphones",
                    value: "\(snapshot.totalListeningMinutes)m",
                    label: "Listened"
                )
                if let mix = snapshot.dailyMixTitle {
                    Divider().opacity(0.35)
                    statBlock(
                        icon: "sparkles",
                        value: mix,
                        label: "Daily Mix"
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Label("Stats", systemImage: "chart.bar.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accentColor)

                Spacer(minLength: 0)

                Text("\(snapshot.totalListeningMinutes) min")
                    .font(.title3.weight(.bold))
                Text("\(snapshot.likedCount) liked songs")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private func statBlock(icon: String, value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(accentColor)
            Text(value)
                .font(.headline.weight(.bold))
                .lineLimit(1)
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
    }
}
