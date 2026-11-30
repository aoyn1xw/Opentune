import OpenTuneCore
import SwiftUI

struct DiscoverView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @Environment(\.openRoute) private var openRoute
    @AppStorage("discovery.personalizationEnabled") private var personalizationEnabled = true

    @State private var intelligenceQuery = ""
    @State private var intelligenceResult: LibraryQueryResult?
    @State private var runningIntelligence = false
    @State private var savedPlaylistBanner: String?

    @State private var collections: [AutomaticCollection] = []
    @State private var cachedStore: LibraryStore?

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

    /** The on-disk store, built once per refresh cycle and reused by the
     * recommendations and intelligence searches in that cycle — not rebuilt
     * from disk on every access. Rebuilt by refreshLocalRecommendations on
     * appear / pull-to-refresh; a search that somehow runs first falls back
     * to a fresh snapshot. */
    private var storeSnapshot: LibraryStore {
        cachedStore ?? openTuneStoreSnapshot()
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppSpacing.lg) {
                intelligenceSection

                if personalizationEnabled {
                    if !library.intelligentMixes.isEmpty {
                        mixesSection
                    }

                    if !collections.isEmpty {
                        collectionsSection
                    }
                } else {
                    personalizationPausedCard
                }

                moodRadioSection
            }
            .padding(.vertical)
        }
        .sheet(item: $mixListSheet) { selection in
            MixListView(title: selection.title, mixes: selection.mixes)
        }
        .bottomScrollClearance()
        .background(AppTheme.background)
        .navigationTitle("Discover")
        .refreshable {
            refreshLocalRecommendations()
            await library.refreshPersonalizedDiscovery(force: true)
        }
        .task {
            refreshLocalRecommendations()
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

    // MARK: - Library Intelligence

    private var intelligenceSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: "Library Intelligence")
                .padding(.horizontal)

            VStack(alignment: .leading, spacing: AppSpacing.md) {
                HStack(spacing: AppSpacing.xs) {
                    Image(systemName: "wand.and.stars")
                        .foregroundStyle(AppTheme.accent)
                        .accessibilityHidden(true)

                    TextField("Try \"new for me\", \"chill indie\", or \"workout\"…", text: $intelligenceQuery)
                        .textFieldStyle(.plain)
                        .submitLabel(.search)
                        .onSubmit {
                            Task { await runIntelligenceSearch() }
                        }

                    if !intelligenceQuery.isEmpty {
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
                    }

                    Button {
                        Task { await runIntelligenceSearch() }
                    } label: {
                        if runningIntelligence {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title3)
                                .foregroundStyle(AppTheme.accent)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(intelligenceQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || runningIntelligence)
                    .accessibilityLabel("Search library with intelligence")
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AppSpacing.xs) {
                        ForEach(quickPrompts, id: \.self) { prompt in
                            Button {
                                Haptics.selection()
                                intelligenceQuery = prompt
                                Task { await runIntelligenceSearch() }
                            } label: {
                                Text(prompt.capitalized)
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }

                if let result = intelligenceResult {
                    intelligenceResult(result)
                }

                if let savedPlaylistBanner {
                    Label(savedPlaylistBanner, systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.success)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal)
        }
    }

    /** The intelligence result as a plain playlist-like list: title, generated playlists, Play/Save, song rows. No card-in-card nesting. */
    private func intelligenceResult(_ result: LibraryQueryResult) -> some View {
        let primarySongs = result.recommendedSongs.isEmpty ? result.matchedSongs : result.recommendedSongs
        let defaultTitle = result.generatedPlaylists.first?.title
            ?? result.suggestedSmartPlaylist?.name
            ?? intelligenceQuery.capitalized

        return VStack(alignment: .leading, spacing: AppSpacing.sm) {
            if !primarySongs.isEmpty {
                Text(defaultTitle)
                    .font(.headline)
                    .foregroundStyle(AppTheme.primaryText)
            }

            HStack(spacing: AppSpacing.xs) {
                Text(result.explanation)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                Spacer()
                if result.usedFoundationModels {
                    Label("Apple Intelligence", systemImage: "apple.intelligence")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.textAccent)
                }
            }

            if !result.generatedPlaylists.isEmpty {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text("Ready-Made Playlists")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)

                    ForEach(result.generatedPlaylists) { mix in
                        Button {
                            Haptics.selection()
                            selectedTrackSet = TrackCollectionSelection(
                                title: mix.title,
                                subtitle: mix.subtitle,
                                songs: mix.songs
                            )
                        } label: {
                            HStack(spacing: AppSpacing.sm) {
                                MixCover(songs: mix.songs)
                                    .frame(width: 40, height: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mix.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(AppTheme.primaryText)
                                        .lineLimit(1)
                                    Text("\(mix.songs.count) new songs")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.subtle)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.subtle)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let suggested = result.suggestedSmartPlaylist {
                Button {
                    Haptics.selection()
                    editingSmartPlaylist = suggested
                } label: {
                    HStack(spacing: AppSpacing.sm) {
                        Image(systemName: "list.bullet.rectangle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                            .frame(width: 40, height: 40)
                            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("View as Smart Playlist")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.primaryText)
                                .lineLimit(1)
                            Text(suggested.name)
                                .font(.caption)
                                .foregroundStyle(AppTheme.subtle)
                                .lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
                .buttonStyle(.plain)
            }

            if primarySongs.isEmpty {
                Text("No matching tracks found. Try another mood, artist, or genre.")
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
            } else {
                HStack(spacing: AppSpacing.sm) {
                    Button {
                        Haptics.impact(.light)
                        player.play(primarySongs)
                    } label: {
                        Label("Play \(primarySongs.count)", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        saveSmartResultAsPlaylist(result)
                    } label: {
                        Label("Save Playlist", systemImage: "plus.rectangle.on.folder")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }

                VStack(spacing: AppSpacing.xs) {
                    ForEach(Array(primarySongs.prefix(5).enumerated()), id: \.element.videoId) { idx, song in
                        SongRow(song: song) {
                            player.play(primarySongs, from: idx)
                        }
                    }
                }

                if primarySongs.count > 5 {
                    Button("See all \(primarySongs.count) tracks") {
                        selectedTrackSet = TrackCollectionSelection(
                            title: defaultTitle,
                            subtitle: result.explanation,
                            songs: primarySongs
                        )
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AppTheme.textAccent)
                }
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
    }

    // MARK: - Personalized Mixes

    private var mixesSection: some View {
        ShelfSection(title: "Made For You", strapline: "Personalized mixes", seeAll: {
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
                    mixCard(
                        title: mix.title,
                        subtitle: mix.subtitle,
                        songs: mix.songs,
                        count: mix.songs.count
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Automatic Collections

    private var collectionsSection: some View {
        ShelfSection(title: "Smart Collections", strapline: "From your listening", seeAll: {
            mixListSheet = MixListSelection(title: "Smart Collections", mixes: collections.map(MixListEntry.init(collection:)))
        }) {
            ForEach(collections) { collection in
                Button {
                    Haptics.selection()
                    selectedTrackSet = TrackCollectionSelection(
                        title: collection.title,
                        subtitle: collection.subtitle,
                        songs: collection.songs
                    )
                } label: {
                    mixCard(
                        title: collection.title,
                        subtitle: collection.subtitle,
                        songs: collection.songs,
                        count: collection.songs.count
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var personalizationPausedCard: some View {
        NavigationLink(destination: AppearanceView()) {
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
                }
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.subtle)
            }
            .padding(AppSpacing.md)
            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
        .accessibilityLabel("Personalization is paused. Open Settings to enable personalization.")
    }

/** A mix's own artwork: a 2×2 collage of its member tracks' artwork — never one arbitrary member track's thumbnail. Built on MosaicGridLayout like PlaylistCover, so no GeometryReader per tile. */
private struct MixCover: View {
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
                ZStack {
                    LinearGradient(colors: [AppTheme.accent.opacity(0.55), AppTheme.card], startPoint: .topLeading, endPoint: .bottomTrailing)
                    // One oversized glyph, clipped by the tile: it reads as a
                    // large note at any tile size without measuring the tile.
                    Image(systemName: "music.note.list")
                        .font(.system(size: 100, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

    @ScaledMetric(relativeTo: .subheadline) private var mixCardWidth: CGFloat = 150

    private func mixCard(title: String, subtitle: String, songs: [Song], count: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                MixCover(songs: songs)
                    .frame(width: mixCardWidth, height: mixCardWidth)

                Text("\(count)")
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
                .lineLimit(2)

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
                .lineLimit(2)
        }
        .frame(width: mixCardWidth, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(count) songs. \(subtitle)")
    }

    // MARK: - Genre & Mood Radio Starters

    private var moodRadioSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: "Mood & Genre Radios", strapline: "Instant stations")
                .padding(.horizontal)

            VStack(spacing: 0) {
                ForEach(moodStarters, id: \.title) { mood in
                    MoodRadioRow(
                        title: mood.title,
                        icon: mood.icon,
                        query: mood.query,
                        isStarting: startingRadioMood == mood.title,
                        catalogProvider: catalogProvider
                    ) {
                        Task { await startMoodRadio(title: mood.title, query: mood.query) }
                    }
                    if mood.title != moodStarters.last?.title {
                        Divider().padding(.leading, 60)
                    }
                }
            }
            .padding(.horizontal)
        }
    }

    // MARK: - Actions

    private func refreshLocalRecommendations() {
        cachedStore = openTuneStoreSnapshot()
        collections = RecommendationEngine.generateCollections(from: cachedStore!)
    }

    private func runIntelligenceSearch() async {
        let prompt = intelligenceQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        runningIntelligence = true
        savedPlaylistBanner = nil
        defer { runningIntelligence = false }

        let result = await LibraryIntelligence.searchWithIntelligence(prompt, in: storeSnapshot)
        intelligenceResult = result
    }

    private func saveSmartResultAsPlaylist(_ result: LibraryQueryResult) {
        let songsToSave = result.recommendedSongs.isEmpty ? result.matchedSongs : result.recommendedSongs
        guard !songsToSave.isEmpty else { return }
        let fallback = LibraryIntelligence.buildSmartPlaylist(from: intelligenceQuery)
        let name = result.generatedPlaylists.first?.title
            ?? result.suggestedSmartPlaylist?.name
            ?? fallback.name
        let id = library.createPlaylist(name)
        for song in songsToSave {
            _ = library.add(song, to: id)
        }
        Haptics.notification(.success)
        savedPlaylistBanner = "Saved “\(name)” with \(songsToSave.count) songs"
    }

    private func startMoodRadio(title: String, query: String) async {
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
            if let first = songs.first {
                if songs.count > 1 {
                    player.play(songs)
                } else {
                    player.play([first])
                }
            }
        } catch {
            moodError = MoodRadioError(mood: title, query: query, message: StructuredNetworkError.from(error).userMessage)
        }
    }
}

// MARK: - Helpers

private struct MoodRadioError: Identifiable {
    let id = UUID()
    let mood: String
    let query: String
    let message: String
}

/** One mood radio as a plain artwork-driven row: the first track of a lazy search supplies the artwork (the icon until it loads). No glass, no hardcoded tint — the accent is the only color. Only the tapped row is busy; a failure surfaces through the moodError alert, never through another section's state. */
private struct MoodRadioRow: View {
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
                        Artwork(url: artworkURL, size: Art.row, corner: 8)
                    } else {
                        ZStack {
                            AppTheme.card
                            Image(systemName: icon)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(AppTheme.accent)
                        }
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)

                Spacer()

                if isStarting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "play.fill")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }
            }
            .padding(.vertical, AppSpacing.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Start \(title) radio")
        .task {
            // Lazy: only rows the user scrolls to fetch, and the search cache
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
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss

    let title: String
    let subtitle: String
    let songs: [Song]

    @State private var savedBanner = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: AppSpacing.sm) {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)

                    HStack(spacing: AppSpacing.sm) {
                        Button {
                            Haptics.impact(.light)
                            player.play(songs)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            Haptics.impact(.light)
                            player.play(songs.shuffled())
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            saveAsPlaylist()
                        } label: {
                            Label("Save", systemImage: "plus.rectangle.on.folder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }

                    if savedBanner {
                        Label("Saved to Playlists", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.success)
                    }
                }
                .padding(.vertical, AppSpacing.xs)
                .listRowBackground(Color.clear)
            }

            Section {
                ForEach(Array(songs.enumerated()), id: \.element.videoId) { idx, song in
                    SongRow(song: song, number: idx + 1) {
                        player.play(songs, from: idx)
                    }
                    .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(AppTheme.background)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button("Close") { dismiss() }
            }
        }
    }

    private func saveAsPlaylist() {
        let id = library.createPlaylist(title)
        for song in songs { _ = library.add(song, to: id) }
        Haptics.notification(.success)
        savedBanner = true
    }
}
