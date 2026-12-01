#if canImport(SwiftUI)
import OpenShareCore
import PhotosUI
import SwiftUI

public struct OpenShareMergeView: View {
    @StateObject private var model: OSMergeModel
    @State private var photoItem: PhotosPickerItem?
    @State private var artworkError: String?
    @State private var showsAllSongs = false

    private static let collapsedSongCount = 30

    public init(configuration: OpenShareConfiguration) {
        _model = StateObject(wrappedValue: OSMergeModel(configuration: configuration))
    }

    private var accent: Color { model.configuration.accent ?? OSColor.brand }

    public var body: some View {
        content
            .navigationTitle("Open Share Merge")
            .osInlineTitle()
            .tint(accent)
            .environment(\.osBrandAccent, accent)
            .toolbar { toolbar }
            .task { await model.load() }
            .onDisappear { model.cancelWork() }
            .osOnChange(of: photoItem) { item in
                guard let item else { return }
                Task { await loadArtwork(from: item) }
            }
            .osErrorAlert("Couldn't Merge", message: $model.errorMessage)
            .osErrorAlert("Couldn't Use That Image", message: $artworkError)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView("Loading playlists").frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .unavailable(message):
            OSUnavailableView(title: "Merge Isn't Available", systemImage: "arrow.triangle.merge", message: message)
        case .selecting:
            selection
        case .preparing, .saving:
            working
        case .preview:
            if let plan = model.plan { preview(plan) }
        case let .finished(result):
            finished(result)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            switch model.phase {
            case .selecting:
                Button("Preview") { model.preparePreview() }
                    .disabled(!model.canPreview)
            case .preview:
                Button("Save") { model.save() }
                    .disabled(model.isReplanning || model.plan?.entries.isEmpty != false || model.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            case .loading, .unavailable, .preparing, .saving, .finished:
                EmptyView()
            }
        }
    }

