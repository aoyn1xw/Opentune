#if canImport(SwiftUI)
import OpenShareCore
import SwiftUI

/**
 * OpenShare's transfer history: finished transfers and interrupted ones, with the actions that
 * apply to each (resume, view results and retry, export or delete the generated document, remove).
 *
 * Present it inside a `NavigationStack`, or push it from your settings screen.
 */
public struct OpenShareHistoryView: View {
    private let configuration: OpenShareConfiguration

    @State private var entries: [OpenShareHistoryEntry] = []
    @State private var interrupted: [OpenShareTransferSession] = []
    @State private var isLoading = true
    @State private var opened: OpenedTransfer?
    @State private var exportFile: OSExportDocument?
    @State private var showsExporter = false
    @State private var errorMessage: String?
    @State private var confirmsClear = false

    private struct OpenedTransfer: Identifiable {
        let id: String
    }

    public init(configuration: OpenShareConfiguration) {
        self.configuration = configuration
    }

    private var client: OpenShareClient { configuration.client }

    private func name(_ provider: OpenShareProviderID) -> String {
        client.provider(for: provider)?.displayName ?? provider.displayName
    }

    public var body: some View {
        Group {
            if isLoading {
                ProgressView("Loading transfer history")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty && interrupted.isEmpty {
                if #available(iOS 17.0, macOS 14.0, *) {
                    ContentUnavailableView {
                        Label("No Transfers Yet", systemImage: "clock.arrow.circlepath")
                    } description: {
                        Text("Playlists you transfer with Open Share are listed here.")
                    }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("No Transfers Yet")
                            .font(.headline)
                        Text("Playlists you transfer with Open Share are listed here.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                listContent
            }
        }
        .navigationTitle("Open Share History")
        .toolbar {
            if !entries.isEmpty || !interrupted.isEmpty {
                ToolbarItem(placement: .destructiveAction) {
                    Button("Clear", role: .destructive) { confirmsClear = true }
                }
            }
        }
        .task { await reload() }
        .sheet(item: $opened, onDismiss: { Task { await reload() } }) { transfer in
            OpenShareTransferView(configuration: configuration, source: .transfer(id: transfer.id))
        }
        .fileExporter(
            isPresented: $showsExporter, document: exportFile, contentType: exportFile?.contentType ?? .data,
            defaultFilename: exportFile?.file.suggestedFilename
        ) { outcome in
            if case let .failure(error) = outcome { errorMessage = error.localizedDescription }
            exportFile = nil
        }
        .confirmationDialog("Remove all transfer history?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Remove History and Files", role: .destructive) {
                Task {
                    for id in entries.map(\.id) + interrupted.map(\.id) { await client.deleteTransfer(id: id) }
                    await reload()
                }
            }
        } message: {
            Text("Generated Open Share files are deleted too. Playlists already in \(configuration.destination.identity.displayName) are not affected.")
        }
        .alert("Couldn't Export", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var listContent: some View {
        let list = List {
            if !interrupted.isEmpty {
                Section {
                    ForEach(interrupted) { session in
                        interruptedRow(session)
                    }
                } header: {
                    Text("Interrupted")
                } footer: {
                    Text("These transfers stopped when the app was closed. Resuming continues with the songs that weren't transferred yet.")
                }
            }
            if !entries.isEmpty {
                Section("Finished") {
                    ForEach(entries) { entry in
                        entryRow(entry)
                    }
                }
            }
        }
        if #available(iOS 17.0, macOS 14.0, *) {
            // The host app's mini-player floats over the bottom of this list; keep the last rows clear of it.
            list.contentMargins(.bottom, OSMetrics.bottomScrollClearance, for: .scrollContent)
        } else {
            list.safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: OSMetrics.bottomScrollClearance)
            }
        }
    }

    private func reload() async {
        let identity = configuration.destination.identity
        let resumable = await client.resumableTransfers().filter { $0.destination == identity }
        let resumableIDs = Set(resumable.map(\.id))
        interrupted = resumable
        entries = await client.history().filter { !resumableIDs.contains($0.id) }
        isLoading = false
    }

    private func interruptedRow(_ session: OpenShareTransferSession) -> some View {
        Button {
            opened = OpenedTransfer(id: session.id)
        } label: {
            HStack(spacing: OSMetrics.spacingM) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.title2)
                    .foregroundStyle(OSColor.inProgress)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.resolvedPlaylistName ?? "Playlist").font(.body).foregroundStyle(.primary)
                    Text("\(name(session.provider)) · \(session.counts.done) of \(session.counts.total) songs transferred")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text("Resume").font(.subheadline.weight(.semibold))
            }
        }
        .swipeActions {
            Button("Remove", role: .destructive) { remove(session.id) }
        }
    }

    private func entryRow(_ entry: OpenShareHistoryEntry) -> some View {
        Button {
            opened = OpenedTransfer(id: entry.id)
        } label: {
            HStack(spacing: OSMetrics.spacingM) {
                Image(systemName: entry.outcome.symbolName)
                    .font(.title2)
                    .foregroundStyle(entry.outcome.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.playlistName ?? "Playlist").font(.body).foregroundStyle(.primary).lineLimit(1)
                    Text("\(entry.outcome.title) · \(name(entry.sourceProvider)) · \(entry.completedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Text("\(entry.transferredTracks) of \(entry.totalTracks) songs transferred\(entry.failedTracks > 0 ? " · \(entry.failedTracks) failed" : "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityHint("Shows the results, with retry and review")
        .contextMenu {
            if entry.hasDocument, configuration.capabilities.contains(.documentExport) {
                // Flat, not nested: the formats sit directly in the menu under a section
                // header, so exporting is one tap instead of two.
                Section("Export Open Share File") {
                    ForEach(OSExportFormat.allCases) { format in
                        Button(format.title) { export(entry.id, format) }
                    }
                }
                Button("Delete Generated File", role: .destructive) {
                    Task {
                        await client.deleteDocument(forTransfer: entry.id)
                        await reload()
                    }
                }
            }
            Button("Remove from History", role: .destructive) { remove(entry.id) }
        }
        .swipeActions {
            Button("Remove", role: .destructive) { remove(entry.id) }
        }
    }

    private func remove(_ id: String) {
        Task {
            await client.deleteTransfer(id: id)
            await reload()
        }
    }

    private func export(_ id: String, _ format: OSExportFormat) {
        Task {
            do {
                guard let url = await client.documentURL(forTransfer: id) else {
                    throw OpenShareError.storage("The Open Share file for this transfer is no longer stored.")
                }
                exportFile = OSExportDocument(file: try await client.export(try await client.read(url), format: format.format))
                showsExporter = true
            } catch {
                errorMessage = OpenShareError.wrap(error) { .storage($0) }.userMessage
            }
        }
    }
}
#endif
