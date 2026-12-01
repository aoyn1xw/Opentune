#if canImport(SwiftUI)
import OpenShareCore
import SwiftUI

struct OSSyncPreviewSheet: View {
    @ObservedObject var model: OSSyncModel
    let preview: OpenShareSyncPreview

    @Environment(\.dismiss) private var dismiss
    @State private var resolutions: [String: OpenShareSyncPlan.Resolution] = [:]
    @State private var skippedMetadata: Set<OpenShareSyncPlan.MetadataField> = []
    @State private var didSeed = false

    private var plan: OpenShareSyncPlan { preview.plan }
    private var unresolved: Int { plan.conflicts.filter { resolutions[$0.id] == nil }.count }
    private var isApplying: Bool { model.activity[preview.link.id] != nil }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: OSMetrics.spacingXS) {
                        Text(preview.link.playlistName).font(.headline)
                        Text("\(model.providerName(preview.link.provider)) · \(plan.sourceTrackCount) songs in the source, \(plan.localTrackCount) here")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    if let progress = model.activity[preview.link.id] {
                        OSProgressRow(label: progress.stage.label, completed: progress.completed, total: progress.total)
                    }
                } footer: {
                    Text("Nothing changes until you choose Apply. If anything fails, the playlist is left as it is.")
                }

                if let reason = plan.incompleteReason {
                    Section {
                        Label(reason, systemImage: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                            .font(.subheadline)
                    } footer: {
                        Text("Because the whole source couldn't be read, removed and reordered songs aren't detected this time. Only new songs are shown.")
                    }
                }

                if !plan.conflicts.isEmpty {
                    Section {
                        ForEach(plan.conflicts) { conflict in
                            conflictRow(conflict)
                        }
                    } header: {
                        Text("Your Changes vs. the Source")
                    } footer: {
                        Text(unresolved == 0
                            ? "Each choice applies only to that item."
                            : (unresolved == 1 ? "1 choice is still needed." : "\(unresolved) choices are still needed."))
                    }
                }

                if !plan.additions.isEmpty {
                    Section("Added in the Source") {
                        ForEach(plan.additions) { addition in
                            OSTrackLine(
                                title: addition.track.title,
                                subtitle: addition.isRetry ? "\(addition.track.artistText) · wasn't matched before, will be tried again" : addition.track.artistText,
                                symbol: "plus.circle.fill", tint: OSColor.done
                            )
                        }
                    }
                }

                if !plan.removals.isEmpty {
                    Section {
                        ForEach(plan.removals) { removal in
                            OSTrackLine(title: removal.track.title, subtitle: removal.track.artist, symbol: "minus.circle.fill", tint: OSColor.error)
                        }
                    } header: {
                        Text("Removed from the Source")
                    } footer: {
                        Text("These songs will be removed from the playlist. They stay in your library.")
                    }
                }

                if !plan.moves.isEmpty, !sourceOrderIsKept {
                    Section("Moved in the Source") {
                        ForEach(plan.moves) { move in
                            OSTrackLine(
                                title: move.title, subtitle: "\(move.artist.isEmpty ? "" : "\(move.artist) · ")position \(move.fromIndex + 1) → \(move.toIndex + 1)",
                                symbol: "arrow.up.arrow.down.circle.fill", tint: OSColor.inProgress
                            )
                        }
                    }
                }

                if !plan.metadata.isEmpty {
                    Section("Playlist Details") {
                        ForEach(plan.metadata) { change in
                            Toggle(isOn: Binding(
                                get: { !skippedMetadata.contains(change.field) },
                                set: { if $0 { skippedMetadata.remove(change.field) } else { skippedMetadata.insert(change.field) } }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Update \(change.field.title)")
                                    Text(metadataDetail(change))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(3)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Review Changes")
            .osInlineTitle()
            .interactiveDismissDisabled(isApplying)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isApplying)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        Task {
                            let decisions = OpenShareSyncDecisions(mode: .full, resolutions: resolutions, skippedMetadata: skippedMetadata)
                            if await model.apply(preview, decisions: decisions) { dismiss() }
                        }
                    }
                    .disabled(unresolved > 0 || isApplying)
                }
            }
            .osErrorAlert("Couldn't Sync", message: $model.errorMessage)
            .onAppear {
                guard !didSeed else { return }
                didSeed = true
                for conflict in plan.conflicts {
                    if let suggested = conflict.suggested { resolutions[conflict.id] = suggested }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
    }

    private var sourceOrderIsKept: Bool {
        plan.conflicts.contains { $0.kind == .reorderedLocally } && resolutions["order"] != .takeSource
    }

    private func metadataDetail(_ change: OpenShareSyncPlan.MetadataChange) -> String {
        switch change.field {
        case .artwork: return "The source playlist has a new cover."
        case .name, .description:
            let old = change.oldValue ?? "None"
            let new = change.newValue ?? "None"
            return "“\(old)” → “\(new)”"
        }
    }

    private func conflictRow(_ conflict: OpenShareSyncPlan.Conflict) -> some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            Text(conflict.title).font(.body.weight(.semibold))
            Text(conflict.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker(conflict.title, selection: Binding(
                get: { resolutions[conflict.id] },
                set: { resolutions[conflict.id] = $0 }
            )) {
                Text(conflict.keepLocalLabel).tag(OpenShareSyncPlan.Resolution?.some(.keepLocal))
                Text(conflict.takeSourceLabel).tag(OpenShareSyncPlan.Resolution?.some(.takeSource))
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Resolution for \(conflict.title)")
        }
        .padding(.vertical, OSMetrics.spacingXS)
    }
}

struct OSSyncLinkDetailSheet: View {
    @ObservedObject var model: OSSyncModel
    let linkID: String

    @Environment(\.dismiss) private var dismiss
    @State private var entries: [OpenShareSyncHistoryEntry] = []
    @State private var confirmsUnlink = false

    var body: some View {
        NavigationStack {
            Group {
                if let link = model.link(linkID) {
                    form(link)
                } else {
                    OSUnavailableView(title: "Link Removed", systemImage: "link.badge.minus", message: "This playlist is no longer linked to a source.")
                }
            }
            .navigationTitle("Sync Details")
            .osInlineTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: model.links) { entries = await model.history(linkID: linkID) }
            .osErrorAlert("Couldn't Sync", message: $model.errorMessage)
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
    }

    private func form(_ link: OpenShareSyncLink) -> some View {
        let status = OSSyncStatus(link: link, progress: model.activity[link.id], hasPreview: model.pendingPreviews[link.id] != nil)
        return Form {
            Section {
                LabeledContent("Playlist", value: link.playlistName)
                LabeledContent("Source", value: model.providerName(link.provider))
                if let url = link.sourceURL {
                    Link(destination: url) {
                        Label("Open Source Playlist", systemImage: "arrow.up.right.square")
                    }
                }
                Label(status.text, systemImage: status.symbol)
                    .foregroundStyle(status.color)
                    .font(.subheadline)
                if let progress = model.activity[link.id] {
                    OSProgressRow(label: progress.stage.label, completed: progress.completed, total: progress.total)
                }
            } footer: {
                if !link.snapshot.isComplete {
                    Text("The whole source playlist couldn't be read last time, so removed and reordered songs may not be detected yet.")
                }
            }

            Section {
                Button {
                    dismiss()
                    model.review(link.id)
                } label: {
                    Label(status.needsReview ? "Review Changes" : "Check for Changes", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(model.activity[link.id] != nil || model.isApplying)
                if link.failedTrackCount > 0 {
                    Button {
                        model.retryFailed(link.id)
                    } label: {
                        Label("Retry Songs That Weren't Matched", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.activity[link.id] != nil || model.isApplying)
                }
            } footer: {
                Text("Changes that remove, reorder or rename are always shown for review before they are applied.")
            }

            Section {
                Picker("When Your Changes Differ", selection: Binding(get: { link.policy }, set: { model.setPolicy($0, for: link.id) })) {
                    ForEach(OpenShareSyncPolicy.allCases, id: \.self) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                Toggle("Include in Background Sync", isOn: Binding(
                    get: { link.includedInBackgroundSync }, set: { model.setIncludedInBackground($0, for: link.id) }
                ))
            } footer: {
                Text(link.policy.explanation + (model.backgroundSyncEnabled ? "" : " Background sync is turned off for Open Share."))
            }

            if link.failedTrackCount > 0 {
                Section("Not Matched") {
                    ForEach(link.snapshot.failedTracks) { track in
                        OSTrackLine(
                            title: track.title, subtitle: [track.artist, track.failure?.message ?? ""].filter { !$0.isEmpty }.joined(separator: " · "),
                            symbol: "exclamationmark.circle.fill", tint: OSColor.error
                        )
                    }
                }
            }

            if !entries.isEmpty {
                Section("History") {
                    ForEach(entries.prefix(20)) { entry in
                        OSSyncHistoryRow(entry: entry, showsPlaylist: false)
                    }
                }
            }

            Section {
                Button("Unlink Playlist", role: .destructive) { confirmsUnlink = true }
            } footer: {
                Text("Unlinking keeps the playlist and its songs. It just stops following the source.")
            }
        }
        .confirmationDialog("Stop syncing “\(link.playlistName)”?", isPresented: $confirmsUnlink, titleVisibility: .visible) {
            Button("Unlink Playlist", role: .destructive) {
                model.unlink(link.id)
                dismiss()
            }
        }
    }
}

struct OSSyncHistoryRow: View {
    let entry: OpenShareSyncHistoryEntry
    var showsPlaylist = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(showsPlaylist ? entry.playlistName : entry.outcome.title)
                    .font(.body)
                    .lineLimit(1)
                Spacer(minLength: OSMetrics.spacingS)
                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(entry.outcome.isFailure ? OSColor.error : Color.secondary)
                .lineLimit(4)
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts: [String] = []
        if showsPlaylist { parts.append(entry.outcome.title) }
        switch entry.trigger {
        case .manual: break
        case .background: parts.append("Background")
        case .retry: parts.append("Retry")
        }
        if !entry.changes.isEmpty || entry.changes.failed > 0 { parts.append(entry.changes.text) }
        if let message = entry.message, !message.isEmpty { parts.append(message) }
        return parts.joined(separator: " · ")
    }
}

struct OSSyncHistorySheet: View {
    @ObservedObject var model: OSSyncModel
    let linkID: String?

    @Environment(\.dismiss) private var dismiss
    @State private var entries: [OpenShareSyncHistoryEntry] = []
    @State private var isLoading = true
    @State private var confirmsClear = false

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading sync history").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if entries.isEmpty {
                    OSUnavailableView(
                        title: "No Sync History", systemImage: "clock.arrow.circlepath",
                        message: "Each time a linked playlist is synced, the result is recorded here."
                    )
                } else {
                    List(entries) { entry in
                        OSSyncHistoryRow(entry: entry)
                    }
                }
            }
            .navigationTitle("Sync History")
            .osInlineTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                if !entries.isEmpty, linkID == nil {
                    ToolbarItem(placement: .destructiveAction) {
                        Button("Clear", role: .destructive) { confirmsClear = true }
                    }
                }
            }
            .confirmationDialog("Clear sync history?", isPresented: $confirmsClear, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) {
                    Task {
                        await model.clearHistory()
                        entries = []
                    }
                }
            } message: {
                Text("Linked playlists and their songs aren't affected.")
            }
            .task {
                entries = await model.history(linkID: linkID)
                isLoading = false
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 480)
        #endif
    }
}

