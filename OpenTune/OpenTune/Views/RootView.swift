import OpenTuneCore
import OpenShare
import SwiftUI
import UIKit

enum AppTab: String, CaseIterable, Identifiable {
    case home
    case discover
    case library
    case recentlyPlayed
    case downloads
    case statistics
    case settings

    var id: String { rawValue }

    static let primary: [AppTab] = [.home, .discover, .library]
    static let secondary: [AppTab] = [.recentlyPlayed, .downloads, .statistics, .settings]

    var librarySection: LibraryView.Tab? {
        switch self {
        case .recentlyPlayed: return .recentlyPlayed
        case .downloads: return .downloads
        case .statistics: return .statistics
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .home: return "Home"
        case .discover: return "Discover"
        case .library: return "Library"
        case .recentlyPlayed: return "Recently Played"
        case .downloads: return "Downloads"
        case .statistics: return "Statistics"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "house.fill"
        case .discover: return "sparkles"
        case .library: return "square.stack.fill"
        case .recentlyPlayed: return "clock.arrow.circlepath"
        case .downloads: return "arrow.down.circle.fill"
        case .statistics: return "chart.bar.xaxis"
        case .settings: return "gearshape.fill"
        }
    }
}

struct RootView: View {
    @PlayerHandle private var player
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var openShare: OpenShareCenter
    @AppStorage("transfer.onboardingShown") private var transferOnboardingShown = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage("general.restoreSession") private var restoreSession = true
    @AppStorage("appearance.colorScheme") private var colorSchemeSetting = "system"
    @State private var selectedTab: AppTab
    @State private var didRestoreSession = false
    @State private var activeSheet: RootSheet?
    @State private var showingSearch = false

    private enum RootSheet: Identifiable {
        case player(lyrics: Bool)
        case playlist(id: String)
        case transfer(OpenShareCenter.Presentation)
        case onboarding

        var id: String {
            switch self {
            case .player: return "player"
            case .playlist(let id): return "playlist-\(id)"
            case .transfer(let presentation): return "transfer-\(presentation.id.uuidString)"
            case .onboarding: return "onboarding"
            }
        }
    }

    private var activeSheetID: String? { activeSheet?.id }

    init() {
        let raw = UserDefaults.standard.string(forKey: "general.startupTab") ?? AppTab.home.rawValue
        let saved = AppTab(rawValue: raw) ?? .home
        _selectedTab = State(initialValue: AppTab.primary.contains(saved) ? saved : .home)
    }

