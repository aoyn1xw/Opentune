import OpenTuneCore
import OpenShare
import SwiftUI
import UIKit

/// Primary top-level tabs in OpenTune.
enum AppTab: String, CaseIterable, Identifiable {
    case home
    case discover
    case search
    case library
    case recentlyPlayed
    case downloads
    case statistics
    case settings

    var id: String { rawValue }

    /** Destinations in the tab bar; the rest live in the iPad sidebar and in Library / toolbar links. */
    static let primary: [AppTab] = [.home, .discover, .search, .library]
    static let secondary: [AppTab] = [.recentlyPlayed, .downloads, .statistics, .settings]

    /** The Library section a secondary destination opens, if it is one. */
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
        case .search: return "Search"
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
        case .search: return "magnifyingglass"
        case .library: return "square.stack.fill"
        case .recentlyPlayed: return "clock.arrow.circlepath"
        case .downloads: return "arrow.down.circle.fill"
        case .statistics: return "chart.bar.xaxis"
        case .settings: return "gearshape.fill"
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var transfer: MusicTransferService
    @EnvironmentObject private var openShare: OpenShareCenter
    @AppStorage("transfer.onboardingShown") private var transferOnboardingShown = false
    @State private var showTransferOnboarding = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("general.restoreSession") private var restoreSession = true
    @AppStorage("appearance.colorScheme") private var colorSchemeSetting = "dark"
    @State private var selectedTab: AppTab
    @State private var showPlayer = false
    @State private var openPlayerToLyrics = false
    @State private var didRestoreSession = false
    @State private var linkedPlaylist: LinkedPlaylist?

    init() {
        let raw = UserDefaults.standard.string(forKey: "general.startupTab") ?? AppTab.home.rawValue
        let saved = AppTab(rawValue: raw) ?? .home
        _selectedTab = State(initialValue: AppTab.primary.contains(saved) ? saved : .home)
    }

