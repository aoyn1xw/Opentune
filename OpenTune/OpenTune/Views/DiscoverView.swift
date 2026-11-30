import OpenTuneCore
import SwiftUI

/**
 * Discover, top to bottom:
 *
 * 1. Ask — a Library Intelligence prompt with quick suggestions; its answer
 *    appears directly under it.
 * 2. Made For You — personalized mixes.
 * 3. Smart Collections — collections built from the listener's own library.
 * 4. Moods & Genres — a grid of radio starters.
 *
 * Every shelf comes from real listening data or the catalogue; a section with
 * nothing to show is left out rather than padded.
 */
struct DiscoverView: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    @Environment(\.openSettings) private var openSettings
    @AppStorage("discovery.personalizationEnabled") private var personalizationEnabled = true

    @State private var intelligenceQuery = ""
    @State private var intelligenceResult: LibraryQueryResult?
    @State private var runningIntelligence = false
    @State private var savedPlaylistBanner: String?
    @FocusState private var promptFocused: Bool

    @State private var startingRadioMood: String?
    @State private var moodError: MoodRadioError?
    @State private var selectedTrackSet: TrackCollectionSelection?
    @State private var editingSmartPlaylist: SmartPlaylist?
    @State private var mixListSheet: MixListSelection?

    private let catalogProvider = InnertubeCatalogProvider()

    private let quickPrompts = [
        "new for me",
        "late night vibes",
        "focus flow",
        "workout energy",
        "most played",
        "forgotten"
    ]

    private let moodStarters: [(title: String, icon: String, query: String)] = [
        ("Chill", "moon.stars.fill", "chill ambient beats"),
        ("Focus", "brain.head.profile", "deep focus instrumental"),
        ("Workout", "figure.run", "high energy workout mix"),
        ("Late Night", "sparkles", "late night lo-fi soul"),
        ("Indie", "guitars.fill", "indie alternative mix"),
        ("Electronic", "waveform.path", "electronic dance mix"),
        ("Jazz", "music.quarternote.3", "modern jazz instrumental"),
        ("Classical", "pianokeys", "classical piano essentials"),
    ]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppSpacing.xl) {
                askSection

                if personalizationEnabled {
                    if !library.intelligentMixes.isEmpty {
                        mixesSection
                    }

                    if !library.automaticCollections.isEmpty {
                        collectionsSection
                    }
                } else {
                    personalizationPausedCard
                }

                moodRadioSection
            }
            .padding(.vertical, AppSpacing.md)
        }
        .scrollDismissesKeyboard(.immediately)
        .sheet(item: $mixListSheet) { selection in
            MixListView(title: selection.title, mixes: selection.mixes)
        }
        .bottomScrollClearance()
        .background(AppTheme.background)
        .navigationTitle("Discover")
        .refreshable {
            await library.refreshPersonalizedDiscovery(force: true)
        }
        .task {
            await library.refreshPersonalizedDiscovery()
        }
        .sheet(item: $selectedTrackSet) { selection in
            NavigationStack {
                TrackCollectionDetailView(
                    title: selection.title,
                    subtitle: selection.subtitle,
                    songs: selection.songs
                )
            }
        }
        .sheet(item: $editingSmartPlaylist) { suggested in
            SmartPlaylistEditorSheet(existing: suggested) { name, rules, matchAll in
                // The suggestion is a proposal, never saved: saving creates it.
                library.createSmartPlaylist(name: name, rules: rules, matchAll: matchAll)
                savedPlaylistBanner = "Saved smart playlist “\(name)”"
                editingSmartPlaylist = nil
            }
        }
        .alert("Couldn't Start Radio", isPresented: Binding(
            get: { moodError != nil },
            set: { if !$0 { moodError = nil } }
        )) {
            Button("Try Again") {
                if let error = moodError {
                    moodError = nil
                    Task { await startMoodRadio(title: error.mood, query: error.query) }
                }
            }
            Button("OK", role: .cancel) { moodError = nil }
        } message: {
            Text(moodError?.message ?? "")
        }
    }

    // MARK: - Ask (Library Intelligence)

    private var askSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: "Ask for Music", strapline: "Describe a mood, an activity, or an artist")
                .padding(.horizontal)

            promptField
                .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AppSpacing.xs) {
                    ForEach(quickPrompts, id: \.self) { prompt in
                        FilterChip(title: prompt.capitalized, isSelected: intelligenceQuery == prompt) {
                            intelligenceQuery = prompt
                            Task { await runIntelligenceSearch() }
                        }
                    }
                }
                .padding(.horizontal)
            }

            if let result = intelligenceResult {
                intelligenceResult(result)
                    .padding(AppSpacing.md)
                    .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
                    .padding(.horizontal)
                    .transition(.opacity)
            }

            if let savedPlaylistBanner {
                Label(savedPlaylistBanner, systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.success)
                    .padding(.horizontal)
            }
        }
    }

    private var promptField: some View {
        HStack(spacing: AppSpacing.xs) {
            Image(systemName: "wand.and.stars")
                .foregroundStyle(AppTheme.textAccent)
                .accessibilityHidden(true)

            TextField("Try “chill indie” or “workout”", text: $intelligenceQuery)
                .textFieldStyle(.plain)
                .submitLabel(.search)
                .focused($promptFocused)
                .onSubmit {
                    Task { await runIntelligenceSearch() }
                }

            if runningIntelligence {
                ProgressView()
                    .controlSize(.small)
            } else if !intelligenceQuery.isEmpty {
                Button {
                    intelligenceQuery = ""
                    intelligenceResult = nil
                    savedPlaylistBanner = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(AppTheme.subtle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear prompt")

                Button {
                    Task { await runIntelligenceSearch() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .foregroundStyle(AppTheme.textAccent)
                }
                .buttonStyle(.plain)
                .disabled(intelligenceQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Search library with intelligence")
            }
        }
        .padding(.horizontal, AppSpacing.md)
        .frame(minHeight: 48)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
    }

    /** The intelligence answer: title and explanation, Play / Save, the first five songs, then the ready-made playlists and the smart-playlist proposal. */
    private func intelligenceResult(_ result: LibraryQueryResult) -> some View {
        let primarySongs = result.recommendedSongs.isEmpty ? result.matchedSongs : result.recommendedSongs
        let defaultTitle = result.generatedPlaylists.first?.title
            ?? result.suggestedSmartPlaylist?.name
            ?? intelligenceQuery.capitalized

        return VStack(alignment: .leading, spacing: AppSpacing.md) {
            HStack(alignment: .top, spacing: AppSpacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    if !primarySongs.isEmpty {
                        Text(defaultTitle)
                            .font(.headline)
                            .foregroundStyle(AppTheme.primaryText)
                    }
                    Text(result.explanation)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                    if result.usedFoundationModels {
                        Label("Apple Intelligence", systemImage: "apple.intelligence")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(AppTheme.textAccent)
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
                if !primarySongs.isEmpty {
                    HStack(spacing: AppSpacing.xs) {
                        Button {
                            saveSmartResultAsPlaylist(result)
                        } label: {
                            Image(systemName: "plus")
                                .font(.body.weight(.semibold))
                                .frame(width: 40, height: 40)
                                .background(AppTheme.elevatedSurface, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AppTheme.primaryText)
                        .accessibilityLabel("Save as playlist")

                        Button {
                            Haptics.impact(.light)
                            player.play(primarySongs)
                        } label: {
                            Image(systemName: "play.fill")
                                .font(.body.weight(.bold))
                                .frame(width: 40, height: 40)
                                .background(AppTheme.accent, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                        .accessibilityLabel("Play \(primarySongs.count) songs")
                    }
                }
            }

            if primarySongs.isEmpty {
                Text("No matching tracks found. Try another mood, artist, or genre.")
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
            } else {
                VStack(spacing: AppSpacing.xs) {
                    ForEach(Array(primarySongs.prefix(5)).indexed) { entry in
                        SongRow(song: entry.song) {
                            player.play(primarySongs, from: entry.index)
                        }
                    }
                }

                if primarySongs.count > 5 {
                    Button {
                        selectedTrackSet = TrackCollectionSelection(
                            title: defaultTitle,
                            subtitle: result.explanation,
                            songs: primarySongs
                        )
                    } label: {
                        HStack {
                            Text("See all \(primarySongs.count) tracks")
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.semibold))
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.textAccent)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if !result.generatedPlaylists.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: AppSpacing.sm) {
                    Text("Ready-Made Playlists")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)

                    ForEach(result.generatedPlaylists) { mix in
                        resultLinkRow(
                            title: mix.title,
                            subtitle: "\(mix.songs.count) new songs",
                            leading: { MixCover(songs: mix.songs) }
                        ) {
                            selectedTrackSet = TrackCollectionSelection(
                                title: mix.title,
                                subtitle: mix.subtitle,
                                songs: mix.songs
                            )
                        }
                    }
                }
            }

            if let suggested = result.suggestedSmartPlaylist {
                Divider()
                resultLinkRow(
                    title: "Save as Smart Playlist",
                    subtitle: suggested.name,
                    leading: {
                        Image(systemName: "list.bullet.rectangle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textAccent)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(AppTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                ) {
                    editingSmartPlaylist = suggested
                }
            }
        }
    }

    /** One tappable row inside the intelligence answer: a 44 pt leading tile, title, subtitle, chevron. */
    private func resultLinkRow<Leading: View>(
        title: String,
        subtitle: String,
        @ViewBuilder leading: () -> Leading,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            HStack(spacing: AppSpacing.sm) {
                leading()
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.subtle)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Personalized Mixes

    private var mixesSection: some View {
        ShelfSection(title: "Made For You", seeAll: {
            mixListSheet = MixListSelection(title: "Made For You", mixes: library.intelligentMixes.map(MixListEntry.init(mix:)))
        }) {
            ForEach(library.intelligentMixes) { mix in
                Button {
                    Haptics.selection()
                    selectedTrackSet = TrackCollectionSelection(
                        title: mix.title,
                        subtitle: mix.subtitle,
                        songs: mix.songs
                    )
                } label: {
                    MixCard(title: mix.title, subtitle: mix.subtitle, songs: mix.songs)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Automatic Collections

    private var collectionsSection: some View {
        ShelfSection(title: "Smart Collections", seeAll: {
            mixListSheet = MixListSelection(title: "Smart Collections", mixes: library.automaticCollections.map(MixListEntry.init(collection:)))
        }) {
            ForEach(library.automaticCollections) { collection in
                Button {
                    Haptics.selection()
                    selectedTrackSet = TrackCollectionSelection(
                        title: collection.title,
                        subtitle: collection.subtitle,
                        songs: collection.songs
                    )
                } label: {
                    MixCard(title: collection.title, subtitle: collection.subtitle, songs: collection.songs)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var personalizationPausedCard: some View {
        Button {
            openSettings?()
        } label: {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.title3)
                    .foregroundStyle(AppTheme.subtle)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Personalization is paused")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                    Text("Enable personalization in Settings to see custom mixes and smart collections.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.subtle)
            }
            .padding(AppSpacing.md)
            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
        .accessibilityLabel("Personalization is paused. Open Settings to enable personalization.")
    }

    // MARK: - Genre & Mood Radio Starters

    private var moodRadioSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: "Moods & Genres", strapline: "Start a radio")
                .padding(.horizontal)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 150), spacing: AppSpacing.sm)],
                spacing: AppSpacing.sm
            ) {
                ForEach(moodStarters, id: \.title) { mood in
                    MoodRadioTile(
                        title: mood.title,
                        icon: mood.icon,
                        query: mood.query,
                        isStarting: startingRadioMood == mood.title,
                        catalogProvider: catalogProvider
                    ) {
                        Task { await startMoodRadio(title: mood.title, query: mood.query) }
                    }
                }
            }
            .padding(.horizontal)
        }
    }

    // MARK: - Actions

    private func runIntelligenceSearch() async {
        let prompt = intelligenceQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !runningIntelligence else { return }
        promptFocused = false
        runningIntelligence = true
        savedPlaylistBanner = nil
        defer { runningIntelligence = false }

        // The library's own store: no second copy decoded from disk per search.
        let result = await LibraryIntelligence.searchWithIntelligence(prompt, in: library.intelligenceStore)
        withAnimation(.easeInOut(duration: 0.2)) { intelligenceResult = result }
    }

    private func saveSmartResultAsPlaylist(_ result: LibraryQueryResult) {
        let songsToSave = result.recommendedSongs.isEmpty ? result.matchedSongs : result.recommendedSongs
        guard !songsToSave.isEmpty else { return }
        let fallback = LibraryIntelligence.buildSmartPlaylist(from: intelligenceQuery)
        let name = result.generatedPlaylists.first?.title
            ?? result.suggestedSmartPlaylist?.name
            ?? fallback.name
        // One write for the whole list, not one save and refresh per song.
        library.createPlaylist(name, songs: songsToSave)
        Haptics.notification(.success)
        savedPlaylistBanner = "Saved “\(name)” with \(songsToSave.count) songs"
    }

    private func startMoodRadio(title: String, query: String) async {
        guard startingRadioMood == nil else { return }
        startingRadioMood = title
        defer { startingRadioMood = nil }
        do {
            let results = try await catalogProvider.search(query)
            let songs: [Song] = results.compactMap { result in
                switch result {
                case let .topTrack(song), let .track(song):
                    return song
                case .browse:
                    return nil
                }
            }
            if !songs.isEmpty {
                player.play(songs)
            }
        } catch {
            moodError = MoodRadioError(mood: title, query: query, message: StructuredNetworkError.from(error).userMessage)
        }
    }
}

// MARK: - Mix Cover & Card

/** A mix's own artwork: a 2×2 collage of its member tracks' artwork — never one arbitrary member track's thumbnail. Built on MosaicGridLayout like PlaylistCover, so no GeometryReader per tile. */
struct MixCover: View {
    let songs: [Song]
    var corner: CGFloat = AppRadius.sm

    private var thumbnails: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for song in songs {
            guard let url = song.thumbnailUrl, !url.isEmpty, seen.insert(url).inserted else { continue }
            out.append(url)
            if out.count == 4 { break }
        }
        return out
    }

    var body: some View {
        let thumbs = thumbnails
        Group {
            if thumbs.count >= 2 {
                MosaicGridLayout {
                    ForEach(0..<4, id: \.self) { i in
                        Artwork(url: thumbs[i % thumbs.count], size: Art.row, corner: 0)
                    }
                }
            } else if let first = thumbs.first {
                Artwork(url: first, size: Art.card, corner: 0)
            } else {
                EmptyCoverFallback()
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/** A mix or collection in a shelf: collage cover with its song count, title, and one line of subtitle. */
private struct MixCard: View {
    let title: String
    let subtitle: String
    let songs: [Song]
    @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                MixCover(songs: songs, corner: AppRadius.md)
                    .frame(width: width, height: width)

                Text("\(songs.count)")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(AppSpacing.xs)
            }

            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(1)

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
                .lineLimit(2)
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(songs.count) songs. \(subtitle)")
    }
}

// MARK: - Helpers

private struct MoodRadioError: Identifiable {
    let id = UUID()
    let mood: String
    let query: String
    let message: String
}

/** One mood radio as a tile: the first track of a lazy search supplies the artwork (the icon until it loads), with the name over a scrim. No hardcoded tint — the accent is the only colour. Only the tapped tile is busy; a failure surfaces through the moodError alert, never through another section's state. */
private struct MoodRadioTile: View {
    let title: String
    let icon: String
    let query: String
    let isStarting: Bool
    let catalogProvider: InnertubeCatalogProvider
    var onTap: () -> Void

    @State private var artworkURL: String?

    var body: some View {
        Button {
            Haptics.impact(.light)
            onTap()
        } label: {
            HStack(spacing: AppSpacing.sm) {
                Group {
                    if let artworkURL {
                        Artwork(url: artworkURL, size: Art.row, corner: 10)
                    } else {
                        Image(systemName: icon)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(AppTheme.textAccent)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(AppTheme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .frame(width: 48, height: 48)

                Text(LocalizedStringKey(title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer(minLength: 0)

                if isStarting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "play.fill")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }
            }
            .padding(AppSpacing.xs)
            .padding(.trailing, AppSpacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Start \(title) radio")
        .task {
            // Lazy: only tiles the user scrolls to fetch, and the search cache
            // dedups the tap's identical query for 3 minutes.
            guard artworkURL == nil else { return }
            guard let results = try? await catalogProvider.search(query) else { return }
            artworkURL = results.compactMap { result in
                switch result {
                case let .topTrack(song), let .track(song): return song.thumbnailUrl
                case .browse: return nil
                }
            }.first
        }
    }
}

private struct MixListSelection: Identifiable {
    let id = UUID()
    let title: String
    let mixes: [MixListEntry]
}

private struct MixListEntry: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let songs: [Song]

    init(mix: IntelligentMix) {
        id = mix.id
        title = mix.title
        subtitle = mix.subtitle
        songs = mix.songs
    }

    init(collection: AutomaticCollection) {
        id = collection.id
        title = collection.title
        subtitle = collection.subtitle
        songs = collection.songs
    }
}

/** A shelf's full list of mixes/collections. Rows push the detail view in this sheet's own NavigationStack — no second sheet. */
private struct MixListView: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let mixes: [MixListEntry]

    var body: some View {
        NavigationStack {
            List(mixes) { mix in
                NavigationLink(destination: TrackCollectionDetailView(title: mix.title, subtitle: mix.subtitle, songs: mix.songs)) {
                    HStack(spacing: AppSpacing.sm) {
                        MixCover(songs: mix.songs)
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mix.title)
                                .font(.body.weight(.medium))
                                .foregroundStyle(AppTheme.primaryText)
                                .lineLimit(2)
                            Text(mix.subtitle)
                                .font(.caption)
                                .foregroundStyle(AppTheme.subtle)
                                .lineLimit(1)
                        }
                    }
                }
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(AppTheme.background)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct TrackCollectionSelection: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String
    let songs: [Song]
}

private struct TrackCollectionDetailView: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss

    let title: String
    let subtitle: String
    let songs: [Song]

    @State private var saved = false

    private var durationText: String {
        let totalMs = songs.reduce(Int64(0)) { $0 + $1.durationMs }
        return totalMs > 0 ? formatTime(Double(totalMs) / 1000) : ""
    }

    var body: some View {
        List {
            DetailHeader(
                cover: { MixCover(songs: songs, corner: AppRadius.md) },
                title: title,
                subtitle: subtitle,
                countText: songCount(songs.count),
                durationText: durationText,
                isExplicit: false,
                showsDownload: true,
                allDownloaded: !songs.isEmpty && songs.allSatisfy { library.isDownloaded($0) },
                isEmpty: songs.isEmpty,
                onPlay: { player.play(songs) },
                onShuffle: { player.play(songs.shuffled()) },
                onDownload: { library.downloadAll(songs) }
            )
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            ForEach(songs.indexed) { entry in
                SongRow(song: entry.song, number: entry.index + 1) {
                    player.play(songs, from: entry.index)
                }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .artworkBackdrop(songs.first?.thumbnailUrl)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Close")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    saveAsPlaylist()
                } label: {
                    Image(systemName: saved ? "checkmark" : "plus")
                }
                .disabled(saved || songs.isEmpty)
                .accessibilityLabel(saved ? "Saved to Playlists" : "Save as playlist")
            }
        }
    }

    private func saveAsPlaylist() {
        // One write for the whole list, not one save and refresh per song.
        library.createPlaylist(title, songs: songs)
        Haptics.notification(.success)
        saved = true
    }
}
