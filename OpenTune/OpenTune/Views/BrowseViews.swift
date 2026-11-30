import OpenTuneCore
import SwiftUI

/** An album or playlist: artwork-tinted header, Liquid Glass action bar, and track list. */
struct CollectionView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @AppStorage("appearance.artworkColors") private var artworkColors = true

    let browseId: String
    var initialTitle: String?

    @State private var page: CollectionPage?
    @State private var loading = false
    @State private var structuredError: StructuredNetworkError?
    @State private var headerTint: Color?
    @State private var downloadedAllBanner = false

    private var shareURL: URL {
        URL(string: "https://music.youtube.com/browse/\(browseId)")!
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header

                if let page {
                    actionBar(for: page)

                    if downloadedAllBanner {
                        Label("Queued \(page.songs.count) songs for download", systemImage: "arrow.down.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                            .padding(.bottom, AppSpacing.sm)
                    }

                    if page.songs.isEmpty {
                        EmptyState(
                            systemImage: "music.note.list",
                            title: "No tracks available",
                            message: "This collection doesn't have any playable tracks."
                        )
                    } else {
                        let isAlbum = BrowseType.of(browseId) == .album
                        LazyVStack(spacing: 10) {
                            ForEach(Array(page.songs.enumerated()), id: \.element.videoId) { i, song in
                                SongRow(song: song, number: isAlbum ? i + 1 : nil) {
                                    player.play(page.songs, from: i)
                                }
                            }
                        }
                        .padding(.horizontal)
                    }

                    if let d = page.description, !d.isEmpty {
                        Text(d)
                            .font(.footnote)
                            .foregroundStyle(AppTheme.subtle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                } else if let structuredError {
                    if structuredError == .offline {
                        OfflineState { Task { await load() } }
                    } else {
                        ErrorState(message: structuredError.userMessage) { Task { await load() } }
                    }
                } else {
                    LoadingState(message: "Loading collection…")
                }
            }
            .padding(.bottom, AppSpacing.lg)
        }
        .background(AppTheme.background)
        .navigationTitle(page?.title ?? initialTitle ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if let page {
                    let saved = library.isSaved(browseId)
                    Button {
                        Haptics.impact(.light)
                        library.toggleSaved(
                            SavedCollection(
                                browseId: browseId,
                                title: page.title.isEmpty ? (initialTitle ?? "") : page.title,
                                subtitle: page.subtitle,
                                thumbnailUrl: page.thumbnailUrl
                            )
                        )
                    } label: {
                        Image(systemName: saved ? "heart.fill" : "heart")
                            .foregroundStyle(saved ? AppTheme.accent : AppTheme.primaryText)
                    }
                    .accessibilityLabel(saved ? "Remove from library" : "Save to library")

                    Menu {
                        Button {
                            Haptics.impact(.light)
                            library.downloadAll(page.songs)
                            downloadedAllBanner = true
                        } label: {
                            Label("Download all", systemImage: "arrow.down.circle")
                        }
                        Button {
                            page.songs.forEach { player.addToQueue($0) }
                        } label: {
                            Label("Add to queue", systemImage: "text.append")
                        }
                        ShareLink(item: shareURL) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .accessibilityLabel("More options")
                    }
                }
            }
        }
        .task {
            if page == nil {
                await load()
            }
        }
        .task(id: page?.thumbnailUrl) {
            await extractHeaderTint(from: page?.thumbnailUrl)
        }
    }

    private var header: some View {
        let tint = artworkColors ? AppTheme.adaptiveTint(from: headerTint) : AppTheme.accent
        return ZStack {
            ZStack {
                Artwork(url: page?.thumbnailUrl, size: Art.header, corner: 0)
                    .frame(height: 360)
                    .blur(radius: 50)
                    .opacity(0.55)
                    .clipped()
                LinearGradient(
                    colors: [tint.opacity(0.28), AppTheme.background.opacity(0.6), AppTheme.background],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(height: 360)

            VStack(spacing: 10) {
                Artwork(url: page?.thumbnailUrl, size: Art.header, corner: 14)
                    .frame(width: 220, height: 220)
                    .shadow(color: .black.opacity(0.45), radius: 24, y: 10)

                Text(page?.title ?? initialTitle ?? "")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(AppTheme.primaryText)
                    .multilineTextAlignment(.center)

                if let page {
                    SubtitleLine(
                        text: [page.subtitle, "\(page.songs.count) songs"].filter { !$0.isEmpty }.joined(separator: " • "),
                        explicit: BrowseType.of(browseId) == .album && page.songs.contains { $0.isExplicit == true }
                    )
                }
            }
            .padding(.top, 20)
            .padding(.horizontal)
        }
    }

    private func actionBar(for page: CollectionPage) -> some View {
        let tint = artworkColors ? AppTheme.adaptiveTint(from: headerTint) : AppTheme.accent
        let saved = library.isSaved(browseId)

        return VStack(spacing: AppSpacing.sm) {
            LiquidGlassContainer(spacing: AppSpacing.sm) {
                HStack(spacing: AppSpacing.sm) {
                    Button {
                        Haptics.impact(.light)
                        player.play(page.songs)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .liquidGlassButton(prominent: true, tint: tint)

                    Button {
                        Haptics.impact(.light)
                        player.play(page.songs.shuffled())
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                            .frame(maxWidth: .infinity)
                    }
                    .liquidGlassButton(prominent: false)
                }
                .controlSize(.large)

                HStack(spacing: AppSpacing.sm) {
                    Button {
                        Haptics.impact(.light)
                        library.toggleSaved(
                            SavedCollection(
                                browseId: browseId,
                                title: page.title.isEmpty ? (initialTitle ?? "") : page.title,
                                subtitle: page.subtitle,
                                thumbnailUrl: page.thumbnailUrl
                            )
                        )
                    } label: {
                        Label(saved ? "Saved" : "Save", systemImage: saved ? "heart.fill" : "heart")
                            .frame(maxWidth: .infinity)
                    }
                    .liquidGlassButton(prominent: false, tint: saved ? AppTheme.accent : nil)

                    Button {
                        Haptics.impact(.light)
                        library.downloadAll(page.songs)
                        downloadedAllBanner = true
                    } label: {
                        Label("Download", systemImage: "arrow.down.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .liquidGlassButton(prominent: false)

                    ShareLink(item: shareURL) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .liquidGlassButton(prominent: false)
                }
                .controlSize(.regular)
            }
        }
        .padding()
        .disabled(page.songs.isEmpty)
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }

        let online = await NetworkMonitor.shared.isOnline
        guard online else {
            structuredError = .offline
            return
        }

        do {
            page = try await MusicRepository.collection(browseId)
            structuredError = nil
        } catch {
            structuredError = StructuredNetworkError.from(error)
        }
    }

    private func extractHeaderTint(from urlString: String?) async {
        guard artworkColors, let url = urlString.artworkAt(Art.header) else {
            headerTint = nil
            return
        }
        if let cached = ArtworkColorExtractor.shared.cachedColor(for: url.absoluteString) {
            headerTint = cached
            return
        }
        if let image = await ArtworkImageCache.shared.image(for: url) {
            headerTint = await ArtworkColorExtractor.shared.dominantColor(for: image, cacheKey: url.absoluteString)
        }
    }
}

struct ArtistView: View {
    @EnvironmentObject private var player: Player
    @Environment(\.openRoute) private var openRoute
    @AppStorage("appearance.artworkColors") private var artworkColors = true

    let browseId: String

    @State private var page: ArtistPage?
    @State private var loading = false
    @State private var structuredError: StructuredNetworkError?
    @State private var headerTint: Color?

    private var shareURL: URL {
        URL(string: "https://music.youtube.com/channel/\(browseId)")!
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppSpacing.lg) {
                if let page {
                    artistHeader(page)

                    if !page.songs.isEmpty {
                        artistActionBar(page)

                        HStack {
                            SectionTitle(title: "Top songs")
                            if let more = page.moreSongsBrowseId {
                                Button("All") {
                                    openRoute?(.collection(browseId: more, title: page.name))
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.accent)
                            }
                        }
                        .padding(.horizontal)

                        LazyVStack(spacing: 10) {
                            ForEach(Array(page.songs.enumerated()), id: \.element.videoId) { i, song in
                                SongRow(song: song) {
                                    player.play(page.songs, from: i)
                                }
                            }
                        }
                        .padding(.horizontal)
                    }

                    ForEach(page.shelves) { shelf in
                        VStack(alignment: .leading, spacing: AppSpacing.sm) {
                            SectionTitle(title: shelf.title)
                                .padding(.horizontal)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(alignment: .top, spacing: 14) {
                                    ForEach(shelf.items) { item in
                                        Button {
                                            Haptics.selection()
                                            if let id = item.browseId {
                                                openRoute?(.of(browseId: id, title: item.title))
                                            } else if let s = item.song {
                                                player.play([s])
                                            }
                                        } label: {
                                            ShelfCard(item: item, width: 140)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }
                    }

                    if let d = page.description, !d.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            SectionTitle(title: "About")
                            Text(d)
                                .font(.footnote)
                                .foregroundStyle(AppTheme.subtle)
                                .lineLimit(8)
                        }
                        .padding(.horizontal)
                    }
                } else if let structuredError {
                    if structuredError == .offline {
                        OfflineState { Task { await load() } }
                            .padding(.top, 40)
                    } else {
                        ErrorState(message: structuredError.userMessage) { Task { await load() } }
                            .padding(.top, 40)
                    }
                } else {
                    LoadingState(message: "Loading artist…")
                        .padding(.top, 60)
                }
            }
            .padding(.bottom, AppSpacing.lg)
        }
        .ignoresSafeArea(edges: .top)
        .background(AppTheme.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                ShareLink(item: shareURL) {
                    Image(systemName: "square.and.arrow.up")
                        .accessibilityLabel("Share artist")
                }
            }
        }
        .task {
            if page == nil {
                await load()
            }
        }
        .task(id: page?.thumbnailUrl) {
            await extractHeaderTint(from: page?.thumbnailUrl)
        }
    }

    private func artistHeader(_ page: ArtistPage) -> some View {
        let tint = artworkColors ? AppTheme.adaptiveTint(from: headerTint) : AppTheme.accent
        return ZStack(alignment: .bottomLeading) {
            ZStack {
                Artwork(url: page.thumbnailUrl, size: Art.header, corner: 0)
                    .frame(height: 320)
                    .frame(maxWidth: .infinity)
                    .clipped()
                LinearGradient(
                    colors: [.clear, tint.opacity(0.22), AppTheme.background],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(height: 320)

            VStack(alignment: .leading, spacing: 4) {
                Text(page.name ?? "")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(AppTheme.primaryText)
                if let listeners = page.monthlyListenerCount ?? page.subscriberCountText {
                    Text(listeners)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
            }
            .padding()
        }
    }

    private func artistActionBar(_ page: ArtistPage) -> some View {
        let tint = artworkColors ? AppTheme.adaptiveTint(from: headerTint) : AppTheme.accent
        return LiquidGlassContainer(spacing: AppSpacing.sm) {
            HStack(spacing: AppSpacing.sm) {
                Button {
                    Haptics.impact(.light)
                    player.play(page.songs)
                } label: {
                    Label("Play", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .liquidGlassButton(prominent: true, tint: tint)

                Button {
                    Haptics.impact(.light)
                    player.play(page.songs.shuffled())
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .frame(maxWidth: .infinity)
                }
                .liquidGlassButton(prominent: false)

                ShareLink(item: shareURL) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .liquidGlassButton(prominent: false)
            }
            .controlSize(.large)
        }
        .padding(.horizontal)
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }

        let online = await NetworkMonitor.shared.isOnline
        guard online else {
            structuredError = .offline
            return
        }

        do {
            page = try await MusicRepository.artist(browseId)
            structuredError = nil
        } catch {
            structuredError = StructuredNetworkError.from(error)
        }
    }

    private func extractHeaderTint(from urlString: String?) async {
        guard artworkColors, let url = urlString.artworkAt(Art.header) else {
            headerTint = nil
            return
        }
        if let cached = ArtworkColorExtractor.shared.cachedColor(for: url.absoluteString) {
            headerTint = cached
            return
        }
        if let image = await ArtworkImageCache.shared.image(for: url) {
            headerTint = await ArtworkColorExtractor.shared.dominantColor(for: image, cacheKey: url.absoluteString)
        }
    }
}
