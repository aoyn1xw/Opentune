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
    @State private var browseShelves: [HomeShelf] = []
    @State private var loadingShelves = false
    @State private var shelfError: StructuredNetworkError?
    @State private var isOnline = true

    @State private var startingRadioMood: String?
    @State private var selectedTrackSet: TrackCollectionSelection?

    private let catalogProvider = InnertubeCatalogProvider()

    private let quickPrompts = [
        "new for me",
        "late night vibes",
        "focus flow",
        "workout energy",
        "most played",
        "forgotten"
    ]

    private let moodStarters: [(title: String, icon: String, query: String, tint: Color)] = [
        ("Chill", "moon.stars.fill", "chill ambient beats", .indigo),
        ("Focus", "brain.head.profile", "deep focus instrumental", .cyan),
        ("Workout", "figure.run", "high energy workout mix", .orange),
        ("Late Night", "sparkles", "late night lo-fi soul", .purple),
        ("Indie", "guitars.fill", "indie alternative mix", .emeraldColor),
        ("Electronic", "waveform.path", "electronic dance mix", .pink),
        ("Jazz", "music.quarternote.3", "modern jazz instrumental", .amberColor),
        ("Classical", "pianokeys", "classical piano essentials", .teal)
    ]

    private var storeSnapshot: LibraryStore {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune")
        return LibraryStore(directory: dir)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppSpacing.lg) {
                intelligenceSection

                if personalizationEnabled {
                    if !library.recommendedSongs.isEmpty || library.loadingRecommendations {
                        recommendedSongsSection
                    }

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

                browseShelvesSection
            }
            .padding(.vertical)
        }
        .background(AppTheme.background)
        .navigationTitle("Discover")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                NavigationLink {
                    AppearanceView()
                } label: {
                    Image(systemName: "gearshape")
                        .accessibilityLabel("Settings")
                }
            }
        }
        .refreshable {
            refreshLocalRecommendations()
            await library.refreshPersonalizedDiscovery(force: true)
            await loadBrowseShelves()
        }
        .task {
            refreshLocalRecommendations()
            await library.refreshPersonalizedDiscovery()
            if browseShelves.isEmpty {
                await loadBrowseShelves()
            }
        }
        .task {
            for await status in await NetworkMonitor.shared.updates() {
                let wasOffline = !isOnline
                isOnline = status.isConnected
                if wasOffline && status.isConnected && browseShelves.isEmpty {
                    await loadBrowseShelves()
                }
            }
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
    }

    // MARK: - Library Intelligence

    private var intelligenceSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: "Library Intelligence", strapline: "Discover new tracks or generate a playlist")
                .padding(.horizontal)

            VStack(alignment: .leading, spacing: AppSpacing.sm) {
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
                .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous), interactive: true)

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
                                    .foregroundStyle(AppTheme.primaryText)
                                    .padding(.horizontal, AppSpacing.sm)
                                    .padding(.vertical, 6)
                                    .liquidGlass(in: Capsule(), interactive: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let result = intelligenceResult {
                    intelligenceResultCard(result)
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

    private func intelligenceResultCard(_ result: LibraryQueryResult) -> some View {
        let primarySongs = result.recommendedSongs.isEmpty ? result.matchedSongs : result.recommendedSongs
        let defaultTitle = result.generatedPlaylists.first?.title
            ?? result.suggestedSmartPlaylist?.name
            ?? intelligenceQuery.capitalized

        return VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack(spacing: AppSpacing.xs) {
                Text(result.explanation)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.primaryText)
                Spacer()
                if result.usedFoundationModels {
                    Label("Apple Intelligence", systemImage: "apple.intelligence")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                }
            }

            if !result.generatedPlaylists.isEmpty {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text("Ready-Made Playlists")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.subtle)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: AppSpacing.sm) {
                            ForEach(result.generatedPlaylists) { mix in
                                Button {
                                    Haptics.selection()
                                    selectedTrackSet = TrackCollectionSelection(
                                        title: mix.title,
                                        subtitle: mix.subtitle,
                                        songs: mix.songs
                                    )
                                } label: {
                                    HStack(spacing: AppSpacing.xs) {
                                        Artwork(url: mix.songs.first?.thumbnailUrl, size: Art.row, corner: AppRadius.sm)
                                            .frame(width: 40, height: 40)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(mix.title)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(AppTheme.primaryText)
                                                .lineLimit(1)
                                            Text("\(mix.songs.count) new songs")
                                                .font(.caption2)
                                                .foregroundStyle(AppTheme.subtle)
                                        }
                                    }
                                    .padding(AppSpacing.xs)
                                    .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous), interactive: true)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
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
                    }
                    .liquidGlassButton(prominent: true)

                    Button {
                        saveSmartResultAsPlaylist(result)
                    } label: {
                        Label("Save Playlist", systemImage: "plus.rectangle.on.folder")
                            .font(.subheadline.weight(.semibold))
                    }
                    .liquidGlassButton(prominent: false)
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
                    .foregroundStyle(AppTheme.accent)
                }
            }
        }
        .padding(AppSpacing.md)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
    }

    // MARK: - Recommended For You (New Tracks Outside Library)

    private var recommendedSongsSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(title: "Recommended For You", strapline: "New tracks outside your library")
                Spacer()
                Button {
                    Haptics.selection()
                    Task { await library.refreshPersonalizedDiscovery(force: true) }
                } label: {
                    if library.loadingRecommendations {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                    }
                }
                .buttonStyle(.plain)
                .disabled(library.loadingRecommendations)
                .accessibilityLabel("Refresh recommendations")
            }
            .padding(.horizontal)

            if library.recommendedSongs.isEmpty {
                HStack(spacing: AppSpacing.sm) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Finding new tracks based on your listening…")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.subtle)
                }
                .padding(AppSpacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
                .padding(.horizontal)
            } else {
                VStack(alignment: .leading, spacing: AppSpacing.sm) {
                    HStack(spacing: AppSpacing.sm) {
                        Button {
                            Haptics.impact(.light)
                            player.play(library.recommendedSongs)
                        } label: {
                            Label("Play \(library.recommendedSongs.count)", systemImage: "play.fill")
                                .font(.subheadline.weight(.semibold))
                        }
                        .liquidGlassButton(prominent: true)

                        Button {
                            let title = "Recommended For You"
                            let id = library.createPlaylist(title)
                            for song in library.recommendedSongs { _ = library.add(song, to: id) }
                            Haptics.notification(.success)
                            savedPlaylistBanner = "Saved “\(title)” with \(library.recommendedSongs.count) songs"
                        } label: {
                            Label("Save Playlist", systemImage: "plus.rectangle.on.folder")
                                .font(.subheadline.weight(.semibold))
                        }
                        .liquidGlassButton(prominent: false)
                    }

                    VStack(spacing: AppSpacing.xs) {
                        ForEach(Array(library.recommendedSongs.prefix(5).enumerated()), id: \.element.videoId) { idx, song in
                            SongRow(song: song) {
                                player.play(library.recommendedSongs, from: idx)
                            }
                        }
                    }

                    if library.recommendedSongs.count > 5 {
                        Button("See all \(library.recommendedSongs.count) recommendations") {
                            selectedTrackSet = TrackCollectionSelection(
                                title: "Recommended For You",
                                subtitle: "New tracks outside your library",
                                songs: library.recommendedSongs
                            )
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                    }
                }
                .padding(AppSpacing.md)
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
                .padding(.horizontal)
            }
        }
    }

    // MARK: - Personalized Mixes

    private var mixesSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: "Made For You", strapline: "Personalized mixes")
                .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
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
                                thumbnailUrl: mix.songs.first?.thumbnailUrl,
                                count: mix.songs.count
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    // MARK: - Automatic Collections

    private var collectionsSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: "Smart Collections", strapline: "From your listening")
                .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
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
                                thumbnailUrl: collection.songs.first?.thumbnailUrl,
                                count: collection.songs.count
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private var personalizationPausedCard: some View {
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
        }
        .padding(AppSpacing.md)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
        .padding(.horizontal)
    }

    private func mixCard(title: String, subtitle: String, thumbnailUrl: String?, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                Artwork(url: thumbnailUrl, size: Art.card, corner: AppRadius.md)
                    .frame(width: 156, height: 156)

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
                .lineLimit(1)

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
                .lineLimit(2)
        }
        .frame(width: 156, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(count) songs. \(subtitle)")
    }

    // MARK: - Genre & Mood Radio Starters

    private var moodRadioSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: "Mood & Genre Radios", strapline: "Instant stations")
                .padding(.horizontal)

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: AppSpacing.sm), GridItem(.flexible(), spacing: AppSpacing.sm)],
                spacing: AppSpacing.sm
            ) {
                ForEach(moodStarters, id: \.title) { mood in
                    Button {
                        Haptics.impact(.light)
                        Task { await startMoodRadio(title: mood.title, query: mood.query) }
                    } label: {
                        HStack(spacing: AppSpacing.sm) {
                            Image(systemName: mood.icon)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(mood.tint)
                                .frame(width: 28, height: 28)
                                .background(mood.tint.opacity(0.16), in: Circle())

                            Text(mood.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.primaryText)

                            Spacer()

                            if startingRadioMood == mood.title {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.subtle)
                            }
                        }
                        .padding(.horizontal, AppSpacing.sm)
                        .padding(.vertical, AppSpacing.sm)
                        .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous), interactive: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(startingRadioMood != nil)
                    .accessibilityLabel("Start \(mood.title) radio")
                }
            }
            .padding(.horizontal)
        }
    }

    // MARK: - Browse Shelves

    @ViewBuilder
    private var browseShelvesSection: some View {
        if loadingShelves && browseShelves.isEmpty {
            LoadingState(message: "Finding new music…")
        } else if !isOnline && browseShelves.isEmpty {
            OfflineState(
                title: "Explore is offline",
                message: "Your local Library Intelligence and downloaded mixes still work offline."
            ) {
                Task { await loadBrowseShelves() }
            }
        } else if let shelfError, browseShelves.isEmpty {
            ErrorState(message: shelfError.userMessage) {
                Task { await loadBrowseShelves() }
            }
        } else {
            ForEach(browseShelves) { shelf in
                VStack(alignment: .leading, spacing: AppSpacing.sm) {
                    SectionTitle(title: shelf.title, strapline: shelf.strapline)
                        .padding(.horizontal)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(shelf.items) { item in
                                Button {
                                    Haptics.selection()
                                    if let browseId = item.browseId {
                                        openRoute?(.of(browseId: browseId, title: item.title))
                                    } else if let song = item.song {
                                        player.play([song])
                                    }
                                } label: {
                                    ShelfCard(item: item)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func refreshLocalRecommendations() {
        collections = RecommendationEngine.generateCollections(from: storeSnapshot)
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
            shelfError = StructuredNetworkError.from(error)
        }
    }

    private func loadBrowseShelves() async {
        guard !loadingShelves else { return }
        loadingShelves = true
        defer { loadingShelves = false }

        let online = await NetworkMonitor.shared.isOnline
        isOnline = online
        guard online else {
            shelfError = .offline
            return
        }

        do {
            browseShelves = try await catalogProvider.home()
            shelfError = nil
        } catch {
            shelfError = StructuredNetworkError.from(error)
        }
    }
}

// MARK: - Helpers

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
                        .liquidGlassButton(prominent: true)

                        Button {
                            Haptics.impact(.light)
                            player.play(songs.shuffled())
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .frame(maxWidth: .infinity)
                        }
                        .liquidGlassButton(prominent: false)

                        Button {
                            let id = library.createPlaylist(title)
                            for song in songs { _ = library.add(song, to: id) }
                            Haptics.notification(.success)
                            savedBanner = true
                        } label: {
                            Label("Save", systemImage: "plus.rectangle.on.folder")
                                .frame(maxWidth: .infinity)
                        }
                        .liquidGlassButton(prominent: false)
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
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    let id = library.createPlaylist(title)
                    for song in songs { _ = library.add(song, to: id) }
                    Haptics.notification(.success)
                    savedBanner = true
                } label: {
                    Image(systemName: "plus.rectangle.on.folder")
                        .accessibilityLabel("Save as playlist")
                }
            }
        }
    }
}

private extension Color {
    static var emeraldColor: Color { AppTheme.AccentPreset.emerald.color }
    static var amberColor: Color { AppTheme.AccentPreset.amber.color }
}
