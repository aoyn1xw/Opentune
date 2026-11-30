import OpenTuneCore
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @Environment(\.openRoute) private var openRoute

    @State private var shelves: [HomeShelf] = []
    @State private var continuation: String?
    @State private var loading = false
    @State private var loadingMore = false
    @State private var structuredError: StructuredNetworkError?
    @State private var isOnline = true
    @State private var selectedRecentCollection: RecentAlbumCollection?

    private var recentlyPlayedEntries: [RecentlyPlayedEntry] {
        RecentlyPlayedEntry.group(library.recent)
    }

    private var heavyRotationSongs: [Song] {
        let cutoff = Date().addingTimeInterval(-14 * 86_400)
        var counts: [String: Int] = [:]
        var latestSong: [String: Song] = [:]
        for record in library.history where record.playedAt >= cutoff {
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
                    ShelfItemSection(title: "Top Tracks", items: items(for: heavyRotationSongs)) { item in
                        open(item, in: items(for: heavyRotationSongs), songs: heavyRotationSongs)
                    }
                }

                if !library.recommendedSongs.isEmpty {
                    ShelfItemSection(title: "Recommended For You", strapline: "New tracks outside your library", items: items(for: library.recommendedSongs)) { item in
                        open(item, in: items(for: library.recommendedSongs), songs: library.recommendedSongs)
                    }
                }

                ForEach(shelves) { s in
                    ShelfItemSection(title: s.title, strapline: s.strapline, items: s.items) { item in
                        open(item, in: s.items, songs: nil)
                    }
                }

                if loading && shelves.isEmpty {
                    ProgressView("Loading your music…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, AppSpacing.lg)
                } else if !isOnline && shelves.isEmpty {
                    ContentUnavailableView(
                        "You're offline",
                        systemImage: "wifi.slash",
                        description: Text("Connect to the internet to browse YouTube Music shelves, or play your downloads from Library.")
                    ) {
                        Button("Try again") { Task { await load() } }
                    }
                } else if let structuredError, shelves.isEmpty {
                    ContentUnavailableView(
                        "Couldn't load",
                        systemImage: "wifi.exclamationmark",
                        description: Text(structuredError.userMessage)
                    ) {
                        Button("Try again") { Task { await load() } }
                    }
                } else if !loading && shelves.isEmpty && library.recent.isEmpty && heavyRotationSongs.isEmpty {
                    ContentUnavailableView(
                        "Nothing here yet",
                        systemImage: "music.note.house",
                        description: Text("Pull to refresh or search for something to listen to.")
                    ) {
                        Button("Refresh") { Task { await load() } }
                    }
                } else if continuation != nil {
                    Color.clear
                        .frame(height: 1)
                        .onAppear { Task { await loadMore() } }
                }

                if loadingMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, AppSpacing.sm)
                }
            }
            .padding(.vertical)
        }
        .bottomScrollClearance()
        .background(AppTheme.background)
        .navigationTitle("Home")
        .refreshable { await load() }
        .sheet(item: $selectedRecentCollection) { collection in
            RecentCollectionSheet(collection: collection)
        }
        .task {
            await library.refreshPersonalizedDiscovery()
            if shelves.isEmpty {
                await load()
            }
        }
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
                .foregroundStyle(AppTheme.accent)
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
        guard let token = continuation, !loading, !loadingMore else { return }
        loadingMore = true
        continuation = nil
        defer { loadingMore = false }

        if let page = try? await MusicRepository.moreHome(token) {
            shelves += page.shelves.filter { s in !shelves.contains { $0.title == s.title } }
            continuation = page.continuation
        }
    }

    // MARK: - Recently Played Grouping

    private var recentlyPlayedShelf: some View {
        ShelfSection(title: "Recently Played", strapline: "Listen again") {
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
                        RecentCollectionCard(collection: collection)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if let albumId = collection.albumId {
                            Button {
                                openRoute?(.collection(browseId: albumId, title: collection.title))
                            } label: {
                                Label("Open Album", systemImage: "rectangle.stack")
                            }
                        }
                        Button {
                            selectedRecentCollection = collection
                        } label: {
                            Label("View Played Tracks", systemImage: "list.bullet")
                        }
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
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(.white.opacity(0.2), lineWidth: 0.5)
                )
                .padding(8)
            }

            Text(collection.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: width ?? .infinity, alignment: .leading)

            SubtitleLine(
                text: "\(collection.artist) · \(collection.songs.count) tracks",
                explicit: collection.explicit,
                font: .caption
            )
            .frame(maxWidth: width ?? .infinity, alignment: .leading)
        }
        .frame(width: width)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(collection.title), album by \(collection.artist), \(collection.songs.count) recently played tracks")
    }
}

struct RecentCollectionSheet: View {
    @EnvironmentObject private var player: Player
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
                            Text("\(collection.songs.count) recently played tracks")
                                .font(.caption)
                                .foregroundStyle(AppTheme.accent)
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
                        .buttonStyle(.borderedProminent)

                        Button {
                            Haptics.selection()
                            player.play(collection.songs.shuffled(), from: 0)
                            dismiss()
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .listRowBackground(Color.clear)
                }

                Section("Played Tracks") {
                    ForEach(Array(collection.songs.enumerated()), id: \.element.videoId) { index, song in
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
            .navigationTitle("Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
