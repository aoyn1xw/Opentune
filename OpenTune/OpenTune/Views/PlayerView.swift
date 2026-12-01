import AVKit
import MediaPlayer
import OpenTuneCore
import SwiftUI

struct PlayerView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @AppStorage("player.background") private var background = "artwork"
    @AppStorage("player.animatedBackground") private var animatedBackground = true
    @AppStorage("player.lyricsPreview") private var lyricsPreview = true

    @State private var pane: Pane
    @State private var scrub: Double?
    @State private var artworkTint: Color?
    @State private var activeSheet: PlayerSheet?
    @State private var motionEditor = MotionArtworkEditorModel()
    @State private var motionTarget: MotionArtworkTarget?

    private struct MotionTargetSync: Hashable {
        let videoId: String?
        let picking: Bool
    }

    private enum PlayerSheet: Identifiable {
        case audioSettings
        case transitionStudio
        case sectionRepeat
        case trackInfo
        case history
        case route(Route)
        case addToPlaylist(Song)
        case editInfo(String)

        var id: String {
            switch self {
            case .audioSettings: return "audioSettings"
            case .transitionStudio: return "transitionStudio"
            case .sectionRepeat: return "sectionRepeat"
            case .trackInfo: return "trackInfo"
            case .history: return "history"
            case .route(let route): return "route-\(String(describing: route))"
            case .addToPlaylist(let song): return "addToPlaylist-\(song.videoId)"
            case .editInfo(let videoId): return "editInfo-\(videoId)"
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
        .background {
            PlayerBackdrop(
                artworkURL: player.current?.thumbnailUrl,
                tint: activeTint,
                style: background,
                animated: animatedBackground
            )
        }
        .adaptiveAnimation(.spring(response: 0.38, dampingFraction: 0.92), value: pane, reduceMotion: reduceMotion)
        .task(id: player.current?.videoId) {
            await loadArtworkTint(for: player.current)
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .audioSettings:
                AudioSettingsSheet()
            case .transitionStudio:
                TransitionStudioSheet()
            case .sectionRepeat:
                SectionRepeatSheet()
            case .trackInfo:
                TrackDiagnosticsSheet(song: player.current, artworkTint: activeTint)
            case .history:
                QueueHistorySheet()
            case .route(let route):
                PlayerRouteSheet(route: route)
            case .addToPlaylist(let song):
                PlaylistPicker(song: song)
            case .editInfo(let videoId):
                TrackMetadataEditor(videoId: videoId)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openTuneShowLyrics)) { _ in
            pane = .lyrics
        }
        .onChange(
            of: MotionTargetSync(videoId: player.current?.videoId, picking: motionEditor.showsPhotos || motionEditor.showsFiles),
            initial: true
        ) { _, sync in
            guard !sync.picking else { return }
            let target = player.current.map(MotionArtworkTarget.song)
            motionTarget = target?.keys.isEmpty == false ? target : nil
        }
        .motionArtworkEditor(motionEditor, target: motionTarget)
        .environment(\.openRoute) { route in
            activeSheet = .route(route)
        }
    }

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

    private var isImmersive: Bool { pane == .lyrics }

    private var portraitBody: some View {
        VStack(spacing: AppSpacing.md) {
            headerBar

            paneContent

            if !isImmersive {
                Group {
                    titleRow

                    if lyricsPreview && pane == .cover, case let .synced(lines, _)? = player.lyrics {
                        ProgressReader { progress in
                            let at = lines.activeIndex(Int64(progress.position * 1000))
                            LyricPreviewCard(
                                text: lines.indices.contains(at) ? lines[at].text : nil,
                                index: at,
                                tint: activeTint,
                                animated: !reduceMotion
                            ) {
                                Haptics.selection()
                                pane = .lyrics
                            }
                        }
                    }

                    seekBar
                    controls
                    VolumeBar(tint: activeTint)
                    bottomBar
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.bottom, AppSpacing.sm)
    }

    private var compactBody: some View {
        VStack(spacing: AppSpacing.xs) {
            headerBar

            HStack(alignment: .top, spacing: AppSpacing.md) {
                paneContent

                if !isImmersive {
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
                    .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.xs)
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

    private func setArtworkTint(_ color: Color) {
        if reduceMotion {
            artworkTint = color
        } else {
            withAnimation(.easeInOut(duration: 0.6)) { artworkTint = color }
        }
    }

    private func shareURL(for song: Song) -> URL? {
        guard !song.isLocalTrack else { return nil }
        return URL(string: "https://music.youtube.com/watch?v=\(song.videoId)")
    }

    private var panePicker: some View {
        Picker("Player view", selection: Binding(
            get: { pane == .queue ? Pane.queue : Pane.cover },
            set: { newValue in
                Haptics.selection()
                pane = newValue
            }
        )) {
            Text("Now Playing").tag(Pane.cover)
            Text("Queue").tag(Pane.queue)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 230)
        .accessibilityIdentifier("now-playing-pane-picker")
    }

    @ViewBuilder
    private var lyricsHeaderTitle: some View {
        if let song = player.current {
            VStack(spacing: 1) {
                Text(song.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(1)
                Text(song.artist)
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }

    private var sleepIsOn: Bool { player.sleepAt != nil || player.sleepAtSongEnd }

    private var sleepMenuTitle: String {
        if player.sleepAtSongEnd { return String(localized: "Sleep Timer · End of Song") }
        if let at = player.sleepAt {
            return String(localized: "Sleep Timer · \(at.formatted(date: .omitted, time: .shortened))")
        }
        return String(localized: "Sleep Timer")
    }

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

                if isImmersive {
                    lyricsHeaderTitle
                } else {
                    panePicker
                }

                Spacer(minLength: 4)

                if isImmersive {
                    Button {
                        Haptics.selection()
                        pane = .cover
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.primaryText)
                            .frame(width: 36, height: 36)
                    }
                    .liquidGlass(in: Circle(), interactive: true)
                    .accessibilityLabel("Close lyrics")
                    .accessibilityIdentifier("now-playing-close-lyrics")
                } else {
                    optionsMenu
                }
            }
        }
    }

    private var optionsMenu: some View {
        Menu {
            Section {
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
                    if sleepIsOn {
                        Divider()
                        Button("Turn Off", role: .destructive) {
                            Haptics.selection()
                            player.sleep(inMinutes: nil)
                        }
                    }
                } label: {
                    Label(sleepMenuTitle, systemImage: sleepIsOn ? "moon.zzz.fill" : "moon.zzz")
                }

                Menu {
                    Picker("Speed", selection: Binding(get: { player.speed }, set: { player.speed = $0 })) {
                        ForEach(PlaybackSpeed.options, id: \.self) { value in
                            Text(PlaybackSpeed.label(value)).tag(value)
                        }
                    }
                    Toggle("Keep the pitch", isOn: Binding(get: { player.keepPitch }, set: { player.keepPitch = $0 }))
                } label: {
                    Label(String(localized: "Speed · \(PlaybackSpeed.label(player.speed))"), systemImage: "gauge.with.needle")
                }
            }

            if let song = player.current {
                Section {
                    Button {
                        activeSheet = .addToPlaylist(song)
                    } label: {
                        Label("Add to Playlist", systemImage: "text.badge.plus")
                    }
                    SongOfflineMenuItems(song: song) {
                        activeSheet = .editInfo(song.videoId)
                    }
                    if let motionTarget {
                        Menu {
                            MotionArtworkMenuItems(model: motionEditor, target: motionTarget)
                        } label: {
                            Label("Motion Artwork", systemImage: "livephoto")
                        }
                    }
                }

                Section {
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
            }

            Section {
                Button {
                    activeSheet = .trackInfo
                } label: {
                    Label("Track Info & Quality", systemImage: "waveform.path.ecg")
                }

                audioMenu

                if background != "amoled" {
                    Toggle(isOn: $animatedBackground) {
                        Label("Animated Backdrop", systemImage: "sparkles")
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(sleepIsOn || player.speed != 1 ? activeTint : AppTheme.primaryText)
                .frame(width: 36, height: 36)
        }
        .liquidGlass(in: Circle(), interactive: true)
        .accessibilityLabel("Player options")
        .accessibilityValue(sleepIsOn ? Text("Sleep timer on") : Text(""))
        .accessibilityIdentifier("now-playing-options")
    }

    private var audioMenu: some View {
        Menu {
            Button {
                activeSheet = .audioSettings
            } label: {
                Label("Equalizer & Effects", systemImage: "slider.horizontal.3")
            }
            Button {
                activeSheet = .transitionStudio
            } label: {
                Label("Transition Studio", systemImage: "arrow.triangle.merge")
            }
            if player.current != nil {
                Section("Section Repeat") {
                    Button {
                        Haptics.selection()
                        player.setRepeatSectionStart(at: player.precisePosition)
                    } label: {
                        Label("Set Start Here", systemImage: "arrow.right.to.line")
                    }
                    Button {
                        Haptics.selection()
                        player.setRepeatSectionEnd(at: player.precisePosition)
                    } label: {
                        Label("Set End Here", systemImage: "arrow.left.to.line")
                    }
                    if player.repeatSection != nil {
                        Toggle(isOn: Binding(get: { player.repeatSectionEnabled }, set: { player.setRepeatSectionEnabled($0) })) {
                            Label("Repeat Section", systemImage: "repeat.1")
                        }
                    }
                    Button {
                        activeSheet = .sectionRepeat
                    } label: {
                        Label("Edit Section…", systemImage: "slider.horizontal.below.rectangle")
                    }
                    if player.repeatSection != nil {
                        Button {
                            player.saveRepeatSection(named: "")
                            Haptics.notification(.success)
                        } label: {
                            Label("Save Section", systemImage: "bookmark")
                        }
                        Button(role: .destructive) {
                            player.clearRepeatSection()
                        } label: {
                            Label("Reset Section", systemImage: "arrow.counterclockwise")
                        }
                    }
                }
            }
        } label: {
            Label("Audio", systemImage: "waveform")
        }
    }

    private var coverPane: some View {
        GeometryReader { geo in
            let side = max(0, min(geo.size.width, geo.size.height))
            MotionArtworkView(song: player.current, staticURL: player.current?.thumbnailUrl, size: Art.player, corner: AppRadius.xl)
                .frame(width: side, height: side)
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.xl, style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
                .scaleEffect(player.isPlaying ? 1.0 : 0.88)
                .shadow(color: .black.opacity(0.35), radius: 22, y: 14)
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
                    }
                }

                if let error = player.error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(2)
                }

                if motionEditor.isProcessing {
                    Label("Preparing motion artwork…", systemImage: "livephoto.play")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.textAccent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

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
            .overlay(alignment: .bottom) {
                if let section = player.repeatSection, duration > 0 {
                    GeometryReader { geo in
                        let start = CGFloat(min(max(section.lowerBound / duration, 0), 1)) * geo.size.width
                        let end = CGFloat(min(max(section.upperBound / duration, 0), 1)) * geo.size.width
                        Capsule()
                            .fill(player.repeatSectionEnabled ? activeTint : AppTheme.subtle)
                            .frame(width: max(4, end - start), height: 3)
                            .offset(x: start)
                    }
                    .frame(height: 3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .accessibilityLabel("Playback position")
            .accessibilityValue(Text(sectionAccessibilityValue(position: activePosition, duration: duration)))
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

    private func sectionAccessibilityValue(position: Double, duration: Double) -> String {
        let base = String(localized: "\(formatTime(position)) of \(formatTime(duration))")
        guard let section = player.repeatSection else { return base }
        let state = player.repeatSectionEnabled ? String(localized: "repeating") : String(localized: "marked")
        return base + ", " + String(localized: "section \(formatTime(section.lowerBound)) to \(formatTime(section.upperBound)) \(state)")
    }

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
            .contextMenu { ShuffleModeMenuItems() }
            .accessibilityLabel("Shuffle")
            .accessibilityIdentifier("now-playing-shuffle")
            .accessibilityValue(player.shuffled ? Text(player.shuffleMode.title) : Text("Off"))
            .accessibilityHint("Touch and hold to choose the shuffle mode")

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

    private var bottomBar: some View {
        HStack(spacing: 0) {
            Button {
                Haptics.selection()
                pane = .lyrics
            } label: {
                Label("Lyrics", systemImage: "quote.bubble")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the lyrics full screen")
            .accessibilityIdentifier("now-playing-lyrics")

            Rectangle()
                .fill(Color.primary.opacity(0.18))
                .frame(width: 1, height: 18)
                .accessibilityHidden(true)

            Label("AirPlay", systemImage: "airplayaudio")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
                .frame(maxWidth: .infinity, minHeight: 40)
                .accessibilityHidden(true)
                .overlay {
                    AirPlayButton(activeTint: UIColor(activeTint))
                        .opacity(0.02)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("AirPlay")
                        .accessibilityHint("Choose speakers, headphones, or AirPlay devices")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("now-playing-airplay")
                }
        }
        .frame(maxWidth: 280)
        .padding(.horizontal, 4)
        .liquidGlass(in: Capsule())
        .frame(maxWidth: .infinity)
    }
}

private struct LyricPreviewCard: View {
    let text: String?
    let index: Int
    let tint: Color
    let animated: Bool
    let action: () -> Void

    var body: some View {
        if let text, !text.trimmingCharacters(in: .whitespaces).isEmpty {
            Button(action: action) {
                HStack(spacing: AppSpacing.xs) {
                    Image(systemName: "quote.bubble.fill")
                        .font(.caption)
                        .foregroundStyle(tint)
                        .symbolEffect(.bounce, options: .nonRepeating, value: animated ? index : 0)
                    ZStack(alignment: .leading) {
                        Text(text)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.primaryText)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                            .transition(
                                .asymmetric(
                                    insertion: .move(edge: .bottom).combined(with: .opacity),
                                    removal: .move(edge: .top).combined(with: .opacity)
                                )
                            )
                    }
                    .clipped()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.subtle)
                }
                .padding(.horizontal, AppSpacing.sm)
                .padding(.vertical, AppSpacing.xs)
                .liquidGlass(in: Capsule(), tint: tint.opacity(0.22), interactive: true)
            }
            .buttonStyle(.plain)
            .animation(animated ? .spring(response: 0.4, dampingFraction: 0.82) : nil, value: index)
            .accessibilityLabel(Text("Open lyrics: \(text)"))
        }
    }
}

enum PlaybackSpeed {
    static let options: [Float] = [0.5, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 2]

    static func label(_ value: Float) -> String {
        let text = value == value.rounded() ? String(format: "%.0f", value) : String(format: "%g", value)
        return text + "×"
    }
}

private struct PlayerBackdrop: View {
    let artworkURL: String?
    let tint: Color
    let style: String
    let animated: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    @State private var image: UIImage?
    @State private var drifting = false

    private var moves: Bool {
        animated && !reduceMotion && scenePhase == .active && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private var scrim: Color { colorScheme == .dark ? .black : .white }

    var body: some View {
        ZStack {
            if style == "amoled" {
                Color.black
            } else if reduceTransparency {
                AppTheme.background
            } else {
                AppTheme.background

                if style == "artwork", let image {
                    Color.clear
                        .overlay {
                            Image(uiImage: image)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFill()
                                .scaleEffect(drifting ? 1.5 : 1.3)
                                .rotationEffect(.degrees(drifting ? 7 : -4))
                        }
                        .clipped()
                        .opacity(0.6)
                        .transition(.opacity)
                }

                LinearGradient(
                    colors: [
                        tint.opacity(style == "gradient" ? 0.42 : 0.24),
                        scrim.opacity(0.45),
                        scrim.opacity(0.78)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .ignoresSafeArea()
        .task(id: [style, artworkURL ?? ""]) {
            guard style == "artwork", !reduceTransparency else {
                image = nil
                return
            }
            let blurred = await BlurredArtworkCache.shared.image(for: artworkURL)
            guard !Task.isCancelled else { return }
            if reduceMotion {
                image = blurred
            } else {
                withAnimation(.easeInOut(duration: 0.6)) { image = blurred }
            }
        }
        .onAppear { setDrifting(moves) }
        .onChange(of: moves) { _, moves in setDrifting(moves) }
    }

    private func setDrifting(_ on: Bool) {
        if on {
            withAnimation(.easeInOut(duration: 12).repeatForever(autoreverses: true)) { drifting = true }
        } else {
            withAnimation(.easeOut(duration: 0.3)) { drifting = false }
        }
    }
}

struct QueuePane: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library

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
        let manuallyQueued = self.manuallyQueued
        let autoplayUpcoming = self.autoplayUpcoming
        VStack(spacing: AppSpacing.xs) {
            queueToolbar

            List {
                if !manuallyQueued.isEmpty {
                    Section {
                        ForEach(manuallyQueued, id: \.offset) { item in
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
                        ForEach(autoplayUpcoming, id: \.offset) { item in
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
        guard !tracks.isEmpty else { return }
        library.createPlaylist(name, songs: tracks)
        Haptics.notification(.success)
    }
}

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
                    LabeledContent("Effects", value: player.effectsAreProcessing ? String(localized: "Processing") : String(localized: "Not processing"))
                    LabeledContent("Equalizer", value: player.isEqualizerActive ? String(localized: "Active") : String(localized: "Bypassed"))
                    LabeledContent("Crossfade", value: player.crossfadeDuration > 0 ? String(localized: "\(String(format: "%.1f", player.crossfadeDuration)) s") : String(localized: "Off"))
                    LabeledContent("Loudness Normalization", value: player.loudnessNormalization ? String(localized: "On") : String(localized: "Off"))
                    if let loudness = d.loudnessDb {
                        LabeledContent("Track Loudness", value: String(format: "%+.1f dB", loudness))
                    }
                    if let gain = d.replayGainDb {
                        LabeledContent(d.replayGainSource ?? "ReplayGain", value: String(format: "%+.2f dB", gain))
                    }
                    if let gain = d.normalizationGainDb {
                        LabeledContent("Volume Adjustment", value: String(format: "%+.1f dB", gain))
                    }
                    if d.isGaplessQueued {
                        LabeledContent("Next Track", value: String(localized: "Queued gapless"))
                    }
                    LabeledContent("Mono Audio", value: player.monoAudio && player.effectsAreProcessing ? String(localized: "On") : String(localized: "Off"))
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
        addSubview(volumeView)
    }

    required init?(coder: NSCoder) { nil }

    func apply(tint: UIColor) {
        volumeView.tintColor = tint
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        volumeView.frame = bounds
    }
}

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
