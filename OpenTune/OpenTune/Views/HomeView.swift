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
                header

                if !isOnline {
                    offlineBanner
                }

                if library.playlists.isEmpty {
                    TransferOnboardingCard()
                        .padding(.horizontal, AppSpacing.md)
                }

                if !library.recent.isEmpty {
                    shelf(
                        title: "Recently Played",
                        strapline: "Listen again",
                        items: library.recent.map {
                            ShelfItem(
                                title: $0.title,
                                subtitle: $0.artist,
                                thumbnailUrl: $0.thumbnailUrl,
                                videoId: $0.videoId,
                                browseId: nil,
                                explicit: $0.isExplicit == true
                            )
                        },
                        songs: library.recent
                    )
                }

                if !heavyRotationSongs.isEmpty {
                    shelf(
                        title: "Heavy Rotation",
                        strapline: "Your top tracks",
                        items: heavyRotationSongs.map {
                            ShelfItem(
                                title: $0.title,
                                subtitle: $0.artist,
                                thumbnailUrl: $0.thumbnailUrl,
                                videoId: $0.videoId,
                                browseId: nil,
                                explicit: $0.isExplicit == true
                            )
                        },
                        songs: heavyRotationSongs
                    )
                }

                ForEach(shelves) { s in
                    shelf(title: s.title, strapline: s.strapline, items: s.items)
                }

                if loading && shelves.isEmpty {
                    LoadingState(message: "Loading your music…")
                } else if !isOnline && shelves.isEmpty {
                    OfflineState(
                        title: "You're offline",
                        message: "Connect to the internet to browse YouTube Music shelves, or play your downloads from Library."
                    ) {
                        Task { await load() }
                    }
                } else if let structuredError, shelves.isEmpty {
                    ErrorState(message: structuredError.userMessage) {
                        Task { await load() }
                    }
                } else if !loading && shelves.isEmpty && library.recent.isEmpty && heavyRotationSongs.isEmpty {
                    EmptyState(
                        systemImage: "music.note.house",
                        title: "Nothing here yet",
                        message: "Pull to refresh or search for something to listen to.",
                        actionTitle: "Refresh"
                    ) {
                        Task { await load() }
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
        .background(AppTheme.background)
        .navigationBarTitleDisplayMode(.inline)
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
        .refreshable { await load() }
        .task {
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

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(greeting)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.accent)
            Text("What's playing?")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)
        }
        .padding(.horizontal)
        .padding(.top, AppSpacing.xs)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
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
        .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous))
        .padding(.horizontal)
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: return String(localized: "Good morning")
        case 12..<17: return String(localized: "Good afternoon")
        case 17..<22: return String(localized: "Good evening")
        default: return String(localized: "Late night")
        }
    }

    private func shelf(title: String, strapline: String = "", items: [ShelfItem], songs: [Song]? = nil) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: title, strapline: strapline)
                .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in
                        Button {
                            Haptics.selection()
                            open(item, in: items, songs: songs)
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
}
