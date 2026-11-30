import OpenTuneCore
import SwiftUI

/** The wizard's state: which stage, what was loaded and chosen, and the options. All work is real. */
@MainActor
final class TransferWizardModel: ObservableObject {
    enum Stage: Equatable {
        /** A: pick a source. */
        case source
        /** B: connect / pick a file / paste a link or text. */
        case connect
        /** C: choose playlists. */
        case content
        /** D: options and conflicts. */
        case configure
        /** Loading tracks of the chosen playlists before the session starts. */
        case preparing
        /** E–G: the running session (progress, review, report). */
        case session(String)
    }

    enum SortOrder: String, CaseIterable, Identifiable {
        case source, name, count
        var id: String { rawValue }
        var title: String {
            switch self {
            case .source: return String(localized: "Source Order")
            case .name: return String(localized: "Name")
            case .count: return String(localized: "Song Count")
            }
        }
    }

    @Published var stage: Stage = .source
    @Published var providerID: TransferProviderID?
    @Published private(set) var playlists: [SourcePlaylist] = []
    @Published var selection: Set<String> = []
    @Published var isWorking = false
    @Published var errorMessage: String?
    @Published var warnings: [String] = []

    // Files
    @Published private(set) var file: ImportedTransferFile?
    @Published private(set) var csvHeader: [String]?
    @Published var showMappingEditor = false
    /** A copied file whose CSV couldn't be read without a mapping. */
    @Published private(set) var unparsedFile: IncomingTransferFile?
    // Text
    @Published var textInput = ""
    @Published var textPlaylistName = ""
    /** Track ids from a TXT import whose title/artist the user swapped. */
    @Published var swappedTrackIDs: Set<String> = []
    @Published private(set) var ambiguousTrackIDs: Set<String> = []
    // Links
    @Published var linkInput = ""
    @Published private(set) var linkValidation: Result<ResolvedPlaylistLink, TransferError>?

    // Options
    @Published var options = TransferOptions()
    @Published var useCollectionFolder = false
    @Published var collectionFolderName = String(localized: "Imported")
    @Published var preparingStatus = ""
    @Published var preparingFraction: Double = 0

    let mergeIntoPlaylistID: String?
    private var provider: (any TransferSourceProvider)?
    private var prepareTask: Task<Void, Never>?
    private weak var transfer: MusicTransferService?

    init(seed: TransferWizardSeed) {
        mergeIntoPlaylistID = seed.mergeIntoPlaylistID
        providerID = seed.providerID
        if let link = seed.link { linkInput = link }
        if let text = seed.text { textInput = text }
        if seed.providerID != nil { stage = .connect }
        if seed.mergeIntoPlaylistID != nil { options.conflictPolicy = .merge }
    }

    func attach(_ transfer: MusicTransferService, seed: TransferWizardSeed) {
        guard self.transfer == nil else { return }
        self.transfer = transfer
        if let incoming = seed.incomingFile {
            providerID = .file
            stage = .connect
            Task { await parse(incoming, mapping: nil) }
        } else if seed.link != nil {
            validateLink()
            if case .success = linkValidation { Task { await loadLink() } }
        }
    }

    var descriptor: TransferProviderDescriptor? { providerID.flatMap { transfer?.descriptor(for: $0) } }

    var selectedPlaylists: [SourcePlaylist] { playlists.filter { selection.contains($0.id) } }

    var canGoBack: Bool {
        switch stage {
        case .source, .session, .preparing: return false
        default: return true
        }
    }

    func back() {
        errorMessage = nil
        switch stage {
        case .connect: stage = .source
        case .content: stage = .connect
        case .configure: stage = .content
        default: break
        }
    }

    func choose(_ id: TransferProviderID) {
        providerID = id
        playlists = []
        selection = []
        file = nil
        warnings = []
        errorMessage = nil
        stage = .connect
    }

    // MARK: Services

    func loadFromConnectedProvider() async {
        guard let transfer, let providerID, let provider = transfer.connectedProvider(providerID) else { return }
        await load(provider)
    }

