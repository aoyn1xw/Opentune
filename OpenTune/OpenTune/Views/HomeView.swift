import OpenTuneCore
import SwiftUI

struct HomeView: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    @Environment(\.openRoute) private var openRoute
    @Environment(\.openSettings) private var openSettings
    @ScaledMetric(relativeTo: .subheadline) private var recentCardWidth: CGFloat = 150

    @State private var shelves: [HomeShelf] = []
    @State private var continuation: String?
    @State private var loading = false
    @State private var loadingMore = false
    @State private var loadMoreError = false
    @State private var structuredError: StructuredNetworkError?
    @State private var isOnline = true
    @State private var selectedRecentCollection: RecentAlbumCollection?
    @State private var selectedShelf: ShelfSelection?
    @State private var showingAllRecentlyPlayed = false

    // Local shelves are memoized into @State and recomputed only when the
    // data they derive from changes — not on every body evaluation.
    @State private var recentlyPlayedEntries: [RecentlyPlayedEntry] = []
    @State private var heavyRotationSongs: [Song] = []
    @State private var topTrackItems: [ShelfItem] = []
    @State private var recommendedItems: [ShelfItem] = []

    private func recomputeLocalShelves() {
        recentlyPlayedEntries = RecentlyPlayedEntry.group(library.recent)
        heavyRotationSongs = Self.topTracks(from: library.history)
        topTrackItems = items(for: heavyRotationSongs)
        recommendedItems = items(for: library.recommendedSongs)
    }

    /** Last 14 days, >= 2 plays, top 20 by play count — the one most-played definition in the app (see RecommendationEngine). */
    private static func topTracks(from history: [PlayRecord]) -> [Song] {
        let cutoff = Date().addingTimeInterval(-14 * 86_400)
        var counts: [String: Int] = [:]
        var latestSong: [String: Song] = [:]
        for record in history where record.playedAt >= cutoff {
            counts[record.song.videoId, default: 0] += 1
            if latestSong[record.song.videoId] == nil {
                latestSong[record.song.videoId] = record.song
            }
        }
        return counts
            .filter { $0.value >= 2 }
            .sorted { $0.value > $1.value }
            .prefix(20)
            .compactMap { latestSong[$0.key] }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppSpacing.lg) {
                if !isOnline {
                    offlineBanner
                }

                if !recentlyPlayedEntries.isEmpty {
                    recentlyPlayedShelf
                }

                if !heavyRotationSongs.isEmpty {
                    ShelfItemSection(title: "Top Tracks", items: topTrackItems, seeAll: {
                        selectedShelf = ShelfSelection(title: "Top Tracks", items: topTrackItems, songs: heavyRotationSongs)
                    }) { item in
                        open(item, in: topTrackItems, songs: heavyRotationSongs)
                    }
                }

                if !recommendedItems.isEmpty {
                    ShelfItemSection(title: "Recommended For You", strapline: "New tracks outside your library", items: recommendedItems, seeAll: {
                        selectedShelf = ShelfSelection(title: "Recommended For You", items: recommendedItems, songs: library.recommendedSongs)
                    }) { item in
                        open(item, in: recommendedItems, songs: library.recommendedSongs)
                    }
                }

                ForEach(shelves) { s in
                    ShelfItemSection(title: s.title, strapline: s.strapline, items: s.items, seeAll: {
                        selectedShelf = ShelfSelection(title: s.title, items: s.items, songs: nil)
                    }) { item in
                        open(item, in: s.items, songs: nil)
                    }
                }

                if loading && shelves.isEmpty {
                    ProgressView("Loading your music…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, AppSpacing.lg)
                } else if !isOnline && shelves.isEmpty {
                    ContentUnavailableView {
                        Label("You're offline", systemImage: "wifi.slash")
                    } description: {
                        Text("Connect to the internet to browse YouTube Music shelves, or play your downloads from Library.")
                    } actions: {
                        Button("Try again") { Task { await load() } }
                    }
                } else if let structuredError, shelves.isEmpty {
                    ContentUnavailableView {
                        Label("Couldn't load", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(structuredError.userMessage)
                    } actions: {
                        Button("Try again") { Task { await load() } }
                    }
                } else if !loading && shelves.isEmpty && library.recent.isEmpty && heavyRotationSongs.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing here yet", systemImage: "music.note.house")
                    } description: {
                        Text("Pull to refresh or search for something to listen to.")
                    } actions: {
                        Button("Refresh") { Task { await load() } }
                    }
                } else if continuation != nil || loadingMore {
                    // An explicit footer row, not an invisible sentinel: it
                    // shows the loading state and, on a failed page, a retry.
                    // The token is kept until a page succeeds (see loadMore).
                    if loadMoreError {
                        Button("Couldn't load more — Try again") {
                            loadMoreError = false
                            Task { await loadMore() }
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppTheme.textAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, AppSpacing.md)
                    } else {
                        ProgressView("Loading more…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, AppSpacing.sm)
                            .onAppear { Task { await loadMore() } }
                    }
                }
            }
            .padding(.vertical)
            .sheet(item: $selectedShelf) { selection in
                ShelfFullListView(title: selection.title, items: selection.items) { item in
                    open(item, in: selection.items, songs: selection.songs)
                }
            }
        }
        .bottomScrollClearance()
        .sheet(isPresented: $showingAllRecentlyPlayed) {
            RecentlyPlayedListView(entries: recentlyPlayedEntries, selectedRecentCollection: $selectedRecentCollection)
        }
        .background(AppTheme.background)
        .navigationTitle("Home")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    openSettings?()
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
        }
        .refreshable { await load() }
        .sheet(item: $selectedRecentCollection) { collection in
            RecentCollectionSheet(collection: collection)
        }
        .task {
            recomputeLocalShelves()
            await library.refreshPersonalizedDiscovery()
            if shelves.isEmpty {
                await load()
            }
        }
        .onChange(of: library.historyCount) { recomputeLocalShelves() }
        .onChange(of: library.recent) { recomputeLocalShelves() }
        .onChange(of: library.recommendedSongs) { recomputeLocalShelves() }
        .task {
            for await status in await NetworkMonitor.shared.updates() {
                let wasOffline = !isOnline
                isOnline = status.isConnected
                if wasOffline && status.isConnected && shelves.isEmpty {
                    await load()
                }
            }
        }
    }

    private var offlineBanner: some View {
        HStack(spacing: AppSpacing.sm) {
            Image(systemName: "wifi.slash")
                .foregroundStyle(AppTheme.textAccent)
                .accessibilityHidden(true)
            Text("Offline mode — showing your recent & downloaded music")
                .font(.footnote.weight(.medium))
                .foregroundStyle(AppTheme.subtle)
            Spacer()
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.sm)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
        .padding(.horizontal)
    }

    /** Shelf items for a list of songs, in order. */
    private func items(for songs: [Song]) -> [ShelfItem] {
        songs.map {
            ShelfItem(
                title: $0.title,
                subtitle: $0.artist,
                thumbnailUrl: $0.thumbnailUrl,
                videoId: $0.videoId,
                browseId: nil,
                explicit: $0.isExplicit == true
            )
        }
    }

    private func open(_ item: ShelfItem, in items: [ShelfItem], songs: [Song]?) {
        if let browseId = item.browseId {
            openRoute?(.of(browseId: browseId, title: item.title))
        } else if let songs, let i = songs.firstIndex(where: { $0.videoId == item.videoId }) {
            player.play(songs, from: i)
        } else if let song = item.song {
            player.play([song])
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }

        let online = await NetworkMonitor.shared.isOnline
        isOnline = online
        guard online else {
            structuredError = .offline
            return
        }

        do {
            let page = try await MusicRepository.home()
            shelves = page.shelves
            continuation = page.continuation
            structuredError = nil
        } catch {
            structuredError = StructuredNetworkError.from(error)
        }
    }

    private func loadMore() async {
        // The token is kept until a page succeeds: a failed page leaves the
        // token in place and surfaces a retryable footer instead of silently
        // ending pagination.
        guard let token = continuation, !loading, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }

        do {
            let page = try await MusicRepository.moreHome(token)
            shelves += page.shelves.filter { s in !shelves.contains { $0.title == s.title } }
            continuation = page.continuation
            loadMoreError = false
        } catch {
            loadMoreError = true
        }
    }

    // MARK: - Recently Played Grouping

    private var recentlyPlayedShelf: some View {
        ShelfSection(title: "Recently Played", seeAll: { showingAllRecentlyPlayed = true }) {
            ForEach(recentlyPlayedEntries) { entry in
                switch entry {
                case .song(let song):
                    Button {
                        Haptics.selection()
                        if let i = library.recent.firstIndex(where: { $0.videoId == song.videoId }) {
                            player.play(library.recent, from: i)
                        } else {
                            player.play([song])
                        }
                    } label: {
                        ShelfCard(
                            item: ShelfItem(
                                title: song.title,
                                subtitle: song.artist,
                                thumbnailUrl: song.thumbnailUrl,
                                videoId: song.videoId,
                                browseId: nil,
                                explicit: song.isExplicit == true
                            )
                        )
                    }
                    .buttonStyle(.plain)

                case .album(let collection):
                    Button {
                        Haptics.selection()
                        if let albumId = collection.albumId {
                            openRoute?(.collection(browseId: albumId, title: collection.title))
                        } else {
                            selectedRecentCollection = collection
                        }
                    } label: {
                        RecentCollectionCard(collection: collection, width: recentCardWidth)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        // Play/Shuffle only: the navigation items duplicated
                        // the tap (open album / view played tracks).
                        Button {
                            player.play(collection.songs, from: 0)
                        } label: {
                            Label("Play Recent Tracks", systemImage: "play.fill")
                        }
                        Button {
                            player.play(collection.songs.shuffled(), from: 0)
                        } label: {
                            Label("Shuffle Recent Tracks", systemImage: "shuffle")
                        }
                    }
                }
            }
        }
    }
}

