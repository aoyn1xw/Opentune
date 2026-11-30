import OpenTuneCore
import SwiftUI
import UIKit

/// Legacy alias bridged to `AppTheme` so existing views stay compatible.
enum Theme {
    static var accent: Color { AppTheme.accent }
    static var background: Color { AppTheme.background }
    static var card: Color { AppTheme.card }
    static var subtle: Color { AppTheme.subtle }
}

/** Where a tap on a card or row goes. */
enum Route: Hashable {
    case collection(browseId: String, title: String?)
    case artist(browseId: String)
    /** A playlist made on the phone. */
    case playlist(id: String)

    static func of(browseId: String, title: String? = nil) -> Route {
        BrowseType.of(browseId) == .artist ? .artist(browseId: browseId) : .collection(browseId: browseId, title: title)
    }
}

// MARK: - Artwork Cache & View

/// Bounded `NSCache`-backed image store that prevents repeated network fetches and image decoding.
actor ArtworkImageCache {
    static let shared = ArtworkImageCache()

    nonisolated(unsafe) private let cache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 200
        c.totalCostLimit = 40 * 1024 * 1024
        return c
    }()

    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    nonisolated func cachedImage(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    func image(for url: URL) async -> UIImage? {
        if let hit = cache.object(forKey: url as NSURL) {
            return hit
        }
        if let existing = inFlight[url] {
            return await existing.value
        }

        let task = Task<UIImage?, Never> {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    return nil
                }
                guard let image = UIImage(data: data) else { return nil }
                let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
                cache.setObject(image, forKey: url as NSURL, cost: max(1, cost))
                return image
            } catch {
                return nil
            }
        }

        inFlight[url] = task
        let result = await task.value
        inFlight[url] = nil
        return result
    }
}

/** A cover, fetched at the size it's drawn, with bounded caching and smooth fade-in. */
struct Artwork: View {
    let url: String?
    var size: Int = Art.row
    var corner: CGFloat = AppRadius.sm
    var circle = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loadedImage: UIImage?
    @State private var didFadeIn = false

    private var resolvedURL: URL? {
        url.artworkAt(size)
    }

    var body: some View {
        let displayed = loadedImage ?? resolvedURL.flatMap { ArtworkImageCache.shared.cachedImage(for: $0) }

        ZStack {
            placeholder
            if let displayed {
                Image(uiImage: displayed)
                    .resizable()
                    .scaledToFill()
                    .opacity(didFadeIn || loadedImage == nil ? 1 : 0)
            }
        }
        .clipShape(circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: corner, style: .continuous)))
        .task(id: resolvedURL) {
            guard let resolvedURL else {
                loadedImage = nil
                return
            }
            if let cached = ArtworkImageCache.shared.cachedImage(for: resolvedURL) {
                loadedImage = cached
                didFadeIn = true
                return
            }
            didFadeIn = false
            let fetched = await ArtworkImageCache.shared.image(for: resolvedURL)
            guard !Task.isCancelled else { return }
            loadedImage = fetched
            if reduceMotion {
                didFadeIn = true
            } else {
                withAnimation(.easeOut(duration: 0.22)) {
                    didFadeIn = true
                }
            }
        }
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            AppTheme.card
            Image(systemName: "music.note")
                .font(.body)
                .foregroundStyle(AppTheme.tertiaryText)
        }
    }
}

// MARK: - Typography & Badges

/** YouTube Music's explicit mark, a small square E in front of a subtitle. */
struct ExplicitBadge: View {
    @ScaledMetric(relativeTo: .caption2) private var badgeSize: CGFloat = 14

    var body: some View {
        Text("E")
            .font(.system(size: max(9, badgeSize * 0.64), weight: .bold))
            .foregroundStyle(AppTheme.subtle)
            .frame(width: badgeSize, height: badgeSize)
            .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(AppTheme.separator))
            .accessibilityLabel("Explicit")
    }
}

struct SubtitleLine: View {
    let text: String
    var explicit = false
    var font: Font = .subheadline

    var body: some View {
        HStack(spacing: 5) {
            if explicit { ExplicitBadge() }
            Text(text)
                .font(font)
                .foregroundStyle(AppTheme.subtle)
                .lineLimit(1)
        }
    }
}

// MARK: - Song Row & Menu

