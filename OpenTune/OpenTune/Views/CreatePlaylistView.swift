import ImagePlayground
import OpenTuneCore
import PhotosUI
import SwiftUI

struct CreatePlaylistView: View {
    @EnvironmentObject private var library: Library
    @PlayerHandle private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openRoute) private var openRoute
    @Environment(\.supportsImagePlayground) private var supportsImagePlayground
    @StateObject private var previews = PreviewCoordinator()

    let initialSongs: [Song]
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
    @State private var suggestionsExpanded = false
    @State private var showingGenerator = false
    @State private var loadingRecommendations = false
    @State private var recommendationsLoaded = false
    @State private var searchQuery = ""
    @State private var searchResults: [Song] = []
    @State private var searching = false
    @State private var customArtworkData: Data?
    @State private var photoItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var showImagePlayground = false
    @State private var isEditingSelection = false
    @State private var errorMessage: String?

    private var canCreate: Bool { !selected.isEmpty }

    var body: some View {
        let selectedIds = Set(selected.map(\.videoId))
        return NavigationStack {
            List {
                detailsSection
                generateSection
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
                await loadRecommendations()
            }
            .sheet(isPresented: $showingGenerator) {
                GeneratePlaylistView { generated in
                    let known = Set(selected.map(\.videoId))
                    selected.append(contentsOf: generated.songs.filter { !known.contains($0.videoId) })
                    if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { name = generated.title }
                    if descriptionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { descriptionText = generated.summary }
                }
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
            .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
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
                Label("Generate a playlist, or add songs from the suggestions and search below.", systemImage: "music.note.list")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
            } else {
                ForEach(selected.indexed) { entry in
                    songRow(entry.song) { EmptyView() }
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

    private var generateSection: some View {
        Section {
            Button {
                Haptics.selection()
                showingGenerator = true
            } label: {
                HStack(spacing: AppSpacing.sm) {
                    IntelligenceSymbol(size: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Generate Playlist")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(AppTheme.primaryText)
                        Text("Describe it and pick genres, languages and more")
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.subtle)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("create-playlist-generate")
        }
    }

    private func suggestionsSection(_ selectedIds: Set<String>) -> some View {
        Section {
            DisclosureGroup(isExpanded: $suggestionsExpanded) {
                if recommendations.isEmpty {
                    Text(loadingRecommendations ? "Finding songs you might like…" : "No suggestions yet — search below to add songs.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                } else {
                    ForEach(recommendations.indexed) { entry in
                        recommendationRow(entry.song, added: selectedIds.contains(entry.song.videoId))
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
            } label: {
                HStack(spacing: AppSpacing.xs) {
                    Label("Suggested Songs", systemImage: "sparkles")
                        .foregroundStyle(AppTheme.primaryText)
                    Spacer(minLength: 0)
                    if loadingRecommendations {
                        ProgressView()
                            .controlSize(.small)
                    } else if !recommendations.isEmpty {
                        Text("\(recommendations.count)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
            }
        } footer: {
            Text("Up to 25 songs picked from your listening history and the catalogue. Expand to add them.")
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
            ForEach(searchResults.indexed) { entry in
                recommendationRow(entry.song, added: selectedIds.contains(entry.song.videoId))
            }
        } header: {
            Text("Search")
        }
    }

    private var coverPicker: some View {
        VStack(spacing: AppSpacing.xs) {
            coverPreview
                .frame(width: 160, height: 160)
                .shadow(color: .black.opacity(0.2), radius: 14, y: 8)
                .overlay(alignment: .bottomTrailing) {
                    Menu {
                        Button {
                            showPhotoPicker = true
                        } label: {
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
            PlaylistCover(
                playlist: LocalPlaylist(id: "create-preview", name: name, songs: selected, createdAt: Date()),
                corner: AppRadius.lg
            )
        }
    }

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

    private func loadRecommendations() async {
        loadingRecommendations = true
        defer { loadingRecommendations = false }
        let mixes = await LibraryIntelligence.generateActivityPlaylists(for: library.intelligenceStore, limitPerPlaylist: 20)
        let selectedIds = Set(selected.map(\.videoId))
        var seen = Set<String>()
        let songs = mixes.flatMap(\.songs).filter { song in
            !selectedIds.contains(song.videoId) && seen.insert(song.videoId).inserted
        }
        recommendations = Array(songs.prefix(25))
    }

    private func create() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = trimmedName.isEmpty ? "New Playlist" : trimmedName
        var finalName = baseName
        var suffix = 2
        while library.playlists.contains(where: { $0.name == finalName }) {
            finalName = "\(baseName) (\(suffix))"
            suffix += 1
        }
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