enum RecentlyPlayedEntry: Identifiable, Sendable {
    case song(Song)
    case album(RecentAlbumCollection)

    var id: String {
        switch self {
        case .song(let song):
            return "song:\(song.videoId)"
        case .album(let album):
            return "album:\(album.id)"
        }
    }

    static func albumKey(for song: Song) -> String? {
        if let albumId = song.albumId?.trimmingCharacters(in: .whitespacesAndNewlines), !albumId.isEmpty {
            return "id:\(albumId)"
        }
        if let albumName = song.albumName?.trimmingCharacters(in: .whitespacesAndNewlines), !albumName.isEmpty {
            let artistKey = song.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return "name:\(albumName.lowercased())|\(artistKey)"
        }
        return nil
    }

    static func group(_ songs: [Song]) -> [RecentlyPlayedEntry] {
        var groupedSongs: [String: [Song]] = [:]
        var orderedTokens: [(key: String?, song: Song)] = []
        orderedTokens.reserveCapacity(songs.count)

        for song in songs {
            if let key = albumKey(for: song) {
                groupedSongs[key, default: []].append(song)
                orderedTokens.append((key, song))
            } else {
                orderedTokens.append((nil, song))
            }
        }

        var emittedAlbumKeys = Set<String>()
        var entries: [RecentlyPlayedEntry] = []
        entries.reserveCapacity(songs.count)

        for (key, song) in orderedTokens {
            if let key, let albumSongs = groupedSongs[key], albumSongs.count >= 2 {
                guard emittedAlbumKeys.insert(key).inserted else { continue }
                let albumId = albumSongs.compactMap(\.albumId).first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                let albumTitle = albumSongs.compactMap(\.albumName).first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? song.title
                let thumbnailUrl = albumSongs.compactMap(\.thumbnailUrl).first { !$0.isEmpty }
                entries.append(
                    .album(
                        RecentAlbumCollection(
                            id: key,
                            albumId: albumId,
                            title: albumTitle,
                            artist: song.artist,
                            thumbnailUrl: thumbnailUrl,
                            songs: albumSongs
                        )
                    )
                )
            } else {
                entries.append(.song(song))
            }
        }

        return entries
    }
}