struct OSSyncAddLinkSheet: View {
    @ObservedObject var model: OSSyncModel

    @Environment(\.dismiss) private var dismiss
    @State private var playlists: [OpenShareLibraryPlaylist] = []
    @State private var isLoading = true
    @State private var playlistID: String?
    @State private var urlText = ""
    @State private var policy = OpenShareSyncPolicy.ask
    @State private var isLinking = false

    private var detectionMessage: String? {
        switch model.client.detect(urlText) {
        case .empty, .playlist, .shortLink: return nil
        case let .invalid(error): return error.userMessage
        }
    }

    private var canLink: Bool {
        guard playlistID != nil, !isLinking else { return false }
        switch model.client.detect(urlText) {
        case .playlist, .shortLink: return true
        case .empty, .invalid: return false
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if isLoading {
                        ProgressView()
                    } else if playlists.isEmpty {
                        Text("Every playlist in \(model.destinationName) is already linked, or there are none yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Playlist", selection: $playlistID) {
                            Text("Choose").tag(String?.none)
                            ForEach(playlists) { playlist in
                                Text(playlist.name).tag(String?.some(playlist.id))
                            }
                        }
                    }
                } header: {
                    Text("Your Playlist")
                }

                Section {
                    TextField("Playlist link", text: $urlText)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        #endif
                    if let detectionMessage {
                        Text(detectionMessage).font(.caption).foregroundStyle(OSColor.error)
                    }
                } header: {
                    Text("Source")
                } footer: {
                    Text("\(model.client.supportedProvidersDescription) The playlist must be public.")
                }

                Section {
                    Picker("When Your Changes Differ", selection: $policy) {
                        ForEach(OpenShareSyncPolicy.allCases, id: \.self) { policy in
                            Text(policy.title).tag(policy)
                        }
                    }
                } footer: {
                    Text("\(policy.explanation) Linking doesn't change the playlist: songs already in it are matched to the source, and the songs only you have are kept.")
                }
            }
            .navigationTitle("Link a Playlist")
            .osInlineTitle()
            .interactiveDismissDisabled(isLinking)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isLinking)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isLinking {
                        ProgressView().accessibilityLabel("Linking")
                    } else {
                        Button("Link") {
                            guard let playlistID else { return }
                            isLinking = true
                            Task {
                                let linked = await model.createLink(url: urlText, playlistID: playlistID, policy: policy)
                                isLinking = false
                                if linked { dismiss() }
                            }
                        }
                        .disabled(!canLink)
                    }
                }
            }
            .task {
                playlists = await model.linkablePlaylists()
                isLoading = false
            }
            .osErrorAlert("Couldn't Link", message: $model.errorMessage)
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 420)
        #endif
    }
}
#endif
