import OpenTuneCore
import SwiftUI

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

    @ObservedObject private var rediscover = RediscoverStore.shared
    @State private var selectedTrackSet: TrackCollectionSelection?
    @State private var mixListSheet: MixListSelection?

    private let quickPrompts = [
        "new for me",
        "late night vibes",
        "focus flow",
        "workout energy",
        "most played",
        "forgotten"
    ]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppSpacing.xl) {
                DJEntryCard()

                askSection

                MoodStationsSection()

                if personalizationEnabled {
                    if !library.intelligentMixes.isEmpty {
                        mixesSection
                    }

                    RediscoverSection()

                    if !smartCollections.isEmpty {
                        collectionsSection
                    }
                } else {
                    personalizationPausedCard
                }

                OfflineMixSection()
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
            await rediscover.refreshAndWait(force: true)
        }
        .task {
            rediscover.activate()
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
    }

    private var askSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack(spacing: AppSpacing.sm) {
                IntelligenceSymbol(size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ask for Music")
                        .font(.headline)
                        .foregroundStyle(AppTheme.primaryText)
                        .accessibilityAddTraits(.isHeader)
                    Text("Describe a mood, an activity, or an artist")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }
                Spacer(minLength: 0)
            }

            promptField

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AppSpacing.xs) {
                    ForEach(quickPrompts, id: \.self) { prompt in
                        FilterChip(title: prompt.capitalized, isSelected: intelligenceQuery == prompt) {
                            intelligenceQuery = prompt
                            Task { await runIntelligenceSearch() }
                        }
                    }
                }
            }
            .scrollClipDisabled()

            if let result = intelligenceResult {
                Divider()
                intelligenceResult(result)
                    .transition(.opacity)
            }

            if let savedPlaylistBanner {
                Label(savedPlaylistBanner, systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.success)
            }
        }
        .padding(AppSpacing.md)
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.xl, style: .continuous))
        .intelligenceCard()
        .padding(.horizontal)
    }

    private var promptField: some View {
        HStack(spacing: AppSpacing.xs) {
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
                .accessibilityLabel("Ask for music")
            }
        }
        .padding(.horizontal, AppSpacing.md)
        .frame(minHeight: 46)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }

    private func intelligenceResult(_ result: LibraryQueryResult) -> some View {
        let primarySongs = result.recommendedSongs.isEmpty ? result.matchedSongs : result.recommendedSongs
        let defaultTitle = result.generatedPlaylists.first?.title ?? intelligenceQuery.capitalized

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
                            .foregroundStyle(AppTheme.intelligenceGradient)
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
                if !primarySongs.isEmpty {
                    HStack(spacing: AppSpacing.xs) {
                        Button {
                            saveResultAsPlaylist(result)
                        } label: {
                            Image(systemName: "plus")
                                .font(.body.weight(.semibold))
                                .frame(width: 40, height: 40)
                                .background(Color.primary.opacity(0.08), in: Circle())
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
        }
    }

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

    private var smartCollections: [AutomaticCollection] {
        guard !rediscover.collections.isEmpty else { return library.automaticCollections }
        return library.automaticCollections.filter { $0.type != .forgottenFavorites && $0.type != .rediscover }
    }

    private var collectionsSection: some View {
        let collections = smartCollections
        return ShelfSection(title: "Smart Collections", seeAll: {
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

    private func runIntelligenceSearch() async {
        let prompt = intelligenceQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !runningIntelligence else { return }
        promptFocused = false
        runningIntelligence = true
        savedPlaylistBanner = nil
        defer { runningIntelligence = false }

        let result = await LibraryIntelligence.searchWithIntelligence(prompt, in: library.intelligenceStore)
        withAnimation(.easeInOut(duration: 0.2)) { intelligenceResult = result }
    }

    private func saveResultAsPlaylist(_ result: LibraryQueryResult) {
        let songsToSave = result.recommendedSongs.isEmpty ? result.matchedSongs : result.recommendedSongs
        guard !songsToSave.isEmpty else { return }
        let trimmed = intelligenceQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = result.generatedPlaylists.first?.title ?? (trimmed.isEmpty ? "New Playlist" : trimmed.capitalized)
        library.createPlaylist(name, songs: songsToSave)
        Haptics.notification(.success)
        savedPlaylistBanner = "Saved “\(name)” with \(songsToSave.count) songs"
    }
}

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

struct MixCard: View {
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

private struct MixListSelection: Identifiable {
    let id = UUID()
    let title: String
    let mixes: [MixListEntry]
}

private struct MixListEntry: Identifiable, Hashable {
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

private struct MixListView: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let mixes: [MixListEntry]

    var body: some View {
        NavigationStack {
            List(mixes) { mix in
                NavigationLink(value: mix) {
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
            .navigationDestination(for: MixListEntry.self) { mix in
                TrackCollectionDetailView(title: mix.title, subtitle: mix.subtitle, songs: mix.songs)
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
        library.createPlaylist(title, songs: songs)
        Haptics.notification(.success)
        saved = true
    }
}
