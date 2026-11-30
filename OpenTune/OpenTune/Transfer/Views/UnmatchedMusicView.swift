import OpenTuneCore
import SwiftUI

/** "Unmatched Music": every source track a transfer couldn't import, kept until resolved or removed. */
struct UnmatchedMusicView: View {
    @EnvironmentObject private var transfer: MusicTransferService
    /** Only this session's items (from a transfer report). */
    var sessionFilter: String?
    /** Starts "Retry All" as soon as the view appears (the report's Retry Failures). */
    var retryAllOnAppear = false

    @State private var searchText = ""
    @State private var resolving: UnmatchedTrack?
    @State private var selection: Set<String> = []
    @State private var isSelecting = false
    @State private var exportDocument: TransferExportDocument?
    @State private var showExporter = false
    @State private var confirmRemoveSelected = false
    @State private var retryProgress: (done: Int, total: Int)?
    @State private var retryTask: Task<Void, Never>?
    /** Fresh candidates from retries that still need a choice, by item id. */
    @State private var retryResults: [String: TrackMatchResult] = [:]
    @State private var statusMessage: String?
    @State private var didAutoRetry = false

    private var items: [UnmatchedTrack] {
        transfer.unmatched.filter { item in
            (sessionFilter == nil || item.sessionID == sessionFilter)
                && (searchText.isEmpty
                    || item.sourceTrack.title.localizedCaseInsensitiveContains(searchText)
                    || item.sourceTrack.artistLine.localizedCaseInsensitiveContains(searchText)
                    || item.sourcePlaylistName.localizedCaseInsensitiveContains(searchText))
        }
    }

    private var groups: [(key: String, name: String, items: [UnmatchedTrack])] {
        var order: [String] = []
        var byKey: [String: [UnmatchedTrack]] = [:]
        var names: [String: String] = [:]
        for item in items {
            let key = item.sessionID + "|" + item.sourcePlaylistID
            if byKey[key] == nil { order.append(key) }
            byKey[key, default: []].append(item)
            names[key] = item.sourcePlaylistName
        }
        return order.map { key in
            (key, names[key] ?? "", (byKey[key] ?? []).sorted { $0.sourceTrack.position < $1.sourceTrack.position })
        }
    }

