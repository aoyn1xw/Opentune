import OpenTuneCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/** The guided transfer: source → connect → content → options → matching → review → report. */
struct TransferWizardView: View {
    @EnvironmentObject private var transfer: MusicTransferService
    @Environment(\.dismiss) private var dismiss
    let seed: TransferWizardSeed
    @StateObject private var model: TransferWizardModel

    init(seed: TransferWizardSeed) {
        self.seed = seed
        _model = StateObject(wrappedValue: TransferWizardModel(seed: seed))
    }

    var body: some View {
        RoutedStack {
            TransferWizardContent(model: model, close: { dismiss() })
        }
        .environmentObject(transfer.spotifyAuth)
        .onAppear { model.attach(transfer, seed: seed) }
        .onDisappear { model.discardUnusedFiles() }
        .interactiveDismissDisabled(model.stage == .preparing)
    }
}

private struct TransferWizardContent: View {
    @EnvironmentObject private var transfer: MusicTransferService
    @ObservedObject var model: TransferWizardModel
    let close: () -> Void

    var body: some View {
        Group {
            switch model.stage {
            case .source: TransferSourceStage(model: model)
            case .connect: TransferConnectStage(model: model)
            case .content: TransferContentStage(model: model)
            case .configure: TransferConfigureStage(model: model)
            case .preparing: preparing
            case .session(let id): TransferSessionDetailView(sessionID: id)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if case .session = model.stage {
                    Button("Done", action: close)
                } else {
                    Button("Cancel") {
                        model.cancelPreparing()
                        close()
                    }
                }
            }
            if model.canGoBack {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        model.back()
                    } label: {
                        Label("Back", systemImage: "chevron.backward")
                    }
                }
            }
        }
        .alert("Something Went Wrong", isPresented: Binding(
            get: { model.errorMessage != nil && model.stage == .configure },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var title: String {
        switch model.stage {
        case .source: return String(localized: "Choose a Source")
        case .connect: return model.descriptor?.displayName ?? String(localized: "Connect")
        case .content: return String(localized: "Choose Playlists")
        case .configure: return String(localized: "Options")
        case .preparing: return String(localized: "Preparing")
        case .session(let id):
            switch transfer.session(id)?.status {
            case .awaitingReview, .failed: return String(localized: "Review Matches")
            case .completed: return String(localized: "Transfer Complete")
            default: return String(localized: "Matching")
            }
        }
    }

    private var preparing: some View {
        VStack(spacing: AppSpacing.md) {
            ProgressView(value: model.preparingFraction)
                .accessibilityLabel("Loading playlists")
                .accessibilityValue(Text(model.preparingStatus))
            Text(model.preparingStatus)
                .font(.subheadline)
                .foregroundStyle(AppTheme.subtle)
                .multilineTextAlignment(.center)
            Button("Cancel", role: .cancel) { model.cancelPreparing() }
                .liquidGlassButton()
        }
        .padding(AppSpacing.xl)
        .frame(maxHeight: .infinity)
    }
}

// MARK: - A: source

private struct TransferSourceStage: View {
    @EnvironmentObject private var transfer: MusicTransferService
    @ObservedObject var model: TransferWizardModel

    var body: some View {
        List {
            if let target = model.mergeTarget {
                Section {
                    Label("Songs will be added to “\(target.name)”.", systemImage: "text.badge.plus")
                }
            }
            Section {
                ForEach(transfer.providers.filter(\.availability.isUsable)) { descriptor in
                    Button {
                        Haptics.selection()
                        model.choose(descriptor.id)
                    } label: {
                        HStack {
                            TransferProviderRow(descriptor: descriptor)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.forward")
                                .font(.caption)
                                .foregroundStyle(AppTheme.subtle)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            let unavailable = transfer.providers.filter { !$0.availability.isUsable }
            if !unavailable.isEmpty {
                Section("Not Available") {
                    ForEach(unavailable) { descriptor in
                        VStack(alignment: .leading, spacing: AppSpacing.xs) {
                            TransferProviderRow(descriptor: descriptor)
                            if let alt = descriptor.alternative, let altDescriptor = transfer.descriptor(for: alt) {
                                Button {
                                    model.choose(alt)
                                } label: {
                                    Label("Use \(altDescriptor.displayName) Instead", systemImage: altDescriptor.systemImage)
                                        .font(.subheadline)
                                }
                                .liquidGlassButton()
                            }
                        }
                    }
                }
            }
        }
        .task { await transfer.refreshProviders() }
    }
}

// MARK: - B: connect

private struct TransferConnectStage: View {
    @EnvironmentObject private var transfer: MusicTransferService
    @EnvironmentObject private var spotifyAuth: SpotifyAuthService
    @Environment(\.openURL) private var openURL
    @ObservedObject var model: TransferWizardModel

    @State private var showFilePicker = false
    @State private var showSpotifyHelp = false
    @State private var showAppleHelp = false
    @FocusState private var linkFocused: Bool

    var body: some View {
        List {
            if let descriptor = model.descriptor {
                Section {
                    TransferProviderRow(descriptor: descriptor)
                }
            }
            switch model.providerID {
            case .appleMusic: appleMusic
            case .spotify: spotify
            case .spotifyExport, .file: filePicker
            case .playlistLink: link
            case .text: text
            default:
                Section { Text("Choose another source.") }
            }
            if let message = model.errorMessage {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(AppTheme.destructive)
                }
            }
        }
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: TransferFileTypes.importable, allowsMultipleSelection: false) { result in
            switch result {
            case let .success(urls):
                if let url = urls.first { Task { await model.importPicked(url) } }
            case let .failure(error):
                model.errorMessage = error.localizedDescription
            }
        }
        .sheet(isPresented: $model.showMappingEditor) {
            if let header = model.csvHeader {
                NavigationStack {
                    CSVMappingEditor(header: header, initial: model.mappingForEditor) { mapping in
                        Task { await model.applyMapping(mapping) }
                    }
                }
            }
        }
        .sheet(isPresented: $showSpotifyHelp) {
            NavigationStack { SpotifyExportInstructionsView() }
        }
        .sheet(isPresented: $showAppleHelp) {
            NavigationStack { AppleMusicExportGuideView() }
        }
    }

    // Apple Music

    @ViewBuilder
    private var appleMusic: some View {
        Section {
            switch model.descriptor?.availability ?? .requiresAuthorization {
            case .available:
                continueButton(String(localized: "Load My Apple Music Playlists")) {
                    await model.loadFromConnectedProvider()
                }
            case .requiresAuthorization:
                Text("OpenTune asks iOS for permission to read your Apple Music library. It only reads playlists and songs; it never changes them.")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                continueButton(String(localized: "Allow Access to Apple Music")) {
                    await transfer.requestAppleMusicAuthorization()
                    if transfer.descriptor(for: .appleMusic)?.availability == .available {
                        await model.loadFromConnectedProvider()
                    }
                }
            case .restricted, .unavailable:
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Label("Open Settings", systemImage: "gear")
                }
                Button {
                    model.choose(.file)
                } label: {
                    Label("Import an Apple Music Export Instead", systemImage: "doc.text")
                }
            }
            Button {
                showAppleHelp = true
            } label: {
                Label("How to export from Apple Music", systemImage: "questionmark.circle")
            }
        }
    }

    // Spotify

    @ViewBuilder
    private var spotify: some View {
        Section {
            switch spotifyAuth.state {
            case .signedIn(let name):
                Label(name.map { String(localized: "Signed in as \($0)") } ?? String(localized: "Signed in to Spotify"), systemImage: "person.crop.circle.badge.checkmark")
                continueButton(String(localized: "Load My Spotify Playlists")) {
                    await model.loadFromConnectedProvider()
                }
                Button(role: .destructive) {
                    Task { await transfer.signOutOfSpotify() }
                } label: {
                    Label("Sign Out of Spotify", systemImage: "rectangle.portrait.and.arrow.right")
                }
            case .signingIn:
                HStack {
                    ProgressView()
                    Text("Waiting for Spotify…")
                }
            case .signedOut, .error:
                if case let .error(message) = spotifyAuth.state {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(AppTheme.destructive)
                }
                if spotifyAuth.configuration.isEnabled {
                    continueButton(String(localized: "Sign In with Spotify")) {
                        do {
                            try await transfer.signInToSpotify()
                            if spotifyAuth.isSignedIn { await model.loadFromConnectedProvider() }
                        } catch {
                            model.errorMessage = error.transferMessage
                        }
                    }
                }
            }
            if let reason = model.descriptor?.availability.reason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
            }
        }
        Section {
            Button {
                model.choose(.spotifyExport)
            } label: {
                Label("Use Spotify Data Export Instead", systemImage: "archivebox")
            }
            Button {
                showSpotifyHelp = true
            } label: {
                Label("How to get your Spotify data export", systemImage: "questionmark.circle")
            }
        } footer: {
            Text("The data export works for every Spotify account and doesn't need sign-in.")
        }
    }

    // Files

    @ViewBuilder
    private var filePicker: some View {
        Section {
            if model.isWorking {
                HStack {
                    ProgressView()
                    Text("Reading file…")
                }
            } else {
                Button {
                    showFilePicker = true
                } label: {
                    Label(model.providerID == .spotifyExport ? "Choose Spotify Export (ZIP or JSON)…" : "Choose File…", systemImage: "folder")
                }
                .keyboardShortcut(.defaultAction)
            }
        } footer: {
            if model.providerID == .spotifyExport {
                Text("Pick the “my_spacy_data.zip” Spotify emailed you, or the Playlist JSON files inside it.")
            } else {
                Text("CSV, JSON, TXT, M3U/M3U8, PLS, XSPF, or an Apple Music / iTunes library XML. Files are read on this device.")
            }
        }
        if model.providerID == .spotifyExport {
            Section {
                Button {
                    showSpotifyHelp = true
                } label: {
                    Label("How to get your Spotify data export", systemImage: "questionmark.circle")
                }
            }
        } else {
            Section {
                Button {
                    showAppleHelp = true
                } label: {
                    Label("How to export from Apple Music", systemImage: "questionmark.circle")
                }
            }
        }
    }

    // Link

    @ViewBuilder
    private var link: some View {
        Section {
            HStack {
                TextField("https://open.spotify.com/playlist/…", text: $model.linkInput)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($linkFocused)
                    .submitLabel(.go)
                    .onSubmit { Task { await model.loadLink() } }
                    .onChange(of: model.linkInput) { _ in model.validateLink() }
                    .accessibilityLabel("Playlist link")
                PasteButton(payloadType: String.self) { strings in
                    guard let first = strings.first else { return }
                    Task { @MainActor in
                        model.linkInput = first.trimmingCharacters(in: .whitespacesAndNewlines)
                        model.validateLink()
                    }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.capsule)
            }
            switch model.linkValidation {
            case .success(let resolved)?:
                Label("\(resolved.provider.displayName) \(resolved.kind.rawValue) link", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(AppTheme.success)
                    .font(.subheadline)
            case .failure(let error)?:
                Label(error.userMessage, systemImage: "xmark.octagon")
                    .foregroundStyle(AppTheme.destructive)
                    .font(.subheadline)
            case nil:
                EmptyView()
            }
            continueButton(String(localized: "Load Playlist")) {
                await model.loadLink()
            }
            .disabled({ if case .success? = model.linkValidation { return false } else { return true } }())
        } footer: {
            Text("Public Spotify and Apple Music playlist links work. Private playlists need a sign-in or a data export.")
        }
    }

    // Text

    @ViewBuilder
    private var text: some View {
        Section("Playlist Name") {
            TextField("Pasted Playlist", text: $model.textPlaylistName)
        }
        Section {
            TextEditor(text: $model.textInput)
                .frame(minHeight: 180)
                .font(.body.monospaced())
                .accessibilityLabel("Songs, one per line")
            PasteButton(payloadType: String.self) { strings in
                guard let first = strings.first else { return }
                Task { @MainActor in model.textInput = first }
            }
            Button {
                model.parseText()
            } label: {
                Label("Continue", systemImage: "arrow.forward")
            }
            .disabled(model.textInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .keyboardShortcut(.defaultAction)
        } header: {
            Text("Songs")
        } footer: {
            Text("One song per line, like “Artist - Title” or “Title by Artist”. You can fix lines OpenTune isn't sure about on the next screen.")
        }
    }

    private func continueButton(_ title: String, action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            HStack {
                Text(title)
                Spacer()
                if model.isWorking { ProgressView() }
            }
        }
        .disabled(model.isWorking)
    }
}

// MARK: - C: content

private struct TransferContentStage: View {
    @ObservedObject var model: TransferWizardModel
    @State private var searchText = ""
    @State private var sort: TransferWizardModel.SortOrder = .source

    private var visible: [SourcePlaylist] {
        var list = model.playlists
        if !searchText.isEmpty {
            list = list.filter { $0.name.localizedCaseInsensitiveContains(searchText) || ($0.ownerName?.localizedCaseInsensitiveContains(searchText) ?? false) }
        }
        switch sort {
        case .source: break
        case .name: list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .count: list.sort { ($0.trackCount ?? -1) > ($1.trackCount ?? -1) }
        }
        return list
    }

    var body: some View {
        List {
            if !model.warnings.isEmpty {
                Section("Notes") {
                    ForEach(model.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "info.circle")
                            .font(.subheadline)
                    }
                }
            }
            if model.file?.parsed.format == .csv, model.csvHeader != nil {
                Section {
                    Button {
                        model.showMappingEditor = true
                    } label: {
                        Label("Change Column Mapping", systemImage: "tablecells")
                    }
                }
            }
            if !model.ambiguousTracks.isEmpty {
                Section {
                    ForEach(model.ambiguousTracks) { track in
                        let swapped = model.swappedTrackIDs.contains(track.id)
                        Button {
                            model.toggleSwap(track.id)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(swapped ? track.artistLine : track.title)
                                        .foregroundStyle(AppTheme.primaryText)
                                    Text(swapped ? track.title : track.artistLine)
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.subtle)
                                }
                                Spacer()
                                Image(systemName: "arrow.left.arrow.right")
                                    .foregroundStyle(swapped ? AppTheme.accent : AppTheme.subtle)
                            }
                        }
                        .accessibilityLabel(Text("Title \(swapped ? track.artistLine : track.title), artist \(swapped ? track.title : track.artistLine)"))
                        .accessibilityHint("Swaps title and artist")
                    }
                } header: {
                    Text("Check These Lines")
                } footer: {
                    Text("OpenTune guessed which part is the title and which is the artist. Tap a line to swap them.")
                }
            }

            Section {
                HStack {
                    Button(model.selection.count == model.playlists.count ? "Deselect All" : "Select All") {
                        if model.selection.count == model.playlists.count {
                            model.selection.removeAll()
                        } else {
                            model.selection = Set(model.playlists.map(\.id))
                        }
                    }
                    Spacer()
                    Picker("Sort", selection: $sort) {
                        ForEach(TransferWizardModel.SortOrder.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                .buttonStyle(.borderless)
                ForEach(visible) { playlist in
                    PlaylistChoiceRow(playlist: playlist, isSelected: model.selection.contains(playlist.id)) {
                        if model.selection.contains(playlist.id) {
                            model.selection.remove(playlist.id)
                        } else {
                            model.selection.insert(playlist.id)
                        }
                    }
                }
            } header: {
                Text("\(model.selection.count) of \(model.playlists.count) selected")
            }
        }
        .searchable(text: $searchText, prompt: "Search playlists")
        .safeAreaInset(edge: .bottom) {
            Button {
                model.stage = .configure
            } label: {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .liquidGlassButton(prominent: true)
            .disabled(model.selection.isEmpty)
            .keyboardShortcut(.defaultAction)
            .padding(AppSpacing.md)
            .background(.bar)
        }
    }
}

private struct PlaylistChoiceRow: View {
    let playlist: SourcePlaylist
    let isSelected: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AppTheme.accent : AppTheme.subtle)
                    .accessibilityHidden(true)
                artwork
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(2)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var subtitle: String {
        var parts: [String] = []
        switch playlist.kind {
        case .likedSongs: parts.append(String(localized: "Liked Songs"))
        case .librarySongs: parts.append(String(localized: "All Library Songs"))
        case .album: parts.append(String(localized: "Album"))
        case .playlist: break
        }
        if let owner = playlist.ownerName { parts.append(owner) }
        if let count = playlist.trackCount { parts.append(String(localized: "\(count) songs")) }
        return parts.joined(separator: " • ")
    }

    @ViewBuilder
    private var artwork: some View {
        if let raw = playlist.artworkURL, let url = URL(string: raw) {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    placeholder
                }
            }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            AppTheme.card
            Image(systemName: playlist.kind == .likedSongs ? "heart.fill" : "music.note.list")
                .foregroundStyle(AppTheme.tertiaryText)
        }
    }
}

