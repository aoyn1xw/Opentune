import Foundation
import OpenTuneCore
import SwiftUI
import UIKit

/**
 * OpenTune Transfer for the app: owns the transfer folders, the coordinator,
 * unmatched-music store, match memory and matching engine, the providers and
 * Spotify sign-in, and republishes their state for SwiftUI. Created once in
 * `OpenTuneApp` and injected as an environment object.
 */
@MainActor
final class MusicTransferService: ObservableObject {
    /** Every transfer on disk, newest first. */
    @Published private(set) var sessions: [TransferSession] = []
    /** Unmatched Music, newest first. */
    @Published private(set) var unmatched: [UnmatchedTrack] = []
    /** Sources in the order the hub shows them, with live availability. */
    @Published private(set) var providers: [TransferProviderDescriptor] = []
    /** Latest progress per running session, straight from coordinator events. */
    @Published private(set) var liveProgress: [String: TransferProgress] = [:]
    @Published private(set) var networkStatus = NetworkStatus()
    /** What RootView should present (deep links, Open in…, Share, Library entry points). */
    @Published var presentation: TransferPresentation?
    /** A message for an incoming item that couldn't be opened. */
    @Published var incomingError: String?

    let spotifyAuth: SpotifyAuthService
    let library: Library

    static let backgroundNotice = String(localized: "Transfers pause if iOS suspends OpenTune and resume when you return.")
    static let appGroupID = "group.com.opentune.ios"

    private let rootDirectory: URL
    private let incomingDirectory: URL
    private let sessionStore: TransferSessionStore
    private let unmatchedStore: UnmatchedTrackStore
    private let memory: FileTransferMatchMemory
    private let engine: TrackMatchingEngine
    private let coordinator: TransferCoordinator
    private let appleMusic: AppleMusicTransferProvider
    private let spotify: SpotifyTransferProvider

    private var eventTask: Task<Void, Never>?
    private var networkTask: Task<Void, Never>?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    /** Sessions this service paused because the app left the foreground; resumed on return. */
    private var pausedForBackground: Set<String> = []
    private var didLaunch = false

    init(library: Library) {
        self.library = library
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune", isDirectory: true)
            .appendingPathComponent("Transfers", isDirectory: true)
        rootDirectory = base
        incomingDirectory = base.appendingPathComponent("Incoming", isDirectory: true)
        let sessionsDir = base.appendingPathComponent("Sessions", isDirectory: true)
        let unmatchedDir = base.appendingPathComponent("Unmatched", isDirectory: true)
        let memoryDir = base.appendingPathComponent("MatchMemory", isDirectory: true)
        for dir in [base, incomingDirectory, sessionsDir, unmatchedDir, memoryDir] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        sessionStore = TransferSessionStore(directory: sessionsDir)
        unmatchedStore = UnmatchedTrackStore(directory: unmatchedDir)
        memory = FileTransferMatchMemory(directory: memoryDir)
        engine = TrackMatchingEngine(catalog: YouTubeMusicTransferCatalog(), memory: memory)
        coordinator = TransferCoordinator(
            store: sessionStore, unmatched: unmatchedStore, matcher: engine, writer: library, memory: memory
        )
        let auth = SpotifyAuthService.shared
        spotifyAuth = auth
        appleMusic = AppleMusicTransferProvider()
        spotify = SpotifyTransferProvider(auth: auth)
        providers = Self.staticDescriptors(appleMusic: nil, spotify: nil)
    }

    // MARK: - Lifecycle

    /** Called once from the root view: recovers interrupted sessions, then listens for events. */
    func launch() async {
        guard !didLaunch else { return }
        didLaunch = true
        await coordinator.markInterruptedSessionsOnLaunch()
        startListening()
        await reload()
        await refreshProviders()
        processPendingTransfers()
    }

