import OpenTuneCore
import SwiftUI

struct CollectionView: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    @AppStorage("appearance.artworkColors") private var artworkColors = true

    let browseId: String
    var initialTitle: String?

    @State private var page: CollectionPage?
    @State private var cachedDiscSections: [(disc: Int, songs: [Song])] = []
    @State private var cachedDurationText = ""
    @State private var loading = false
    @State private var structuredError: StructuredNetworkError?
    @State private var headerTint: Color?
    @State private var downloadedAllBanner = false
    @State private var motionTarget: MotionArtworkTarget?
    @State private var motionEditor = MotionArtworkEditorModel()

    private var shareURL: URL {
        let encoded = browseId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? browseId
        return URL(string: "https://music.youtube.com/browse/\(encoded)") ?? URL(string: "https://music.youtube.com")!
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if let page {
                    DetailHeader(
                        cover: {
                            if let motionTarget {
                                MotionArtworkView(albumKeys: motionTarget.keys, staticURL: page.thumbnailUrl, size: Art.header, corner: 14)
                            } else {
                                Artwork(url: page.thumbnailUrl, size: Art.header, corner: 14)
                            }
                        },
                        title: page.title.isEmpty ? initialTitle : page.title,
                        subtitle: page.subtitle,
                        countText: songCount(page.songs.count),
                        durationText: cachedDurationText,
                        isExplicit: BrowseType.of(browseId) == .album && page.songs.contains { $0.isExplicit == true },
                        showsDownload: true,
                        allDownloaded: !page.songs.isEmpty && page.songs.allSatisfy { library.isDownloaded($0) },
                        isEmpty: page.songs.isEmpty,
                        playTint: artworkColors ? AppTheme.adaptiveTint(from: headerTint) : AppTheme.accent,
                        onPlay: { player.play(page.songs) },
                        onShuffle: { player.play(page.songs.shuffled()) },
                        onDownload: {
                            library.downloadAll(page.songs, batchTitle: page.title.isEmpty ? initialTitle : page.title)
                            downloadedAllBanner = true
                        }
                    )

                    MotionArtworkStatusLabel(model: motionEditor)

                    if downloadedAllBanner {
                        Label("Queued \(page.songs.count) songs for download", systemImage: "arrow.down.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.textAccent)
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
                        let sections = cachedDiscSections
                        VStack(alignment: .leading, spacing: AppSpacing.md) {
                            ForEach(sections, id: \.disc) { section in
                                if sections.count > 1 {
                                    Text("Disc \(section.disc)")
                                        .font(.headline)
                                        .foregroundStyle(AppTheme.primaryText)
                                        .padding(.horizontal)
                                }
                                LazyVStack(spacing: 10) {
                                    ForEach(section.songs.indexed) { entry in
                                        let i = entry.index
                                        let song = entry.song
                                        SongRow(song: song, number: isAlbum ? (song.trackNumber ?? i + 1) : nil) {
                                            player.play(page.songs, from: page.songs.firstIndex(where: { $0.videoId == song.videoId }) ?? i)
                                        }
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
                        }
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
        }
        .background { ArtworkBackdrop(tint: artworkColors ? headerTint : nil) }
        .bottomScrollClearance()
        .navigationTitle(page == nil ? (initialTitle ?? "") : "")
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
                            .foregroundStyle(saved ? AppTheme.textAccent : AppTheme.primaryText)
                    }
                    .accessibilityLabel(saved ? "Remove from library" : "Save to library")

                    Menu {
                        Button {
                            player.addToQueue(page.songs)
                        } label: {
                            Label("Add to queue", systemImage: "text.append")
                        }
                        ShareLink(item: shareURL) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                        if let motionTarget {
                            Section {
                                MotionArtworkMenuItems(model: motionEditor, target: motionTarget)
                            }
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
        .onChange(of: library.downloads.count) {
            if downloadedAllBanner, let page, page.songs.allSatisfy({ library.isDownloaded($0) }) {
                downloadedAllBanner = false
            }
        }
        .task(id: downloadedAllBanner) {
            guard downloadedAllBanner else { return }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            downloadedAllBanner = false
        }
        .task(id: page?.thumbnailUrl) {
            await extractHeaderTint(from: page?.thumbnailUrl)
        }
        .motionArtworkEditor(motionEditor, target: motionTarget)
    }

    private func applyPage(_ nextPage: CollectionPage) {
        page = nextPage
        let title = nextPage.title.isEmpty ? (initialTitle ?? "") : nextPage.title
        motionTarget = BrowseType.of(browseId) == .album ? .album(browseId: browseId, title: title, songs: nextPage.songs) : nil
        cachedDiscSections = Self.discSections(nextPage.songs)
        cachedDurationText = collectionLengthText(nextPage.songs)
    }

    private func collectionLengthText(_ songs: [Song]) -> String {
        let totalMs = songs.reduce(Int64(0)) { $0 + $1.durationMs }
        guard totalMs > 0 else { return "" }
        return formatTime(Double(totalMs) / 1000)
    }

    private static func discSections(_ songs: [Song]) -> [(disc: Int, songs: [Song])] {
        let grouped = Dictionary(grouping: songs) { $0.discNumber ?? 1 }
        return grouped.keys.sorted().map { disc in (disc, grouped[disc] ?? []) }
    }

    private func load(forceRefresh: Bool = false) async {
        guard !loading else { return }
        if !forceRefresh, page == nil, let cached = await MusicRepository.cachedCollection(browseId, allowStale: true) {
            applyPage(cached.page)
            structuredError = nil
            if cached.isFresh { return }
        }
        loading = true
        defer { loading = false }

        let online = await NetworkMonitor.shared.isOnline
        guard online else {
            if page == nil { structuredError = .offline }
            return
        }

        do {
            let fetched = try await MusicRepository.collection(browseId, forceRefresh: forceRefresh)
            applyPage(fetched)
            structuredError = nil
        } catch {
            if page == nil {
                structuredError = StructuredNetworkError.from(error)
            }
        }
    }

    private func extractHeaderTint(from urlString: String?) async {
        guard artworkColors else {
            headerTint = nil
            return
        }
        headerTint = await ArtworkColorExtractor.shared.dominantColor(forArtwork: urlString)
    }
}

struct ArtistView: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    @Environment(\.openRoute) private var openRoute
    @AppStorage("appearance.artworkColors") private var artworkColors = true

    let browseId: String

    @State private var page: ArtistPage?
    @State private var loading = false
    @State private var structuredError: StructuredNetworkError?
    @State private var headerTint: Color?

    private var shareURL: URL {
        let encoded = browseId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? browseId
        return URL(string: "https://music.youtube.com/channel/\(encoded)") ?? URL(string: "https://music.youtube.com")!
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
                                .foregroundStyle(AppTheme.textAccent)
                            }
                        }
                        .padding(.horizontal)

                        LazyVStack(spacing: 10) {
                            ForEach(page.songs.indexed) { entry in
                                let i = entry.index
                                let song = entry.song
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
                    } else {
                        ErrorState(message: structuredError.userMessage) { Task { await load() } }
                    }
                } else {
                    LoadingState(message: "Loading artist…")
                }
            }
        }
        .ignoresSafeArea(edges: page == nil ? [] : .top)
        .background(AppTheme.background)
        .navigationTitle(page?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if page == nil {
                await load()
            }
        }
        .task(id: page?.thumbnailUrl) {
            await extractHeaderTint(from: page?.thumbnailUrl)
        }
        .bottomScrollClearance()
    }

    private func artistHeader(_ page: ArtistPage) -> some View {
        let tint = artworkColors ? AppTheme.adaptiveTint(from: headerTint) : AppTheme.accent
        return ZStack(alignment: .bottomLeading) {
            ZStack {
                Artwork(url: page.thumbnailUrl, size: Art.header, corner: 0)
                    .aspectRatio(1.6, contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: 320)
                    .clipped()
                LinearGradient(
                    colors: [.clear, tint.opacity(0.22), AppTheme.background],
                    startPoint: .top,
                    endPoint: .bottom
                )
                LinearGradient(
                    colors: [.black.opacity(0.4), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(maxHeight: 110, alignment: .top)
            }
            .aspectRatio(1.6, contentMode: .fill)
            .frame(maxWidth: .infinity, maxHeight: 320)
            .clipped()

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

                Button {
                    Haptics.impact(.light)
                    library.toggleSavedArtist(SavedArtist(
                        browseId: browseId,
                        name: page.name ?? "",
                        thumbnailUrl: page.thumbnailUrl
                    ))
                } label: {
                    Image(systemName: library.isSavedArtist(browseId) ? "heart.fill" : "heart")
                        .foregroundStyle(library.isSavedArtist(browseId) ? AppTheme.textAccent : AppTheme.primaryText)
                        .frame(width: 44)
                }
                .liquidGlassButton(prominent: false)
                .accessibilityLabel(library.isSavedArtist(browseId) ? "Unfollow artist" : "Follow artist")
            }
            .controlSize(.large)
        }
        .padding(.horizontal)
    }

    private func load(forceRefresh: Bool = false) async {
        guard !loading else { return }
        if !forceRefresh, page == nil, let cached = await MusicRepository.cachedArtist(browseId, allowStale: true) {
            page = cached.page
            structuredError = nil
            if cached.isFresh { return }
        }
        loading = true
        defer { loading = false }

        let online = await NetworkMonitor.shared.isOnline
        guard online else {
            if page == nil { structuredError = .offline }
            return
        }

        do {
            page = try await MusicRepository.artist(browseId, forceRefresh: forceRefresh)
            structuredError = nil
        } catch {
            if page == nil {
                structuredError = StructuredNetworkError.from(error)
            }
        }
    }

    private func extractHeaderTint(from urlString: String?) async {
        guard artworkColors else {
            headerTint = nil
            return
        }
        headerTint = await ArtworkColorExtractor.shared.dominantColor(forArtwork: urlString)
    }
}