struct RecentAlbumCollection: Identifiable, Sendable {
    let id: String
    let albumId: String?
    let title: String
    let artist: String
    let thumbnailUrl: String?
    let songs: [Song]

    var explicit: Bool {
        songs.contains { $0.isExplicit == true }
    }
}

struct RecentCollectionCard: View {
    let collection: RecentAlbumCollection
    var width: CGFloat? = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let width {
                        Artwork(url: collection.thumbnailUrl, size: Art.card, corner: 10)
                            .frame(width: width, height: width)
                    } else {
                        Artwork(url: collection.thumbnailUrl, size: Art.card, corner: 10)
                            .aspectRatio(1, contentMode: .fit)
                    }
                }

                HStack(spacing: 4) {
                    Image(systemName: "square.stack.fill")
                        .font(.caption2.weight(.semibold))
                    Text("\(collection.songs.count)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(.black.opacity(0.65), in: Capsule())
                .padding(8)
            }

            Text(collection.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: width ?? .infinity, alignment: .leading)

            SubtitleLine(
                text: "\(collection.artist) · \(songCount(collection.songs.count))",
                explicit: collection.explicit,
                font: .caption
            )
            .frame(maxWidth: width ?? .infinity, alignment: .leading)
        }
        .frame(width: width)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(collection.title), album by \(collection.artist), \(songCount(collection.songs.count)) recently played")
    }
}