    var body: some View {
        rootTabView
            .sheet(item: showingSearch ? .constant(nil) : $activeSheet) { sheet in rootSheet(sheet) }
            .fullScreenCover(isPresented: $showingSearch) {
                RoutedStack {
                    SearchView()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button {
                                    showingSearch = false
                                } label: {
                                    Image(systemName: "xmark")
                                }
                                .accessibilityLabel("Close search")
                            }
                        }
                }
                .bottomScrollClearance()
                .safeAreaInset(edge: .bottom) {
                    MiniPlayerSearchBar { activeSheet = .player(lyrics: false) }
                }
                .sheet(item: $activeSheet) { sheet in rootSheet(sheet) }
            }
            .onChange(of: openShare.presentation?.id) { _, newID in
                if newID != nil, let presentation = openShare.presentation {
                    activeSheet = .transfer(presentation)
                }
            }
            .onChange(of: activeSheetID) { oldID, _ in
                if oldID?.hasPrefix("transfer-") == true {
                    openShare.presentation = nil
                }
            }
            .background(AppTheme.background.ignoresSafeArea())
            .background {
                HardwareKeyboardBridge(
                    onTogglePlay: { player.toggle() },
                    onNextTrack: { player.next() },
                    onPreviousTrack: { player.previous() },
                    onFocusSearch: { openSearch() }
                )
                .frame(width: 0, height: 0)
            }
            .background {
                NowPlayingActivityBridge()
            }
            .preferredColorScheme(resolvedColorScheme)
            .onReceive(NotificationCenter.default.publisher(for: .openTuneShowNowPlaying)) { _ in
                activeSheet = .player(lyrics: false)
            }
            .onReceive(NotificationCenter.default.publisher(for: .openTuneShowLyrics)) { _ in
                activeSheet = .player(lyrics: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: .openTuneOpenPlaylist)) { note in
                guard let id = note.userInfo?["playlistId"] as? String else { return }
                activeSheet = .playlist(id: id)
            }
            .onReceive(NotificationCenter.default.publisher(for: .openTuneOpenTransfer)) { _ in
                openShare.present()
            }
            .onReceive(NotificationCenter.default.publisher(for: .openTuneFocusSearch)) { note in
                PendingSearchQuery.set(note.userInfo?["query"] as? String)
                openSearch()
            }
            .task {
                await NetworkMonitor.shared.start()
                if !transferOnboardingShown {
                    transferOnboardingShown = true
                    if library.playlists.isEmpty && library.liked.isEmpty && openShare.presentation == nil {
                        activeSheet = .onboarding
                    }
                }
                if !didRestoreSession {
                    didRestoreSession = true
                    if restoreSession && player.current == nil {
                        player.restoreSession()
                    }
                }
            }
    }

    @ViewBuilder
    private func rootSheet(_ sheet: RootSheet) -> some View {
        switch sheet {
        case .player(let lyrics):
            PlayerView(initialPane: lyrics ? .lyrics : .cover)
                .presentationDragIndicator(.visible)
        case .playlist(let id):
            RoutedStack {
                LocalPlaylistView(id: id)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { activeSheet = nil }
                        }
                    }
            }
            .presentationDragIndicator(.visible)
        case .transfer(let presentation):
            OpenShareTransferView(configuration: openShare.configuration, source: presentation.source)
                .presentationDragIndicator(.visible)
        case .onboarding:
            TransferOnboardingSheet {
                activeSheet = nil
                openShare.present()
            }
            .presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder
    private var rootTabView: some View {
        TabView(selection: $selectedTab) {
            Tab(AppTab.home.title, systemImage: AppTab.home.systemImage, value: .home) {
                RoutedStack { HomeView() }
                    .bottomScrollClearance()
            }
            Tab(AppTab.discover.title, systemImage: AppTab.discover.systemImage, value: .discover) {
                RoutedStack {
                    DiscoverView()
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button {
                                    Haptics.selection()
                                    openSearch()
                                } label: {
                                    Label("Search", systemImage: "magnifyingglass")
                                }
                                .accessibilityLabel("Search")
                            }
                        }
                }
                .bottomScrollClearance()
            }
            Tab(AppTab.library.title, systemImage: AppTab.library.systemImage, value: .library) {
                RoutedStack { LibraryView() }
                    .bottomScrollClearance()
            }
            if horizontalSizeClass == .regular {
                TabSection("Your Music") {
                    ForEach(AppTab.secondary) { tab in
                        Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                            secondaryDestination(tab)
                        }
                        .defaultVisibility(.hidden, for: .tabBar)
                    }
                }
                .defaultVisibility(.hidden, for: .tabBar)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            MiniPlayerTabAccessory { activeSheet = .player(lyrics: false) }
        }
    }

    private func openSearch() {
        guard !showingSearch else { return }
        if activeSheet != nil {
            activeSheet = nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                showingSearch = true
            }
        } else {
            showingSearch = true
        }
    }

    private var resolvedColorScheme: ColorScheme? {
        switch colorSchemeSetting {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    @ViewBuilder
    private func secondaryDestination(_ tab: AppTab) -> some View {
        if tab == .settings {
            RoutedStack { AppearanceView() }
                .bottomScrollClearance()
        } else {
            RoutedStack {
                LibraryView(initialSection: tab.librarySection)
            }
            .bottomScrollClearance()
        }
    }
}

private struct MiniPlayerTabAccessory: View {
    @EnvironmentObject private var status: NowPlayingStatus
    let open: () -> Void

    var body: some View {
        if status.currentId != nil {
            MiniPlayer(open: open)
        }
    }
}

private struct MiniPlayerSearchBar: View {
    @EnvironmentObject private var status: NowPlayingStatus
    let open: () -> Void

    var body: some View {
        if status.currentId != nil {
            MiniPlayer(open: open)
                .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
                .padding(.horizontal, AppSpacing.md)
                .padding(.bottom, AppSpacing.xs)
        }
    }
}

private struct NowPlayingActivityBridge: View {
    @EnvironmentObject private var player: Player

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .userActivity("com.opentune.ios.playing", element: player.current) { song, activity in
                activity.title = "\(song.title) — \(song.artist)"
                activity.isEligibleForHandoff = true
                activity.isEligibleForSearch = true
                activity.userInfo = [
                    "videoId": song.videoId,
                    "title": song.title,
                    "artist": song.artist
                ]
                activity.webpageURL = URL(string: "https://music.youtube.com/watch?v=\(song.videoId)")
            }
    }
}

struct MiniPlayer: View {
    @EnvironmentObject private var player: Player
    @AppStorage("appearance.artworkColors") private var artworkColors = true
    let open: () -> Void

    @State private var artworkTint: Color?