/** One track in a list: tap plays (or toggles selection), the menu queues it, likes it or opens its pages. */
struct SongRow: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @ScaledMetric(relativeTo: .body) private var artworkSize: CGFloat = 50

    let song: Song
    var number: Int?
    var inPlaylist: String?
    var isSelected: Bool?
    var onTap: () -> Void

    init(
        song: Song,
        number: Int? = nil,
        inPlaylist: String? = nil,
        isSelected: Bool? = nil,
        onTap: @escaping () -> Void
    ) {
        self.song = song
        self.number = number
        self.inPlaylist = inPlaylist
        self.isSelected = isSelected
        self.onTap = onTap
    }

    private var isPlaying: Bool {
        player.current?.videoId == song.videoId
    }

    private var subtitleText: String {
        [song.artist, song.durationText].compactMap { $0 }.joined(separator: " • ")
    }

    var body: some View {
        Button {
            Haptics.selection()
            onTap()
        } label: {
            HStack(spacing: AppSpacing.sm) {
                if let isSelected {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? AppTheme.accent : AppTheme.subtle)
                        .accessibilityHidden(true)
                }

                if let number {
                    Text("\(number)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(isPlaying ? AppTheme.accent : AppTheme.subtle)
                        .frame(minWidth: 28)
                } else {
                    ZStack {
                        Artwork(url: song.thumbnailUrl)
                            .frame(width: artworkSize, height: artworkSize)
                        if isPlaying {
                            RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                                .fill(.black.opacity(0.45))
                                .frame(width: artworkSize, height: artworkSize)
                            NowPlayingBars(playing: player.isPlaying)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(isPlaying ? AppTheme.accent : AppTheme.primaryText)

                    HStack(spacing: 5) {
                        if library.isDownloaded(song) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(AppTheme.accent)
                                .accessibilityLabel("Downloaded")
                        }
                        SubtitleLine(text: subtitleText, explicit: song.isExplicit == true)
                    }
                }

                Spacer(minLength: 0)

                if let fraction = library.downloading[song.videoId] {
                    ZStack {
                        Circle().stroke(AppTheme.separator, lineWidth: 2.5)
                        Circle().trim(from: 0, to: max(0.03, fraction))
                            .stroke(AppTheme.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.easeOut(duration: 0.3), value: fraction)
                    }
                    .frame(width: 18, height: 18)
                    .accessibilityLabel("Downloading, \(Int(fraction * 100)) percent")
                }

                if isSelected == nil {
                    SongMenu(song: song, inPlaylist: inPlaylist)
                        .foregroundStyle(AppTheme.subtle)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityHint(isSelected != nil ? "Double tap to toggle selection" : "Double tap to play")
        .accessibilityAddTraits(isSelected == true ? [.isSelected] : [])
    }

    private var accessibilitySummary: String {
        var parts = [song.title, song.artist]
        if song.isExplicit == true { parts.append("Explicit") }
        if isPlaying { parts.append(player.isPlaying ? "Playing" : "Paused") }
        if library.isDownloaded(song) { parts.append("Downloaded") }
        if let duration = song.durationText, !duration.isEmpty { parts.append(duration) }
        return parts.joined(separator: ", ")
    }
}

/** The "…" menu for a song. */
struct SongMenu: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @Environment(\.openRoute) private var openRoute
    let song: Song
    /** The playlist this row is in, for a "Remove from playlist" item. */
    var inPlaylist: String?
    @State private var choosingPlaylist = false
    @State private var editingInfo = false

    private var shareURL: URL {
        URL(string: "https://music.youtube.com/watch?v=\(song.videoId)")!
    }

    var body: some View {
        Menu {
            Button {
                Haptics.impact(.light)
                player.playNext(song)
            } label: {
                Label("Play next", systemImage: "text.insert")
            }

            Button {
                Haptics.impact(.light)
                player.addToQueue(song)
            } label: {
                Label("Add to queue", systemImage: "text.append")
            }

            Button {
                Haptics.impact(.light)
                player.play([song])
            } label: {
                if song.isLocalTrack {
                    Label("Play", systemImage: "play")
                } else {
                    Label("Start radio", systemImage: "dot.radiowaves.left.and.right")
                }
            }

            Button {
                Haptics.impact(.light)
                library.toggleLike(song)
            } label: {
                library.isLiked(song)
                    ? Label("Remove from liked", systemImage: "heart.slash")
                    : Label("Like", systemImage: "heart")
            }

            Button { choosingPlaylist = true } label: {
                Label("Add to playlist", systemImage: "text.badge.plus")
            }

            if let inPlaylist {
                Button(role: .destructive) {
                    library.remove(song.videoId, from: inPlaylist)
                } label: {
                    Label("Remove from playlist", systemImage: "minus.circle")
                }
            }

            if song.isLocalTrack {
                // Imported files are already on the device: no download, but their tags can be edited.
                Button { editingInfo = true } label: {
                    Label("Edit Info", systemImage: "pencil")
                }
            } else if library.isDownloaded(song) {
                Button(role: .destructive) {
                    library.removeDownload(song.videoId)
                } label: {
                    Label("Remove download", systemImage: "trash")
                }
            } else if library.downloading[song.videoId] != nil {
                Button {
                    library.cancelDownload(song.videoId)
                } label: {
                    Label("Stop downloading", systemImage: "xmark.circle")
                }
            } else {
                Button {
                    library.download(song)
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
            }

            if let openRoute, let artistId = song.artistId {
                Button { openRoute(.artist(browseId: artistId)) } label: {
                    Label("Go to artist", systemImage: "person")
                }
            }

            if let openRoute, let albumId = song.albumId {
                Button { openRoute(.collection(browseId: albumId, title: song.albumName)) } label: {
                    Label("Go to album", systemImage: "square.stack")
                }
            }

            if !song.isLocalTrack {
                // A local file has no public link to share.
                ShareLink(item: shareURL, subject: Text(song.title), message: Text(verbatim: "\(song.title) — \(song.artist)")) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .frame(minWidth: 36, minHeight: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("More options for \(song.title)"))
        .sheet(isPresented: $choosingPlaylist) { PlaylistPicker(song: song) }
        .sheet(isPresented: $editingInfo) { TrackMetadataEditor(videoId: song.videoId) }
    }
}

// MARK: - Playlists & Covers

/** Picks a playlist for a song, or makes a new one with it in. */
struct PlaylistPicker: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    let song: Song
    @State private var newName = ""
    @State private var naming = false

    var body: some View {
        NavigationStack {
            List {
                Button { naming = true } label: { Label("New playlist", systemImage: "plus") }
                ForEach(library.playlists) { p in
                    let there = p.songs.contains { $0.videoId == song.videoId }
                    Button {
                        Haptics.impact(.light)
                        library.add(song, to: p.id)
                        dismiss()
                    } label: {
                        HStack(spacing: AppSpacing.sm) {
                            PlaylistCover(playlist: p).frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).foregroundStyle(AppTheme.primaryText)
                                Text(songCount(p.songs.count)).font(.caption).foregroundStyle(AppTheme.subtle)
                            }
                            Spacer()
                            if there { Image(systemName: "checkmark").foregroundStyle(AppTheme.accent) }
                        }
                    }
                    .disabled(there)
                }
            }
            .navigationTitle("Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("New playlist", isPresented: $naming) {
                TextField("Name", text: $newName)
                Button("Create") {
                    library.createPlaylist(newName, with: song)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/** A playlist's tile: four covers in a square, one when there's one, a note when there are none. */
struct PlaylistCover: View {
    let playlist: LocalPlaylist
    var corner: CGFloat = AppRadius.sm

    var body: some View {
        let covers = playlist.covers
        let custom = Library.customArtworkURL(for: playlist)
        GeometryReader { geo in
            let half = geo.size.width / 2
            Group {
                if let custom {
                    Artwork(url: custom.absoluteString, size: Art.card, corner: 0)
                } else if covers.count >= 4 {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) { tile(covers[0], half); tile(covers[1], half) }
                        HStack(spacing: 0) { tile(covers[2], half); tile(covers[3], half) }
                    }
                } else if let first = covers.first {
                    Artwork(url: first, size: Art.card, corner: 0)
                } else {
                    ZStack {
                        LinearGradient(colors: [AppTheme.accent.opacity(0.55), AppTheme.card], startPoint: .topLeading, endPoint: .bottomTrailing)
                        Image(systemName: "music.note.list")
                            .font(.system(size: geo.size.width * 0.32))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }

    private func tile(_ url: String, _ side: CGFloat) -> some View {
        Artwork(url: url, size: Art.row, corner: 0).frame(width: side, height: side).clipped()
    }
}

func songCount(_ n: Int) -> String { String(localized: "\(n) songs", comment: "Number of songs; pluralized in the string catalog") }

// MARK: - Cards & Section Headers

/** A card in a horizontal shelf. */
struct ShelfCard: View {
    let item: ShelfItem
    var width: CGFloat = 150

    var body: some View {
        MediaCard(
            title: item.title,
            subtitle: item.subtitle,
            thumbnailUrl: item.thumbnailUrl,
            explicit: item.explicit,
            isCircle: item.type == .artist,
            width: width
        )
    }
}

/** Reusable media card for horizontal shelves and responsive grids. */
struct MediaCard: View {
    let title: String
    var subtitle: String = ""
    var thumbnailUrl: String?
    var explicit: Bool = false
    var isCircle: Bool = false
    var width: CGFloat? = 150
    var corner: CGFloat = 10

    var body: some View {
        VStack(alignment: isCircle ? .center : .leading, spacing: 6) {
            Group {
                if let width {
                    Artwork(url: thumbnailUrl, size: Art.card, corner: corner, circle: isCircle)
                        .frame(width: width, height: width)
                } else {
                    Artwork(url: thumbnailUrl, size: Art.card, corner: corner, circle: isCircle)
                        .aspectRatio(1, contentMode: .fit)
                }
            }

            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(2)
                .multilineTextAlignment(isCircle ? .center : .leading)
                .frame(maxWidth: width ?? .infinity, alignment: isCircle ? .center : .leading)

            if !subtitle.isEmpty || explicit {
                SubtitleLine(text: subtitle, explicit: explicit, font: .caption)
                    .frame(maxWidth: width ?? .infinity, alignment: isCircle ? .center : .leading)
            }
        }
        .frame(width: width)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([title, explicit ? "Explicit" : nil, subtitle.isEmpty ? nil : subtitle].compactMap { $0 }.joined(separator: ", "))
    }
}

/** Three bars that move while the song plays. */
struct NowPlayingBars: View {
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<3, id: \.self) { i in
                Capsule().fill(.white)
                    .frame(width: 3, height: playing ? (phase && !reduceMotion ? [14, 8, 11][i] : [6, 14, 8][i]) : 4)
            }
        }
        .frame(height: 16)
        .animation(playing && !reduceMotion ? .easeInOut(duration: 0.45).repeatForever(autoreverses: true) : .default, value: phase)
        .onAppear {
            if !reduceMotion { phase.toggle() }
        }
        .accessibilityHidden(true)
    }
}

struct SectionTitle: View {
    let title: String
    var strapline: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if !strapline.isEmpty {
                Text(strapline.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.subtle)
            }
            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
}

/** One horizontal shelf: section header + horizontally scrolling cards. The single shelf renderer shared by Home and Discover — do not re-implement this pattern per tab. */
struct ShelfSection<Content: View>: View {
    let title: String
    var strapline: String = ""
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            SectionTitle(title: title, strapline: strapline)
                .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: AppSpacing.md) {
                    content()
                }
                .padding(.horizontal)
            }
        }
    }
}

/** A shelf of tappable media cards — the shared Home/Discover pattern for provider shelves and local song shelves. */
struct ShelfItemSection: View {
    let title: String
    var strapline: String = ""
    let items: [ShelfItem]
    var onSelect: (ShelfItem) -> Void

    var body: some View {
        ShelfSection(title: title, strapline: strapline) {
            ForEach(items) { item in
                Button {
                    Haptics.selection()
                    onSelect(item)
                } label: {
                    ShelfCard(item: item)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Share Sheet

/// UIKit share sheet wrapper for imperative sharing flows.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var excludedActivityTypes: [UIActivity.ActivityType]? = nil

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.excludedActivityTypes = excludedActivityTypes
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Navigation from anywhere

private struct OpenRouteKey: EnvironmentKey {
    // Computed so no shared mutable non-Sendable closure is stored (Swift 6 concurrency safety).
    static var defaultValue: ((Route) -> Void)? { nil }
}

extension EnvironmentValues {
    /** Pushes a page onto the current tab's stack; set by each tab's NavigationStack, nil elsewhere (the player sheet). */
    var openRoute: ((Route) -> Void)? {
        get { self[OpenRouteKey.self] }
        set { self[OpenRouteKey.self] = newValue }
    }
}

/** A tab's navigation stack, with album, playlist and artist pages wired in. */
struct RoutedStack<Content: View>: View {
    @State private var path = NavigationPath()
    @ViewBuilder var content: () -> Content

    var body: some View {
        NavigationStack(path: $path) {
            content()
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case let .collection(id, title): CollectionView(browseId: id, initialTitle: title)
                    case let .artist(id): ArtistView(browseId: id)
                    case let .playlist(id): LocalPlaylistView(id: id)
                    }
                }
        }
        .environment(\.openRoute) { path.append($0) }
    }
}

// MARK: - Utilities

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

extension View {
    /** A bounce on iOS 17's symbol effects; nothing before. */
    @ViewBuilder func symbolEffectBounce(_ value: Bool) -> some View {
        if #available(iOS 17.0, *) { self.symbolEffect(.bounce, value: value) } else { self }
    }
}
