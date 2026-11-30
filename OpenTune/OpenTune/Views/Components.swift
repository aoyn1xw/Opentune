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

    private var inFlight: [NSURL: Task<UIImage?, Never>] = [:]

    nonisolated func cachedImage(for url: URL, maxPixelSize: Int? = nil) -> UIImage? {
        cache.object(forKey: Self.cacheKey(for: url, maxPixelSize: maxPixelSize))
    }

    /** Cache entries are keyed by URL *and* requested size: a local file URL carries no size, so the same photo at row size and header size are different entries — otherwise the first (small) decode would be served everywhere, blurry. */
    private static func cacheKey(for url: URL, maxPixelSize: Int?) -> NSURL {
        NSURL(string: "\(url.absoluteString)#\(maxPixelSize ?? 0)") ?? url as NSURL
    }

    /**
     * A thumbnail of [data] at the pixel size the YouTube image URL asks for
     * (`w…-h…`), or at [maxPixelSize] when the URL carries no size (local
     * files, picked photos) — never a full decode when the caller knows the
     * display size. When both are known, the smaller wins. Thumbnailing at
     * decode time is what keeps a 160px row from holding a 1200px bitmap.
     */
    nonisolated static func downsampled(data: Data, url: URL, maxPixelSize: Int? = nil) -> UIImage? {
        // The size YouTube's URL asks for (`w…-h…`); a plain string search,
        // not a max over every digit run in the URL (ids carry big numbers).
        let urlPixels: Int? = {
            let string = url.absoluteString
            guard let range = string.range(of: #"w(\d+)-h(\d+)"#, options: .regularExpression) else { return nil }
            let sizePart = String(string[range]).dropFirst()
            let numbers = sizePart.split(separator: "-").compactMap { Int($0.dropFirst()) }
            return numbers.max()
        }()
        let maxPixels = [urlPixels, maxPixelSize].compactMap { $0 }.min()
        guard let maxPixels, maxPixels > 0 else { return UIImage(data: data) }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: thumbnail)
    }

    func image(for url: URL, maxPixelSize: Int? = nil) async -> UIImage? {
        let key = Self.cacheKey(for: url, maxPixelSize: maxPixelSize)
        if let hit = cache.object(forKey: key) {
            return hit
        }
        if let existing = inFlight[key] {
            return await existing.value
        }

        let task = Task<UIImage?, Never> {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    return nil
                }
                // Decode at the size the URL asks for, never full resolution: a
                // 160px row and a 1200px player image of the same art are
                // different URLs, and each must cost only the pixels it draws.
                // Local files carry no size in the URL, so the caller's display
                // size is the bound instead (see downsampled).
                guard let image = Self.downsampled(data: data, url: url, maxPixelSize: maxPixelSize) else { return nil }
                let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
                cache.setObject(image, forKey: key, cost: max(1, cost))
                return image
            } catch {
                return nil
            }
        }

        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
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
        let displayed = loadedImage ?? resolvedURL.flatMap { ArtworkImageCache.shared.cachedImage(for: $0, maxPixelSize: size) }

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
            if let cached = ArtworkImageCache.shared.cachedImage(for: resolvedURL, maxPixelSize: size) {
                loadedImage = cached
                didFadeIn = true
                return
            }
            didFadeIn = false
            let fetched = await ArtworkImageCache.shared.image(for: resolvedURL, maxPixelSize: size)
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

/**
 * A song with its position in a list and an id that stays unique when the
 * same song appears twice (a playlist with a duplicate, a queue with a
 * repeat). `List` requires unique row ids — two rows sharing a video id is
 * undefined behaviour there and has crashed on reorder and delete.
 */
struct IndexedSong: Identifiable {
    let id: String
    let index: Int
    let song: Song
}

extension Array where Element == Song {
    /** Each song with its index and a per-occurrence unique id. */
    var indexed: [IndexedSong] {
        var seen: [String: Int] = [:]
        seen.reserveCapacity(count)
        return enumerated().map { index, song in
            let occurrence = seen[song.videoId, default: 0]
            seen[song.videoId] = occurrence + 1
            return IndexedSong(id: occurrence == 0 ? song.videoId : "\(song.videoId)#\(occurrence)", index: index, song: song)
        }
    }
}

