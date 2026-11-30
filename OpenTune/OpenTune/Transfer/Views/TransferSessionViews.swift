import OpenTuneCore
import SwiftUI

/**
 * One transfer, whatever state it's in: live matching progress, review, failure
 * recovery, or the final report. Used by the wizard (stages E–G) and the Transfer Center.
 */
struct TransferSessionDetailView: View {
    @EnvironmentObject private var transfer: MusicTransferService
    let sessionID: String

    var body: some View {
        Group {
            if let session = transfer.session(sessionID) {
                switch session.status {
                case .pending, .running, .paused, .interrupted:
                    TransferProgressPanel(session: session)
                case .awaitingReview, .failed:
                    TransferReviewView(sessionID: sessionID)
                case .completed:
                    TransferReportView(session: session)
                case .cancelled:
                    TransferCancelledView(session: session)
                }
            } else {
                EmptyState(
                    systemImage: "tray",
                    title: String(localized: "Transfer not found"),
                    message: String(localized: "This transfer was removed.")
                )
            }
        }
        .navigationTitle(transfer.session(sessionID)?.title ?? String(localized: "Transfer"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Stage E: matching progress

struct TransferProgressPanel: View {
    @EnvironmentObject private var transfer: MusicTransferService
    let session: TransferSession

    @State private var confirmCancel = false
    @State private var busy = false

    private var progress: TransferProgress { transfer.liveProgress[session.id] ?? session.progress }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: AppSpacing.sm) {
                    Text(phaseTitle)
                        .font(.headline)
                    if progress.total > 0 {
                        ProgressView(value: progress.fraction) {
                            Text("\(progress.processed) of \(progress.total) songs")
                                .font(.subheadline.monospacedDigit())
                        }
                        .accessibilityLabel("Matching progress")
                        .accessibilityValue(Text("\(progress.processed) of \(progress.total) songs"))
                    } else {
                        ProgressView()
                    }
                    if let name = progress.currentPlaylistName, progress.playlistCount > 0 {
                        Text("Playlist \(min(progress.playlistIndex + 1, progress.playlistCount)) of \(progress.playlistCount): \(name)")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.subtle)
                    }
                    if session.status == .running, let track = progress.currentTrackTitle {
                        Text("Matching “\(track)”")
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                            .lineLimit(2)
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        if session.status == .running, let remaining = progress.estimatedRemaining(now: context.date) {
                            Text("About \(Self.format(remaining)) remaining")
                                .font(.caption)
                                .foregroundStyle(AppTheme.subtle)
                        }
                    }
                }
                .padding(.vertical, AppSpacing.xxs)
            }

            Section("So Far") {
                LabeledContent("Matched", value: "\(progress.matched)")
                LabeledContent("Needs review", value: "\(progress.needsReview)")
                LabeledContent("Not found", value: "\(progress.unavailable)")
                LabeledContent("Failed", value: "\(progress.failed)")
            }

            Section {
                HStack {
                    Image(systemName: transfer.networkStatus.isConnected ? "wifi" : "wifi.slash")
                        .accessibilityHidden(true)
                    Text(networkText)
                }
                .font(.subheadline)
                .foregroundStyle(transfer.networkStatus.isConnected ? AppTheme.subtle : AppTheme.destructive)
                Text(MusicTransferService.backgroundNotice)
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
            }

            Section {
                if session.status == .running {
                    Button {
                        Task {
                            busy = true
                            await transfer.pause(session.id)
                            busy = false
                        }
                    } label: {
                        Label("Pause", systemImage: "pause.fill")
                    }
                    .disabled(busy)
                } else {
                    Button {
                        Task {
                            busy = true
                            await transfer.resume(session.id)
                            busy = false
                        }
                    } label: {
                        Label(session.status == .pending ? "Start" : "Resume", systemImage: "play.fill")
                    }
                    .disabled(busy)
                }
                Button(role: .destructive) {
                    confirmCancel = true
                } label: {
                    Label("Cancel Transfer", systemImage: "xmark.circle")
                }
            }
        }
        .confirmationDialog("Cancel this transfer?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel Transfer", role: .destructive) {
                Task { await transfer.cancel(session.id) }
            }
            Button("Keep Going", role: .cancel) {}
        } message: {
            Text("Matching stops. Nothing has been added to your library yet.")
        }
    }

    private var phaseTitle: String {
        switch session.status {
        case .paused: return String(localized: "Paused")
        case .interrupted: return String(localized: "Interrupted — resume to continue")
        case .pending: return String(localized: "Ready to start")
        default:
            switch progress.phase {
            case .loadingSource: return String(localized: "Loading playlists…")
            case .matching: return String(localized: "Matching songs…")
            case .awaitingReview: return String(localized: "Ready for review")
            case .applying: return String(localized: "Adding to your library…")
            case .finished: return String(localized: "Finished")
            }
        }
    }

    private var networkText: String {
        let status = transfer.networkStatus
        guard status.isConnected else { return String(localized: "Offline — matching waits for a connection.") }
        switch status.connectionType {
        case .wifi: return String(localized: "Connected over Wi-Fi")
        case .cellular: return String(localized: "Connected over cellular")
        default: return String(localized: "Connected")
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: seconds) ?? ""
    }
}

