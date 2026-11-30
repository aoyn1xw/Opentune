#if canImport(SwiftUI)
import OpenShareCore
import SwiftUI

/**
 * The official OpenShare transfer interface. Present it in a sheet (or full-screen cover) and
 * the SDK does the rest: it collects the playlist link, name and cover, signs in to the source
 * provider when needed, retrieves the playlist, generates the `.openshare` document, matches
 * every song against your catalog, creates and fills the playlist, and shows the results.
 *
 * ```swift
 * .sheet(isPresented: $showOpenShare) {
 *     OpenShareTransferView(configuration: configuration)
 * }
 * ```
 *
 * The view owns its navigation: which screen is visible always follows the transfer's real
 * state, and the screens themselves are not replaceable.
 */
public struct OpenShareTransferView: View {
    private let source: OpenShareTransferSource
    @StateObject private var coordinator: OSTransferCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var didOpen = false

    /**
     * - Parameters:
     *   - configuration: The destination adapter, authorized providers and result callbacks.
     *   - source: What to start with: nothing, a link, a playlist file, or an existing transfer to resume.
     */
    public init(configuration: OpenShareConfiguration, source: OpenShareTransferSource = .none) {
        self.source = source
        _coordinator = StateObject(wrappedValue: OSTransferCoordinator(configuration: configuration))
    }

    init(coordinator: OSTransferCoordinator, source: OpenShareTransferSource = .none) {
        self.source = source
        _coordinator = StateObject(wrappedValue: coordinator)
    }

    public var body: some View {
        NavigationStack {
            content
                .osAnimation(.osSmooth, value: coordinator.screen)
                #if os(iOS)
                // The link screen carries its own large navigation title ("Transfer Playlist");
                // the other screens use the inline principal title in the toolbar.
                .navigationBarTitleDisplayMode(coordinator.screen == .link ? .large : .inline)
                #endif
                .toolbar { toolbar }
        }
        // The host's accent when the configuration supplies one, Open Share's indigo otherwise.
        .tint(coordinator.configuration.accent ?? OSColor.brand)
        .environment(\.osBrandAccent, coordinator.configuration.accent ?? OSColor.brand)
        .interactiveDismissDisabled(coordinator.isRunning)
        .task {
            guard !didOpen else { return }
            didOpen = true
            await coordinator.open(source)
        }
        .onDisappear { coordinator.interfaceDismissed() }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 620, idealHeight: 760)
        #endif
    }

    /** The screen for the transfer's current state. */
    @ViewBuilder
    private var content: some View {
        switch coordinator.screen {
        case .link:
            OSSLinkURLView(coordinator: coordinator)
                .transition(.opacity)
        case .progress:
            OSProgressLoadingView(coordinator: coordinator)
                .transition(.opacity)
        case .finished:
            if let result = coordinator.result {
                OSTransferFinishedView(
                    coordinator: coordinator, result: result,
                    onDone: { dismiss() },
                    onOpenPlaylist: { playlistID in
                        let open = coordinator.configuration.onOpenPlaylist
                        dismiss()
                        open?(playlistID)
                    }
                )
                .transition(.opacity)
            } else {
                ProgressView()
                    .accessibilityLabel("Loading transfer results")
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // On iOS the link screen shows its own large navigation title, so no principal title
        // there — one heading per screen. Other screens keep the inline principal title.
        // macOS has no large titles, so the principal title stays on every screen there.
        #if os(iOS)
        if coordinator.screen != .link {
            ToolbarItem(placement: .principal) {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        #else
        ToolbarItem(placement: .principal) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
        }
        #endif
        ToolbarItem(placement: .cancellationAction) {
            switch coordinator.screen {
            case .link:
                Button("Close") { dismiss() }
            case .progress:
                // No toolbar Cancel here: the progress screen's own bottom bar carries
                // the one Cancel action, so there is exactly one Cancel path.
                EmptyView()
            case .finished:
                EmptyView()
            }
        }
    }

    private var title: String {
        switch coordinator.screen {
        case .link: return "Open Share"
        case .progress: return "Transferring"
        case .finished: return "Transfer Results"
        }
    }
}
#endif