/** A shelf's full list, opened from its "See All": the shelf title, its items, and the songs they play from (nil for provider shelves, where a card plays just itself). */
private struct ShelfSelection: Identifiable {
    let id = UUID()
    let title: String
    let items: [ShelfItem]
    let songs: [Song]?
}

/** The full Recently Played list: songs play in place, albums open the album or the played-tracks sheet. */
private struct RecentlyPlayedListView: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    @Environment(\.openRoute) private var openRoute
    @Environment(\.dismiss) private var dismiss

    let entries: [RecentlyPlayedEntry]
    @Binding var selectedRecentCollection: RecentAlbumCollection?

    var body: some View {
        NavigationStack {
            List(entries) { entry in
                switch entry {
                case .song(let song):
                    SongRow(song: song) {
                        if let i = library.recent.firstIndex(where: { $0.videoId == song.videoId }) {
                            player.play(library.recent, from: i)
                        } else {
                            player.play([song])
                        }
                        dismiss()
                    }
                    .listRowBackground(Color.clear)
                case .album(let collection):
                    Button {
                        if let albumId = collection.albumId {
                            openRoute?(.collection(browseId: albumId, title: collection.title))
                        } else {
                            selectedRecentCollection = collection
                        }
                        dismiss()
                    } label: {
                        HStack(spacing: AppSpacing.sm) {
                            Artwork(url: collection.thumbnailUrl)
                                .frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(collection.title)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(AppTheme.primaryText)
                                    .lineLimit(2)
                                Text("\(collection.artist) · \(songCount(collection.songs.count))")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.subtle)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.forward")
                                .foregroundStyle(AppTheme.subtle)
                        }
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(AppTheme.background)
            .navigationTitle("Recently Played")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct RecentCollectionSheet: View {
    @PlayerHandle private var player
    @Environment(\.dismiss) private var dismiss

    let collection: RecentAlbumCollection

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: AppSpacing.md) {
                        Artwork(url: collection.thumbnailUrl, size: Art.card, corner: 12)
                            .frame(width: 72, height: 72)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(collection.title)
                                .font(.headline)
                                .foregroundStyle(AppTheme.primaryText)
                                .lineLimit(2)
                            Text(collection.artist)
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.subtle)
                                .lineLimit(1)
                            Text("\(songCount(collection.songs.count)) recently played")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textAccent)
                        }
                    }
                    .padding(.vertical, AppSpacing.xs)
                    .listRowBackground(Color.clear)

                    HStack(spacing: AppSpacing.sm) {
                        Button {
                            Haptics.selection()
                            player.play(collection.songs, from: 0)
                            dismiss()
                        } label: {
                            Label("Play", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .liquidGlassButton(prominent: true)

                        Button {
                            Haptics.selection()
                            player.play(collection.songs.shuffled(), from: 0)
                            dismiss()
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .frame(maxWidth: .infinity)
                        }
                        .liquidGlassButton(prominent: false)
                    }
                    .listRowBackground(Color.clear)
                }

                Section("Played Tracks") {
                    ForEach(collection.songs.indexed) { entry in
                        let index = entry.index
                        let song = entry.song
                        SongRow(song: song) {
                            player.play(collection.songs, from: index)
                            dismiss()
                        }
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(AppTheme.background)
            .navigationTitle(collection.title.isEmpty ? "Recently Played" : collection.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