// MARK: - D: configure

private struct TransferConfigureStage: View {
    @EnvironmentObject private var library: Library
    @ObservedObject var model: TransferWizardModel
    @State private var confirmReplace = false

    var body: some View {
        Form {
            if let target = model.mergeTarget {
                Section {
                    Label("Songs from \(model.selectedPlaylists.count) playlists will be added to the end of “\(target.name)”.", systemImage: "text.badge.plus")
                }
            } else {
                Section {
                    Toggle("Keep Playlist Names", isOn: $model.options.preservePlaylistNames)
                    Toggle("Keep Descriptions", isOn: $model.options.preserveDescriptions)
                    Toggle("Keep imported playlists in a folder", isOn: $model.useCollectionFolder)
                    if model.useCollectionFolder {
                        TextField("Folder Name", text: $model.collectionFolderName)
                    }
                } header: {
                    Text("Playlists")
                }
            }

            Section {
                Toggle("Keep Song Order", isOn: $model.options.preserveTrackOrder)
                Toggle("Keep Repeated Songs", isOn: $model.options.preserveDuplicates)
                Toggle("Skip Songs That Aren't Found", isOn: $model.options.skipUnavailableTracks)
                Toggle("Let Me Review Uncertain Matches", isOn: $model.options.reviewUncertainMatches)
                if model.hasLikedSongs, model.mergeTarget == nil {
                    Toggle("Also Like My Liked Songs in OpenTune", isOn: $model.options.importFavorites)
                }
            } header: {
                Text("Songs")
            } footer: {
                Text("Songs that aren't found are kept in Unmatched Music either way. Uncertain matches are left out unless you review them.")
            }

            if model.mergeTarget == nil {
                Section {
                    Picker("When a Name Is Taken", selection: $model.options.conflictPolicy) {
                        ForEach(TransferConflictPolicy.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    let conflicts = model.conflicts
                    if conflicts.isEmpty {
                        Text("None of the chosen playlists has the same name as one in your library.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                    } else {
                        ForEach(conflicts, id: \.playlist.id) { conflict in
                            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                                Text("“\(conflict.playlist.name)” matches your playlist “\(conflict.existing.name)” (\(conflict.existing.songs.count) songs)")
                                    .font(.subheadline)
                                Picker("Action", selection: model.overrideBinding(for: conflict.playlist.id)) {
                                    ForEach(TransferConflictPolicy.allCases, id: \.self) { Text($0.label).tag($0) }
                                }
                                if model.options.policy(for: conflict.playlist.id) == .rename {
                                    TextField("New Name", text: model.renameBinding(for: conflict.playlist))
                                }
                                if model.options.policy(for: conflict.playlist.id) == .replace {
                                    Text("Its current songs are replaced. You can undo the import afterwards.")
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.destructive)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Name Conflicts")
                }
            }

            Section {
                Text(MusicTransferService.backgroundNotice)
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                if model.replacesSomething {
                    confirmReplace = true
                } else {
                    model.start()
                }
            } label: {
                Text("Start Transfer").frame(maxWidth: .infinity)
            }
            .liquidGlassButton(prominent: true)
            .keyboardShortcut(.defaultAction)
            .padding(AppSpacing.md)
            .background(.bar)
        }
        .confirmationDialog("Replace existing playlists?", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("Replace and Start", role: .destructive) { model.start() }
            Button("Cancel", role: .cancel) {}
        } message: {
            let names = model.conflicts.filter { model.options.policy(for: $0.playlist.id) == .replace }.map { "“\($0.existing.name)”" }
            Text("The songs in \(ListFormatter.localizedString(byJoining: names)) will be replaced by the imported songs. Undo Import restores them.")
        }
    }
}

// MARK: - CSV mapping

/** Pick which CSV column holds which field. */
struct CSVMappingEditor: View {
    @Environment(\.dismiss) private var dismiss
    let header: [String]
    let onApply: (CSVColumnMapping) -> Void
    @State private var mapping: CSVColumnMapping

    init(header: [String], initial: CSVColumnMapping, onApply: @escaping (CSVColumnMapping) -> Void) {
        self.header = header
        self.onApply = onApply
        _mapping = State(initialValue: initial)
    }

    var body: some View {
        Form {
            Section {
                picker("Title", \.title)
                picker("Artist", \.artist)
                picker("Album", \.album)
                picker("Duration", \.duration)
                picker("ISRC", \.isrc)
                picker("Playlist", \.playlist)
                picker("Release Date", \.releaseDate)
                picker("Source ID or Link", \.sourceIdentifier)
            } footer: {
                Text("A title column is required. With a playlist column, each distinct value becomes its own playlist.")
            }
        }
        .navigationTitle("CSV Columns")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") {
                    onApply(mapping)
                    dismiss()
                }
                .disabled(!mapping.isUsable)
            }
        }
    }

    private func picker(_ title: LocalizedStringKey, _ keyPath: WritableKeyPath<CSVColumnMapping, Int?>) -> some View {
        Picker(title, selection: Binding(get: { mapping[keyPath: keyPath] }, set: { mapping[keyPath: keyPath] = $0 })) {
            Text("None").tag(Int?.none)
            ForEach(Array(header.enumerated()), id: \.offset) { index, name in
                Text(name.isEmpty ? String(localized: "Column \(index + 1)") : name).tag(Optional(index))
            }
        }
    }
}