    private func load(_ provider: any TransferSourceProvider) async {
        guard let transfer else { return }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            let lists = try await transfer.playlists(from: provider)
            self.provider = provider
            playlists = lists
            selection = Set(lists.map(\.id))
            if lists.isEmpty {
                errorMessage = String(localized: "No playlists were found.")
            } else {
                stage = .content
            }
        } catch {
            errorMessage = error.transferMessage
        }
    }

    // MARK: Files

    func importPicked(_ url: URL) async {
        guard let transfer else { return }
        isWorking = true
        errorMessage = nil
        do {
            let local = try await transfer.copyIncoming(url)
            await parse(IncomingTransferFile(localURL: local, displayName: url.lastPathComponent), mapping: nil)
        } catch {
            errorMessage = error.transferMessage
        }
        isWorking = false
    }

    func parse(_ incoming: IncomingTransferFile, mapping: CSVColumnMapping?) async {
        guard let transfer else { return }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            let parsed = try await transfer.parse(localURL: incoming.localURL, csvMapping: mapping)
            let imported = ImportedTransferFile(localURL: incoming.localURL, displayName: incoming.displayName, parsed: parsed)
            unparsedFile = nil
            if let old = file?.localURL, old != incoming.localURL { transfer.discardIncoming(old) }
            file = imported
            csvHeader = parsed.csvHeader
            providerID = imported.providerID
            adopt(parsed)
            if parsed.format == .csv, parsed.csvMapping?.isUsable == false { showMappingEditor = true }
        } catch {
            errorMessage = error.transferMessage
            // A CSV whose columns weren't recognized can still be read with a mapping.
            if let header = await transfer.csvHeader(localURL: incoming.localURL), !header.isEmpty {
                unparsedFile = incoming
                csvHeader = header
                showMappingEditor = true
            }
        }
    }

    var mappingForEditor: CSVColumnMapping {
        if let mapping = file?.parsed.csvMapping { return mapping }
        return csvHeader.map { CSVTransferParser.suggestedMapping(header: $0) } ?? CSVColumnMapping()
    }

    func applyMapping(_ mapping: CSVColumnMapping) async {
        if let file {
            await parse(IncomingTransferFile(localURL: file.localURL, displayName: file.displayName), mapping: mapping)
        } else if let unparsedFile {
            await parse(unparsedFile, mapping: mapping)
        }
    }

    // MARK: Text

    func parseText() {
        guard let transfer else { return }
        let name = textPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = transfer.parseText(textInput, playlistName: name.isEmpty ? String(localized: "Pasted Playlist") : name)
        guard parsed.playlists.contains(where: { !($0.tracks ?? []).isEmpty }) else {
            errorMessage = parsed.warnings.first ?? String(localized: "No songs were found in the text. Put one song per line, like “Artist - Title”.")
            return
        }
        errorMessage = nil
        file = nil
        adopt(parsed)
    }

    private func adopt(_ parsed: ParsedImport) {
        playlists = parsed.playlists
        selection = Set(parsed.playlists.map(\.id))
        warnings = parsed.warnings
        ambiguousTrackIDs = parsed.ambiguousTrackIDs
        swappedTrackIDs = []
        provider = nil
        stage = .content
    }

    /** Tracks the parser guessed at, with the user's swaps applied for display. */
    var ambiguousTracks: [SourceTrack] {
        playlists.flatMap { $0.tracks ?? [] }.filter { ambiguousTrackIDs.contains($0.id) }
    }

    func toggleSwap(_ id: String) {
        if swappedTrackIDs.contains(id) { swappedTrackIDs.remove(id) } else { swappedTrackIDs.insert(id) }
    }

    private func applyingSwaps(_ list: [SourcePlaylist]) -> [SourcePlaylist] {
        guard !swappedTrackIDs.isEmpty else { return list }
        return list.map { playlist in
            var copy = playlist
            copy.tracks = playlist.tracks?.map { track in
                guard swappedTrackIDs.contains(track.id) else { return track }
                var t = track
                let oldTitle = t.title
                t.title = track.artistLine
                t.artists = oldTitle.isEmpty ? [] : [oldTitle]
                return t
            }
            return copy
        }
    }

    // MARK: Links

    func validateLink() {
        let trimmed = linkInput.trimmingCharacters(in: .whitespacesAndNewlines)
        linkValidation = trimmed.isEmpty ? nil : transfer?.validateLink(trimmed)
    }

    func loadLink() async {
        guard let transfer, case let .success(link)? = linkValidation else { return }
        await load(transfer.linkProvider(for: link))
    }

    // MARK: Configure

    var mergeTarget: LocalPlaylist? {
        mergeIntoPlaylistID.flatMap { transfer?.library.playlist($0) }
    }

    /** The name each selected playlist would get before conflict handling (mirrors the import rules). */
    func destinationName(for playlist: SourcePlaylist) -> String {
        if let mergeTarget { return mergeTarget.name }
        if let index = selectedPlaylists.firstIndex(where: { $0.id == playlist.id }) {
            if playlist.kind == .likedSongs { return "Liked Songs (from \(playlist.providerID.displayName))" }
            let trimmed = playlist.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if options.preservePlaylistNames, !trimmed.isEmpty { return trimmed }
            return "Imported Playlist \(index + 1)"
        }
        return playlist.name
    }

    /** Selected playlists whose destination name matches a playlist already in the library. */
    var conflicts: [(playlist: SourcePlaylist, existing: LocalPlaylist)] {
        guard let library = transfer?.library, mergeTarget == nil else { return [] }
        return selectedPlaylists.compactMap { playlist in
            let name = destinationName(for: playlist).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let existing = library.playlists.first(where: {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines).compare(name, options: .caseInsensitive) == .orderedSame
            }) else { return nil }
            return (playlist, existing)
        }
    }

    var replacesSomething: Bool {
        conflicts.contains { options.policy(for: $0.playlist.id) == .replace }
    }

    var hasLikedSongs: Bool { selectedPlaylists.contains { $0.kind == .likedSongs } }

    func overrideBinding(for id: String) -> Binding<TransferConflictPolicy> {
        Binding(
            get: { self.options.policy(for: id) },
            set: { newValue in
                if newValue == self.options.conflictPolicy {
                    self.options.conflictOverrides[id] = nil
                } else {
                    self.options.conflictOverrides[id] = newValue
                }
            }
        )
    }

    func renameBinding(for playlist: SourcePlaylist) -> Binding<String> {
        Binding(
            get: { self.options.renames[playlist.id] ?? "" },
            set: { self.options.renames[playlist.id] = $0 }
        )
    }

    private var sessionTitle: String {
        let count = selectedPlaylists.count
        if let file { return file.displayName }
        if let providerID {
            let name = descriptor?.displayName ?? providerID.displayName
            return count == 1 ? "\(name) · \(selectedPlaylists[0].name)" : "\(name) · \(count) playlists"
        }
        return String(localized: "Transfer")
    }

    // MARK: Start

    /** Loads every chosen playlist's tracks, then creates and starts the session. */
    func start() {
        guard let transfer, let providerID, !selectedPlaylists.isEmpty else { return }
        var finalOptions = options
        finalOptions.collectionFolderName = useCollectionFolder
            ? collectionFolderName.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            : nil
        let chosen = applyingSwaps(selectedPlaylists)
        if let mergeTarget {
            // Every chosen playlist is appended to the target playlist, matched by id rather than name.
            finalOptions.conflictOverrides = [:]
            finalOptions.renames = [:]
            finalOptions.collectionFolderName = nil
            finalOptions.mergeTargetPlaylistIDs = Dictionary(uniqueKeysWithValues: chosen.map { ($0.id, mergeTarget.id) })
        }
        let sourceProvider: any TransferSourceProvider = provider ?? transfer.fileProvider(
            for: ParsedImport(format: file?.parsed.format ?? .text, playlists: chosen), providerID: providerID)
        let title = sessionTitle
        let sessionProvider: TransferProviderID = file?.providerID ?? providerID
        stage = .preparing
        errorMessage = nil
        preparingFraction = 0
        prepareTask = Task {
            do {
                let loaded = try await transfer.loadTracks(from: sourceProvider, playlists: chosen) { done, total, name in
                    self.preparingFraction = total > 0 ? Double(done) / Double(total) : 0
                    self.preparingStatus = name.isEmpty
                        ? String(localized: "Starting matching…")
                        : String(localized: "Loading playlist \(done + 1) of \(total): \(name)")
                }
                let id = try await transfer.startTransfer(providerID: sessionProvider, title: title, playlists: loaded, options: finalOptions)
                if let file { transfer.discardIncoming(file.localURL) }
                stage = .session(id)
            } catch is CancellationError {
                stage = .configure
            } catch {
                errorMessage = error.transferMessage
                stage = .configure
            }
        }
    }

    /** Called when the wizard closes: drops a copied file that never became a transfer. */
    func discardUnusedFiles() {
        guard case .session = stage else {
            if let url = file?.localURL ?? unparsedFile?.localURL { transfer?.discardIncoming(url) }
            return
        }
    }

    func cancelPreparing() {
        prepareTask?.cancel()
        prepareTask = nil
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
