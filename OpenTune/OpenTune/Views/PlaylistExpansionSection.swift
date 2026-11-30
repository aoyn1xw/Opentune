import OpenTuneCore
import SwiftUI

/**
 * "Add to {playlistName}": five real catalogue tracks the playlist doesn't
 * already have, recommended by Library Intelligence from the playlist's own
 * artists, description and listening history. Add persists immediately;
 * Refresh shows five new ones and never repeats a song shown this session.
 * Alternate versions of tracks already in the playlist (same title and
 * artist, different recording) are never suggested.
 *
 * The results come from `PlaylistSuggestionStore`, which generates them at
 * app start and keeps them on disk — so they are on screen with the playlist,
 * not after a spinner. The section only asks for generation itself when the
 * store has nothing left to show.
 */
struct PlaylistExpansionSection: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var suggestions: PlaylistSuggestionStore
    @StateObject private var previews = PreviewCoordinator()

    let playlistId: String

    /** Songs added from this section this visit: they stay listed, marked as added. */
    @State private var addedIds: Set<String> = []
    /** Songs Refresh moved past this visit: never shown again. */
    @State private var dismissedIds: Set<String> = []

    private var playlist: LocalPlaylist? { library.playlist(playlistId) }

    var body: some View {
        if let playlist, !playlist.songs.isEmpty {
            let visible = Array(
                suggestions.candidates(for: playlist, keeping: addedIds, excluding: dismissedIds)
                    .prefix(PlaylistSuggestionStore.pageSize)
            )
            let loading = suggestions.isLoading(playlistId)
            Section {
                if visible.isEmpty {
                    if loading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("No recommendations for this playlist right now.")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.subtle)
                    }
                } else {
                    ForEach(visible) { song in
                        row(song, in: playlist)
                    }
                    Button {
                        refresh(visible)
                    } label: {
                        HStack(spacing: AppSpacing.xs) {
                            if loading {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text("Refresh recommendations")
                        }
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.textAccent)
                    .disabled(loading)
                }
            } header: {
                Text("Add to \(playlist.name)")
            }
            .listRowBackground(Color.clear)
            .task(id: playlistId) {
                // Normally already generated at launch. This covers a playlist
                // made since, or one whose remembered results are used up.
                if suggestions.candidates(for: playlist, excluding: dismissedIds).count < PlaylistSuggestionStore.pageSize {
                    await suggestions.generate(for: playlistId, merge: .append)
                }
            }
        }
    }

    private func row(_ song: Song, in playlist: LocalPlaylist) -> some View {
        let added = addedIds.contains(song.videoId)
        return HStack(spacing: AppSpacing.sm) {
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
            PreviewButton(song: song, previews: previews)
            Button {
                add(song)
            } label: {
                Image(systemName: added ? "checkmark.circle.fill" : "plus.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(added ? AppTheme.subtle : AppTheme.textAccent)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(added)
            .accessibilityLabel(added ? "Added \(song.title)" : "Add \(song.title) to \(playlist.name)")
        }
    }

    private func add(_ song: Song) {
        guard library.add(song, to: playlistId) else { return }
        addedIds.insert(song.videoId)
        Haptics.notification(.success)
        // The row stays visible as "Added" this session; the playlist's count
        // and duration update live because LocalPlaylistView reads the library.
    }

    /** Moves past the five on screen. When the remembered pool runs low, asks for more with the next prompt variant. */
    private func refresh(_ visible: [Song]) {
        Haptics.selection()
        dismissedIds.formUnion(visible.map(\.videoId))
        addedIds.subtract(visible.map(\.videoId))
        guard let playlist else { return }
        let remaining = suggestions.candidates(for: playlist, excluding: dismissedIds).count
        if remaining < PlaylistSuggestionStore.pageSize {
            Task { await suggestions.generate(for: playlistId, merge: .append, rotate: true) }
        }
    }
}
