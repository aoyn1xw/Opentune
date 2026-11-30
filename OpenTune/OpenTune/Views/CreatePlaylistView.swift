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
    @PlayerHandle private var player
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

    private var canCreate: Bool { !selected.isEmpty }

    var body: some View {
        // Built once per body: every row asks whether its song is selected.
        let selectedIds = Set(selected.map(\.videoId))
        return NavigationStack {
            List {
                detailsSection
                songsSection
                suggestionsSection(selectedIds)
                searchSection(selectedIds)
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("New Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { create() }
                        .fontWeight(.semibold)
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
                searchResults = found
            }
            .onChange(of: photoItem) { _, item in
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

    // MARK: - Sections

    /** Cover, name and description: the cover is centred with its picker on it, the fields sit under it as one card. */
    @ViewBuilder
    private var detailsSection: some View {
        Section {
            coverPicker
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: AppSpacing.xs, leading: 0, bottom: AppSpacing.xs, trailing: 0))
                .listRowSeparator(.hidden)
        }

        Section {
            TextField("Playlist name", text: $name)
                .font(.headline)
            TextField("Description (optional)", text: $descriptionText, axis: .vertical)
                .lineLimit(1...3)
        }
    }

    private var songsSection: some View {
        Section {
            if selected.isEmpty {
                Label("Add songs from the suggestions or search below.", systemImage: "music.note.list")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
            } else {
                ForEach(selected) { song in
                    songRow(song) { EmptyView() }
                }
                .onDelete { offsets in selected.remove(atOffsets: offsets) }
                .onMove { from, to in selected.move(fromOffsets: from, toOffset: to) }
            }
        } header: {
            HStack {
                Text("Songs")
                if !selected.isEmpty {
                    Text("\(selected.count)")
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.subtle)
                }
                Spacer()
                if !selected.isEmpty {
                    Button {
                        isEditingSelection.toggle()
                    } label: {
                        Image(systemName: isEditingSelection ? "checkmark" : "arrow.up.arrow.down")
                    }
                    .accessibilityLabel(isEditingSelection ? "Done reordering" : "Reorder or remove songs")
                    Button(role: .destructive) {
                        selected.removeAll()
                        isEditingSelection = false
                    } label: {
                        Image(systemName: "trash")
                    }
                    .foregroundStyle(AppTheme.destructive)
                    .accessibilityLabel("Remove all songs")
                    .padding(.leading, AppSpacing.sm)
                }
            }
        }
        .environment(\.editMode, .constant(isEditingSelection ? .active : .inactive))
    }

    private func suggestionsSection(_ selectedIds: Set<String>) -> some View {
        Section {
            HStack(spacing: AppSpacing.xs) {
                Image(systemName: "wand.and.stars")
                    .foregroundStyle(AppTheme.textAccent)
                    .accessibilityHidden(true)
                TextField("Describe it — mood, activity, artists…", text: $prompt, axis: .vertical)
                    .lineLimit(1...3)
                    .submitLabel(.search)
                if loadingRecommendations {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button {
                        Task { await loadRecommendations(prompt: prompt) }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.textAccent)
                    .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Suggest songs")
                }
            }

            if recommendations.isEmpty {
                if !loadingRecommendations {
                    Text("No suggestions yet — describe the playlist above, or search below.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
            } else {
                ForEach(recommendations) { song in
                    recommendationRow(song, added: selectedIds.contains(song.videoId))
                }
                if recommendations.contains(where: { !selectedIds.contains($0.videoId) }) {
                    Button {
                        selected.append(contentsOf: recommendations.filter { !selectedIds.contains($0.videoId) })
                        Haptics.notification(.success)
                    } label: {
                        Label("Add all \(recommendations.count) songs", systemImage: "plus.circle")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(AppTheme.textAccent)
                }
            }
        } header: {
            Text("Suggestions")
        } footer: {
            Text("Suggestions come from your listening history and the catalogue — every track is a real song you can add.")
        }
    }

    private func searchSection(_ selectedIds: Set<String>) -> some View {
        Section {
            HStack(spacing: AppSpacing.xs) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(AppTheme.subtle)
                    .accessibilityHidden(true)
                TextField("Search songs", text: $searchQuery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if searching {
                    ProgressView()
                        .controlSize(.small)
                } else if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(AppTheme.subtle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            ForEach(searchResults) { song in
                recommendationRow(song, added: selectedIds.contains(song.videoId))
            }
        } header: {
            Text("Search")
        }
    }

    // MARK: - Cover

    /** The cover with its picker menu on the corner: tap the badge to choose a photo, create one, or go back to the automatic collage. */
    private var coverPicker: some View {
        VStack(spacing: AppSpacing.xs) {
            coverPreview
                .frame(width: 160, height: 160)
                .shadow(color: .black.opacity(0.2), radius: 14, y: 8)
                .overlay(alignment: .bottomTrailing) {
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
                        Image(systemName: "camera.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.primaryText)
                            .frame(width: 40, height: 40)
                            .liquidGlass(in: Circle(), interactive: true)
                    }
                    .offset(x: 10, y: 10)
                    .accessibilityLabel("Change cover")
                }

            Text(customArtworkData == nil ? "Automatic collage from the songs you add" : "Custom cover")
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
                .padding(.top, AppSpacing.xs)
        }
    }

    @ViewBuilder
    private var coverPreview: some View {
        if let customArtworkData, let image = UIImage(data: customArtworkData) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 160, height: 160)
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
        } else {
            // The automatic collage, from the songs selected so far.
            PlaylistCover(
                playlist: LocalPlaylist(id: "create-preview", name: name, songs: selected, createdAt: Date()),
                corner: AppRadius.lg
            )
        }
    }

    // MARK: - Rows

    /** Artwork, title, artist, the preview button, then whatever the caller puts on the trailing edge. */
    private func songRow<Trailing: View>(_ song: Song, @ViewBuilder trailing: () -> Trailing) -> some View {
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
            PreviewButton(song: song, previews: previews)
            trailing()
        }
    }

    private func recommendationRow(_ song: Song, added: Bool) -> some View {
        songRow(song) {
            Button {
                if added {
                    selected.removeAll { $0.videoId == song.videoId }
                } else {
                    selected.append(song)
                    Haptics.selection()
                }
            } label: {
                Image(systemName: added ? "checkmark.circle.fill" : "plus.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(added ? AppTheme.subtle : AppTheme.textAccent)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(added ? "Remove \(song.title)" : "Add \(song.title)")
        }
    }

    // MARK: - Data

    /** Up to 25 real songs: from the prompt when given, else from the user's own listening mixes. */
    private func loadRecommendations(prompt: String?) async {
        loadingRecommendations = true
        defer { loadingRecommendations = false }
        // The library's own store: no second copy decoded from disk.
        let store = library.intelligenceStore
        if let prompt, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let result = await LibraryIntelligence.searchWithIntelligence(prompt, in: store)
            let songs = result.recommendedSongs.isEmpty ? result.matchedSongs : result.recommendedSongs
            let selectedIds = Set(selected.map(\.videoId))
            recommendations = Array(songs.filter { !selectedIds.contains($0.videoId) }.prefix(25))
        } else {
            let mixes = await LibraryIntelligence.generateActivityPlaylists(for: store, limitPerPlaylist: 20)
            let selectedIds = Set(selected.map(\.videoId))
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
        // One write for the name, description and every song — not a save
        // and a full library refresh per song.
        let trimmedDescription = descriptionText.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = library.createPlaylist(
            finalName,
            description: trimmedDescription.isEmpty ? nil : trimmedDescription,
            songs: selected
        )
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