// MARK: - Stage F: review

struct TransferReviewView: View {
    @EnvironmentObject private var transfer: MusicTransferService
    @Environment(\.openRoute) private var openRoute
    let sessionID: String

    enum Filter: String, CaseIterable, Identifiable {
        case needsReview, unavailable, failed, matched, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .needsReview: return String(localized: "Needs Review")
            case .unavailable: return String(localized: "Not Found")
            case .failed: return String(localized: "Failed")
            case .matched: return String(localized: "Matched")
            case .all: return String(localized: "All")
            }
        }
    }

    @State private var filter: Filter = .needsReview
    @State private var reviewing: ReviewItem?
    @State private var errorMessage: String?
    @State private var applying = false
    @State private var bulkAccepting = false

    struct ReviewItem: Identifiable, Hashable {
        let playlistID: String
        let track: SourceTrack
        var id: String { playlistID + "/" + track.id }
    }

    private var session: TransferSession? { transfer.session(sessionID) }

    private func matches(_ result: TrackMatchResult?, _ filter: Filter) -> Bool {
        guard let result else { return filter == .all }
        switch filter {
        case .needsReview: return result.decision == .pending && result.classification.needsReview
        case .unavailable:
            return result.decision == .rejected || (result.chosen == nil && result.decision != .failed && result.decision != .skipped
                && (result.classification == .unavailable || result.classification == .unsupported))
        case .failed: return result.decision == .failed
        case .matched: return result.willImport
        case .all: return true
        }
    }

    private func count(_ filter: Filter) -> Int {
        guard let session else { return 0 }
        var n = 0
        for playlist in session.playlists {
            for track in playlist.tracks ?? [] where matches(session.result(playlistID: playlist.id, trackID: track.id), filter) { n += 1 }
        }
        return n
    }

    private var suggested: [(ReviewItem, Song)] {
        guard let session else { return [] }
        var items: [(ReviewItem, Song)] = []
        for playlist in session.playlists where session.applied[playlist.id] == nil {
            for track in playlist.tracks ?? [] {
                if let r = session.result(playlistID: playlist.id, trackID: track.id),
                   r.decision == .pending, r.classification.needsReview, let song = r.candidates.first?.song {
                    items.append((ReviewItem(playlistID: playlist.id, track: track), song))
                }
            }
        }
        return items
    }

    var body: some View {
        if let session {
            List {
                if session.status == .failed, let message = session.errorMessage {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(AppTheme.destructive)
                        Button {
                            Task { await transfer.retryFailed(sessionID) }
                        } label: {
                            Label("Retry Failed Songs", systemImage: "arrow.clockwise")
                        }
                    }
                }

                Section {
                    Picker("Show", selection: $filter) {
                        ForEach(Filter.allCases) { f in
                            Text("\(f.title) (\(count(f)))").tag(f)
                        }
                    }
                    .pickerStyle(.menu)
                    if !suggested.isEmpty {
                        Button {
                            acceptAllSuggested()
                        } label: {
                            Label("Accept All Suggested (\(suggested.count))", systemImage: "checkmark.circle")
                        }
                        .disabled(bulkAccepting)
                    }
                }

                ForEach(session.playlists) { playlist in
                    let tracks = (playlist.tracks ?? []).filter { matches(session.result(playlistID: playlist.id, trackID: $0.id), filter) }
                    if !tracks.isEmpty {
                        Section(playlist.name) {
                            ForEach(tracks) { track in
                                reviewRow(playlist: playlist, track: track, result: session.result(playlistID: playlist.id, trackID: track.id), applied: session.applied[playlist.id] != nil)
                            }
                        }
                    }
                }

                if count(filter) == 0 {
                    Text("Nothing here.")
                        .foregroundStyle(AppTheme.subtle)
                        .listRowBackground(Color.clear)
                }
            }
            .safeAreaInset(edge: .bottom) {
                applyBar(session)
            }
            .sheet(item: $reviewing) { item in
                NavigationStack {
                    TrackReviewSheet(sessionID: sessionID, playlistID: item.playlistID, track: item.track)
                }
                .environmentObject(transfer)
            }
            .alert("Couldn't Update", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func reviewRow(playlist: SourcePlaylist, track: SourceTrack, result: TrackMatchResult?, applied: Bool) -> some View {
        Button {
            guard !applied else { return }
            reviewing = ReviewItem(playlistID: playlist.id, track: track)
        } label: {
            HStack(alignment: .top, spacing: AppSpacing.sm) {
                VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                    SourceTrackSummary(track: track)
                    if let result {
                        HStack(spacing: AppSpacing.xs) {
                            ClassificationLabel(classification: result.classification)
                            Text(result.decision.label)
                                .font(.caption)
                                .foregroundStyle(AppTheme.subtle)
                        }
                        if let chosen = result.chosen {
                            Text("→ \(chosen.title) — \(chosen.artist)")
                                .font(.caption)
                                .foregroundStyle(AppTheme.primaryText)
                        }
                        if let failure = result.failureMessage {
                            Text(failure)
                                .font(.caption)
                                .foregroundStyle(AppTheme.destructive)
                        }
                    } else {
                        Text("Not matched yet")
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
                Spacer(minLength: 0)
                if !applied {
                    Image(systemName: "chevron.forward")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(applied ? "" : String(localized: "Opens matches for this song"))
        .swipeActions(edge: .trailing) {
            if !applied, let result {
                if result.decision == .failed {
                    Button {
                        Task {
                            do { try await transfer.retry(sessionID, playlistID: playlist.id, trackID: track.id) } catch { errorMessage = error.transferMessage }
                        }
                    } label: { Label("Retry", systemImage: "arrow.clockwise") }
                        .tint(.blue)
                }
                Button {
                    decide(playlist.id, track.id, .skipped, nil)
                } label: { Label("Skip", systemImage: "forward") }
                    .tint(.gray)
                if result.classification.needsReview, let song = result.candidates.first?.song, result.decision == .pending {
                    Button {
                        decide(playlist.id, track.id, .accepted, song)
                    } label: { Label("Accept", systemImage: "checkmark") }
                        .tint(.green)
                }
            }
        }
    }

    @ViewBuilder
    private func applyBar(_ session: TransferSession) -> some View {
        let pending = session.pendingReviewCount
        VStack(spacing: AppSpacing.xs) {
            if pending > 0 {
                Text("\(pending) songs still need a decision. Importing now leaves them out and keeps them in Unmatched Music.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
                    .multilineTextAlignment(.center)
            }
            Button {
                Task {
                    applying = true
                    do {
                        try await transfer.apply(sessionID)
                        Haptics.notification(.success)
                    } catch {
                        errorMessage = error.transferMessage
                        Haptics.notification(.error)
                    }
                    applying = false
                }
            } label: {
                HStack {
                    if applying { ProgressView() }
                    Text("Import to Library")
                        .frame(maxWidth: .infinity)
                }
            }
            .liquidGlassButton(prominent: true)
            .disabled(applying)
            .keyboardShortcut(.defaultAction)
        }
        .padding(AppSpacing.md)
        .background(.bar)
    }

    private func decide(_ playlistID: String, _ trackID: String, _ decision: MatchDecision, _ song: Song?) {
        Task {
            do {
                try await transfer.resolve(sessionID, playlistID: playlistID, trackID: trackID, decision: decision, song: song)
            } catch {
                errorMessage = error.transferMessage
            }
        }
    }

    private func acceptAllSuggested() {
        let items = suggested
        bulkAccepting = true
        Task {
            for (item, song) in items {
                do {
                    try await transfer.resolve(sessionID, playlistID: item.playlistID, trackID: item.track.id, decision: .accepted, song: song)
                } catch {
                    errorMessage = error.transferMessage
                    break
                }
            }
            bulkAccepting = false
        }
    }
}

/** Every option for one source track: candidates, manual search, reject, skip, retry. */
struct TrackReviewSheet: View {
    @EnvironmentObject private var transfer: MusicTransferService
    @Environment(\.dismiss) private var dismiss
    let sessionID: String
    let playlistID: String
    let track: SourceTrack

    @State private var query = ""
    @State private var searchResults: [MatchCandidate] = []
    @State private var searching = false
    @State private var errorMessage: String?

    private var result: TrackMatchResult? { transfer.session(sessionID)?.result(playlistID: playlistID, trackID: track.id) }

    var body: some View {
        List {
            Section("From the Source") {
                SourceTrackSummary(track: track)
                if let result {
                    ClassificationLabel(classification: result.classification)
                }
            }

            if let result, !result.candidates.isEmpty {
                Section("Suggested Matches") {
                    ForEach(result.candidates) { candidate in
                        MatchCandidateCard(
                            candidate: candidate,
                            isChosen: result.willImport && result.chosen?.videoId == candidate.song.videoId,
                            actionTitle: String(localized: "Use This")
                        ) {
                            decide(.accepted, candidate.song)
                        }
                    }
                }
            }

            Section("Search OpenTune") {
                HStack {
                    TextField("Title and artist", text: $query)
                        .textInputAutocapitalization(.never)
                        .submitLabel(.search)
                        .onSubmit(runSearch)
                    if searching {
                        ProgressView()
                    } else {
                        Button("Search", action: runSearch)
                            .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                ForEach(searchResults) { candidate in
                    MatchCandidateCard(candidate: candidate, actionTitle: String(localized: "Choose")) {
                        decide(.manual, candidate.song)
                    }
                }
            }

            Section {
                if result?.decision == .failed {
                    Button {
                        Task {
                            do {
                                try await transfer.retry(sessionID, playlistID: playlistID, trackID: track.id)
                            } catch {
                                errorMessage = error.transferMessage
                            }
                        }
                    } label: {
                        Label("Retry Matching", systemImage: "arrow.clockwise")
                    }
                }
                Button {
                    decide(.skipped, nil)
                } label: {
                    Label("Skip This Song", systemImage: "forward")
                }
                Button(role: .destructive) {
                    decide(.rejected, nil)
                } label: {
                    Label("None of These (Keep in Unmatched Music)", systemImage: "xmark")
                }
                if let result, result.decision != .pending, result.classification.needsReview {
                    Button {
                        decide(.pending, nil)
                    } label: {
                        Label("Undo Decision", systemImage: "arrow.uturn.backward")
                    }
                }
            }
        }
        .navigationTitle("Review Song")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
        }
        .onAppear { if query.isEmpty { query = track.searchQuery } }
        .alert("Couldn't Update", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func runSearch() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searching = true
        Task {
            do {
                searchResults = try await transfer.search(q, for: track)
                if searchResults.isEmpty { errorMessage = String(localized: "No songs found for “\(q)”.") }
            } catch {
                errorMessage = error.transferMessage
            }
            searching = false
        }
    }

    private func decide(_ decision: MatchDecision, _ song: Song?) {
        Task {
            do {
                try await transfer.resolve(sessionID, playlistID: playlistID, trackID: track.id, decision: decision, song: song)
                Haptics.selection()
                if decision != .pending { dismiss() }
            } catch {
                errorMessage = error.transferMessage
            }
        }
    }
}

// MARK: - Stage G: report

struct TransferReportView: View {
    @EnvironmentObject private var transfer: MusicTransferService
    @Environment(\.openRoute) private var openRoute
    let session: TransferSession

    @State private var confirmUndo = false
    @State private var errorMessage: String?
    @State private var showUnmatched = false
    @State private var retryAllOnOpen = false

    private var importedPlaylists: [AppliedPlaylistRecord] {
        session.applied.values
            .filter { $0.playlistID != nil && ($0.mode == .created || $0.mode == .merged || $0.mode == .replaced) }
            .sorted { $0.appliedAt < $1.appliedAt }
    }

    private var sessionUnmatched: Int {
        transfer.unmatched.filter { $0.sessionID == session.id }.count
    }

    var body: some View {
        List {
            if let report = session.report {
                Section {
                    Label("Transfer complete", systemImage: "checkmark.seal.fill")
                        .font(.headline)
                        .foregroundStyle(AppTheme.success)
                    Text("Finished \(report.completedAt.formatted(date: .abbreviated, time: .shortened)) after \(TransferProgressPanel.format(report.activeDuration)) of work.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
                Section("Summary") {
                    row("Playlists created", report.playlistsCreated)
                    row("Playlists merged", report.playlistsMerged)
                    row("Playlists replaced", report.playlistsReplaced)
                    row("Playlists skipped", report.playlistsSkipped)
                    row("Songs imported", report.tracksImported)
                    row("Repeated songs kept", report.duplicatesPreserved)
                    row("Repeated songs left out", report.duplicatesSkipped)
                    row("Songs not found", report.unmatched)
                    row("Songs skipped", report.skipped)
                    row("Favorites added", report.favoritesAdded)
                }
                if !report.failures.isEmpty {
                    Section("Problems") {
                        ForEach(report.failures, id: \.self) { failure in
                            Label(failure, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(AppTheme.destructive)
                        }
                    }
                }
            }

            if !importedPlaylists.isEmpty {
                Section("Imported Playlists") {
                    ForEach(importedPlaylists, id: \.sourcePlaylistID) { record in
                        if let id = record.playlistID {
                            Button {
                                if let openRoute {
                                    openRoute(.playlist(id: id))
                                } else {
                                    NotificationCenter.default.post(name: .openTuneOpenPlaylist, object: nil, userInfo: ["playlistId": id])
                                }
                            } label: {
                                HStack {
                                    Label(record.playlistName ?? String(localized: "Playlist"), systemImage: "music.note.list")
                                    Spacer()
                                    Text(record.mode == .created ? String(localized: "New") : record.mode == .merged ? String(localized: "Merged") : String(localized: "Replaced"))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.subtle)
                                }
                            }
                        }
                    }
                }
            }

            Section {
                if sessionUnmatched > 0 {
                    Button {
                        showUnmatched = true
                    } label: {
                        Label("Review \(sessionUnmatched) Unmatched Songs", systemImage: "questionmark.square.dashed")
                    }
                }
                if sessionUnmatched > 0 {
                    Button {
                        retryAllOnOpen = true
                        showUnmatched = true
                    } label: {
                        Label("Retry Failures", systemImage: "arrow.clockwise")
                    }
                }
                Button(role: .destructive) {
                    confirmUndo = true
                } label: {
                    Label("Undo Import", systemImage: "arrow.uturn.backward")
                }
            }
        }
        .navigationDestination(isPresented: $showUnmatched) {
            UnmatchedMusicView(sessionFilter: session.id, retryAllOnAppear: retryAllOnOpen)
                .onDisappear { retryAllOnOpen = false }
        }
        .confirmationDialog("Undo this import?", isPresented: $confirmUndo, titleVisibility: .visible) {
            Button("Undo Import", role: .destructive) {
                Task {
                    do { try await transfer.undo(session.id) } catch { errorMessage = error.transferMessage }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Playlists this transfer created are deleted, merged and replaced playlists get their previous songs back, and songs it liked are unliked.")
        }
        .alert("Couldn't Undo", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: Int) -> some View {
        LabeledContent(title, value: "\(value)")
    }
}

struct TransferCancelledView: View {
    @EnvironmentObject private var transfer: MusicTransferService
    @Environment(\.dismiss) private var dismiss
    let session: TransferSession
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                Label("This transfer was cancelled.", systemImage: "xmark.circle")
                if let message = session.errorMessage { Text(message).foregroundStyle(AppTheme.subtle) }
                if !session.applied.isEmpty {
                    Text("Playlists it had already written stay in your library until you undo them.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
            }
            Section {
                if !session.applied.isEmpty {
                    Button(role: .destructive) {
                        Task {
                            do { try await transfer.undo(session.id) } catch { errorMessage = error.transferMessage }
                        }
                    } label: {
                        Label("Undo What Was Written", systemImage: "arrow.uturn.backward")
                    }
                }
                Button(role: .destructive) {
                    Task {
                        do {
                            try await transfer.remove(session.id)
                            dismiss()
                        } catch {
                            errorMessage = error.transferMessage
                        }
                    }
                } label: {
                    Label("Remove from Transfer Center", systemImage: "trash")
                }
            }
        }
        .alert("Couldn't Update", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }
}