    var body: some View {
        rootTabView
            .adaptiveAnimation(.spring(response: 0.35, dampingFraction: 0.85), value: player.current?.videoId, reduceMotion: reduceMotion)
            .sheet(isPresented: $showPlayer, onDismiss: {
                openPlayerToLyrics = false
            }) {
                PlayerView(initialPane: openPlayerToLyrics ? .lyrics : .cover)
                    .presentationDragIndicator(.visible)
            }
            .background(AppTheme.background.ignoresSafeArea())
            .background {
                HardwareKeyboardBridge(
                    onTogglePlay: { player.toggle() },
                    onNextTrack: { player.next() },
                    onPreviousTrack: { player.previous() },
                    onFocusSearch: { selectedTab = .search }
                )
                .frame(width: 0, height: 0)
            }
            .preferredColorScheme(resolvedColorScheme)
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
            .onReceive(NotificationCenter.default.publisher(for: .openTuneShowNowPlaying)) { _ in
                openPlayerToLyrics = false
                showPlayer = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .openTuneShowLyrics)) { _ in
                openPlayerToLyrics = true
                showPlayer = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .openTuneOpenPlaylist)) { note in
                guard let id = note.userInfo?["playlistId"] as? String else { return }
                showPlayer = false
                linkedPlaylist = LinkedPlaylist(id: id)
            }
            .sheet(item: $linkedPlaylist) { link in
                RoutedStack {
                    LocalPlaylistView(id: link.id)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { linkedPlaylist = nil }
                            }
                        }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .openTuneOpenTransfer)) { note in
                let raw = note.userInfo?["destination"] as? String ?? ""
                showPlayer = false
                transfer.open(OpenTuneDeepLink.TransferDestination(rawValue: raw) ?? .hub)
            }
            .onChange(of: transfer.presentation) { value in
                if value != nil { showPlayer = false }
            }
            .sheet(item: $transfer.presentation) { presentation in
                transferSheet(presentation)
                    .environmentObject(transfer)
                    .environmentObject(transfer.spotifyAuth)
            }
            .onChange(of: openShare.presentation?.id) { value in
                if value != nil { showPlayer = false }
            }
            .sheet(item: $openShare.presentation) { presentation in
                // The whole transfer experience is the SDK's; OpenTune only presents it.
                OpenShareTransferView(configuration: openShare.configuration, source: presentation.source)
            }
            .sheet(isPresented: $showTransferOnboarding) {
                TransferOnboardingSheet {
                    showTransferOnboarding = false
                    transfer.presentation = .hub
                } startOpenShare: {
                    showTransferOnboarding = false
                    openShare.present()
                }
            }
            .alert("Couldn't Open", isPresented: Binding(
                get: { transfer.incomingError != nil },
                set: { if !$0 { transfer.incomingError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(transfer.incomingError ?? "")
            }
            .onReceive(NotificationCenter.default.publisher(for: .openTuneFocusSearch)) { note in
                PendingSearchQuery.set(note.userInfo?["query"] as? String)
                showPlayer = false
                selectedTab = .search
            }
            .task {
                await NetworkMonitor.shared.start()
                // First launch with an empty library: offer to bring music from another service, once.
                if !transferOnboardingShown {
                    transferOnboardingShown = true
                    if library.playlists.isEmpty && library.liked.isEmpty && transfer.presentation == nil {
                        showTransferOnboarding = true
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
    private var rootTabView: some View {
        if #available(iOS 26.0, *) {
            TabView(selection: $selectedTab) {
                Tab(AppTab.home.title, systemImage: AppTab.home.systemImage, value: .home) {
                    RoutedStack { HomeView() }
                }
                Tab(AppTab.discover.title, systemImage: AppTab.discover.systemImage, value: .discover) {
                    RoutedStack { DiscoverView() }
                }
                Tab(AppTab.search.title, systemImage: AppTab.search.systemImage, value: .search, role: .search) {
                    RoutedStack { SearchView() }
                }
                Tab(AppTab.library.title, systemImage: AppTab.library.systemImage, value: .library) {
                    RoutedStack { LibraryView() }
                }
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
            .tabViewStyle(.sidebarAdaptable)
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewBottomAccessory {
                if player.current != nil {
                    MiniPlayer(inNativeAccessory: true) { showPlayer = true }
                }
            }
        } else {
            TabView(selection: $selectedTab) {
                RoutedStack { HomeView() }
                    .safeAreaInset(edge: .bottom) { miniSpace }
                    .tabItem { Label(AppTab.home.title, systemImage: AppTab.home.systemImage) }
                    .tag(AppTab.home)

                RoutedStack { DiscoverView() }
                    .safeAreaInset(edge: .bottom) { miniSpace }
                    .tabItem { Label(AppTab.discover.title, systemImage: AppTab.discover.systemImage) }
                    .tag(AppTab.discover)

                RoutedStack { SearchView() }
                    .safeAreaInset(edge: .bottom) { miniSpace }
                    .tabItem { Label(AppTab.search.title, systemImage: AppTab.search.systemImage) }
                    .tag(AppTab.search)

                RoutedStack { LibraryView() }
                    .safeAreaInset(edge: .bottom) { miniSpace }
                    .tabItem { Label(AppTab.library.title, systemImage: AppTab.library.systemImage) }
                    .tag(AppTab.library)
            }
            .overlay(alignment: .bottom) {
                if player.current != nil {
                    MiniPlayer(inNativeAccessory: false) { showPlayer = true }
                        .padding(.horizontal, AppSpacing.xs)
                        .padding(.bottom, 54)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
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
    private func transferSheet(_ presentation: TransferPresentation) -> some View {
        switch presentation {
        case .hub:
            RoutedStack { TransferHubView(showsDoneButton: true) }
        case .center:
            RoutedStack {
                TransferCenterView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { transfer.presentation = nil }
                        }
                    }
            }
        case .unmatched:
            RoutedStack {
                UnmatchedMusicView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { transfer.presentation = nil }
                        }
                    }
            }
        case .wizard(let seed):
            TransferWizardView(seed: seed)
        }
    }

    /** A sidebar destination: a Library section, or Settings. */
    @ViewBuilder
    private func secondaryDestination(_ tab: AppTab) -> some View {
        if tab == .settings {
            RoutedStack { AppearanceView() }
        } else {
            RoutedStack {
                LibraryView()
                    .onAppear {
                        if let section = tab.librarySection {
                            UserDefaults.standard.set(section.rawValue, forKey: "library.tab")
                        }
                    }
            }
        }
    }

    /** Room under each page for the mini player when one shows. */
    @ViewBuilder private var miniSpace: some View {
        if player.current != nil {
            Color.clear.frame(height: 68)
        }
    }
}

/** A playlist opened from a widget, Spotlight or a deep link. */
private struct LinkedPlaylist: Identifiable {
    let id: String
}

/** The playing song above the tab bar; tap or swipe up for the full player. */
struct MiniPlayer: View {
    @EnvironmentObject private var player: Player
    @AppStorage("appearance.artworkColors") private var artworkColors = true
    var inNativeAccessory = false
    let open: () -> Void

    @State private var artworkTint: Color?

    var body: some View {
        if let song = player.current {
            content(for: song)
                .task(id: song.thumbnailUrl) {
                    await refreshTint(for: song)
                }
        }
    }

    @ViewBuilder
    private func content(for song: Song) -> some View {
        let base = HStack(spacing: AppSpacing.sm) {
            Artwork(url: song.thumbnailUrl, size: Art.row, corner: AppRadius.sm)
                .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(1)
                SubtitleLine(text: song.artist, explicit: song.isExplicit == true, font: .caption)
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
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(AppTheme.primaryText)
                        }
                    }
                    .frame(width: 38, height: 38)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                Button {
                    Haptics.impact(.light)
                    player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .frame(width: 34, height: 38)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next track")
            }
        }
        .padding(.horizontal, AppSpacing.sm)
        .frame(height: inNativeAccessory ? 52 : 60)
        .overlay(alignment: .bottom) {
            if !inNativeAccessory {
                ProgressReader { progress in
                    GeometryReader { proxy in
                        Capsule()
                            .fill(AppTheme.adaptiveTint(from: artworkTint).opacity(0.85))
                            .frame(width: proxy.size.width * progress.fraction, height: 2)
                    }
                }
                .frame(height: 2)
                .padding(.horizontal, AppSpacing.md)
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

        if inNativeAccessory {
            base
        } else {
            base
                .liquidGlass(
                    in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous),
                    tint: artworkColors ? artworkTint?.opacity(0.25) : nil,
                    interactive: true,
                    prominentFallback: true
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous)
                        .stroke(AppTheme.separator.opacity(0.6), lineWidth: 0.5)
                )
        }
    }

    private func refreshTint(for song: Song) async {
        guard artworkColors, let url = song.thumbnailUrl.artworkAt(Art.row) else {
            artworkTint = nil
            return
        }
        if let cached = ArtworkColorExtractor.shared.cachedColor(for: url.absoluteString) {
            artworkTint = cached
            return
        }
        if let image = await ArtworkImageCache.shared.image(for: url) {
            artworkTint = await ArtworkColorExtractor.shared.dominantColor(for: image, cacheKey: url.absoluteString)
        }
    }
}

// MARK: - Hardware Keyboard Shortcuts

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