/** One track in a list: tap plays (or toggles selection), the menu queues it, likes it or opens its pages. */
struct SongRow: View {
    // Rows observe only the current-song id and play state, never the whole
    // player: a long list must not re-evaluate on every player publish.
    @EnvironmentObject private var status: NowPlayingStatus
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
        status.currentId == song.videoId
    }

    private var subtitleText: String {
        [song.artist, song.durationText].compactMap { $0 }.joined(separator: " • ")
    }

    var body: some View {
        HStack(spacing: AppSpacing.sm) {
            Button {
                Haptics.selection()
                onTap()
            } label: {
                HStack(spacing: AppSpacing.sm) {
                    if let isSelected {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? AppTheme.textAccent : AppTheme.subtle)
                            .accessibilityHidden(true)
                    }

                    if let number {
                        Text("\(number)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(isPlaying ? AppTheme.textAccent : AppTheme.subtle)
                            .frame(minWidth: 28)
                    } else {
                        ZStack {
                            Artwork(url: song.thumbnailUrl)
                                .frame(width: artworkSize, height: artworkSize)
                            if isPlaying {
                                RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                                    .fill(.black.opacity(0.45))
                                    .frame(width: artworkSize, height: artworkSize)
                                NowPlayingBars(playing: status.isPlaying)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                            .foregroundStyle(isPlaying ? AppTheme.textAccent : AppTheme.primaryText)

                        HStack(spacing: 5) {
                            if library.isDownloaded(song) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(AppTheme.textAccent)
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
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilitySummary)
            .accessibilityHint(isSelected != nil ? "Double tap to toggle selection" : "Double tap to play")
            .accessibilityAddTraits(isSelected == true ? [.isSelected] : [])

            // The menu is a sibling of the play button, not inside it: the old
            // combined element swallowed it, so VoiceOver could never reach it.
            if isSelected == nil {
                SongMenu(song: song, inPlaylist: inPlaylist)
                    .foregroundStyle(AppTheme.subtle)
            }
        }
    }

    private var accessibilitySummary: String {
        var parts = [song.title, song.artist]
        if song.isExplicit == true { parts.append("Explicit") }
        if isPlaying { parts.append(status.isPlaying ? "Playing" : "Paused") }
        if library.isDownloaded(song) { parts.append("Downloaded") }
        if let duration = song.durationText, !duration.isEmpty { parts.append(duration) }
        return parts.joined(separator: ", ")
    }
}

/** The "…" menu for a song. */
struct SongMenu: View {
    @PlayerHandle private var player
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
            Section("Playback") {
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
                        // Labelled radio because Player.play(_:from:) appends a
                        // radio queue after a lone song; if that changes, so must this.
                        Label("Start radio", systemImage: "dot.radiowaves.left.and.right")
                    }
                }

                if !song.isLocalTrack {
                    Button {
                        Haptics.impact(.light)
                        player.play([song])
                        NotificationCenter.default.post(name: .openTuneShowLyrics, object: nil)
                    } label: {
                        Label("View Lyrics", systemImage: "music.note")
                    }
                }
            }

            Section("Library") {
                Button {
                    Haptics.impact(.light)
                    library.toggleLike(song)
                } label: {
                    library.isLiked(song)
                        ? Label("Remove from Favorites", systemImage: "heart.slash")
                        : Label("Favorite", systemImage: "heart")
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

                if library.isLiked(song) || library.isDownloaded(song) {
                    Button(role: .destructive) {
                        if library.isLiked(song) { library.toggleLike(song) }
                        if library.isDownloaded(song) { library.removeDownload(song.videoId) }
                    } label: {
                        Label("Remove from Library", systemImage: "trash")
                    }
                }
            }

            Section("Offline") {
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
            }

            Section("Navigate") {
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
            }

            if !song.isLocalTrack {
                // A local file has no public link to share.
                Section("Share") {
                    ShareLink(item: shareURL, subject: Text(song.title), message: Text(verbatim: "\(song.title) — \(song.artist)")) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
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
                            if there { Image(systemName: "checkmark").foregroundStyle(AppTheme.textAccent) }
                        }
                    }
                    .disabled(there)
                }
            }
            .navigationTitle("Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            // The full creation sheet, not a name-only alert: the pending song
            // rides along as the initial selection, so nothing is dropped.
            .sheet(isPresented: $naming) {
                CreatePlaylistView(initialSongs: [song]) { _ in dismiss() }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/** A playlist's tile: four covers in a square, one when there's one, a note when there are none. */
/** The shared no-artwork cover fallback for PlaylistCover and MixCover: a tinted gradient with a dark scrim behind the glyph, so the white glyph reads on a light canvas too (without the scrim the gradient's bottom half is near-white in light mode and the glyph washes out). */
struct EmptyCoverFallback: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [AppTheme.accent.opacity(0.55), AppTheme.card], startPoint: .topLeading, endPoint: .bottomTrailing)
            Color.black.opacity(0.35)
            // One oversized glyph, clipped by the tile: it reads as a
            // large note at any tile size without measuring the tile.
            Image(systemName: "music.note.list")
                .font(.system(size: 100, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
        }
    }
}

/** The 15-second preview button shared by CreatePlaylistView and PlaylistExpansionSection: a progress ring around a play/stop glyph. Kept in one place so the two call sites cannot drift. */
struct PreviewButton: View {
    let song: Song
    @ObservedObject var previews: PreviewCoordinator
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library

    var body: some View {
        if previews.supportsPreview(song) {
            Button {
                previews.preview(song, player: player, localURL: library.offline(song.videoId)?.url)
            } label: {
                ZStack {
                    if previews.isPreviewing(song) {
                        Circle()
                            .trim(from: 0, to: max(0.03, previews.progress))
                            .stroke(AppTheme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 28, height: 28)
                    }
                    Image(systemName: previews.isPreviewing(song) ? "stop.fill" : "play.fill")
                        .font(.caption)
                        .foregroundStyle(AppTheme.primaryText)
                }
                .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(previews.isPreviewing(song) ? "Stop preview of \(song.title)" : "Preview \(song.title), 15 seconds")
        }
    }
}

struct PlaylistCover: View {
    let playlist: LocalPlaylist
    var corner: CGFloat = AppRadius.sm

    var body: some View {
        let covers = playlist.covers
        let custom = Library.customArtworkURL(for: playlist)
        Group {
            if let custom {
                Artwork(url: custom.absoluteString, size: Art.card, corner: 0)
            } else if covers.count >= 4 {
                MosaicGridLayout {
                    ForEach(Array(covers.prefix(4).enumerated()), id: \.offset) { _, url in
                        Artwork(url: url, size: Art.row, corner: 0)
                    }
                }
            } else if let first = covers.first {
                Artwork(url: first, size: Art.card, corner: 0)
            } else {
                EmptyCoverFallback()
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/**
 * Four square covers in a 2×2 grid, each at half the proposed size. The
 * layout pass — not a GeometryReader per tile — does the measuring, so a
 * long playlist list doesn't pay a layout pass per row.
 */
struct MosaicGridLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let half = CGSize(width: bounds.width / 2, height: bounds.height / 2)
        for (index, subview) in subviews.enumerated() {
            let origin = CGPoint(
                x: bounds.minX + (index % 2 == 1 ? half.width : 0),
                y: bounds.minY + (index >= 2 ? half.height : 0)
            )
            subview.place(at: origin, proposal: ProposedViewSize(half))
        }
    }
}

/**
 * One chip treatment for every filter row in the app (Library categories and
 * Search scopes were two different components with two selected states).
 * Selected is a tinted accent treatment, not a filled pill: white text on a
 * vivid accent fill fails WCAG AA 4.5:1 for every preset in light mode.
 * Unselected is the card surface.
 */
struct FilterChip: View {
    let title: String
    var isSelected: Bool
    var action: () -> Void

    var body: some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            Text(LocalizedStringKey(title))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isSelected ? AppTheme.textAccent : AppTheme.primaryText)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    isSelected ? AnyShapeStyle(AppTheme.accent.opacity(0.15)) : AnyShapeStyle(AppTheme.card),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/**
 * Normalizes any picked image to a bounded JPEG so covers stay small on disk.
 * One helper for every cover picker (TrackMetadataEditor and
 * PlaylistArtworkMenu used to carry identical copies).
 */
func normalizedCoverJPEG(_ data: Data) -> Data? {
    guard let image = UIImage(data: data) else { return nil }
    let maxSide: CGFloat = 1200
    let scale = min(1, maxSide / max(image.size.width, image.size.height))
    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    let resized = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    return resized.jpegData(compressionQuality: 0.88)
}

func songCount(_ n: Int) -> String { String(localized: "\(n) songs", comment: "Number of songs; pluralized in the string catalog") }

// MARK: - Cards & Section Headers

/** A card in a horizontal shelf. The width scales with Dynamic Type (150pt at standard sizes) so titles don't truncate at accessibility sizes; explicit widths (e.g. the artist-albums grid) are left alone. */
struct ShelfCard: View {
    let item: ShelfItem
    var width: CGFloat? = nil
    @ScaledMetric(relativeTo: .subheadline) private var scaledWidth: CGFloat = 150

    var body: some View {
        MediaCard(
            title: item.title,
            subtitle: item.subtitle,
            thumbnailUrl: item.thumbnailUrl,
            explicit: item.explicit,
            isCircle: item.type == .artist,
            width: width ?? scaledWidth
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
                // Straplines stay only where they add information, rendered as
                // plain subheadline — never uppercased marketing copy.
                Text(strapline)
                    .font(.subheadline)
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

/** One horizontal shelf: section header + horizontally scrolling cards. The single shelf renderer shared by Home and Discover — do not re-implement this pattern per tab. Pass `seeAll` and the header gains a "See All" affordance opening the shelf's full list. */
struct ShelfSection<Content: View>: View {
    let title: String
    var strapline: String = ""
    var seeAll: (() -> Void)? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack(alignment: .center, spacing: AppSpacing.sm) {
                SectionTitle(title: title, strapline: strapline)
                if let seeAll {
                    Button("See All") { seeAll() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.textAccent)
                        .accessibilityLabel("See all \(title)")
                }
            }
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
    var seeAll: (() -> Void)? = nil
    var onSelect: (ShelfItem) -> Void

    var body: some View {
        ShelfSection(title: title, strapline: strapline, seeAll: seeAll) {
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

/** A shelf's full list, as a sheet: every item as a row, tap routes the same way the card does. */
struct ShelfFullListView: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let items: [ShelfItem]
    var onSelect: (ShelfItem) -> Void

    var body: some View {
        NavigationStack {
            List(items) { item in
                Button {
                    onSelect(item)
                    dismiss()
                } label: {
                    HStack(spacing: AppSpacing.sm) {
                        Artwork(url: item.thumbnailUrl)
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.body.weight(.medium))
                                .foregroundStyle(AppTheme.primaryText)
                                .lineLimit(2)
                            SubtitleLine(text: item.subtitle, explicit: item.explicit)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.forward")
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
                .buttonStyle(.plain)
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

private struct OpenLibraryDestinationKey: EnvironmentKey {
    static var defaultValue: ((LibraryDestination) -> Void)? { nil }
}

private struct OpenSettingsKey: EnvironmentKey {
    static var defaultValue: (() -> Void)? { nil }
}

extension EnvironmentValues {
    /** Pushes a page onto the current tab's stack; set by each tab's NavigationStack, nil elsewhere (the player sheet). */
    var openRoute: ((Route) -> Void)? {
        get { self[OpenRouteKey.self] }
        set { self[OpenRouteKey.self] = newValue }
    }

    /** Pushes a library page onto the current stack; set by `RoutedStack`. */
    var openLibraryDestination: ((LibraryDestination) -> Void)? {
        get { self[OpenLibraryDestinationKey.self] }
        set { self[OpenLibraryDestinationKey.self] = newValue }
    }

    /** Pushes Settings onto the current stack; set by `RoutedStack`. */
    var openSettings: (() -> Void)? {
        get { self[OpenSettingsKey.self] }
        set { self[OpenSettingsKey.self] = newValue }
    }
}

/** Library pages that are pushed by value, so they sit in the stack's path like every other page. */
enum LibraryDestination: Hashable {
    case collections
    case smartPlaylists
    case imported
    case automaticCollection(AutomaticCollection)
    case smartPlaylist(id: String)
    /** An album or artist grouped from library songs that has no catalogue page. */
    case localCollection(title: String, subtitle: String, songs: [Song])
}

/**
 * A tab's navigation stack, with every pushable page wired in at the root.
 *
 * All destinations are value-based and registered here, once. Pushing a view
 * with `NavigationLink(destination:)` onto this path-bound stack and then
 * declaring `navigationDestination` inside that pushed view is what broke
 * Settings: the links inside it resolved against a path that did not contain
 * the screen they were on, so tapping a section did nothing.
 */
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
                .navigationDestination(for: SettingsDestination.self) { destination in
                    SettingsDestinationView(destination: destination)
                }
                .navigationDestination(for: LibraryDestination.self) { destination in
                    switch destination {
                    case .collections: LibraryView.CollectionsListView()
                    case .smartPlaylists: LibraryView.SmartPlaylistsListView()
                    case .imported: LibraryView.ImportedListView()
                    case let .automaticCollection(collection): AutomaticCollectionDetailView(collection: collection)
                    case let .smartPlaylist(id): SmartPlaylistDetailView(id: id)
                    case let .localCollection(title, subtitle, songs):
                        LocalCollectionDetailView(title: title, subtitle: subtitle, songs: songs)
                    }
                }
        }
        .environment(\.openRoute) { path.append($0) }
        .environment(\.openSettings) { path.append(SettingsDestination.hub) }
        .environment(\.openLibraryDestination) { path.append($0) }
    }
}

// MARK: - Utilities

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

extension View {
    /** A bounce on iOS 17's symbol effects. The floor is iOS 26, so the availability guard is dead — the effect applies unconditionally. */
    func symbolEffectBounce(_ value: Bool) -> some View {
        self.symbolEffect(.bounce, value: value)
    }
}
