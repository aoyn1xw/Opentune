import ImagePlayground
import OpenTuneCore
import PhotosUI
import SwiftUI

/**
 * The full-height playlist creation sheet: name, description, cover (automatic
 * collage, a photo, or Image Playground where the device supports it), the
 * selected songs with reorder/remove, Library Intelligence recommendations
 * (up to 25 real catalogue tracks, plus-to-add), a natural-language prompt,
 * and manual song search with per-song 15-second previews.
 *
 * Create persists a real playlist with the chosen tracks and cover.
 * Dismissing creates nothing — never an empty or duplicate playlist: Create
 * stays disabled until at least one song is selected, and a name that already
 * exists gets a number suffix instead of a second playlist with the same name.
 */
struct CreatePlaylistView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openRoute) private var openRoute
    @Environment(\.supportsImagePlayground) private var supportsImagePlayground
    @StateObject private var previews = PreviewCoordinator()

    /** Songs a caller already picked (e.g. PlaylistPicker's pending song): they start selected, and Create reports the new name through [onCreate] instead of navigating away. */
    let initialSongs: [Song]
    /** Called with the created playlist's name when [initialSongs] was given; nil keeps the normal "open the new playlist" flow. */
    let onCreate: ((String) -> Void)?

    init(initialSongs: [Song] = [], onCreate: ((String) -> Void)? = nil) {
        self.initialSongs = initialSongs
        self.onCreate = onCreate
        _selected = State(initialValue: initialSongs)
    }

    @State private var name = ""
    @State private var descriptionText = ""
    @State private var selected: [Song] = []
    @State private var recommendations: [Song] = []
    @State private var prompt = ""
    @State private var loadingRecommendations = false
    @State private var recommendationsLoaded = false
    @State private var searchQuery = ""
    @State private var searchResults: [Song] = []
    @State private var searching = false
    @State private var customArtworkData: Data?
    @State private var photoItem: PhotosPickerItem?
    @State private var showImagePlayground = false
    @State private var isEditingSelection = false
    @State private var errorMessage: String?

    private var selectedIds: Set<String> { Set(selected.map(\.videoId)) }
    private var canCreate: Bool { !selected.isEmpty }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    coverRow
                    TextField("Playlist name", text: $name)
                    TextField("Description (optional)", text: $descriptionText, axis: .vertical)
                        .lineLimit(1...3)
                } header: {
                    Text("Details")
                }

                Section {
                    if selected.isEmpty {
                        Text("No songs yet — add songs from the recommendations or search below.")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.subtle)
                    } else {
                        ForEach(selected) { song in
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
                            }
                        }
                        .onDelete { offsets in selected.remove(atOffsets: offsets) }
                        .onMove { from, to in selected.move(fromOffsets: from, toOffset: to) }
                    }
                } header: {
                    HStack {
                        Text("Songs (\(selected.count))")
                        Spacer()
                        if !selected.isEmpty {
                            Button(isEditingSelection ? "Done" : "Edit") {
                                isEditingSelection.toggle()
                            }
                            .font(.caption.weight(.semibold))
                            Button("Clear") {
                                selected.removeAll()
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.destructive)
                        }
                    }
                }
                .environment(\.editMode, .constant(isEditingSelection ? .active : .inactive))

                Section {
                    HStack(spacing: AppSpacing.sm) {
                        TextField("Describe the playlist — mood, activity, artists…", text: $prompt, axis: .vertical)
                            .lineLimit(1...3)
                        Button("Suggest") {
                            Task { await loadRecommendations(prompt: prompt) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || loadingRecommendations)
                    }

                    if loadingRecommendations {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else if recommendations.isEmpty {
                        Text("No suggestions yet — describe the playlist above or search for songs below.")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.subtle)
                    } else {
                        ForEach(recommendations) { song in
                            recommendationRow(song)
                        }
                        Button("Add all \(recommendations.count) songs") {
                            for song in recommendations where !selectedIds.contains(song.videoId) {
                                selected.append(song)
                            }
                            Haptics.notification(.success)
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.textAccent)
                    }
                } header: {
                    Text("Recommended for you")
                } footer: {
                    Text("Suggestions come from your listening history and the catalogue — every track is a real song you can add.")
                }

                Section {
                    TextField("Search songs", text: $searchQuery)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if searching {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        ForEach(searchResults) { song in
                            recommendationRow(song)
                        }
                    }
                } header: {
                    Text("Add songs")
                }
            }
            .navigationTitle("New Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { create() }
                        .disabled(!canCreate)
                }
            }
            .task {
                guard !recommendationsLoaded else { return }
                recommendationsLoaded = true
                await loadRecommendations(prompt: nil)
            }
            .task(id: searchQuery) {
                let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !query.isEmpty else {
                    searchResults = []
                    return
                }
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                searching = true
                defer { searching = false }
                let found = (try? await MusicCatalogSearch.shared.songs(query)) ?? []
                guard !Task.isCancelled, searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
                searchResults = found.filter { !selectedIds.contains($0.videoId) }
            }
            .onChange(of: photoItem) { item in
                guard let item else { return }
                Task {
                    do {
                        if let data = try await item.loadTransferable(type: Data.self),
                           let normalized = normalizedCoverJPEG(data) {
                            customArtworkData = normalized
                        }
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                    photoItem = nil
                }
            }
            .imagePlaygroundSheet(isPresented: $showImagePlayground) { url in
                if let data = try? Data(contentsOf: url), let normalized = normalizedCoverJPEG(data) {
                    customArtworkData = normalized
                }
            }
            .alert("Couldn't Create Playlist", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    // MARK: - Cover

    @ViewBuilder
    private var coverRow: some View {
        HStack(spacing: AppSpacing.md) {
            coverPreview
                .frame(width: 96, height: 96)
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                Text("Cover")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                Text(customArtworkData == nil ? "Automatic collage from the songs you add." : "Custom cover.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
                Menu {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label("Choose from Photos", systemImage: "photo.on.rectangle")
                    }
                    if supportsImagePlayground {
                        Button {
                            showImagePlayground = true
                        } label: {
                            Label("Create with Image Playground", systemImage: "apple.intelligence")
                        }
                    }
                    if customArtworkData != nil {
                        Button(role: .destructive) {
                            customArtworkData = nil
                        } label: {
                            Label("Use Automatic Cover", systemImage: "square.grid.2x2")
                        }
                    }
                } label: {
                    Label("Change Cover", systemImage: "photo")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var coverPreview: some View {
        if let customArtworkData, let image = UIImage(data: customArtworkData) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
        } else {
            // The automatic collage, from the songs selected so far.
            PlaylistCover(
                playlist: LocalPlaylist(id: "create-preview", name: name, songs: selected, createdAt: Date()),
                corner: AppRadius.md
            )
        }
    }

    // MARK: - Rows

    private func recommendationRow(_ song: Song) -> some View {
        let added = selectedIds.contains(song.videoId)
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
            previewButton(for: song)
            Button {
                if added {
                    selected.removeAll { $0.videoId == song.videoId }
                } else {
                    selected.append(song)
                    Haptics.selection()
                }
            } label: {
                Image(systemName: added ? "checkmark.circle.fill" : "plus.circle.fill")
                    .font(.title3)
                    .foregroundStyle(added ? AppTheme.accent : AppTheme.subtle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(added ? "Remove \(song.title)" : "Add \(song.title)")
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

    // MARK: - Data

    /** Up to 25 real songs: from the prompt when given, else from the user's own listening mixes. */
    private func loadRecommendations(prompt: String?) async {
        loadingRecommendations = true
        defer { loadingRecommendations = false }
        let store = openTuneStoreSnapshot()
        if let prompt, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let result = await LibraryIntelligence.searchWithIntelligence(prompt, in: store)
            let songs = result.recommendedSongs.isEmpty ? result.matchedSongs : result.recommendedSongs
            recommendations = Array(songs.filter { !selectedIds.contains($0.videoId) }.prefix(25))
        } else {
            let mixes = await LibraryIntelligence.generateActivityPlaylists(for: store, limitPerPlaylist: 20)
            var seen = Set<String>()
            let songs = mixes.flatMap(\.songs).filter { song in
                !selectedIds.contains(song.videoId) && seen.insert(song.videoId).inserted
            }
            recommendations = Array(songs.prefix(25))
        }
    }

    private func create() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = trimmedName.isEmpty ? "New Playlist" : trimmedName
        // Never a duplicate name: suffix until it's unique.
        var finalName = baseName
        var suffix = 2
        while library.playlists.contains(where: { $0.name == finalName }) {
            finalName = "\(baseName) (\(suffix))"
            suffix += 1
        }
        let id = library.createPlaylist(finalName)
        for song in selected {
            _ = library.add(song, to: id)
        }
        let trimmedDescription = descriptionText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDescription.isEmpty {
            library.setPlaylistDescription(id, description: trimmedDescription)
        }
        if let customArtworkData {
            do {
                try library.setPlaylistArtwork(id, imageData: customArtworkData)
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        Haptics.notification(.success)
        if let onCreate {
            onCreate(finalName)
        } else {
            openRoute?(.playlist(id: id))
        }
        dismiss()
    }
}
