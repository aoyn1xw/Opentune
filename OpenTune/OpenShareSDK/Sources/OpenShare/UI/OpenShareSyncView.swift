#if canImport(SwiftUI)
import OpenShareCore
import SwiftUI

public struct OpenShareSyncView: View {
    @StateObject private var model: OSSyncModel
    @State private var unlinking: OpenShareSyncLink?

    public init(configuration: OpenShareConfiguration) {
        _model = StateObject(wrappedValue: OSSyncModel(configuration: configuration))
    }

    private var accent: Color { model.configuration.accent ?? OSColor.brand }

    public var body: some View {
        content
            .navigationTitle("Open Share Sync")
            .osInlineTitle()
            .tint(accent)
            .environment(\.osBrandAccent, accent)
            .toolbar { toolbar }
            .task { await model.load() }
            .onDisappear { model.cancelAll() }
            .sheet(item: $model.sheet, onDismiss: { Task { await model.reload() } }) { sheet in
                Group {
                    switch sheet {
                    case let .preview(preview): OSSyncPreviewSheet(model: model, preview: preview)
                    case let .detail(id): OSSyncLinkDetailSheet(model: model, linkID: id)
                    case let .history(id): OSSyncHistorySheet(model: model, linkID: id)
                    case .addLink: OSSyncAddLinkSheet(model: model)
                    }
                }
                .tint(accent)
                .environment(\.osBrandAccent, accent)
            }
            .confirmationDialog(
                "Stop syncing “\(unlinking?.playlistName ?? "")”?", isPresented: Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } }),
                titleVisibility: .visible
            ) {
                Button("Unlink Playlist", role: .destructive) {
                    if let id = unlinking?.id { model.unlink(id) }
                    unlinking = nil
                }
            } message: {
                Text("The playlist stays in \(model.destinationName) with all of its songs. Only the link to its source is removed.")
            }
            .osErrorAlert("Couldn't Sync", message: model.sheet == nil ? $model.errorMessage : .constant(nil))
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView("Loading linked playlists")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .unavailable(message):
            OSUnavailableView(title: "Sync Isn't Available", systemImage: "arrow.triangle.2.circlepath", message: message)
        case .ready:
            if model.links.isEmpty {
                OSUnavailableView(
                    title: "No Linked Playlists", systemImage: "arrow.triangle.2.circlepath",
                    message: "Playlists you transfer from a link are listed here so they can follow their source. You can also link a playlist you already have."
                ) {
                    Button("Link a Playlist") { model.sheet = .addLink }
                        .osGlassButton(prominent: true)
                }
            } else {
                list
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button {
                    model.syncAll()
                } label: {
                    Label("Sync All", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(model.links.isEmpty || model.isBusy)
                Button {
                    model.sheet = .addLink
                } label: {
                    Label("Link a Playlist", systemImage: "link.badge.plus")
                }
                Button {
                    model.sheet = .history(nil)
                } label: {
                    Label("Sync History", systemImage: "clock.arrow.circlepath")
                }
                .disabled(model.links.isEmpty)
            } label: {
                Label("Sync Options", systemImage: "ellipsis.circle")
            }
            .disabled(model.phase != .ready)
        }
    }

    private var list: some View {
        List {
            Section {
                Toggle("Sync in Background", isOn: Binding(get: { model.backgroundSyncEnabled }, set: { model.setBackgroundSync($0) }))
            } footer: {
                Text("When the system allows it, Open Share checks the sources of your linked playlists. New songs are added on their own unless a playlist is set to Always Ask; removed or reordered songs and renamed playlists always wait for your review.")
            }

            Section {
                ForEach(model.links) { link in
                    row(link)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                unlinking = link
                            } label: {
                                Label("Unlink", systemImage: "link.badge.minus")
                            }
                        }
                }
            } header: {
                Text("Linked Playlists")
            } footer: {
                if let notice = model.notice {
                    Text(notice)
                } else {
                    Text("Open Share reads only what each service shows publicly. Private or removed playlists can't be synced.")
                }
            }
        }
    }

    private func row(_ link: OpenShareSyncLink) -> some View {
        let status = OSSyncStatus(link: link, progress: model.activity[link.id], hasPreview: model.pendingPreviews[link.id] != nil)
        return HStack(spacing: OSMetrics.spacingM) {
            Button {
                model.sheet = .detail(link.id)
            } label: {
                HStack(spacing: OSMetrics.spacingM) {
                    Image(systemName: status.symbol)
                        .font(.title3)
                        .foregroundStyle(status.color)
                        .frame(width: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(link.playlistName.isEmpty ? "Playlist" : link.playlistName)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text("\(model.providerName(link.provider)) · \(status.text)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows sync details")

            if model.activity[link.id] != nil {
                ProgressView()
                    .accessibilityLabel("Syncing")
            } else if status.needsReview {
                Button("Review") { model.review(link.id) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isApplying)
            } else {
                Button {
                    model.sync(link.id)
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Sync \(link.playlistName) now")
                .disabled(model.isSyncingAll || model.isApplying)
            }
        }
    }
}

struct OSSyncStatus {
    var text: String
    var symbol: String
    var color: Color
    var needsReview: Bool

    init(link: OpenShareSyncLink, progress: OpenShareSyncProgress?, hasPreview: Bool) {
        needsReview = false
        if let progress {
            if let total = progress.total, total > 0, progress.stage == .matching {
                text = "\(progress.stage.label) (\(progress.completed) of \(total))"
            } else {
                text = progress.stage.label
            }
            symbol = "arrow.triangle.2.circlepath"
            color = OSColor.inProgress
            return
        }
        if hasPreview || link.pendingReview != nil {
            text = link.pendingReview.map { "Changes to review: \($0.text)" } ?? "Changes to review"
            symbol = "exclamationmark.circle.fill"
            color = .orange
            needsReview = true
            return
        }
        let checked = (link.lastCheckedAt ?? link.lastSyncedAt).map { $0.formatted(.relative(presentation: .named)) }
        switch link.lastOutcome {
        case nil:
            text = link.lastSyncedAt.map { "Transferred \($0.formatted(.relative(presentation: .named)))" } ?? "Not synced yet"
            symbol = "link.circle.fill"
            color = .secondary
        case .upToDate?, .applied?:
            text = checked.map { "Up to date · checked \($0)" } ?? "Up to date"
            symbol = "checkmark.circle.fill"
            color = OSColor.done
        case .appliedWithFailures?:
            text = link.lastMessage ?? "Synced with issues"
            symbol = "exclamationmark.triangle.fill"
            color = .orange
        case .pendingReview?:
            text = "Changes to review"
            symbol = "exclamationmark.circle.fill"
            color = .orange
            needsReview = true
        case .inaccessible?:
            text = link.lastMessage ?? "The source playlist can't be read"
            symbol = "lock.slash.fill"
            color = OSColor.error
        case .rateLimited?:
            text = link.lastMessage ?? "The service is limiting requests"
            symbol = "hourglass"
            color = .orange
        case .offline?:
            text = link.lastMessage ?? "Offline"
            symbol = "wifi.slash"
            color = .orange
        case .destinationMissing?:
            text = link.lastMessage ?? "The playlist is no longer in your library"
            symbol = "questionmark.folder.fill"
            color = OSColor.error
        case .failed?:
            text = link.lastMessage ?? "The last sync failed"
            symbol = "xmark.octagon.fill"
            color = OSColor.error
        case .cancelled?:
            text = "The last sync was cancelled"
            symbol = "slash.circle.fill"
            color = .secondary
        }
        if link.failedTrackCount > 0, link.lastOutcome?.isFailure != true, !needsReview {
            text += link.failedTrackCount == 1 ? " · 1 song not matched" : " · \(link.failedTrackCount) songs not matched"
        }
    }
}

public struct OpenShareSyncSheet: View {
    private let configuration: OpenShareConfiguration
    @Environment(\.dismiss) private var dismiss

    public init(configuration: OpenShareConfiguration) {
        self.configuration = configuration
    }

    public var body: some View {
        NavigationStack {
            OpenShareSyncView(configuration: configuration)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

public struct OpenShareExportSheet: View {
    private let configuration: OpenShareConfiguration
    private let preselected: Set<String>
    @Environment(\.dismiss) private var dismiss

    public init(configuration: OpenShareConfiguration, preselectedPlaylistIDs: Set<String> = []) {
        self.configuration = configuration
        preselected = preselectedPlaylistIDs
    }

    public var body: some View {
        NavigationStack {
            OpenShareExportView(configuration: configuration, preselectedPlaylistIDs: preselected)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

public struct OpenShareMergeSheet: View {
    private let configuration: OpenShareConfiguration
    @Environment(\.dismiss) private var dismiss

    public init(configuration: OpenShareConfiguration) {
        self.configuration = configuration
    }

    public var body: some View {
        NavigationStack {
            OpenShareMergeView(configuration: configuration)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}
#endif
