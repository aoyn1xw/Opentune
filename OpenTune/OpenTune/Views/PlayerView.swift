import AVKit
import MediaPlayer
import OpenTuneCore
import SwiftUI

/// Full-screen Now Playing experience with adaptive artwork-derived Liquid Glass,
/// Lyrics / Queue panes, full transport & utility controls, and an advanced
/// QueuePane with manual vs. autoplay separation, undo, and history.
struct PlayerView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.colorScheme) private var colorScheme

    @AppStorage("player.background") private var background = "artwork"
    @AppStorage("player.animatedBackground") private var animatedBackground = true
    @AppStorage("player.lyricsPreview") private var lyricsPreview = true

    @State private var pane: Pane
    @State private var scrub: Double?
    @State private var artworkTint: Color?
    /** The single sheet router for this view: one sheet at a time, no races
     between competing `.sheet` modifiers. */
    @State private var activeSheet: PlayerSheet?
    @State private var animateBackdropPhase = false

    /** Every sheet the player can present. The route case carries the
     destination directly — no wrapper struct needed. */
    private enum PlayerSheet: Identifiable {
        case audioSettings
        case trackInfo
        case history
        case route(Route)

        var id: String {
            switch self {
            case .audioSettings: return "audioSettings"
            case .trackInfo: return "trackInfo"
            case .history: return "history"
            case .route(let route): return "route-\(String(describing: route))"
            }
        }
    }

    init(initialPane: Pane = .cover) {
        _pane = State(initialValue: initialPane)
    }

    enum Pane: String, Identifiable {
        case cover = "Cover"
        case lyrics = "Lyrics"
        case queue = "Queue"

        var id: String { rawValue }
    }

    private var activeTint: Color {
        AppTheme.adaptiveTint(from: artworkTint)
    }

    var body: some View {
        Group {
            if verticalSizeClass == .compact {
                compactBody
            } else {
                portraitBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { backdrop }
        .adaptiveAnimation(.spring(response: 0.38, dampingFraction: 0.92), value: pane, reduceMotion: reduceMotion)
        .task(id: player.current?.videoId) {
            await loadArtworkTint(for: player.current)
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .audioSettings:
                AudioSettingsSheet()
            case .trackInfo:
                TrackDiagnosticsSheet(song: player.current, artworkTint: activeTint)
            case .history:
                QueueHistorySheet()
            case .route(let route):
                PlayerRouteSheet(route: route)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openTuneShowLyrics)) { _ in
            pane = .lyrics
        }
        // The player is a sheet outside the tabs' stacks, so album / artist links open here.
        .environment(\.openRoute) { route in
            activeSheet = .route(route)
        }
    }

    /** The current pane, in a frame that flexes to whatever space is left. */
    private var paneContent: some View {
        Group {
            switch pane {
            case .cover:
                coverPane
            case .lyrics:
                LyricsPane()
            case .queue:
                QueuePane(onShowHistory: { activeSheet = .history })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
    }

    /** Portrait: header, pane, title, transport, volume, utility bar. The pane is
     the only flexible child, so it absorbs the artwork space on tall screens and
     shrinks toward zero on short ones instead of pushing fixed controls offscreen. */
    private var portraitBody: some View {
        VStack(spacing: AppSpacing.md) {
            headerBar

            paneContent

            titleRow

            if lyricsPreview && pane == .cover, case let .synced(lines, _)? = player.lyrics {
                ProgressReader { progress in
                    let at = lines.activeIndex(Int64(progress.position * 1000))
                    if lines.indices.contains(at) {
                        Button {
                            Haptics.selection()
                            pane = .lyrics
                        } label: {
                            HStack(spacing: AppSpacing.xs) {
                                Image(systemName: "quote.bubble.fill")
                                    .font(.caption)
                                    .foregroundStyle(activeTint)
                                Text(lines[at].text)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(AppTheme.primaryText)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(AppTheme.subtle)
                            }
                            .padding(.horizontal, AppSpacing.sm)
                            .padding(.vertical, AppSpacing.xs)
                            .liquidGlass(in: Capsule(), tint: activeTint.opacity(0.22), interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Open lyrics: \(lines[at].text)"))
                    }
                }
            }

            seekBar
            controls
            VolumeBar(tint: activeTint)
            bottomBar
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.bottom, AppSpacing.sm)
    }

    /** Landscape / compact height: the pane takes the left half and the controls
     scroll on the right, so nothing is clipped when the screen is ~390 pt tall. */
    private var compactBody: some View {
        VStack(spacing: AppSpacing.xs) {
            headerBar

            HStack(alignment: .top, spacing: AppSpacing.md) {
                paneContent

                ScrollView(showsIndicators: false) {
                    VStack(spacing: AppSpacing.sm) {
                        titleRow
                        seekBar
                        controls
                        VolumeBar(tint: activeTint)
                        bottomBar
                    }
                    .padding(.bottom, AppSpacing.xs)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.xs)
    }

    // MARK: - Backdrop

    private var backdrop: some View {
        ZStack {
            if background == "amoled" {
                Color.black
            } else if reduceTransparency {
                // Reduce Transparency: no blurred artwork, gradients, or
                // animated glow — a flat surface, same as the amoled path.
                AppTheme.background
            } else {
                AppTheme.background

                if background == "artwork" {
                    GeometryReader { geo in
                        Artwork(url: player.current?.thumbnailUrl, size: Art.card, corner: 0)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .scaleEffect(animatedBackground && !reduceMotion && animateBackdropPhase ? 1.75 : 1.55)
                            .rotationEffect(.degrees(animatedBackground && !reduceMotion && animateBackdropPhase ? 8 : -4))
                            .blur(radius: 75)
                            .opacity(0.55)
                    }
                    .clipped()
                }

                // The scrim grades toward the backdrop colour of the current
                // appearance — white over the blurred artwork in light mode,
                // black in dark mode — so foreground text stays readable
                // without pinning the player dark.
                LinearGradient(
                    colors: [
                        activeTint.opacity(background == "gradient" ? 0.42 : 0.24),
                        scrimColor.opacity(0.45),
                        scrimColor.opacity(0.78)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                // plusLighter only reads on a dark canvas; in light mode the
                // blur + scrim is the backdrop.
                if animatedBackground && !reduceMotion && background != "amoled" && colorScheme == .dark {
                    RadialGradient(
                        colors: [activeTint.opacity(0.28), .clear],
                        center: animateBackdropPhase ? .topTrailing : .bottomLeading,
                        startRadius: 20,
                        endRadius: 420
                    )
                    .blendMode(.plusLighter)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .ignoresSafeArea()
        .adaptiveAnimation(.easeInOut(duration: 0.65), value: player.current?.videoId, reduceMotion: reduceMotion)
        .adaptiveAnimation(.easeInOut(duration: 0.65), value: artworkTint, reduceMotion: reduceMotion)
        .onAppear {
            guard animatedBackground, !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 9).repeatForever(autoreverses: true)) {
                animateBackdropPhase = true
            }
        }
        .onChange(of: reduceMotion) { reduced in
            if reduced {
                animateBackdropPhase = false
            } else if animatedBackground {
                withAnimation(.easeInOut(duration: 9).repeatForever(autoreverses: true)) {
                    animateBackdropPhase = true
                }
            }
        }
        .onChange(of: animatedBackground) { enabled in
            if enabled && !reduceMotion {
                withAnimation(.easeInOut(duration: 9).repeatForever(autoreverses: true)) {
                    animateBackdropPhase = true
                }
            } else {
                animateBackdropPhase = false
            }
        }
    }

    /** The backdrop scrim colour for the current appearance: black in dark
     mode, white in light mode. The "amoled" background choice stays black
     in both modes — that is the user's explicit setting, not a force. */
    private var scrimColor: Color {
        colorScheme == .dark ? .black : .white
    }

    private func loadArtworkTint(for song: Song?) async {
        guard let song else {
            artworkTint = nil
            return
        }
        if let cached = ArtworkColorExtractor.shared.cachedColor(for: song.videoId) {
            setArtworkTint(cached)
            return
        }
        guard let url = song.thumbnailUrl.artworkAt(Art.card),
              let image = await ArtworkImageCache.shared.image(for: url) else {
            return
        }
        guard let extracted = await ArtworkColorExtractor.shared.dominantColor(for: image, cacheKey: song.videoId),
              !Task.isCancelled else { return }
        setArtworkTint(extracted)
    }

    /** One place for the reduce-motion rule on artwork-tint changes: animate
     unless Reduce Motion is on. */
    private func setArtworkTint(_ color: Color) {
        if reduceMotion {
            artworkTint = color
        } else {
            withAnimation(.easeInOut(duration: 0.6)) { artworkTint = color }
        }
    }

    /** The share URL for a streamed track, or nil for local tracks. */
    private func shareURL(for song: Song) -> URL? {
        guard !song.isLocalTrack else { return nil }
        return URL(string: "https://music.youtube.com/watch?v=\(song.videoId)")
    }

    /** The current pane's name, shown in the header so the player always says where you are. */
    private var paneTitle: String {
        switch pane {
        case .cover: return String(localized: "Now Playing")
        case .lyrics: return String(localized: "Lyrics")
        case .queue: return String(localized: "Queue")
        }
    }

    // MARK: - Header

    /** Dismiss + pane title + options. Lyrics and Queue live in the bottom bar,
     so there is no second pane switcher here — the old fixed-size segmented
     capsule is what overflowed 320 pt screens. */
    private var headerBar: some View {
        VStack(spacing: AppSpacing.sm) {
            Capsule()
                .fill(Color.primary.opacity(0.28))
                .frame(width: 36, height: 5)
                .padding(.top, AppSpacing.xs)
                .accessibilityHidden(true)

            HStack(spacing: AppSpacing.xs) {
                Button {
                    Haptics.impact(.light)
                    dismiss()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .frame(width: 36, height: 36)
                }
                .liquidGlass(in: Circle(), interactive: true)
                .accessibilityLabel("Close player")

                Spacer(minLength: 4)

                Text(paneTitle)
                    .font(.headline)
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 4)

                Menu {
                    Button {
                        activeSheet = .trackInfo
                    } label: {
                        Label("Track Info & Quality", systemImage: "waveform.path.ecg")
                    }

                    Button {
                        activeSheet = .audioSettings
                    } label: {
                        Label("Equalizer & Audio", systemImage: "slider.horizontal.3")
                    }

                    if background != "amoled" {
                        Toggle(isOn: $animatedBackground) {
                            Label("Animated Backdrop", systemImage: "sparkles")
                        }
                    }

                    if let song = player.current {
                        if let albumId = song.albumId {
                            Button {
                                activeSheet = .route(.collection(browseId: albumId, title: song.albumName))
                            } label: {
                                Label("View Album", systemImage: "square.stack")
                            }
                        }
                        if let artistId = song.artistId {
                            Button {
                                activeSheet = .route(.artist(browseId: artistId))
                            } label: {
                                Label("View Artist", systemImage: "person")
                            }
                        }
                        if let shareURL = shareURL(for: song) {
                            ShareLink(item: shareURL, subject: Text(song.title), message: Text(verbatim: "\(song.title) — \(song.artist)")) {
                                Label("Share Track", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .frame(width: 36, height: 36)
                }
                .liquidGlass(in: Circle(), interactive: true)
                .accessibilityLabel("Player options")
            }
        }
    }

    // MARK: - Cover Pane

    private var coverPane: some View {
        GeometryReader { geo in
            let side = max(0, min(geo.size.width, geo.size.height))
            Artwork(url: player.current?.thumbnailUrl, size: Art.player, corner: AppRadius.xl)
                .frame(width: side, height: side)
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.xl, style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
                .scaleEffect(player.isPlaying ? 1.0 : 0.88)
                .shadow(color: activeTint.opacity(player.isPlaying ? 0.38 : 0.14), radius: 28, y: 14)
                .shadow(color: .black.opacity(0.55), radius: 24, y: 16)
                .adaptiveAnimation(.spring(response: 0.5, dampingFraction: 0.72), value: player.isPlaying, reduceMotion: reduceMotion)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    guard let song = player.current else { return }
                    Haptics.impact(.medium)
                    library.toggleLike(song)
                }
                .accessibilityLabel(player.current.map { Text("Album artwork for \($0.title) by \($0.artist)") } ?? Text("Album artwork"))
                .accessibilityHint("Double tap to like or unlike")
        }
    }

    // MARK: - Title & Metadata Row

    @ViewBuilder
    private var titleRow: some View {
        if let song = player.current {
            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                HStack(alignment: .center, spacing: AppSpacing.xs) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(AppTheme.primaryText)
                            .lineLimit(1)
                        SubtitleLine(text: song.artist, explicit: song.isExplicit == true, font: .body)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 2) {
                        Button {
                            Haptics.impact(.light)
                            library.toggleLike(song)
                        } label: {
                            Image(systemName: library.isLiked(song) ? "heart.fill" : "heart")
                                .font(.title3.weight(.medium))
                                .foregroundStyle(library.isLiked(song) ? activeTint : AppTheme.primaryText)
                                .symbolEffectBounce(library.isLiked(song))
                                .frame(width: 36, height: 36)
                                .background(
                                    library.isLiked(song) ? AnyShapeStyle(activeTint.opacity(0.16)) : AnyShapeStyle(.clear),
                                    in: Circle()
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(library.isLiked(song) ? "Remove from liked songs" : "Like song")

                        if let shareURL = shareURL(for: song) {
                            ShareLink(item: shareURL, subject: Text(song.title), message: Text(verbatim: "\(song.title) — \(song.artist)")) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.title3.weight(.medium))
                                    .foregroundStyle(AppTheme.primaryText)
                                    .frame(width: 36, height: 36)
                            }
                            .accessibilityLabel(Text("Share \(song.title)"))
                        }

                        SongMenu(song: song)
                            .font(.title3)
                            .foregroundStyle(AppTheme.primaryText)
                            .frame(width: 36, height: 36)
                    }
                }

                if let error = player.error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(2)
                }
            }
        }
    }

    // MARK: - Seek Bar

    private var seekBar: some View {
        ProgressReader { progress in
            seekBar(position: progress.position, duration: progress.duration)
        }
    }

    private func seekBar(position: Double, duration: Double) -> some View {
        let activePosition = scrub ?? position
        let safeDuration = max(duration, 1)

        return VStack(spacing: AppSpacing.xxs) {
            Slider(
                value: Binding(
                    get: { min(max(activePosition, 0), safeDuration) },
                    set: { newValue in
                        if scrub == nil { Haptics.selection() }
                        scrub = newValue
                    }
                ),
                in: 0...safeDuration
            ) { editing in
                if !editing, let target = scrub {
                    Haptics.selection()
                    player.seek(to: target)
                    scrub = nil
                }
            }
            .tint(activeTint)
            .accessibilityLabel("Playback position")
            .accessibilityValue(Text("\(formatTime(activePosition)) of \(formatTime(duration))"))
            .accessibilityAdjustableAction { direction in
                let delta: Double = direction == .increment ? 10 : -10
                let target = min(max(position + delta, 0), safeDuration)
                player.seek(to: target)
            }

            HStack {
                Text(formatTime(activePosition))
                    .foregroundStyle(scrub != nil ? AppTheme.primaryText : AppTheme.subtle)
                Spacer()
                if scrub != nil {
                    Text("Scrubbing")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(activeTint)
                    Spacer()
                }
                Text("-" + formatTime(max(0, duration - activePosition)))
                    .foregroundStyle(AppTheme.subtle)
            }
            .font(.caption.monospacedDigit())
        }
    }

    // MARK: - Transport Controls

    private var controls: some View {
        HStack(spacing: 0) {
            Button {
                Haptics.selection()
                player.toggleShuffle()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "shuffle")
                        .foregroundStyle(player.shuffled ? activeTint : AppTheme.subtle)
                    Circle()
                        .fill(player.shuffled ? activeTint : .clear)
                        .frame(width: 4, height: 4)
                }
                .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Shuffle")
            .accessibilityIdentifier("now-playing-shuffle")
            .accessibilityValue(player.shuffled ? Text("On") : Text("Off"))

            Spacer(minLength: 4)

            Button {
                Haptics.impact(.light)
                player.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .frame(width: 50, height: 50)
            }
            .accessibilityLabel("Previous track")
            .accessibilityIdentifier("now-playing-previous-track")

            Spacer(minLength: 4)

            Button {
                Haptics.impact(.medium)
                player.toggle()
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.primary)
                        .frame(width: 72, height: 72)
                        .shadow(color: activeTint.opacity(0.32), radius: 16, y: 4)
                        .shadow(color: .black.opacity(0.28), radius: 8, y: 4)
                    if player.isBuffering && !player.isPlaying {
                        ProgressView()
                            .tint(Color(.systemBackground))
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 29, weight: .bold))
                            .foregroundStyle(Color(.systemBackground))
                            .offset(x: player.isPlaying ? 0 : 2)
                    }
                }
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("now-playing-play-pause")
            .accessibilityValue(player.isBuffering && !player.isPlaying ? Text("Loading") : Text(""))

            Spacer(minLength: 4)

            Button {
                Haptics.impact(.light)
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .frame(width: 50, height: 50)
            }
            .accessibilityLabel("Next track")
            .accessibilityIdentifier("now-playing-next-track")

            Spacer(minLength: 4)

            Button {
                Haptics.selection()
                player.repeatMode = player.repeatMode.next
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                        .foregroundStyle(player.repeatMode == .off ? AppTheme.subtle : activeTint)
                    Circle()
                        .fill(player.repeatMode == .off ? .clear : activeTint)
                        .frame(width: 4, height: 4)
                }
                .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Repeat")
            .accessibilityIdentifier("now-playing-repeat")
            .accessibilityValue(
                player.repeatMode == .off
                    ? Text("Off")
                    : player.repeatMode == .all ? Text("All songs") : Text("This song")
            )
        }
        .buttonStyle(.plain)
        .font(.title3)
    }

    /** Lyrics / Sleep / AirPlay / Speed / Queue. Items take their intrinsic width
     with spacers between them — the old equal-share cells are what clipped the
     Speed and Sleep labels on ≤390 pt screens. The equalizer button is gone:
     it duplicated the "Equalizer & Audio" item in the header menu.
     At accessibility sizes the five items may not fit side by side, so
     `ViewThatFits` falls back to a horizontally scrollable row instead of
     clipping — Dynamic Type is never capped. */
    private var bottomBar: some View {
        LiquidGlassContainer(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                bottomBarContent
                ScrollView(.horizontal, showsIndicators: false) {
                    bottomBarContent
                }
            }
            .padding(.horizontal, AppSpacing.xs)
            .padding(.vertical, 6)
            .liquidGlass(in: Capsule())
        }
    }

    private var bottomBarContent: some View {
        HStack(spacing: 0) {
            paneButton(.lyrics, "quote.bubble", label: "Lyrics")
            Spacer(minLength: 2)
            SleepMenu(accentTint: activeTint)
            Spacer(minLength: 2)
            AirPlayButton(activeTint: UIColor(activeTint))
                .frame(width: 36, height: 36)
                .accessibilityLabel("Audio output")
                .accessibilityHint("Choose speakers, headphones, or AirPlay devices")
            Spacer(minLength: 2)
            SpeedMenu()
            Spacer(minLength: 2)
            paneButton(.queue, "list.bullet", label: "Queue")
        }
    }

    private func paneButton(_ target: Pane, _ icon: String, label: String) -> some View {
        Button {
            Haptics.selection()
            pane = pane == target ? .cover : target
        } label: {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(pane == target ? Color(.systemBackground) : AppTheme.primaryText)
                .frame(width: 38, height: 34)
                .background(
                    // Shared selected-pill treatment: primary fill with
                    // system-background content — same as the speed menu and
                    // the EQ preset chips.
                    pane == target ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.clear),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(LocalizedStringKey(label)))
        .accessibilityValue(pane == target ? Text("Showing") : Text(""))
        .accessibilityAddTraits(pane == target ? [.isSelected] : [])
    }
}

// MARK: - Advanced Queue Pane

/** The queue: Manually Queued first, then Up Next / Autoplay. The current
 song is not re-listed here — it is already the title row directly above
 the pane switcher. Rows are not in edit mode by default — delete is a
 swipe action, reorder and the delete affordances appear only in explicit
 edit mode. */
struct QueuePane: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library

    /** The history sheet is routed through PlayerView's single sheet router,
     not a second `.sheet` on this struct. */
    var onShowHistory: (() -> Void)?

    @State private var editMode: EditMode = .inactive
    @State private var showingSavePlaylist = false
    @State private var playlistName = ""

    private var indexedUpNext: [(offset: Int, song: Song)] {
        player.upNext.enumerated().map { (offset: $0.offset, song: $0.element) }
    }

    private var manuallyQueued: [(offset: Int, song: Song)] {
        indexedUpNext.filter { player.isManuallyQueued($0.song) }
    }

    private var autoplayUpcoming: [(offset: Int, song: Song)] {
        indexedUpNext.filter { !player.isManuallyQueued($0.song) }
    }

    var body: some View {
        VStack(spacing: AppSpacing.xs) {
            queueToolbar

            List {
                if !manuallyQueued.isEmpty {
                    Section {
                        ForEach(manuallyQueued, id: \.song.videoId) { item in
                            SongRow(song: item.song) {
                                player.jump(to: player.index + 1 + item.offset)
                            }
                            .listRowBackground(Color.clear)
                        }
                        .onDelete { localOffsets in
                            let mapped = IndexSet(localOffsets.map { manuallyQueued[$0].offset })
                            Haptics.impact(.light)
                            player.remove(at: mapped)
                        }
                        .onMove { localSource, localDestination in
                            move(within: manuallyQueued, from: localSource, to: localDestination)
                        }
                    } header: {
                        HStack {
                            Label("Manually Queued", systemImage: "text.insert")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.textAccent)
                            Spacer()
                            Text("\(manuallyQueued.count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(AppTheme.subtle)
                        }
                    }
                }

                Section {
                    if autoplayUpcoming.isEmpty && manuallyQueued.isEmpty {
                        Text("Queue is empty")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.subtle)
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(autoplayUpcoming, id: \.song.videoId) { item in
                            SongRow(song: item.song) {
                                player.jump(to: player.index + 1 + item.offset)
                            }
                            .listRowBackground(Color.clear)
                        }
                        .onDelete { localOffsets in
                            let mapped = IndexSet(localOffsets.map { autoplayUpcoming[$0].offset })
                            Haptics.impact(.light)
                            player.remove(at: mapped)
                        }
                        .onMove { localSource, localDestination in
                            move(within: autoplayUpcoming, from: localSource, to: localDestination)
                        }
                    }
                } header: {
                    HStack {
                        Text(manuallyQueued.isEmpty ? "Up Next" : "Up Next / Autoplay")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.subtle)
                        Spacer()
                        Toggle("Autoplay", isOn: Binding(get: { player.autoplay }, set: { player.autoplay = $0 }))
                            .labelsHidden()
                            .tint(AppTheme.accent)
                        Text("Autoplay")
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, $editMode)
        }
        .alert("Save Queue as Playlist", isPresented: $showingSavePlaylist) {
            TextField("Playlist name", text: $playlistName)
            Button("Save") {
                saveQueueAsPlaylist()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves the current song and all upcoming tracks to a new playlist.")
        }
    }

    /** Undo when there is something to undo, an explicit Edit/Done toggle, and
     one menu for History, Save Playlist, and Clear — no permanent action
     buttons above the queue. */
    private var queueToolbar: some View {
        HStack(spacing: AppSpacing.xs) {
            if player.canUndoQueue {
                Button {
                    Haptics.impact(.light)
                    player.undoQueueChange()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                }
                .liquidGlass(in: Capsule(), tint: AppTheme.accent.opacity(0.3), interactive: true)
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.primaryText)
            }

            Spacer()

            Button {
                Haptics.selection()
                withAnimation { editMode = editMode == .active ? .inactive : .active }
            } label: {
                Text(editMode == .active ? "Done" : "Edit")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
            .liquidGlass(in: Capsule(), interactive: true)
            .buttonStyle(.plain)
            .foregroundStyle(AppTheme.primaryText)
            .accessibilityLabel(editMode == .active ? "Done editing queue" : "Edit queue")

            Menu {
                Button {
                    Haptics.selection()
                    onShowHistory?()
                } label: {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }

                if player.current != nil || !player.upNext.isEmpty {
                    Button {
                        playlistName = player.current.map { "\($0.title) Mix" } ?? "Saved Queue"
                        showingSavePlaylist = true
                    } label: {
                        Label("Save Queue as Playlist", systemImage: "text.badge.plus")
                    }
                }

                if !player.upNext.isEmpty {
                    Button(role: .destructive) {
                        Haptics.impact(.medium)
                        player.clearUpcoming()
                    } label: {
                        Label("Clear Queue", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .frame(width: 34, height: 34)
            }
            .liquidGlass(in: Circle(), interactive: true)
            .accessibilityLabel("Queue options")
        }
        .padding(.vertical, 2)
    }

    private func move(within section: [(offset: Int, song: Song)], from localSource: IndexSet, to localDestination: Int) {
        let mappedSource = IndexSet(localSource.map { section[$0].offset })
        let mappedDestination: Int
        if localDestination >= section.count {
            mappedDestination = (section.last?.offset ?? 0) + 1
        } else {
            mappedDestination = section[localDestination].offset
        }
        Haptics.selection()
        player.move(from: mappedSource, to: mappedDestination)
    }

    private func saveQueueAsPlaylist() {
        let trimmed = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "Saved Queue" : trimmed
        var tracks: [Song] = []
        if let current = player.current { tracks.append(current) }
        tracks.append(contentsOf: player.upNext)
        guard let first = tracks.first else { return }
        let id = library.createPlaylist(name, with: first)
        for song in tracks.dropFirst() {
            library.add(song, to: id)
        }
        Haptics.notification(.success)
    }
}

// MARK: - Queue History Sheet

private struct QueueHistorySheet: View {
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if player.queueHistory.isEmpty {
                    ContentUnavailableView(
                        "No queue history yet",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("Tracks you play during this session will appear here.")
                    )
                } else {
                    List {
                        ForEach(Array(player.queueHistory.enumerated()), id: \.offset) { _, song in
                            SongRow(song: song) {
                                player.play([song])
                                dismiss()
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Queue History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Track Info & Audio Quality Diagnostics Sheet

private struct TrackDiagnosticsSheet: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss

    let song: Song?
    let artworkTint: Color

    var body: some View {
        NavigationStack {
            List {
                if let song {
                    Section("Track") {
                        LabeledContent("Title", value: song.title)
                        LabeledContent("Artist", value: song.artist)
                        if let album = song.albumName, !album.isEmpty {
                            LabeledContent("Album", value: album)
                        }
                        if let genre = song.genre, !genre.isEmpty {
                            LabeledContent("Genre", value: genre)
                        }
                        if let year = song.releaseYear {
                            LabeledContent("Year", value: String(year))
                        }
                        if player.duration > 0 {
                            LabeledContent("Duration", value: formatTime(player.duration))
                        } else if let duration = song.durationText, !duration.isEmpty {
                            LabeledContent("Duration", value: duration)
                        }
                        LabeledContent("Source", value: sourceDescription(for: song))
                    }
                }

                Section {
                    let d = player.diagnostics
                    LabeledContent("Codec", value: d.codec?.isEmpty == false ? d.codec! : String(localized: "Not reported"))
                    LabeledContent("Bitrate", value: d.bitrateKbps.map { String(localized: "\($0) kbps") } ?? String(localized: "Not reported"))
                    LabeledContent("Delivery", value: deliveryDescription(d))
                    LabeledContent("Output Route", value: d.outputRoute)
                    LabeledContent("Equalizer", value: player.isEqualizerActive ? String(localized: "Active") : String(localized: "Bypassed"))
                    LabeledContent("Crossfade", value: player.crossfadeDuration > 0 ? String(localized: "\(String(format: "%.1f", player.crossfadeDuration)) s") : String(localized: "Off"))
                    LabeledContent("Loudness Normalization", value: player.loudnessNormalization ? String(localized: "On") : String(localized: "Off"))
                    if let loudness = d.loudnessDb {
                        LabeledContent("Track Loudness", value: String(format: "%+.1f dB", loudness))
                    }
                    if let gain = d.replayGainDb {
                        LabeledContent(d.replayGainSource ?? "ReplayGain", value: String(format: "%+.2f dB", gain))
                    }
                    if d.isGaplessQueued {
                        LabeledContent("Next Track", value: String(localized: "Queued gapless"))
                    }
                    LabeledContent("Mono Audio", value: player.monoAudio ? String(localized: "On") : String(localized: "Off"))
                } header: {
                    Text("Audio Pipeline")
                } footer: {
                    Text("Values are reported by the playback pipeline for the current stream. Streams are lossy-compressed; values that aren't reported are shown as such.")
                }
            }
            .navigationTitle("Track & Audio Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(artworkTint)
        .presentationDetents([.medium, .large])
    }

    private func sourceDescription(for song: Song) -> String {
        if song.isLocalTrack { return String(localized: "Imported File") }
        if library.isDownloaded(song) { return String(localized: "Offline Download") }
        return String(localized: "YouTube Music Stream")
    }

    private func deliveryDescription(_ d: AudioDiagnostics) -> String {
        if d.isOffline { return String(localized: "Local file") }
        return d.isHLS ? String(localized: "Adaptive stream (HLS)") : String(localized: "Progressive stream")
    }
}

// MARK: - Speed & Sleep Menus & AirPlay

/// Playback speed and pitch preservation menu.
struct SpeedMenu: View {
    @EnvironmentObject private var player: Player
    static let speeds: [Float] = [0.5, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 2]

    var body: some View {
        Menu {
            Picker("Speed", selection: Binding(get: { player.speed }, set: { player.speed = $0 })) {
                ForEach(Self.speeds, id: \.self) { v in
                    Text(Self.label(v)).tag(v)
                }
            }
            Toggle("Keep the pitch", isOn: Binding(get: { player.keepPitch }, set: { player.keepPitch = $0 }))
        } label: {
            Text(Self.label(player.speed))
                .font(.subheadline.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(player.speed == 1 ? AppTheme.primaryText : Color(.systemBackground))
                .frame(minWidth: 38, minHeight: 34)
                .padding(.horizontal, 6)
                .background(
                    // Shared selected-pill treatment: primary fill with
                    // system-background content — same as the player pane
                    // buttons and the EQ preset chips.
                    player.speed == 1 ? AnyShapeStyle(.clear) : AnyShapeStyle(Color.primary),
                    in: Capsule()
                )
        }
        .accessibilityLabel("Playback speed")
        .accessibilityValue(Text(verbatim: Self.label(player.speed)) + Text(player.keepPitch ? ", pitch preserved" : ""))
    }

    static func label(_ v: Float) -> String {
        let text = v == v.rounded() ? String(format: "%.0f", v) : String(format: "%g", v)
        return text + "×"
    }
}

/// Stops playback after a selected duration or at the end of the current song.
struct SleepMenu: View {
    @EnvironmentObject private var player: Player
    var accentTint: Color = AppTheme.accent

    var body: some View {
        Menu {
            ForEach([15, 30, 45, 60], id: \.self) { minutes in
                Button(String(localized: "\(minutes) minutes")) {
                    Haptics.selection()
                    player.sleep(inMinutes: minutes)
                }
            }
            Button("End of Song") {
                Haptics.selection()
                player.sleepAtEndOfSong()
            }
            if player.sleepAt != nil || player.sleepAtSongEnd {
                Divider()
                Button("Turn Off", role: .destructive) {
                    Haptics.selection()
                    player.sleep(inMinutes: nil)
                }
            }
        } label: {
            let on = player.sleepAt != nil || player.sleepAtSongEnd
            HStack(spacing: 4) {
                Image(systemName: on ? "moon.zzz.fill" : "moon.zzz")
                if let at = player.sleepAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(formatTime(max(0, at.timeIntervalSince(context.date))))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
            }
            .font(.title3)
            .foregroundStyle(on ? accentTint : AppTheme.primaryText)
            .frame(minWidth: 38, minHeight: 34)
        }
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(
            player.sleepAtSongEnd ? Text("At end of song")
                : player.sleepAt.map { Text("Stops at \($0, style: .time)") } ?? Text("Off")
        )
    }
}

/// System AirPlay route picker wrapped for SwiftUI. The default tint is the
/// user's accent preset, not a hardcoded color.
struct AirPlayButton: UIViewRepresentable {
    var activeTint: UIColor = AppTheme.currentPreset.uiColor

    func makeUIView(context: Context) -> AVRoutePickerViewWrapper {
        let view = AVRoutePickerViewWrapper()
        view.setActiveTint(activeTint)
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerViewWrapper, context: Context) {
        uiView.setActiveTint(activeTint)
    }
}

final class AVRoutePickerViewWrapper: UIView {
    private let picker = AVRoutePickerView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        picker.tintColor = .label
        picker.prioritizesVideoDevices = false
        addSubview(picker)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setActiveTint(_ color: UIColor) {
        picker.activeTintColor = color
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        picker.frame = bounds
    }
}

// MARK: - System Volume

/** The system volume slider (MPVolumeView), flanked by speaker glyphs, styled for the player. */
struct VolumeBar: View {
    var tint: Color

    var body: some View {
        HStack(spacing: AppSpacing.sm) {
            Image(systemName: "speaker.fill")
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
                .accessibilityHidden(true)
            SystemVolumeSlider(tint: UIColor(tint))
                .frame(height: 34)
                .accessibilityLabel("Volume")
            Image(systemName: "speaker.wave.3.fill")
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
                .accessibilityHidden(true)
        }
    }
}

/** Wraps `MPVolumeView`, which drives the device's real output volume and also exposes hardware-button changes. */
struct SystemVolumeSlider: UIViewRepresentable {
    var tint: UIColor

    func makeUIView(context: Context) -> SystemVolumeContainer {
        SystemVolumeContainer()
    }

    func updateUIView(_ uiView: SystemVolumeContainer, context: Context) {
        uiView.apply(tint: tint)
    }
}

final class SystemVolumeContainer: UIView {
    private let volumeView = MPVolumeView(frame: .zero)

    override init(frame: CGRect) {
        super.init(frame: frame)
        // The volume row already sits next to the AirPlay button in the bottom
        // bar; the route button MPVolumeView would inject here is a duplicate.
        volumeView.showsRouteButton = false
        addSubview(volumeView)
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(tint: UIColor) {
        volumeView.tintColor = tint
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        volumeView.frame = bounds
    }
}

// MARK: - Album / Artist From the Player

/** Album and artist pages opened from Now Playing, with their own navigation stack. */
private struct PlayerRouteSheet: View {
    @Environment(\.dismiss) private var dismiss
    let route: Route

    var body: some View {
        RoutedStack {
            Group {
                switch route {
                case let .collection(id, title): CollectionView(browseId: id, initialTitle: title)
                case let .artist(id): ArtistView(browseId: id)
                case let .playlist(id): LocalPlaylistView(id: id)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
