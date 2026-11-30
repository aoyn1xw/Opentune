#if canImport(SwiftUI)
import OpenShareCore
import SwiftUI

/**
 * The last screen of the official transfer flow: what really happened. The outcome, the counts,
 * the songs that were added and the songs that weren't, each computed from the transfer's final
 * persisted result.
 *
 * Internal to the SDK: applications present `OpenShareTransferView`, which shows this screen.
 */
struct OSTransferFinishedView: View {
    @ObservedObject var coordinator: OSTransferCoordinator
    let result: OpenShareTransferResult
    /** Dismisses the whole OpenShare interface. */
    let onDone: () -> Void
    /** Dismisses the interface, then asks the application to show the playlist. */
    let onOpenPlaylist: (String) -> Void

    @State private var reviewing: OpenShareFailedTrack?
    @State private var exportFile: OSExportDocument?
    @State private var showsExporter = false
    @State private var exportError: String?
    @State private var showsAllTransferred = false
    /** Failed tracks whose verification details are expanded. */
    @State private var expandedFailedIDs: Set<String> = []
    @State private var expandedTransferredIDs: Set<String> = []

    /** Rows shown before "Show All" on long playlists. */
    private static let collapsedTransferredCount = 25

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: OSMetrics.spacingXL) {
                    header
                    summary
                    actions(proxy)
                    if !result.failedTracks.isEmpty { failedSection.id(Anchor.failed) }
                    if !result.transferredTracks.isEmpty { transferredSection }
                }
                .padding(.horizontal, OSMetrics.spacingL)
                .padding(.top, OSMetrics.spacingS)
                .padding(.bottom, OSMetrics.spacingXL)
                .osReadableWidth()
            }
        }
        .background(OSColor.groupedBackground.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) { doneBar }
        .sheet(item: $reviewing) { failed in
            OSMatchReviewSheet(failed: failed, destinationName: coordinator.destinationName) { track in
                Task { await coordinator.resolve(itemID: failed.id, with: track) }
            }
        }
        .fileExporter(
            isPresented: $showsExporter, document: exportFile, contentType: exportFile?.contentType ?? .data,
            defaultFilename: exportFile?.file.suggestedFilename
        ) { outcome in
            if case let .failure(error) = outcome { exportError = error.localizedDescription }
            exportFile = nil
        }
        .alert("Something Went Wrong", isPresented: Binding(
            get: { exportError != nil || coordinator.actionError != nil },
            set: { if !$0 { exportError = nil; coordinator.actionError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? coordinator.actionError ?? "")
        }
    }

    private enum Anchor: Hashable {
        case failed
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: OSMetrics.spacingM) {
            ZStack(alignment: .bottomTrailing) {
                OSArtworkView(
                    imageData: coordinator.customArtworkData,
                    url: coordinator.customArtworkData == nil ? coordinator.session?.playlistArtwork?.url : nil,
                    size: OSMetrics.coverArtwork, symbol: "music.note.list"
                )
                .shadow(color: .primary.opacity(0.18), radius: 14, y: 6)
                Image(systemName: result.outcome.symbolName)
                    .font(.largeTitle.bold())
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, result.outcome.color)
                    .background(Circle().fill(OSColor.groupedBackground).padding(-3))
                    .offset(x: 10, y: 10)
                    .accessibilityHidden(true)
            }
            Text(result.outcome.title)
                .font(.title.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(result.destinationPlaylistName ?? coordinator.displayPlaylistName)
                .font(.headline)
                .multilineTextAlignment(.center)
            OSProviderChip(provider: result.sourceProvider, name: coordinator.providerName(result.sourceProvider))
            Text(outcomeDescription)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    /** One sentence that says exactly what happened; success is only claimed when a playlist with songs exists. */
    private var outcomeDescription: String {
        let destination = coordinator.destinationName
        let added = result.transferredTracks.count
        switch result.outcome {
        case .completed:
            return "All \(added) \(added == 1 ? "song was" : "songs were") added to your new playlist in \(destination)."
        case .completedWithErrors:
            let missing = result.failedTracks.count + result.skippedTrackCount
            return "\(added) of \(result.totalTracks) songs were added to your new playlist in \(destination). \(missing) couldn't be transferred."
        case .failed:
            if let message = result.failureMessage { return message }
            return "No playlist was created."
        case .cancelled:
            if added > 0 {
                return "You cancelled the transfer. \(added) \(added == 1 ? "song was" : "songs were") already added to the playlist in \(destination)."
            }
            return "You cancelled the transfer before any song was added. No playlist was created."
        }
    }

    // MARK: Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingM) {
            OSSectionHeader(title: "Transfer Summary")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: OSMetrics.spacingM)], spacing: OSMetrics.spacingM) {
                stat("Source songs", "\(result.totalTracks)", "music.note.list", .primary)
                stat("Transferred", "\(result.transferredTracks.count)", OpenShareTrackTransferState.done.symbolName, OSColor.done)
                stat("Failed", "\(result.failedTracks.count)", OpenShareTrackTransferState.error.symbolName, result.failedTracks.isEmpty ? .secondary : OSColor.error)
                if result.skippedTrackCount > 0 {
                    stat("Not processed", "\(result.skippedTrackCount)", "slash.circle", .secondary)
                }
                stat("Duration", Self.durationText(result.duration), "timer", .primary)
                stat(
                    "Playlist", result.destinationPlaylistID == nil ? "Not created" : "Created",
                    result.destinationPlaylistID == nil ? "xmark.circle" : "checkmark.circle",
                    result.destinationPlaylistID == nil ? .secondary : OSColor.done
                )
            }
        }
    }

    private func stat(_ title: String, _ value: String, _ symbol: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingXS) {
            Label(title, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(color)
        }
        .padding(OSMetrics.spacingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .osGlassCard(cornerRadius: OSMetrics.radiusM)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(value)")
    }

    static func durationText(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = .dropLeading
        return formatter.string(from: max(0, seconds.rounded())) ?? "\(Int(seconds)) s"
    }

    // MARK: Actions

    private var canRetry: Bool {
        !result.failedTracks.isEmpty || result.skippedTrackCount > 0 || (result.outcome == .failed && result.totalTracks == 0)
    }

    private var reviewableCount: Int {
        guard coordinator.configuration.capabilities.contains(.manualReview) else { return 0 }
        return result.failedTracks.filter { !$0.candidates.isEmpty }.count
    }

    /** Only the actions that apply to this result are shown. */
    private func actions(_ proxy: ScrollViewProxy) -> some View {
        OSGlassContainer {
            VStack(spacing: OSMetrics.spacingM) {
                if let playlistID = result.destinationPlaylistID, coordinator.configuration.onOpenPlaylist != nil {
                    Button {
                        onOpenPlaylist(playlistID)
                    } label: {
                        Label("Open Playlist", systemImage: "music.note.list")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .osGlassButton(prominent: true)
                    .controlSize(.large)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: OSMetrics.spacingM)], spacing: OSMetrics.spacingM) {
                    if canRetry {
                        actionButton(result.failedTracks.isEmpty ? "Retry Transfer" : "Retry Failed Songs", "arrow.clockwise") {
                            Task { await coordinator.retryFailed() }
                        }
                    }
                    if !result.failedTracks.isEmpty {
                        actionButton("Review Failed Songs", "list.bullet.rectangle") {
                            if let first = result.failedTracks.first(where: { !$0.candidates.isEmpty }), reviewableCount > 0 {
                                reviewing = first
                            } else {
                                proxy.scrollTo(Anchor.failed, anchor: .top)
                            }
                        }
                    }
                    if coordinator.canExportDocument {
                        Menu {
                            ForEach(OSExportFormat.allCases) { format in
                                Button(format.title) { export(format) }
                            }
                        } label: {
                            Label("Export OpenShare File", systemImage: "square.and.arrow.up.on.square")
                                .frame(maxWidth: .infinity)
                        }
                        .osGlassButton()
                    }
                    if coordinator.configuration.capabilities.contains(.transferReport) {
                        ShareLink(item: coordinator.transferReport, subject: Text("OpenShare transfer report")) {
                            Label("Share Transfer Report", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .osGlassButton()
                    }
                }
            }
        }
        .disabled(!coordinator.busyItemIDs.isEmpty)
    }

    private func actionButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity)
        }
        .osGlassButton()
    }

    private func export(_ format: OSExportFormat) {
        Task {
            do {
                exportFile = OSExportDocument(file: try await coordinator.exportDocument(as: format.format))
                showsExporter = true
            } catch {
                exportError = OpenShareError.wrap(error) { .storage($0) }.userMessage
            }
        }
    }

    // MARK: Failed

    private var failedSection: some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            OSSectionHeader(title: "Songs That Couldn't Be Transferred", count: result.failedTracks.count)
            LazyVStack(spacing: 0) {
                ForEach(result.failedTracks) { failed in
                    failedRow(failed)
                    Divider()
                }
            }
            .padding(.horizontal, OSMetrics.spacingM)
            .osGlassCard()
        }
    }

    private func failedRow(_ failed: OpenShareFailedTrack) -> some View {
        let isBusy = coordinator.busyItemIDs.contains(failed.id)
        let canReview = coordinator.configuration.capabilities.contains(.manualReview) && !failed.candidates.isEmpty
        let isExpanded = expandedFailedIDs.contains(failed.id)
        let isExpandable = Self.isRejected(failed) || failed.candidates.contains { $0.evidence != nil }
        return VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            HStack(alignment: .top, spacing: OSMetrics.spacingM) {
                Image(systemName: OpenShareTrackTransferState.error.symbolName)
                    .font(.title3)
                    .foregroundStyle(OSColor.error)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(failed.source.title)
                        .font(.body)
                        .lineLimit(2)
                    if !failed.source.artistText.isEmpty {
                        Text(failed.source.artistText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let album = failed.source.album?.title, !album.isEmpty {
                        Text(album)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(failed.failure.message)
                        .font(.caption)
                        .foregroundStyle(OSColor.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if isExpandable {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .osAnimation(value: isExpanded)
                        .accessibilityHidden(true)
                }
                if isBusy {
                    ProgressView().controlSize(.small).accessibilityLabel("Updating")
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(failedAccessibilityLabel(failed))
            .accessibilityHint(isExpandable ? "Double tap for verification details" : "")
            .accessibilityAddTraits(isExpandable ? .isButton : [])
            .contentShape(Rectangle())
            .onTapGesture {
                guard isExpandable else { return }
                if isExpanded { expandedFailedIDs.remove(failed.id) } else { expandedFailedIDs.insert(failed.id) }
            }

            if isExpanded {
                expandedFailedDetails(failed)
            }

            if !isBusy, canReview || failed.failure.isRetryable {
                HStack(spacing: OSMetrics.spacingS) {
                    if canReview {
                        Button {
                            reviewing = failed
                        } label: {
                            Label("Choose Match", systemImage: "hand.tap")
                        }
                        .osGlassButton()
                        .accessibilityHint("Shows possible matches for this song")
                    }
                    if failed.failure.isRetryable {
                        Button {
                            Task { await coordinator.retry(itemID: failed.id) }
                        } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                        }
                        .osGlassButton()
                    }
                }
                .controlSize(.small)
                .disabled(!coordinator.busyItemIDs.isEmpty)
            }
        }
        .padding(.vertical, OSMetrics.spacingM)
    }

    private static func isRejected(_ failed: OpenShareFailedTrack) -> Bool {
        failed.classification == .rejected
    }

    /** The per-candidate verification evidence behind each failed track, plus its Rejected badge when it was rejected. */
    private func expandedFailedDetails(_ failed: OpenShareFailedTrack) -> some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            if Self.isRejected(failed) {
                Label("Rejected — the closest matches failed verification", systemImage: OpenShareMatchClassification.rejected.symbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(OSColor.error)
                    .accessibilityLabel("Rejected. The closest matches failed verification.")
            }
            ForEach(failed.candidates) { candidate in
                OSCandidateEvidenceDisclosure(candidate: candidate)
            }
            if !failed.rejected.isEmpty {
                Text("Rejected as the wrong recording")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(OSColor.error)
                ForEach(failed.rejected) { candidate in
                    OSCandidateEvidenceDisclosure(candidate: candidate)
                }
            }
        }
    }

    private func failedAccessibilityLabel(_ failed: OpenShareFailedTrack) -> String {
        var parts = ["Error", failed.source.title]
        if !failed.source.artistText.isEmpty { parts.append(failed.source.artistText) }
        if let album = failed.source.album?.title, !album.isEmpty { parts.append(album) }
        parts.append(failed.failure.message)
        if Self.isRejected(failed) { parts.append("Rejected") }
        return parts.joined(separator: ", ")
    }

    // MARK: Transferred

    private var transferredSection: some View {
        let tracks = result.transferredTracks
        let shown = showsAllTransferred ? tracks : Array(tracks.prefix(Self.collapsedTransferredCount))
        return VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            OSSectionHeader(title: "Successfully Transferred", count: tracks.count)
            LazyVStack(spacing: 0) {
                ForEach(shown) { transferred in
                    transferredRow(transferred)
                    Divider()
                }
                if tracks.count > shown.count {
                    Button("Show All \(tracks.count) Songs") { showsAllTransferred = true }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, OSMetrics.spacingM)
                }
            }
            .padding(.horizontal, OSMetrics.spacingM)
            .osGlassCard()
        }
    }

    private func transferredRow(_ transferred: OpenShareTransferredTrack) -> some View {
        let isExpandable = transferred.evidence != nil
        let isExpanded = expandedTransferredIDs.contains(transferred.id)
        return VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            HStack(spacing: OSMetrics.spacingM) {
                OSArtworkView(url: transferred.destination.artworkURL ?? transferred.source.artwork?.url, size: OSMetrics.rowArtwork)
                VStack(alignment: .leading, spacing: 2) {
                    Text(transferred.source.title)
                        .font(.body)
                        .lineLimit(1)
                    if !transferred.source.artistText.isEmpty {
                        Text(transferred.source.artistText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if Self.differs(transferred) {
                        Text("Added as: \(transferred.destination.title)\(transferred.destination.artistText.isEmpty ? "" : " – \(transferred.destination.artistText)")")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let classification = transferred.classification {
                        Label(classification.shortLabel, systemImage: classification.symbolName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(classification.color)
                    }
                }
                Spacer(minLength: 0)
                if isExpandable {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .osAnimation(value: isExpanded)
                        .accessibilityHidden(true)
                }
                Image(systemName: OpenShareTrackTransferState.done.symbolName)
                    .font(.title3)
                    .foregroundStyle(OSColor.done)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, OSMetrics.spacingS)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(transferredAccessibilityLabel(transferred))
            .accessibilityHint(isExpandable ? "Double tap for verification details" : "")
            .accessibilityAddTraits(isExpandable ? .isButton : [])
            .contentShape(Rectangle())
            .onTapGesture {
                guard isExpandable else { return }
                if isExpanded { expandedTransferredIDs.remove(transferred.id) } else { expandedTransferredIDs.insert(transferred.id) }
            }

            if isExpanded, let evidence = transferred.evidence {
                OSVerificationEvidenceView(evidence: evidence)
            }
        }
    }

    /** VoiceOver reads the same "Added as:" destination title sighted users see. */
    private func transferredAccessibilityLabel(_ transferred: OpenShareTransferredTrack) -> String {
        var parts = ["Done", transferred.source.title]
        if !transferred.source.artistText.isEmpty { parts.append(transferred.source.artistText) }
        if let classification = transferred.classification { parts.append(classification.shortLabel) }
        if Self.differs(transferred) {
            parts.append("Added as: \(transferred.destination.title)\(transferred.destination.artistText.isEmpty ? "" : " – \(transferred.destination.artistText)")")
        }
        return parts.joined(separator: ", ")
    }

    /** Whether the destination track's name differs enough from the source's to be worth showing. */
    private static func differs(_ transferred: OpenShareTransferredTrack) -> Bool {
        transferred.source.title.compare(transferred.destination.title, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame
    }

    // MARK: Done

    private var doneBar: some View {
        Button(action: onDone) {
            Text("Done")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .osGlassButton(prominent: result.destinationPlaylistID == nil || coordinator.configuration.onOpenPlaylist == nil)
        .controlSize(.large)
        .keyboardShortcut(.defaultAction)
        .padding(.horizontal, OSMetrics.spacingL)
        .padding(.vertical, OSMetrics.spacingM)
        .osReadableWidth()
        .background(.bar)
    }
}

/** Lets the user pick one of the catalog tracks the matcher found for a song it didn't accept automatically. */
struct OSMatchReviewSheet: View {
    let failed: OpenShareFailedTrack
    let destinationName: String
    let onChoose: (OpenShareCatalogTrack) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(failed.source.title).font(.headline)
                        if !failed.source.artistText.isEmpty {
                            Text(failed.source.artistText).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let album = failed.source.album?.title, !album.isEmpty {
                            Text(album).font(.caption).foregroundStyle(.secondary)
                        }
                        if let duration = failed.source.durationMs {
                            Text(Self.clock(duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                } header: {
                    Text("Original Song")
                }
                Section {
                    ForEach(failed.candidates) { candidate in
                        VStack(alignment: .leading, spacing: OSMetrics.spacingXS) {
                            Button {
                                onChoose(candidate.track)
                                dismiss()
                            } label: {
                                HStack(spacing: OSMetrics.spacingM) {
                                    OSArtworkView(url: candidate.track.artworkURL, size: OSMetrics.rowArtwork)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(candidate.track.title).font(.body).foregroundStyle(.primary)
                                        Text(Self.subtitle(candidate.track)).font(.caption).foregroundStyle(.secondary)
                                        if !candidate.reasons.isEmpty {
                                            Text(candidate.reasons.joined(separator: " · "))
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "plus.circle")
                                        .foregroundStyle(OSColor.brand)
                                        .accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Adds this version to the playlist at the original position")
                            if let evidence = candidate.evidence {
                                DisclosureGroup("Verification details") {
                                    OSVerificationEvidenceView(evidence: evidence)
                                }
                                .font(.caption)
                            }
                        }
                    }
                } header: {
                    Text("Possible Matches in \(destinationName)")
                } footer: {
                    Text("The song you choose is added at the original position in the playlist.")
                }
            }
            .navigationTitle("Choose Match")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    private static func subtitle(_ track: OpenShareCatalogTrack) -> String {
        var parts: [String] = []
        if !track.artistText.isEmpty { parts.append(track.artistText) }
        if let album = track.album, !album.isEmpty { parts.append(album) }
        if let duration = track.durationMs { parts.append(clock(duration)) }
        return parts.joined(separator: " · ")
    }

    static func clock(_ milliseconds: Int64) -> String {
        let seconds = Int(milliseconds / 1000)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
#endif
