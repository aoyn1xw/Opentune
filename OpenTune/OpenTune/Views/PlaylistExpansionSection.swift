import OpenTuneCore
import SwiftUI

/**
 * "Add to {playlistName}": five real catalogue tracks the playlist doesn't
 * already have, recommended by Library Intelligence from the playlist's own
 * artists, description and listening history. Add persists immediately;
 * Refresh shows five new ones and never repeats a song shown this session.
 * Alternate versions of tracks already in the playlist (same title and
 * artist, different recording) are never suggested.
 */
struct PlaylistExpansionSection: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @StateObject private var previews = PreviewCoordinator()

    let playlistId: String

    @State private var pool: [Song] = []
    @State private var visible: [Song] = []
    @State private var shownIds: Set<String> = []
    @State private var addedIds: Set<String> = []
    @State private var loading = false
    @State private var promptVariant = 0
    @State private var loaded = false

    private var playlist: LocalPlaylist? { library.playlist(playlistId) }

    var body: some View {
        if let playlist, !playlist.songs.isEmpty {
            Section {
                if loading && visible.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else if visible.isEmpty {
                    Text("No recommendations for this playlist right now.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                } else {
                    ForEach(visible) { song in
                        HStack(spacing: AppSpacing.sm) {
                            Artwork(url: song.thumbnailUrl)
                                .frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(song.title)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(AppTheme.primaryText)
                                    .lineLimit(1)
                                SubtitleLine(text: song.artist, explicit: song.isExplicit == true)
                            }
                            Spacer(minLength: 0)
                            previewButton(for: song)
                            Button {
                                add(song)
                            } label: {
                                Label("Add", systemImage: addedIds.contains(song.videoId) ? "checkmark" : "plus")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(addedIds.contains(song.videoId))
                            .accessibilityLabel(addedIds.contains(song.videoId) ? "Added \(song.title)" : "Add \(song.title) to \(playlist.name)")
                        }
                    }
                    Button {
                        refresh()
                    } label: {
                        Label("Refresh recommendations", systemImage: "arrow.clockwise")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.accent)
                }
            } header: {
                Text("Add to \(playlist.name)")
            }
            .task {
                guard !loaded else { return }
                loaded = true
                await loadPool()
            }
        }
    }

    @ViewBuilder
    private func previewButton(for song: Song) -> some View {
        if previews.supportsPreview(song) {
            Button {
                previews.preview(song, player: player, localURL: library.offline(song.videoId)?.url)
            } label: {
                ZStack {
                    if previews.isPreviewing(song) {
                        Circle()
                            .trim(from: 0, to: max(0.03, previews.progress))
                            .stroke(AppTheme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 28, height: 28)
                    }
                    Image(systemName: previews.isPreviewing(song) ? "stop.fill" : "play.fill")
                        .font(.caption)
                        .foregroundStyle(AppTheme.primaryText)
                }
                .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(previews.isPreviewing(song) ? "Stop preview of \(song.title)" : "Preview \(song.title), 15 seconds")
        }
    }

    private func add(_ song: Song) {
        guard let playlist else { return }
        guard library.add(song, to: playlist.id) else { return }
        addedIds.insert(song.videoId)
        Haptics.notification(.success)
        // The row stays visible as "Added" this session; the playlist's count
        // and duration update live because LocalPlaylistView reads the library.
    }

    private func refresh() {
        promptVariant += 1
        Task { await loadPool() }
    }

    private func loadPool() async {
        guard let playlist else { return }
        loading = true
        defer { loading = false }
        let prompt = prompt(for: playlist, variant: promptVariant)
        let result = await LibraryIntelligence.searchWithIntelligence(prompt, in: Self.storeSnapshot())
        let fresh = result.recommendedSongs.isEmpty ? result.matchedSongs : result.recommendedSongs
        pool = fresh
        refill()
    }

    private func refill() {
        guard let playlist else { return }
        let inPlaylist = Set(playlist.songs.map(\.videoId))
        let inPlaylistKeys = Set(playlist.songs.map { FuzzyMatcher.normalize("\($0.title) \($0.artist)") })
        let next = pool.filter { song in
            !inPlaylist.contains(song.videoId)
            && !shownIds.contains(song.videoId)
            && !addedIds.contains(song.videoId)
            // Same title + artist under a different id is an alternate
            // version of something already in the playlist — never suggest it.
            && !inPlaylistKeys.contains(FuzzyMatcher.normalize("\(song.title) \(song.artist)"))
        }
        .prefix(5)
        visible = Array(next)
        shownIds.formUnion(visible.map(\.videoId))
    }

    /** A prompt Library Intelligence can answer from the catalogue. Variants rotate the seed artist so Refresh finds new songs. */
    private func prompt(for playlist: LocalPlaylist, variant: Int) -> String {
        let artists = Array(
            Dictionary(grouping: playlist.songs, by: \.artist)
                .sorted { $0.value.count > $1.value.count }
                .prefix(3)
                .map(\.key)
                .filter { !$0.isEmpty && $0 != "Unknown artist" }
        )
        let description = (playlist.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !artists.isEmpty, variant > 0, variant - 1 < artists.count {
            return "Songs like \(artists[variant - 1]) for a playlist called \(playlist.name)"
        }
        var parts = ["Songs like \(artists.isEmpty ? playlist.name : artists.joined(separator: ", "))"]
        if !description.isEmpty {
            parts.append("for a playlist about \(description)")
        }
        return parts.joined(separator: " ")
    }

    private static func storeSnapshot() -> LibraryStore {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune")
        return LibraryStore(directory: dir)
    }
}