    var body: some View {
        if let song = player.current {
            VStack(spacing: 0) {
                HStack(spacing: AppSpacing.sm) {
                    Artwork(url: song.thumbnailUrl, size: Art.row, corner: AppRadius.sm)
                        .frame(width: 36, height: 36)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title)
                            .font(AppType.songTitle)
                            .foregroundStyle(AppTheme.primaryText)
                            .lineLimit(1)
                        SubtitleLine(text: song.artist, explicit: song.isExplicit == true, font: AppType.artist)
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: AppSpacing.xxs) {
                        Button {
                            Haptics.impact(.light)
                            player.toggle()
                        } label: {
                            ZStack {
                                Circle()
                                    .stroke(AppTheme.separator, lineWidth: 2.5)
                                ProgressReader { progress in
                                    Circle()
                                        .trim(from: 0, to: progress.fraction)
                                        .stroke(AppTheme.adaptiveTint(from: artworkTint), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                        .rotationEffect(.degrees(-90))
                                }
                                if player.isBuffering && !player.isPlaying {
                                    ProgressView()
                                        .scaleEffect(0.7)
                                } else {
                                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(AppTheme.primaryText)
                                }
                            }
                            .frame(width: 34, height: 34)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                        .accessibilityIdentifier("mini-player-play-pause")

                        Button {
                            Haptics.impact(.light)
                            player.next()
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(AppTheme.primaryText)
                                .frame(width: 32, height: 34)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Next track")
                        .accessibilityIdentifier("mini-player-next-track")
                    }
                }
                .padding(.horizontal, AppSpacing.sm)
                .padding(.vertical, 6)
                .frame(minHeight: 44)

                ProgressReader { progress in
                    GeometryReader { geo in
                        Rectangle()
                            .fill(AppTheme.adaptiveTint(from: artworkTint))
                            .frame(width: max(0, geo.size.width * CGFloat(progress.fraction)), height: 2, alignment: .leading)
                    }
                    .frame(height: 2)
                    .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                Haptics.selection()
                open()
            }
            .gesture(
                DragGesture(minimumDistance: 20).onEnded { value in
                    if value.translation.height < -30 {
                        Haptics.selection()
                        open()
                    } else if value.translation.width < -60 {
                        Haptics.impact(.light)
                        player.next()
                    } else if value.translation.width > 60 {
                        Haptics.impact(.light)
                        player.previous()
                    }
                }
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Now playing: \(song.title) by \(song.artist)")
            .accessibilityHint("Double-tap to open full player, or swipe left or right to change track")
            .accessibilityAction(named: player.isPlaying ? "Pause" : "Play") {
                player.toggle()
            }
            .accessibilityAction(named: "Next track") {
                player.next()
            }
            .accessibilityAction(named: "Previous track") {
                player.previous()
            }
            .task(id: song.thumbnailUrl) {
                await refreshTint(for: song)
            }
        }
    }

    private func refreshTint(for song: Song) async {
        guard artworkColors else {
            artworkTint = nil
            return
        }
        artworkTint = await ArtworkColorExtractor.shared.dominantColor(forArtwork: song.thumbnailUrl)
    }
}

private struct HardwareKeyboardBridge: UIViewControllerRepresentable {
    var onTogglePlay: () -> Void
    var onNextTrack: () -> Void
    var onPreviousTrack: () -> Void
    var onFocusSearch: () -> Void

    func makeUIViewController(context: Context) -> KeyboardShortcutController {
        let controller = KeyboardShortcutController()
        controller.onTogglePlay = onTogglePlay
        controller.onNextTrack = onNextTrack
        controller.onPreviousTrack = onPreviousTrack
        controller.onFocusSearch = onFocusSearch
        return controller
    }

    func updateUIViewController(_ uiViewController: KeyboardShortcutController, context: Context) {
        uiViewController.onTogglePlay = onTogglePlay
        uiViewController.onNextTrack = onNextTrack
        uiViewController.onPreviousTrack = onPreviousTrack
        uiViewController.onFocusSearch = onFocusSearch
    }
}

private final class KeyboardShortcutController: UIViewController {
    var onTogglePlay: (() -> Void)?
    var onNextTrack: (() -> Void)?
    var onPreviousTrack: (() -> Void)?
    var onFocusSearch: (() -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        let space = UIKeyCommand(title: "Play / Pause", action: #selector(handleSpace), input: " ", modifierFlags: [])
        space.wantsPriorityOverSystemBehavior = false

        let toggleCmd = UIKeyCommand(title: "Play / Pause", action: #selector(handleToggleCommand), input: ".", modifierFlags: .command)
        let nextCmd = UIKeyCommand(title: "Next Track", action: #selector(handleNext), input: UIKeyCommand.inputRightArrow, modifierFlags: .command)
        let prevCmd = UIKeyCommand(title: "Previous Track", action: #selector(handlePrevious), input: UIKeyCommand.inputLeftArrow, modifierFlags: .command)
        let searchCmd = UIKeyCommand(title: "Search", action: #selector(handleSearch), input: "f", modifierFlags: .command)

        return [space, toggleCmd, nextCmd, prevCmd, searchCmd]
    }

    @objc private func handleSpace() {
        guard !UIResponder.isTextInputActive else { return }
        onTogglePlay?()
    }

    @objc private func handleToggleCommand() {
        onTogglePlay?()
    }

    @objc private func handleNext() {
        onNextTrack?()
    }

    @objc private func handlePrevious() {
        onPreviousTrack?()
    }

    @objc private func handleSearch() {
        onFocusSearch?()
    }
}

private extension UIResponder {
    private static weak var currentResponder: UIResponder?

    static var isTextInputActive: Bool {
        currentResponder = nil
        UIApplication.shared.sendAction(#selector(captureFirstResponder), to: nil, from: nil, for: nil)
        return currentResponder is UITextInput
    }

    @objc private func captureFirstResponder() {
        UIResponder.currentResponder = self
    }
}
