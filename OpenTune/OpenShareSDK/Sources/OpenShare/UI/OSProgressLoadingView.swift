#if canImport(SwiftUI)
import OpenShareCore
import SwiftUI

/**
 * The second screen of the official transfer flow: the stage the transfer is really in, overall
 * progress, and every source song as its own queue row moving through Queued, In Progress, Done
 * and Error.
 *
 * Internal to the SDK: applications present `OpenShareTransferView`, which shows this screen.
 */
struct OSProgressLoadingView: View {
    @ObservedObject var coordinator: OSTransferCoordinator
    @Environment(\.osBrandAccent) private var brandAccent

    @State private var confirmsCancel = false

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, OSMetrics.spacingL)
                .padding(.top, OSMetrics.spacingS)
                .padding(.bottom, OSMetrics.spacingM)
                .osReadableWidth()
            if coordinator.rows.isEmpty {
                retrievalPlaceholder
            } else {
                filterBar
                queue
            }
        }
        .background(OSColor.groupedBackground.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) { controls }
        .alert("Couldn't Retry", isPresented: Binding(get: { coordinator.actionError != nil }, set: { if !$0 { coordinator.actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(coordinator.actionError ?? "")
        }
        .confirmationDialog("Cancel this transfer?", isPresented: $confirmsCancel, titleVisibility: .visible) {
            Button("Cancel Transfer", role: .destructive) { coordinator.cancelTransfer() }
            Button("Keep Transferring", role: .cancel) {}
        } message: {
            Text("Songs already added stay in the playlist. The rest won't be transferred.")
        }
    }

    // MARK: Header

    private var session: OpenShareTransferSession? { coordinator.session }
    private var counts: OpenShareTransferCounts { coordinator.counts }
    private var stage: OpenShareTransferStage { session?.stage ?? .connectingToProvider }

    private var header: some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingM) {
            HStack(alignment: .center, spacing: OSMetrics.spacingM) {
                OSArtworkView(
                    imageData: coordinator.customArtworkData,
                    url: coordinator.customArtworkData == nil ? (session?.playlistArtwork?.url ?? coordinator.sourceArtworkURL) : nil,
                    size: OSMetrics.headerArtwork, symbol: "music.note.list"
                )
                VStack(alignment: .leading, spacing: OSMetrics.spacingXS) {
                    Text(coordinator.displayPlaylistName)
                        .font(.title3.bold())
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                    if let provider = session?.provider {
                        OSProviderChip(provider: provider, name: coordinator.providerName(provider))
                    }
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
                HStack(spacing: OSMetrics.spacingS) {
                    Image(systemName: Self.symbol(for: stage))
                        .foregroundStyle(brandAccent)
                        .accessibilityHidden(true)
                    Text(stage.label)
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Stage: \(stage.label)")
                .osAnimation(value: stage)

                progressBar

                HStack(spacing: OSMetrics.spacingL) {
                    Text(progressText)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if counts.failed > 0 {
                        Label("\(counts.failed) failed", systemImage: OpenShareTrackTransferState.error.symbolName)
                            .font(.footnote.weight(.semibold).monospacedDigit())
                            .foregroundStyle(OSColor.error)
                    }
                }
            }
        }
        .padding(OSMetrics.spacingL)
        .osCardBackground()
    }

    /** Determinate once the number of songs is known; indeterminate before that. Never an invented percentage. */
    @ViewBuilder
    private var progressBar: some View {
        if let fraction = counts.fraction {
            ProgressView(value: fraction)
                .tint(brandAccent)
                .accessibilityLabel("Transfer progress")
                .accessibilityValue("\(counts.processed) of \(counts.total) songs processed")
        } else {
            ProgressView()
                .progressViewStyle(.linear)
                .tint(brandAccent)
                .accessibilityLabel(stage.label)
        }
    }

    private var progressText: String {
        if counts.total > 0 {
            return "\(counts.done) of \(counts.total) songs added"
        }
        if let retrieval = coordinator.retrieval {
            if let total = retrieval.totalTracks { return "\(retrieval.loadedTracks) of \(total) songs read" }
            return "\(retrieval.loadedTracks) songs read"
        }
        return "Waiting for the playlist"
    }

    static func symbol(for stage: OpenShareTransferStage) -> String {
        switch stage {
        case .connectingToProvider: return "antenna.radiowaves.left.and.right"
        case .retrievingPlaylist, .retrievingTracks: return "arrow.down.circle"
        case .generatingDocument: return "doc.badge.plus"
        case .preparingTransfer: return "gearshape"
        case .searchingCatalog: return "magnifyingglass"
        case .matchingTracks: return "checklist"
        case .creatingPlaylist: return "music.note.list"
        case .addingTracks: return "plus.circle"
        case .finalizing: return "checkmark.seal"
        case .finished: return "checkmark.circle"
        }
    }

    // MARK: Before the tracklist exists

    private var retrievalPlaceholder: some View {
        VStack(spacing: OSMetrics.spacingM) {
            Spacer()
            ProgressView()
                .controlSize(.large)
            Text(stage.label)
                .font(.headline)
            Text("Songs appear here as soon as the playlist has been read.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .padding(OSMetrics.spacingXL)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: Filters

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            OSGlassContainer(spacing: OSMetrics.spacingS) {
                HStack(spacing: OSMetrics.spacingS) {
                    ForEach(OSQueueFilter.allCases) { filter in
                        let isSelected = coordinator.filter == filter
                        Button {
                            coordinator.filter = filter
                        } label: {
                            HStack(spacing: OSMetrics.spacingXS) {
                                Text(filter.title)
                                Text("\(filter.count(in: counts))")
                                    .monospacedDigit()
                                    .foregroundStyle(isSelected ? .primary : .secondary)
                            }
                            .font(.footnote.weight(isSelected ? .semibold : .regular))
                            .padding(.horizontal, OSMetrics.spacingM)
                            .padding(.vertical, 7)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .osGlassCapsule(interactive: true, tint: isSelected ? brandAccent.opacity(0.35) : nil)
                        .accessibilityLabel("\(filter.title), \(filter.count(in: counts)) songs")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                    // Follow lives here as a chip, not in the bottom bar, so that bar
                    // holds at most two actions and fits at 320 pt.
                    let follows = coordinator.followsActive
                    Button {
                        coordinator.followsActive.toggle()
                    } label: {
                        HStack(spacing: OSMetrics.spacingXS) {
                            Image(systemName: "scope")
                            Text("Follow")
                        }
                        .font(.footnote.weight(follows ? .semibold : .regular))
                        .padding(.horizontal, OSMetrics.spacingM)
                        .padding(.vertical, 7)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .osGlassCapsule(interactive: true, tint: follows ? brandAccent.opacity(0.35) : nil)
                    .accessibilityLabel("Follow the song being processed")
                    .accessibilityHint("Scrolls the queue to the active song automatically")
                    .accessibilityAddTraits(follows ? .isSelected : [])
                }
                .padding(.horizontal, OSMetrics.spacingL)
                .padding(.vertical, OSMetrics.spacingXS)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Queue filter")
    }

    // MARK: Queue

    private var queue: some View {
        ScrollViewReader { proxy in
            List {
                if coordinator.visibleRows.isEmpty {
                    Text(emptyFilterText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else {
                    // List builds rows lazily, so a playlist of thousands of songs costs only what is on screen.
                    ForEach(coordinator.visibleRows) { row in
                        OSQueueRowView(row: row) {
                            Task { await coordinator.retry(itemID: row.id) }
                        }
                            .id(row.id)
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            #if os(iOS)
            .scrollContentBackground(.hidden)
            #endif
            .osReadableWidth()
            .onChange(of: coordinator.activeRowID) { id in
                // Only move the list when the user asked to follow; otherwise their scroll position is theirs.
                guard coordinator.followsActive, coordinator.filter == .all || coordinator.filter == .active, let id else { return }
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }

    private var emptyFilterText: String {
        switch coordinator.filter {
        case .all: return "No songs."
        case .queued: return "No songs are waiting."
        case .active: return "No songs are being processed right now."
        case .done: return "No songs have been added yet."
        case .failed: return "No songs have failed."
        }
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: OSMetrics.spacingM) {
            if counts.failed > 0 {
                Button {
                    Task { await coordinator.retryFailed() }
                } label: {
                    Label("Retry Failed", systemImage: "arrow.clockwise")
                }
                .osGlassButton()
                .accessibilityLabel("Retry \(counts.failed) failed songs")
            }

            Spacer(minLength: 0)

            Button(role: .cancel) {
                confirmsCancel = true
            } label: {
                Label("Cancel Transfer", systemImage: "xmark")
            }
            .osGlassButton()
            .disabled(!coordinator.isRunning)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, OSMetrics.spacingL)
        .padding(.vertical, OSMetrics.spacingM)
        .osReadableWidth()
        .background(.bar)
    }
}
#endif