    private func startListening() {
        let stream = coordinator.events()
        eventTask = Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                self.apply(event)
            }
        }
        networkTask = Task { [weak self] in
            let updates = await NetworkMonitor.shared.updates()
            for await status in updates {
                self?.networkStatus = status
            }
        }
    }

    private func apply(_ event: TransferEvent) {
        switch event {
        case let .progress(sessionID, progress):
            liveProgress[sessionID] = progress
        case let .sessionUpdated(session):
            upsert(session)
        case let .finished(session):
            upsert(session)
            liveProgress[session.id] = nil
            Task { await reloadUnmatched() }
        }
    }

    private func upsert(_ session: TransferSession) {
        if let i = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[i] = session
        } else {
            sessions.insert(session, at: 0)
        }
    }

    func reload() async {
        sessions = await coordinator.sessions().sorted { $0.createdAt > $1.createdAt }
        await reloadUnmatched()
    }

    private func reloadUnmatched() async {
        unmatched = await unmatchedStore.all().sorted { $0.createdAt > $1.createdAt }
    }

    /**
     * Foreground → resume what backgrounding paused and pick up shared items.
     * Background → keep running briefly under a background task, then pause
     * (checkpointing) before iOS suspends the app. Nothing promises more.
     */
    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            endBackgroundTask()
            let ids = pausedForBackground
            pausedForBackground = []
            if !ids.isEmpty {
                Task {
                    for id in ids { await coordinator.resume(id) }
                }
            }
            processPendingTransfers()
            Task { await refreshProviders() }
        case .background:
            let running = sessions.filter { $0.status == .running }.map(\.id)
            guard !running.isEmpty, backgroundTask == .invalid else { return }
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "OpenTune Transfer") { [weak self] in
                // Expiration runs on the main thread.
                MainActor.assumeIsolated {
                    self?.pauseForBackground()
                }
            }
        default:
            break
        }
    }

    private func pauseForBackground() {
        let running = sessions.filter { $0.status == .running }.map(\.id)
        pausedForBackground.formUnion(running)
        let task = backgroundTask
        Task {
            for id in running { await coordinator.pause(id) }
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
        backgroundTask = .invalid
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: - Providers

    func refreshProviders() async {
        let apple = await appleMusic.descriptor()
        let spotifyDescriptor = await spotify.descriptor()
        providers = Self.staticDescriptors(appleMusic: apple, spotify: spotifyDescriptor)
    }

    func descriptor(for id: TransferProviderID) -> TransferProviderDescriptor? {
        providers.first { $0.id == id }
    }

    /** The registry: connected services first, then file/link/text, then services OpenTune can't reach. */
    private static func staticDescriptors(
        appleMusic: TransferProviderDescriptor?, spotify: TransferProviderDescriptor?
    ) -> [TransferProviderDescriptor] {
        // Researched Nov 2026: Soundiiz's keyless Public Playlist Import API only creates import links *into*
        // Soundiiz (OpenTune isn't a destination), and its User API needs a paid Creator plan plus each user's
        // personal key, which must never be shared. TuneMyMusic publishes no developer API.
        let soundiizReason = String(localized: "Not available: Soundiiz has no API that lets OpenTune read your playlists (its free import API only sends playlists into Soundiiz, and its account API needs your own paid key). In Soundiiz, export a playlist as CSV, then use Import from File.")
        let tuneMyMusicReason = String(localized: "Not available: TuneMyMusic doesn't offer a developer API. In TuneMyMusic, choose \"Export to file\" as the destination, then use Import from File.")
        return [
            appleMusic ?? TransferProviderDescriptor(
                id: .appleMusic, displayName: TransferProviderID.appleMusic.displayName, systemImage: "music.note",
                summary: String(localized: "Your Apple Music library playlists."),
                availability: .requiresAuthorization, capabilities: [.playlists, .isrc, .artwork, .descriptions, .trackOrder]
            ),
            spotify ?? TransferProviderDescriptor(
                id: .spotify, displayName: TransferProviderID.spotify.displayName, systemImage: "dot.radiowaves.left.and.right",
                summary: String(localized: "Sign in to import your Spotify playlists and Liked Songs."),
                availability: .requiresAuthorization, capabilities: [.playlists, .favorites, .isrc, .artwork, .trackOrder],
                alternative: .spotifyExport
            ),
            TransferProviderDescriptor(
                id: .spotifyExport, displayName: TransferProviderID.spotifyExport.displayName, systemImage: "archivebox",
                summary: String(localized: "The “Account data” ZIP you request from Spotify's Privacy settings. Works without signing in."),
                availability: .available, capabilities: [.playlists, .favorites, .trackOrder]
            ),
            TransferProviderDescriptor(
                id: .file, displayName: String(localized: "Import from File"), systemImage: "doc.text",
                summary: String(localized: "CSV, JSON, TXT, M3U/M3U8, PLS, XSPF or an Apple Music / iTunes library XML."),
                availability: .available, capabilities: [.playlists, .trackOrder]
            ),
            TransferProviderDescriptor(
                id: .playlistLink, displayName: String(localized: "Import from Playlist Link"), systemImage: "link",
                summary: String(localized: "Paste a public Spotify or Apple Music playlist link."),
                availability: .available, capabilities: [.playlistLinks, .trackOrder]
            ),
            TransferProviderDescriptor(
                id: .text, displayName: String(localized: "Import from Text"), systemImage: "text.alignleft",
                summary: String(localized: "Paste a list of songs, one per line, like “Artist - Title”."),
                availability: .available, capabilities: [.playlists, .trackOrder]
            ),
            TransferProviderDescriptor(
                id: .soundiiz, displayName: TransferProviderID.soundiiz.displayName, systemImage: "square.stack.3d.up.slash",
                summary: String(localized: "Additional music services"),
                availability: .unavailable(reason: soundiizReason), capabilities: [], alternative: .file
            ),
            TransferProviderDescriptor(
                id: .tuneMyMusic, displayName: TransferProviderID.tuneMyMusic.displayName, systemImage: "square.stack.3d.up.slash",
                summary: String(localized: "Additional music services"),
                availability: .unavailable(reason: tuneMyMusicReason), capabilities: [], alternative: .file
            ),
        ]
    }

    /** The live provider for a connected service. */
    func connectedProvider(_ id: TransferProviderID) -> (any TransferSourceProvider)? {
        switch id {
        case .appleMusic: return appleMusic
        case .spotify: return spotify
        default: return nil
        }
    }

    func requestAppleMusicAuthorization() async {
        _ = await appleMusic.requestAuthorization()
        await refreshProviders()
    }

    func signInToSpotify() async throws {
        try await spotifyAuth.signIn()
        await refreshProviders()
    }

    func signOutOfSpotify() async {
        await spotifyAuth.signOut()
        await refreshProviders()
    }

    func playlists(from provider: any TransferSourceProvider) async throws -> [SourcePlaylist] {
        try await provider.playlists()
    }

    // MARK: - Files, links and text

    /**
     * Copies a picked or shared file into Transfers/Incoming (holding its
     * security scope only while copying) and parses the copy off the main actor.
     */
    func importFile(at url: URL, csvMapping: CSVColumnMapping? = nil) async throws -> ImportedTransferFile {
        let local = try await copyIncoming(url)
        let parsed = try await parse(localURL: local, csvMapping: csvMapping)
        return ImportedTransferFile(localURL: local, displayName: url.lastPathComponent, parsed: parsed)
    }

    /** Copies [url] into Transfers/Incoming, enforcing the size limits; returns the copy. */
    func copyIncoming(_ url: URL) async throws -> URL {
        let incoming = incomingDirectory
        return try await Task.detached(priority: .userInitiated) { () throws -> URL in
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            let isArchive = url.pathExtension.lowercased() == "zip"
            let limit = isArchive ? TransferLimits.maxArchiveBytes : TransferLimits.maxFileBytes
            if size > limit { throw TransferError.fileTooLarge(limitBytes: limit) }
            let folder = incoming.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(url.lastPathComponent.isEmpty ? "Import" : url.lastPathComponent)
            do {
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw TransferError.storage(error.localizedDescription)
            }
            return destination
        }.value
    }

    /** Deletes a copied incoming file once its import no longer needs it. */
    func discardIncoming(_ localURL: URL) {
        let folder = localURL.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL == incomingDirectory.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /** Parses an already-copied file again, e.g. after the user changes the CSV column mapping. */
    func parse(localURL: URL, csvMapping: CSVColumnMapping?) async throws -> ParsedImport {
        try await Task.detached(priority: .userInitiated) {
            try TransferFileImporter.parse(fileAt: localURL, csvMapping: csvMapping)
        }.value
    }

    /** The CSV header of a copied file, for the column-mapping editor. */
    func csvHeader(localURL: URL) async -> [String]? {
        await Task.detached(priority: .userInitiated) { () -> [String]? in
            guard let data = try? Data(contentsOf: localURL, options: .mappedIfSafe) else { return nil }
            return CSVTransferParser.header(of: data)
        }.value
    }

    func parseText(_ text: String, playlistName: String) -> ParsedImport {
        TransferFileImporter.parseText(text, playlistName: playlistName)
    }

    func fileProvider(for parsed: ParsedImport, providerID: TransferProviderID) -> any TransferSourceProvider {
        FileTransferProvider(parsed: parsed, providerID: providerID)
    }

    /** Validates a pasted link without the network; the message is safe to show. */
    func validateLink(_ string: String) -> Result<ResolvedPlaylistLink, TransferError> {
        PlaylistURLResolver.resolve(string)
    }

    /** A provider for one public playlist link (Spotify or Apple Music). */
    func linkProvider(for link: ResolvedPlaylistLink) -> any TransferSourceProvider {
        PlaylistLinkProviderFactory.provider(for: link, spotify: spotify)
    }

    // MARK: - Sessions

    /**
     * Loads every track of [playlists] from [provider] in source order (playlists that already
     * carry tracks, e.g. parsed files, are kept as they are). [onProgress] gets (done, total, name).
     */
    func loadTracks(
        from provider: any TransferSourceProvider, playlists: [SourcePlaylist],
        onProgress: @MainActor (Int, Int, String) -> Void
    ) async throws -> [SourcePlaylist] {
        var loaded: [SourcePlaylist] = []
        for (index, playlist) in playlists.enumerated() {
            try Task.checkCancellation()
            onProgress(index, playlists.count, playlist.name)
            var copy = playlist
            if copy.tracks == nil {
                copy.tracks = try await provider.tracks(for: playlist)
            }
            loaded.append(copy)
        }
        onProgress(playlists.count, playlists.count, "")
        return loaded
    }

    /** Creates a session from playlists with their tracks loaded and starts matching. Returns its id. */
    func startTransfer(
        providerID: TransferProviderID, title: String, playlists: [SourcePlaylist], options: TransferOptions
    ) async throws -> String {
        let session = try await coordinator.createSession(provider: providerID, title: title, playlists: playlists, options: options)
        upsert(session)
        await coordinator.start(session.id)
        return session.id
    }

    func session(_ id: String) -> TransferSession? { sessions.first { $0.id == id } }

    func progress(for id: String) -> TransferProgress? {
        liveProgress[id] ?? session(id)?.progress
    }

    func pause(_ id: String) async { await coordinator.pause(id) }
    func resume(_ id: String) async { await coordinator.resume(id) }
    func cancel(_ id: String) async { await coordinator.cancel(id) }
    func retryFailed(_ id: String) async { await coordinator.retryFailed(id) }

    func retry(_ id: String, playlistID: String, trackID: String) async throws {
        try await coordinator.retry(id, playlistID: playlistID, trackID: trackID)
    }

    func resolve(_ id: String, playlistID: String, trackID: String, decision: MatchDecision, song: Song?) async throws {
        try await coordinator.resolve(id, playlistID: playlistID, trackID: trackID, decision: decision, song: song)
    }

    func setOptions(_ id: String, _ options: TransferOptions) async throws {
        try await coordinator.setOptions(id, options)
    }

    @discardableResult
    func apply(_ id: String) async throws -> TransferReport {
        let report = try await coordinator.apply(id)
        await reload()
        return report
    }

    func undo(_ id: String) async throws {
        try await coordinator.undo(id)
        await reload()
    }

    func remove(_ id: String) async throws {
        try await coordinator.remove(id)
        sessions.removeAll { $0.id == id }
        liveProgress[id] = nil
        await reloadUnmatched()
    }

    /** Catalog search for review and Unmatched Music; candidates come back scored and explained. */
    func search(_ query: String, for track: SourceTrack) async throws -> [MatchCandidate] {
        try await engine.search(query, for: track)
    }

    // MARK: - Unmatched Music

    /** Puts [song] where the track belonged (or appends it to [fallbackPlaylistID]). Returns the playlist used. */
    @discardableResult
    func resolveUnmatched(_ item: UnmatchedTrack, with song: Song, fallbackPlaylistID: String?) async throws -> String? {
        let playlistID = try await unmatchedStore.resolve(id: item.id, with: song, fallbackPlaylistID: fallbackPlaylistID, writer: library)
        if playlistID != nil { await memory.remember(song, for: item.sourceTrack) }
        await reloadUnmatched()
        return playlistID
    }

    /** Runs the matcher again for an unmatched track and returns its fresh result. */
    func rematch(_ item: UnmatchedTrack) async throws -> TrackMatchResult {
        try await engine.match(item.sourceTrack)
    }

    func removeUnmatched(ids: Set<String>) async throws {
        try await unmatchedStore.remove(ids: ids)
        await reloadUnmatched()
    }

    func exportUnmatchedCSV(ids: Set<String>?) async -> Data {
        await unmatchedStore.exportCSV(ids: ids)
    }

    // MARK: - Export

    func export(_ playlists: [LocalPlaylist], format: TransferExportFormat) -> Data {
        TransferExporter.export(playlists, format: format)
    }

    // MARK: - Incoming items (Open in…, Share, links)

    /** Routes a URL handed to the app: a file → file import, an https playlist link → link import, `opentune://transfer…` → Transfer. */
    func handleIncoming(url: URL) {
        if url.isFileURL {
            Task {
                do {
                    let local = try await copyIncoming(url)
                    removeIfInInbox(url)
                    presentation = .wizard(TransferWizardSeed(
                        providerID: .file, incomingFile: IncomingTransferFile(localURL: local, displayName: url.lastPathComponent)))
                } catch {
                    incomingError = error.transferMessage
                }
            }
            return
        }
        let scheme = url.scheme?.lowercased()
        if scheme == "https" || scheme == "http" {
            presentation = .wizard(TransferWizardSeed(providerID: .playlistLink, link: url.absoluteString))
            return
        }
        if let link = OpenTuneDeepLink(url: url), case let .transfer(destination) = link {
            open(destination)
        }
    }

    /** "Open in OpenTune" copies land in Documents/Inbox; once copied into Transfers they aren't needed. */
    private func removeIfInInbox(_ url: URL) {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let inbox = documents.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.path
        if url.standardizedFileURL.path.hasPrefix(inbox + "/") { try? FileManager.default.removeItem(at: url) }
    }

    func open(_ destination: OpenTuneDeepLink.TransferDestination) {
        switch destination {
        case .hub: presentation = .hub
        case .center: presentation = .center
        case .unmatched: presentation = .unmatched
        }
    }

    /**
     * Items the share extension left in the App Group's "PendingTransfers" folder:
     * one JSON file per item, `{"kind": "url"|"file"|"text", "value": …}`, with a shared
     * file stored beside it (value = its file name). Each is consumed once.
     */
    func processPendingTransfers() {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID) else { return }
        let folder = container.appendingPathComponent("PendingTransfers", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]
        ) else { return }
        let manifests = entries.filter { $0.pathExtension.lowercased() == "json" }
            .sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
        // One wizard at a time: take the oldest; the rest wait for the next activation.
        guard let manifest = manifests.first else { return }
        defer { try? FileManager.default.removeItem(at: manifest) }
        guard let data = try? Data(contentsOf: manifest),
              let item = try? JSONDecoder().decode(PendingTransferItem.self, from: data) else { return }
        switch item.kind {
        case "url":
            if let url = URL(string: item.value) { handleIncoming(url: url) }
        case "text":
            presentation = .wizard(TransferWizardSeed(providerID: .text, text: item.value))
        case "file":
            let name = (item.value as NSString).lastPathComponent
            let fileURL = folder.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
            Task {
                do {
                    let local = try await copyIncoming(fileURL)
                    try? FileManager.default.removeItem(at: fileURL)
                    presentation = .wizard(TransferWizardSeed(
                        providerID: .file, incomingFile: IncomingTransferFile(localURL: local, displayName: name)))
                } catch {
                    try? FileManager.default.removeItem(at: fileURL)
                    incomingError = error.transferMessage
                }
            }
        default:
            break
        }
    }
}

private struct PendingTransferItem: Decodable {
    var kind: String
    var value: String
}

private extension URL {
    var creationDate: Date? { (try? resourceValues(forKeys: [.creationDateKey]))?.creationDate }
}

extension Error {
    /** The message to show for any transfer-stage error (never contains tokens). */
    var transferMessage: String {
        if let error = self as? TransferError { return error.userMessage }
        if let error = self as? TransferCoordinatorError { return error.userMessage }
        return localizedDescription
    }
}
