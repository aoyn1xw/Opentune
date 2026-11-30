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
    @State private var confirmsClose = false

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
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar { toolbar }
        }
        .tint(OSColor.brand)
        .interactiveDismissDisabled(coordinator.isRunning)
        .task {
            guard !didOpen else { return }
            didOpen = true
            await coordinator.open(source)
        }
        .onDisappear { coordinator.interfaceDismissed() }
        .confirmationDialog("Cancel this transfer?", isPresented: $confirmsClose, titleVisibility: .visible) {
            Button("Cancel Transfer", role: .destructive) { coordinator.cancelTransfer() }
            Button("Keep Transferring", role: .cancel) {}
        } message: {
            Text("Songs already added stay in the playlist. The rest won't be transferred.")
        }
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
        ToolbarItem(placement: .principal) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
        }
        ToolbarItem(placement: .cancellationAction) {
            switch coordinator.screen {
            case .link:
                Button("Close") { dismiss() }
            case .progress:
                Button("Cancel") { confirmsClose = true }
                    .disabled(!coordinator.isRunning)
            case .finished:
                EmptyView()
            }
        }
    }

    private var title: String {
        switch coordinator.screen {
        case .link: return "OpenShare"
        case .progress: return "Transferring"
        case .finished: return "Transfer Results"
        }
    }
}
#endif