    var body: some View {
        List {
            if let retryProgress {
                Section {
                    ProgressView(value: Double(retryProgress.done), total: Double(max(retryProgress.total, 1))) {
                        Text("Retrying \(retryProgress.done) of \(retryProgress.total)")
                    }
                    Button("Stop", role: .cancel) { retryTask?.cancel() }
                }
            }
            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
            }
            if items.isEmpty {
                EmptyState(
                    systemImage: "checkmark.circle",
                    title: String(localized: "No unmatched music"),
                    message: String(localized: "Songs a transfer couldn't find in OpenTune's catalog appear here, so you can find them later.")
                )
                .listRowBackground(Color.clear)
            }
            ForEach(groups, id: \.key) { group in
                Section(group.name) {
                    ForEach(group.items) { item in
                        row(item)
                    }
                }
            }
        }
        .navigationTitle("Unmatched Music")
        .searchable(text: $searchText, prompt: "Search unmatched songs")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !items.isEmpty {
                    Button(isSelecting ? "Done" : "Select") {
                        isSelecting.toggle()
                        if !isSelecting { selection.removeAll() }
                    }
                    Menu {
                        Button {
                            retryAll()
                        } label: {
                            Label("Retry Matching for All", systemImage: "arrow.clockwise")
                        }
                        .disabled(retryProgress != nil)
                        Button {
                            export(ids: isSelecting && !selection.isEmpty ? selection : Set(items.map(\.id)))
                        } label: {
                            Label(isSelecting && !selection.isEmpty ? "Export Selected as CSV" : "Export as CSV", systemImage: "square.and.arrow.up")
                        }
                        if isSelecting, !selection.isEmpty {
                            Button(role: .destructive) {
                                confirmRemoveSelected = true
                            } label: {
                                Label("Remove Selected", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .accessibilityLabel("Unmatched Music options")
                    }
                }
            }
        }
        .sheet(item: $resolving) { item in
            NavigationStack {
                UnmatchedResolveSheet(item: item, initialResult: retryResults[item.id]) {
                    retryResults[item.id] = nil
                }
            }
            .environmentObject(transfer)
        }
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: .commaSeparatedText,
            defaultFilename: "OpenTune-Unmatched-Music"
        ) { result in
            if case .success = result { Haptics.notification(.success) }
            exportDocument = nil
        }
        .confirmationDialog("Remove \(selection.count) songs from Unmatched Music?", isPresented: $confirmRemoveSelected, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                let ids = selection
                Task {
                    do {
                        try await transfer.removeUnmatched(ids: ids)
                        selection.removeAll()
                        isSelecting = false
                    } catch {
                        statusMessage = error.transferMessage
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .onAppear {
            if retryAllOnAppear, !didAutoRetry {
                didAutoRetry = true
                retryAll()
            }
        }
        .onDisappear { retryTask?.cancel() }
    }

    private func row(_ item: UnmatchedTrack) -> some View {
        Button {
            if isSelecting {
                if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
            } else {
                resolving = item
            }
        } label: {
            HStack(alignment: .top, spacing: AppSpacing.sm) {
                if isSelecting {
                    Image(systemName: selection.contains(item.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selection.contains(item.id) ? AppTheme.accent : AppTheme.subtle)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                    SourceTrackSummary(track: item.sourceTrack)
                    HStack(spacing: AppSpacing.xs) {
                        ClassificationLabel(classification: item.reason)
                        Text(item.providerID.displayName)
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                    }
                    if let result = retryResults[item.id], !result.candidates.isEmpty {
                        Text("\(result.candidates.count) new suggestions — tap to choose")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelecting && selection.contains(item.id) ? .isSelected : [])
        .swipeActions {
            Button(role: .destructive) {
                Task {
                    do { try await transfer.removeUnmatched(ids: [item.id]) } catch { statusMessage = error.transferMessage }
                }
            } label: {
                Label("Remove", systemImage: "trash")
            }
        }
    }

    private func export(ids: Set<String>) {
        Task {
            let data = await transfer.exportUnmatchedCSV(ids: ids)
            exportDocument = TransferExportDocument(data: data)
            showExporter = true
        }
    }

    /** Re-matches every listed item; strong matches go straight back to their playlists, the rest wait for a choice. */
    private func retryAll() {
        let targets = items
        guard !targets.isEmpty else { return }
        retryProgress = (0, targets.count)
        statusMessage = nil
        retryTask = Task {
            var restored = 0
            var suggestions = 0
            var failed = 0
            for (index, item) in targets.enumerated() {
                if Task.isCancelled { break }
                do {
                    let result = try await transfer.rematch(item)
                    if result.classification.isAutoAccepted, let song = result.chosen ?? result.candidates.first?.song,
                       item.destinationPlaylistID != nil,
                       try await transfer.resolveUnmatched(item, with: song, fallbackPlaylistID: nil) != nil {
                        restored += 1
                    } else if !result.candidates.isEmpty {
                        retryResults[item.id] = result
                        suggestions += 1
                    }
                } catch {
                    if Task.isCancelled { break }
                    failed += 1
                }
                retryProgress = (index + 1, targets.count)
            }
            retryProgress = nil
            statusMessage = String(localized: "Restored \(restored) songs to their playlists. \(suggestions) have new suggestions to choose from. \(failed) couldn't be retried.")
        }
    }
}

/** Find an alternative for one unmatched track and put it back where it belonged. */
struct UnmatchedResolveSheet: View {
    @EnvironmentObject private var transfer: MusicTransferService
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    let item: UnmatchedTrack
    var initialResult: TrackMatchResult?
    var onResolved: () -> Void

    @State private var query = ""
    @State private var candidates: [MatchCandidate] = []
    @State private var working = false
    @State private var errorMessage: String?
    @State private var fallbackPlaylistID: String?
    @State private var confirmRemove = false

    private var destination: LocalPlaylist? {
        item.destinationPlaylistID.flatMap { library.playlist($0) }
    }

    var body: some View {
        List {
            Section("From the Source") {
                SourceTrackSummary(track: item.sourceTrack)
                LabeledContent("Playlist", value: item.sourcePlaylistName)
                ClassificationLabel(classification: item.reason)
            }

            Section {
                if let destination {
                    Text("A song you choose goes back into “\(destination.name)” at position \((item.intendedIndex ?? destination.songs.count) + 1).")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                } else {
                    Picker("Add to Playlist", selection: $fallbackPlaylistID) {
                        Text("Choose…").tag(String?.none)
                        ForEach(library.playlists) { playlist in
                            Text(playlist.name).tag(Optional(playlist.id))
                        }
                    }
                    Text("The playlist this song was meant for no longer exists. Choose where to add it.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }
            } header: {
                Text("Destination")
            }

            Section("Search OpenTune") {
                HStack {
                    TextField("Title and artist", text: $query)
                        .submitLabel(.search)
                        .onSubmit(search)
                    if working {
                        ProgressView()
                    } else {
                        Button("Search", action: search)
                            .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Button {
                    retryMatching()
                } label: {
                    Label("Retry Matching", systemImage: "arrow.clockwise")
                }
                .disabled(working)
                ForEach(candidates) { candidate in
                    MatchCandidateCard(candidate: candidate, actionTitle: String(localized: "Use This")) {
                        resolve(with: candidate.song)
                    }
                    .disabled(destination == nil && fallbackPlaylistID == nil)
                }
            }

            Section {
                Button(role: .destructive) {
                    confirmRemove = true
                } label: {
                    Label("Remove from Unmatched Music", systemImage: "trash")
                }
            }
        }
        .navigationTitle("Find a Match")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
        }
        .onAppear {
            if query.isEmpty { query = item.sourceTrack.searchQuery }
            if candidates.isEmpty, let initialResult { candidates = initialResult.candidates }
        }
        .confirmationDialog("Remove this song from Unmatched Music?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                Task {
                    do {
                        try await transfer.removeUnmatched(ids: [item.id])
                        dismiss()
                    } catch {
                        errorMessage = error.transferMessage
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Couldn't Update", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func search() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        working = true
        Task {
            do {
                candidates = try await transfer.search(q, for: item.sourceTrack)
                if candidates.isEmpty { errorMessage = String(localized: "No songs found for “\(q)”.") }
            } catch {
                errorMessage = error.transferMessage
            }
            working = false
        }
    }

    private func retryMatching() {
        working = true
        Task {
            do {
                let result = try await transfer.rematch(item)
                candidates = result.candidates
                if candidates.isEmpty { errorMessage = String(localized: "Still no match in OpenTune's catalog. Try searching with different words.") }
            } catch {
                errorMessage = error.transferMessage
            }
            working = false
        }
    }

    private func resolve(with song: Song) {
        Task {
            do {
                if try await transfer.resolveUnmatched(item, with: song, fallbackPlaylistID: fallbackPlaylistID) != nil {
                    Haptics.notification(.success)
                    onResolved()
                    dismiss()
                } else {
                    errorMessage = String(localized: "Choose a playlist to add this song to.")
                }
            } catch {
                errorMessage = error.transferMessage
            }
        }
    }
}