    private var selection: some View {
        List {
            Section {
                if model.playlists.isEmpty {
                    Text("There are no playlists in \(model.destinationName) yet. You can still merge playlists from links.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.playlists) { playlist in
                    Button {
                        model.toggle(playlist.id)
                    } label: {
                        OSPlaylistRow(playlist: playlist, isSelected: model.order(of: playlist.id) != nil, order: model.order(of: playlist.id))
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Your Playlists")
            } footer: {
                Text("Playlists are combined in the order you choose them.")
            }

            Section {
                ForEach(model.links) { link in
                    HStack {
                        OSTrackLine(title: link.providerName, subtitle: link.url, symbol: "link")
                        Button {
                            model.removeLink(link.id)
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(OSColor.error)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove link")
                    }
                }
                .onDelete { model.removeLinks(at: $0) }
                HStack {
                    TextField("Paste a playlist link", text: $model.linkText)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        #endif
                        .onSubmit { model.addLink() }
                    Button("Add") { model.addLink() }
                        .buttonStyle(.borderless)
                        .disabled(!model.canAddLink)
                }
                if let problem = model.linkProblem {
                    Text(problem).font(.caption).foregroundStyle(OSColor.error)
                }
            } header: {
                Text("Playlist Links")
            } footer: {
                Text("\(model.client.supportedProvidersDescription) Each linked song is matched in \(model.destinationName) before the preview.")
            }

            Section {
                Button {
                    model.preparePreview()
                } label: {
                    Label("Preview Merge", systemImage: "arrow.triangle.merge")
                }
                .disabled(!model.canPreview)
            } footer: {
                Text(model.sourceCount < 2
                    ? "Choose at least two playlists or links."
                    : "\(model.sourceCount) playlists selected. Nothing is saved until you confirm the preview.")
            }
        }
    }

    private var working: some View {
        VStack(spacing: OSMetrics.spacingL) {
            if let progress = model.progress {
                OSProgressRow(label: progress.detail.map { "\(progress.stage.label): \($0)" } ?? progress.stage.label, completed: progress.completed, total: progress.total)
            } else {
                ProgressView()
            }
            if model.phase == .preparing {
                Button("Cancel") { model.backToSelection() }
                    .osGlassButton()
            }
        }
        .padding(OSMetrics.spacingXL)
        .osReadableWidth()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func preview(_ plan: OpenShareMergePlan) -> some View {
        let sameGroups = plan.duplicateGroups.filter { $0.kind == .sameRecording }
        let variantGroups = plan.duplicateGroups.filter { $0.kind == .versionVariant }
        let unverifiedGroups = plan.duplicateGroups.filter { $0.kind == .unverified }
        let coverTitle = model.artworkData == nil ? "Choose Cover" : "Replace Cover"
        return List {
            Section {
                HStack(spacing: OSMetrics.spacingL) {
                    OSArtworkView(imageData: model.artworkData, url: model.artworkData == nil ? plan.sources.first?.artwork?.url : nil, size: OSMetrics.headerArtwork, symbol: "music.note.list")
                    VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
                        TextField("Playlist name", text: $model.name)
                            .font(.headline)
                        if model.supportsArtwork {
                            HStack(spacing: OSMetrics.spacingM) {
                                PhotosPicker(selection: $photoItem, matching: .images) {
                                    Text(coverTitle)
                                }
                                if model.artworkData != nil {
                                    Button("Remove", role: .destructive) {
                                        model.setArtwork(nil)
                                        photoItem = nil
                                    }
                                }
                            }
                            .font(.subheadline)
                            .buttonStyle(.borderless)
                        }
                    }
                }
            } header: {
                Text("New Playlist")
            } footer: {
                Text(summary(plan))
            }

            if !plan.notes.isEmpty {
                Section {
                    ForEach(plan.notes, id: \.self) { note in
                        Label(note, systemImage: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                            .font(.subheadline)
                    }
                }
            }

            Section {
                Picker("Order", selection: Binding(get: { model.ordering }, set: { model.setOrdering($0) })) {
                    ForEach(OpenShareMergeOrdering.allCases, id: \.self) { ordering in
                        Text(ordering.title).tag(ordering)
                    }
                }
                Toggle("Remove Songs Found in Several Playlists", isOn: Binding(get: { model.removesAcross }, set: { model.setRemovesAcross($0) }))
                Toggle("Remove Repeats Within a Playlist", isOn: Binding(get: { model.removesWithin }, set: { model.setRemovesWithin($0) }))
            } footer: {
                Text("A song counts as a duplicate only when its title, artist, version and duration or recording code all agree. Songs repeated on purpose inside one playlist are kept unless you turn the second switch on.")
            }

            if !sameGroups.isEmpty {
                Section {
                    ForEach(sameGroups) { group in
                        groupRow(group, plan: plan, onLabel: "Keep one copy")
                    }
                } header: {
                    Text("Duplicates")
                }
            }

            if !variantGroups.isEmpty {
                Section {
                    ForEach(variantGroups) { group in
                        groupRow(group, plan: plan, onLabel: "Treat as the same song")
                    }
                } header: {
                    Text("Different Versions")
                } footer: {
                    Text("Live, remix, instrumental, acoustic and clean or explicit versions are different recordings. They are all kept unless you choose otherwise.")
                }
            }

            if !unverifiedGroups.isEmpty {
                Section {
                    ForEach(unverifiedGroups) { group in
                        groupRow(group, plan: plan, onLabel: "Treat as the same song")
                    }
                } header: {
                    Text("Possibly the Same Song")
                } footer: {
                    Text("These share a title and artist, but the recording couldn't be verified, so both are kept.")
                }
            }

            if !plan.unmatched.isEmpty {
                Section {
                    ForEach(plan.unmatched) { entry in
                        OSTrackLine(
                            title: entry.track.title,
                            subtitle: [entry.track.artistText, entry.sourceTitle, entry.failure?.message ?? ""].filter { !$0.isEmpty }.joined(separator: " · "),
                            symbol: "exclamationmark.circle.fill", tint: OSColor.error
                        )
                    }
                } header: {
                    Text("Not Found in \(model.destinationName)")
                } footer: {
                    Text("These songs from linked playlists have no verified match and are left out. No other version is substituted.")
                }
            }

            Section {
                ForEach(showsAllSongs ? plan.entries : Array(plan.entries.prefix(Self.collapsedSongCount))) { entry in
                    OSTrackLine(
                        title: entry.catalogTrack?.title ?? entry.track.title,
                        subtitle: [entry.catalogTrack?.artistText ?? entry.track.artistText, entry.sourceTitle].filter { !$0.isEmpty }.joined(separator: " · "),
                        artworkURL: entry.catalogTrack?.artworkURL ?? entry.track.artwork?.url
                    )
                }
                if plan.entries.count > Self.collapsedSongCount {
                    Button(showsAllSongs ? "Show Fewer" : "Show All \(plan.entries.count) Songs") { showsAllSongs.toggle() }
                }
            } header: {
                Text("Songs")
            }

            Section {
                Button {
                    model.save()
                } label: {
                    Label("Save as New Playlist", systemImage: "plus.rectangle.on.rectangle")
                }
                .disabled(model.isReplanning || plan.entries.isEmpty || model.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Change Playlists") { model.backToSelection() }
            } footer: {
                Text("The playlists you merged are not changed.")
            }
        }
    }

    private func summary(_ plan: OpenShareMergePlan) -> String {
        var parts = [plan.entries.count == 1 ? "1 song" : "\(plan.entries.count) songs", "from \(plan.sources.count) playlists"]
        if !plan.removed.isEmpty { parts.append(plan.removed.count == 1 ? "1 duplicate removed" : "\(plan.removed.count) duplicates removed") }
        if !plan.unmatched.isEmpty { parts.append("\(plan.unmatched.count) not found") }
        return parts.joined(separator: ", ")
    }

    private func groupRow(_ group: OpenShareMergeDuplicateGroup, plan: OpenShareMergePlan, onLabel: String) -> some View {
        let members = group.entryIDs.compactMap { plan.entry($0) }
        return VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            ForEach(members) { entry in
                HStack(alignment: .firstTextBaseline, spacing: OSMetrics.spacingS) {
                    Image(systemName: group.removedEntryIDs.contains(entry.id) ? "minus.circle" : "checkmark.circle")
                        .foregroundStyle(group.removedEntryIDs.contains(entry.id) ? Color.secondary : OSColor.done)
                        .accessibilityLabel(group.removedEntryIDs.contains(entry.id) ? "Left out" : "Kept")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.track.title).font(.subheadline)
                        Text(memberDetail(entry))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if !group.reasons.isEmpty {
                Text(group.reasons.prefix(4).joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if group.kind != .sameRecording || group.spansPlaylists || model.removesWithin {
                Toggle(onLabel, isOn: Binding(get: { group.isCollapsed }, set: { model.setCollapsed($0, group: group) }))
                    .font(.subheadline)
                    .disabled(group.kind == .sameRecording && !group.isCollapsed && !canCollapse(group))
            }
        }
        .padding(.vertical, OSMetrics.spacingXS)
    }

    private func canCollapse(_ group: OpenShareMergeDuplicateGroup) -> Bool {
        (group.spansPlaylists && model.removesAcross) || model.removesWithin
    }

    private func memberDetail(_ entry: OpenShareMergeEntry) -> String {
        var parts = [entry.track.artistText, entry.sourceTitle]
        let version = OpenShareTrackNormalizer.version(of: entry.track.title, isExplicit: entry.track.isExplicit).names
        if !version.isEmpty { parts.append(version.joined(separator: ", ")) }
        if let duration = entry.track.durationMs, duration > 0 {
            parts.append(Duration.milliseconds(duration).formatted(.time(pattern: .minuteSecond)))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func finished(_ result: OpenShareMergeResult) -> some View {
        VStack(spacing: OSMetrics.spacingL) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(OSColor.done)
                .accessibilityHidden(true)
            Text("Playlist Saved").font(.title2.bold())
            Text(finishedDetail(result))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let open = model.configuration.onOpenPlaylist {
                Button("Open Playlist") { open(result.playlistID) }
                    .osGlassButton(prominent: true)
            }
            Button("Merge More Playlists") { model.startOver() }
                .osGlassButton()
        }
        .padding(OSMetrics.spacingXL)
        .osReadableWidth()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func finishedDetail(_ result: OpenShareMergeResult) -> String {
        var text = "“\(result.playlistName)” was added to \(model.destinationName) with \(result.addedTrackCount == 1 ? "1 song" : "\(result.addedTrackCount) songs")."
        if result.unmatchedTrackCount > 0 {
            text += result.unmatchedTrackCount == 1 ? " 1 song had no verified match and was left out." : " \(result.unmatchedTrackCount) songs had no verified match and were left out."
        }
        return text
    }

    private func loadArtwork(from item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            artworkError = "The photo couldn't be loaded."
            return
        }
        guard Int64(data.count) <= OpenShareLimits.maxCustomArtworkBytes else {
            artworkError = "That photo is too large to use as a cover."
            return
        }
        let cover = await Task.detached(priority: .userInitiated) { OSImageProcessing.playlistCover(from: data) }.value
        guard let cover else {
            artworkError = "That file isn't an image Open Share can use."
            return
        }
        model.setArtwork(cover)
    }
}
#endif
