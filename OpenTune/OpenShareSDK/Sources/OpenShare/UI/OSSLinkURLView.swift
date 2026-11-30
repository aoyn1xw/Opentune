#if canImport(SwiftUI)
import OpenShareCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/**
 * The first screen of the official transfer flow: playlist cover, playlist name, playlist URL,
 * an optional preview of the source playlist, and the Transfer Playlist action.
 *
 * Internal to the SDK: applications present `OpenShareTransferView`, which shows this screen.
 */
struct OSSLinkURLView: View {
    @ObservedObject var coordinator: OSTransferCoordinator

    @State private var photoItem: PhotosPickerItem?
    @State private var showsPhotoPicker = false
    @State private var showsFileImporter = false
    /** The playlist-file picker: the file-import fallback, offered where a link can't be read. */
    @State private var showsPlaylistFileImporter = false
    @State private var artworkError: String?
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case name, url
    }

    var body: some View {
        ScrollView {
            VStack(spacing: OSMetrics.spacingXL) {
                header
                coverSection
                VStack(spacing: OSMetrics.spacingL) {
                    nameSection
                    sourceSection
                }
                previewSection
                if !coordinator.resumable.isEmpty { resumableSection }
            }
            .padding(.horizontal, OSMetrics.spacingL)
            .padding(.top, OSMetrics.spacingS)
            .padding(.bottom, OSMetrics.spacingXL)
            .osReadableWidth()
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        #if os(iOS)
        // The screen's one heading, shown large; the shell hides its principal title here.
        .navigationTitle("Transfer Playlist")
        #endif
        .safeAreaInset(edge: .bottom) { actionBar }
        .background(OSColor.groupedBackground.ignoresSafeArea())
        .photosPicker(isPresented: $showsPhotoPicker, selection: $photoItem, matching: .images)
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.image]) { result in
            if case let .success(url) = result { loadArtwork(fromFile: url) }
        }
        .fileImporter(isPresented: $showsPlaylistFileImporter, allowedContentTypes: Self.playlistFileContentTypes) { result in
            if case let .success(url) = result { Task { await coordinator.open(.file(url)) } }
        }
        .onChange(of: photoItem) { item in
            guard let item else { return }
            Task { await loadArtwork(from: item) }
        }
        .alert("Couldn't Use That Image", isPresented: Binding(get: { artworkError != nil }, set: { if !$0 { artworkError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(artworkError ?? "")
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: OSMetrics.spacingS) {
            OSIdentityMark()
            // The heading is the navigation title ("Transfer Playlist", large display mode on
            // iOS) — there is no second in-content title on this screen.
            Text(coordinator.fileDocument == nil
                ? "Paste a playlist link. Open Share reads the playlist, finds each song in \(coordinator.destinationName) and builds the playlist for you."
                : "Open Share finds each song from this file in \(coordinator.destinationName) and builds the playlist for you.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Cover

    private var customArtworkData: Data? {
        if case let .custom(data) = coordinator.artwork { return data }
        return nil
    }

    private var coverSection: some View {
        VStack(spacing: OSMetrics.spacingM) {
            OSArtworkView(
                imageData: customArtworkData, url: customArtworkData == nil ? coordinator.sourceArtworkURL : nil,
                size: OSMetrics.coverArtwork, symbol: "music.note.list"
            )
            .shadow(color: .primary.opacity(0.18), radius: 14, y: 6)
            .accessibilityHidden(false)
            .accessibilityElement()
            .accessibilityLabel(coverDescription)

            if coordinator.supportsCustomArtwork {
                Menu {
                    Button {
                        showsPhotoPicker = true
                    } label: {
                        Label("Choose from Photos", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        showsFileImporter = true
                    } label: {
                        Label("Choose from Files", systemImage: "folder")
                    }
                    if customArtworkData != nil {
                        Button(role: .destructive) {
                            coordinator.artwork = .automatic
                            photoItem = nil
                        } label: {
                            Label("Remove Custom Cover", systemImage: "trash")
                        }
                    }
                } label: {
                    Label(customArtworkData == nil ? "Choose Cover" : "Replace Cover", systemImage: "photo")
                        .font(.subheadline.weight(.semibold))
                }
                .osGlassButton()
                .accessibilityHint("Pick the cover for the new playlist")
            }
            Text(coverCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private var coverDescription: String {
        if customArtworkData != nil { return "Playlist cover: your image" }
        if coordinator.sourceArtworkURL != nil { return "Playlist cover: the original playlist's cover" }
        return "Playlist cover: none selected"
    }

    private var coverCaption: String {
        if customArtworkData != nil { return "Your image will be the playlist cover." }
        if !coordinator.configuration.destination.capabilities.contains(.playlistArtwork) {
            return "\(coordinator.destinationName) doesn't store playlist covers."
        }
        return "The original playlist's cover is used when it has one."
    }

    private func loadArtwork(from item: PhotosPickerItem) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                artworkError = "The photo couldn't be loaded."
                return
            }
            // The picker hands over the full asset: refuse anything implausibly large before
            // it is decoded or written, matching the cap on files picked from Files.
            guard Int64(data.count) <= OpenShareLimits.maxCustomArtworkBytes else {
                artworkError = "That photo is too large to use as a cover."
                return
            }
            await applyArtwork(data)
        } catch {
            artworkError = "The photo couldn't be loaded."
        }
    }

    private func loadArtwork(fromFile url: URL) {
        Task {
            let data = await Task.detached(priority: .userInitiated) { () -> Data? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                // Covers are small; refuse anything implausibly large before reading it.
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard Int64(size) <= OpenShareLimits.maxCustomArtworkBytes else { return nil }
                return try? Data(contentsOf: url)
            }.value
            guard let data else {
                artworkError = "That file couldn't be read as an image."
                return
            }
            await applyArtwork(data)
        }
    }

    private func applyArtwork(_ data: Data) async {
        let cover = await Task.detached(priority: .userInitiated) { OSImageProcessing.playlistCover(from: data) }.value
        guard let cover else {
            artworkError = "That file isn't an image Open Share can use."
            return
        }
        coordinator.artwork = .custom(cover)
    }

    // MARK: Name

    private var nameSection: some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            Text("Playlist Name")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: OSMetrics.spacingS) {
                TextField("Playlist Name", text: $coordinator.nameText, prompt: Text(coordinator.sourcePlaylistName ?? "Use the original name"))
                    .focused($focus, equals: .name)
                    .submitLabel(.next)
                    .onSubmit { focus = coordinator.fileDocument == nil ? .url : nil }
                    .accessibilityLabel("Playlist Name")
                    .accessibilityHint("Leave empty to use the original playlist's name")
                if !coordinator.nameText.isEmpty {
                    Button {
                        coordinator.clearName()
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear name and use the original")
                } else if coordinator.sourcePlaylistName != nil {
                    Button("Edit") { coordinator.editSourceName() }
                        .font(.subheadline)
                        .accessibilityLabel("Edit the original name")
                }
            }
            .padding(OSMetrics.spacingM)
            .osCardBackground(cornerRadius: OSMetrics.radiusM)
            // No caption when the field is empty and there is no source name:
            // the placeholder already says "Use the original name".
            if let nameCaption {
                Text(nameCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var nameCaption: String? {
        if !coordinator.nameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "The new playlist will use this name."
        }
        if let name = coordinator.sourcePlaylistName { return "The original name, “\(name)”, will be used." }
        return nil
    }

    // MARK: URL or file

    @ViewBuilder
    private var sourceSection: some View {
        if let document = coordinator.fileDocument {
            fileCard(document)
        } else {
            urlSection
        }
    }

    private var urlSection: some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            HStack {
                Text("Playlist URL")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let provider = coordinator.detectedProvider {
                    OSProviderChip(provider: provider, name: coordinator.providerName(provider))
                        .transition(.opacity)
                }
            }
            HStack(spacing: OSMetrics.spacingS) {
                Image(systemName: "link")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Playlist URL", text: $coordinator.urlText, prompt: Text("https://…"))
                    .focused($focus, equals: .url)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .textContentType(.URL)
                    #endif
                    .submitLabel(.go)
                    .onSubmit {
                        focus = nil
                        if coordinator.canStart { Task { await coordinator.startTransfer() } }
                    }
                    .accessibilityLabel("Playlist URL")
                if case .loading = coordinator.preview {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Checking link")
                }
                PasteButton(payloadType: String.self) { strings in
                    guard let pasted = strings.first else { return }
                    Task { @MainActor in
                        coordinator.urlText = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                .labelStyle(.iconOnly)
                .accessibilityLabel("Paste link from clipboard")
                if !coordinator.urlText.isEmpty {
                    Button {
                        coordinator.clearURL()
                        focus = .url
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear link")
                }
            }
            .padding(OSMetrics.spacingM)
            .osCardBackground(cornerRadius: OSMetrics.radiusM)

            if let error = coordinator.urlError {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(OSColor.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Link problem: \(error)")
            } else {
                Text(coordinator.supportedProvidersText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // The blocking-error preview card already offers this exact
            // fallback right where the error is; showing it twice in one
            // scroll view is the D6-3 duplicate, so it hides here while
            // that card is up.
            if !previewShowsBlockingImportFallback {
                importFileButton
            }
        }
        .osAnimation(value: coordinator.detectedProvider)
    }

    /** True when the preview card is showing a blocking error — it already offers the file-import fallback there. */
    private var previewShowsBlockingImportFallback: Bool {
        if case .unavailable(_, let blocks) = coordinator.preview { return blocks }
        return false
    }

    /** The file-import fallback, always reachable from the link screen. */
    private var importFileButton: some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingXS) {
            Button {
                showsPlaylistFileImporter = true
            } label: {
                Label("Import a Playlist File", systemImage: "doc.text")
                    .font(.subheadline.weight(.semibold))
            }
            .osGlassButton()
            .accessibilityHint("Import a playlist file instead of a link")
            Text("From a Spotify account data download (PlaylistN.json), an Apple Music XML export, or any supported playlist file.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /** The playlist file formats the importer accepts (the formats `OpenShareClient.readAll` can read). */
    private static var playlistFileContentTypes: [UTType] {
        let types = ["openshare", "json", "plist", "bplist", "xml", "csv", "tsv", "txt", "m3u", "m3u8", "pls", "xspf"]
            .compactMap { UTType(filenameExtension: $0) }
        return types.isEmpty ? [.data] : types
    }

    private func fileCard(_ document: OpenShareDocument) -> some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            Text("Playlist File")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: OSMetrics.spacingM) {
                OSArtworkView(url: document.playlist.artwork?.url, size: OSMetrics.rowArtwork, symbol: "doc.text")
                VStack(alignment: .leading, spacing: 2) {
                    Text(document.playlist.title.isEmpty ? "Untitled Playlist" : document.playlist.title)
                        .font(.body.weight(.semibold))
                        .lineLimit(2)
                    Text("\(document.playlist.tracks.count) \(document.playlist.tracks.count == 1 ? "song" : "songs")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                OSProviderChip(provider: document.playlist.source.provider, name: coordinator.providerName(document.playlist.source.provider))
            }
            .padding(OSMetrics.spacingM)
            .osCardBackground(cornerRadius: OSMetrics.radiusM)
            .accessibilityElement(children: .combine)
            ForEach(coordinator.fileWarnings, id: \.self) { warning in
                Label(warning, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Preview

    @ViewBuilder
    private var previewSection: some View {
        switch coordinator.preview {
        case .none, .loading:
            EmptyView()
        case let .loaded(summary):
            previewCard(summary)
        case let .needsAuthorization(provider):
            VStack(alignment: .leading, spacing: OSMetrics.spacingM) {
                Label("Connect \(coordinator.providerName(provider))", systemImage: "person.badge.key")
                    .font(.headline)
                Text("\(coordinator.providerName(provider)) asks you to sign in before Open Share can read this playlist. Open Share only reads playlists; it never changes your \(coordinator.providerName(provider)) library.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    Task { await coordinator.connectProvider() }
                } label: {
                    Text("Connect \(coordinator.providerName(provider))").frame(maxWidth: .infinity)
                }
                .osGlassButton()
            }
            .padding(OSMetrics.spacingL)
            .frame(maxWidth: .infinity, alignment: .leading)
            .osCardBackground()
        case let .unavailable(message, blocks):
            VStack(alignment: .leading, spacing: OSMetrics.spacingM) {
                Label(message, systemImage: blocks ? "exclamationmark.triangle.fill" : "info.circle")
                    .font(.subheadline)
                    .foregroundStyle(blocks ? OSColor.error : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                // The link couldn't be read: offer the file fallback right here, not on another screen.
                if blocks { importFileButton }
            }
            .padding(OSMetrics.spacingL)
            .frame(maxWidth: .infinity, alignment: .leading)
            .osCardBackground()
        }
    }

    private func previewCard(_ summary: OpenSharePlaylistSummary) -> some View {
        HStack(alignment: .top, spacing: OSMetrics.spacingM) {
            OSArtworkView(url: summary.artwork?.url, size: OSMetrics.headerArtwork, symbol: "music.note.list")
            VStack(alignment: .leading, spacing: OSMetrics.spacingXS) {
                Text(summary.title)
                    .font(.headline)
                    .lineLimit(2)
                HStack(spacing: OSMetrics.spacingS) {
                    OSProviderChip(provider: summary.source.provider, name: coordinator.providerName(summary.source.provider))
                    if let count = summary.trackCount {
                        Text("\(count) \(count == 1 ? "song" : "songs")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let description = summary.description, !description.isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                if isPossiblyTruncatedPreview(summary) {
                    VStack(alignment: .leading, spacing: OSMetrics.spacingXS) {
                        Label("100 songs retrieved — this playlist may contain more.", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            showsPlaylistFileImporter = true
                        } label: {
                            Label("Import a Playlist File", systemImage: "doc.text")
                                .font(.caption.weight(.semibold))
                        }
                        .osGlassButton()
                        .controlSize(.small)
                        .accessibilityHint("Import the full playlist from a file instead")
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(OSMetrics.spacingL)
        .frame(maxWidth: .infinity, alignment: .leading)
        .osCardBackground()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(previewAccessibilityLabel(summary))
    }

    /**
     * The Spotify embed page lists at most 100 tracks, so a preview that read exactly 100
     * may be incomplete. Apple Music states its total on the page, so its partial state is
     * known only at retrieval and is surfaced by the transfer result, not the preview.
     */
    private func isPossiblyTruncatedPreview(_ summary: OpenSharePlaylistSummary) -> Bool {
        summary.source.provider == .spotify && summary.trackCount == SpotifyEmbedProvider.embedTrackLimit
    }

    private func previewAccessibilityLabel(_ summary: OpenSharePlaylistSummary) -> String {
        var parts = ["Playlist preview", summary.title, "from \(coordinator.providerName(summary.source.provider))"]
        if let count = summary.trackCount { parts.append("\(count) songs") }
        if let description = summary.description, !description.isEmpty { parts.append(description) }
        return parts.joined(separator: ", ")
    }

    // MARK: Interrupted transfers

    private var resumableSection: some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            OSSectionHeader(title: "Interrupted Transfers")
            ForEach(coordinator.resumable) { session in
                Button {
                    Task { await coordinator.resume(session) }
                } label: {
                    HStack(spacing: OSMetrics.spacingM) {
                        Image(systemName: "arrow.clockwise.circle.fill")
                            .font(.title2)
                            .foregroundStyle(OSColor.inProgress)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.resolvedPlaylistName ?? "Playlist")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(resumeCaption(session))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Text("Resume").font(.subheadline.weight(.semibold))
                    }
                    .padding(OSMetrics.spacingM)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .osCardBackground(cornerRadius: OSMetrics.radiusM)
                .accessibilityHint("Continues this transfer where it stopped")
            }
        }
    }

    private func resumeCaption(_ session: OpenShareTransferSession) -> String {
        let counts = session.counts
        guard counts.total > 0 else { return "\(coordinator.providerName(session.provider)) · stopped before the songs were read" }
        return "\(coordinator.providerName(session.provider)) · \(counts.done) of \(counts.total) songs transferred"
    }

    // MARK: Action

    private var actionBar: some View {
        VStack(spacing: OSMetrics.spacingS) {
            if let error = coordinator.startError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(OSColor.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Error: \(error)")
                // No second "Import a Playlist File" button here: the in-flow one in the
                // URL section (and the one in the blocking-error card) is the single path.
            }
            Button {
                focus = nil
                Task { await coordinator.startTransfer() }
            } label: {
                HStack(spacing: OSMetrics.spacingS) {
                    if coordinator.isStarting {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.left.arrow.right")
                    }
                    Text("Transfer Playlist")
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .osGlassButton(prominent: true)
            .controlSize(.large)
            .disabled(!coordinator.canStart)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("transfer-start")
            .accessibilityHint(coordinator.canStart ? "Starts the transfer" : "Enter a supported playlist link first")
        }
        .padding(.horizontal, OSMetrics.spacingL)
        .padding(.vertical, OSMetrics.spacingM)
        .osReadableWidth()
        .background(.bar)
    }
}
#endif
