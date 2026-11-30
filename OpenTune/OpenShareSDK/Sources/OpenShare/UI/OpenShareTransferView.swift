#if canImport(SwiftUI)
import OpenShareCore
import SwiftUI

public struct OpenShareTransferView: View {
    private let source: OpenShareTransferSource
    @StateObject private var coordinator: OSTransferCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var didOpen = false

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
                .navigationBarTitleDisplayMode(coordinator.screen == .link ? .large : .inline)
                #endif
                .toolbar { toolbar }
        }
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
