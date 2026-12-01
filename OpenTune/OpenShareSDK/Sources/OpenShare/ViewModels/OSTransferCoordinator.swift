#if canImport(SwiftUI)
import Foundation
import OpenShareCore
import SwiftUI

@MainActor
final class OSTransferCoordinator: ObservableObject {
    enum Screen: Equatable {
        case link, progress, finished
    }

    enum Preview: Equatable {
        case none
        case loading
        case loaded(OpenSharePlaylistSummary)
        case needsAuthorization(OpenShareProviderID)
        case unavailable(message: String, blocksTransfer: Bool)
    }

    enum ArtworkChoice: Equatable {
        case automatic
        case custom(Data)
    }

    @Published var urlText: String = "" {
        didSet { if urlText != oldValue { urlChanged() } }
    }
    @Published var nameText: String = ""
    @Published private(set) var detection: OpenShareLinkDetection = .empty
    @Published private(set) var preview: Preview = .none
    @Published var artwork: ArtworkChoice = .automatic
    @Published private(set) var isStarting = false
    @Published var startError: String?
    @Published private(set) var resumable: [OpenShareTransferSession] = []
    @Published private(set) var fileDocument: OpenShareDocument?
    @Published private(set) var fileWarnings: [String] = []

    @Published private(set) var screen: Screen = .link
    @Published private(set) var session: OpenShareTransferSession?
    @Published private(set) var counts = OpenShareTransferCounts()
    @Published private(set) var retrieval: OpenShareRetrievalProgress?
    @Published private(set) var rows: [OSQueueRow] = []
    @Published private(set) var visibleRows: [OSQueueRow] = []
    @Published var filter: OSQueueFilter = .all {
        didSet { if filter != oldValue { refreshVisibleRows() } }
    }
    @Published var followsActive = true
    @Published private(set) var activeRowID: String?
    @Published private(set) var result: OpenShareTransferResult?
    @Published private(set) var busyItemIDs: Set<String> = []
    @Published var actionError: String?
    @Published private(set) var customArtworkData: Data?
    @Published private(set) var syncLink: OpenShareSyncLink?
    @Published private(set) var keepsInSync = false

    let configuration: OpenShareConfiguration
    let client: OpenShareClient
    private let authorizationContext: any OpenShareAuthorizationContext

    private var engine: TransferEngine?
    private var eventsTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var visibleRefreshTask: Task<Void, Never>?
    private var countsCoalesceTask: Task<Void, Never>?
    private var stagedCounts: OpenShareTransferCounts?
    private var stagedActiveRowID: String?
    private var rowsByID: [String: OSQueueRow] = [:]
    private var deliveredCompletion = false
    private var showsProgressForRun = true

    init(
        configuration: OpenShareConfiguration, client: OpenShareClient? = nil,
        authorizationContext: (any OpenShareAuthorizationContext)? = nil
    ) {
        self.configuration = configuration
        self.client = client ?? configuration.client
        self.authorizationContext = authorizationContext ?? OSWebAuthorizationContext()
    }

    deinit {
        previewTask?.cancel()
        visibleRefreshTask?.cancel()
        countsCoalesceTask?.cancel()
    }

    var destinationName: String { configuration.destination.identity.displayName }

    func providerName(_ id: OpenShareProviderID) -> String {
        client.provider(for: id)?.displayName ?? id.displayName
    }

    var supportsCustomArtwork: Bool {
        configuration.capabilities.contains(.customArtwork) && configuration.destination.capabilities.contains(.playlistArtwork)
    }

    var detectedProvider: OpenShareProviderID? {
        if let fileDocument { return fileDocument.playlist.source.provider }
        switch detection {
        case let .playlist(reference): return reference.provider
        case let .shortLink(provider, _): return provider
        case .empty, .invalid: return nil
        }
    }

    var urlError: String? {
        if case let .invalid(error) = detection { return error.userMessage }
        return nil
    }

    var sourcePlaylistName: String? {
        if let fileDocument { return fileDocument.playlist.title.isEmpty ? nil : fileDocument.playlist.title }
        if case let .loaded(summary) = preview { return summary.title }
        return nil
    }

    var sourceArtworkURL: URL? {
        if let fileDocument { return fileDocument.playlist.artwork?.url }
        if case let .loaded(summary) = preview { return summary.artwork?.url }
        return nil
    }

    var canStart: Bool {
        guard !isStarting else { return false }
        if fileDocument != nil { return true }
        switch detection {
        case .playlist, .shortLink:
            if case let .unavailable(_, blocks) = preview, blocks { return false }
            return true
        case .empty, .invalid:
            return false
        }
    }

    var supportedProvidersText: String {
        let names = client.registry.providers.map(\.displayName)
        guard !names.isEmpty else { return "No playlist services are configured in this app." }
        return "Supports \(ListFormatter.localizedString(byJoining: names)) playlist links."
    }

    var displayPlaylistName: String {
        session?.resolvedPlaylistName ?? sourcePlaylistName ?? "Playlist"
    }

    var isRunning: Bool { session?.status == .running }

    func open(_ source: OpenShareTransferSource) async {
        switch source {
        case .none:
            break
        case let .link(link):
            urlText = link.trimmingCharacters(in: .whitespacesAndNewlines)
        case let .file(url):
            await loadFile(url)
        case let .transfer(id):
            await restore(id)
        }
        if configuration.capabilities.contains(.resumeInterrupted), screen == .link {
            resumable = await client.resumableTransfers().filter { $0.destination == configuration.destination.identity }
        }
    }

    private func loadFile(_ url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let decoded = try await client.readAll(url)
            guard let first = decoded.documents.first, !first.playlist.tracks.isEmpty else {
                throw OpenShareError.malformedFile("The file doesn't contain any songs.")
            }
            fileDocument = first
            fileWarnings = decoded.warnings
            if decoded.documents.count > 1 {
                fileWarnings.insert("This file holds \(decoded.documents.count) playlists. The first one, “\(first.playlist.title)”, will be transferred.", at: 0)
            }
        } catch {
            startError = OpenShareError.wrap(error) { .malformedFile($0) }.userMessage
        }
    }

    private func restore(_ id: String) async {
        do {
            guard let engine = try await client.restoredEngine(
                id: id, destination: configuration.destination, authorization: authorizationContext
            ) else {
                startError = OpenShareError.transferNotFound(id: id).userMessage
                return
            }
            let stored = await engine.session
            deliveredCompletion = stored.completionDelivered
            if case let .custom(fileName) = stored.artworkSelection {
                customArtworkData = try? Data(contentsOf: client.storage.sessionsDirectory.appendingPathComponent(fileName))
            }
            if stored.status.isTerminal {
                let stored = await engine.result
                attach(engine)
                if deliveredCompletion {
                    result = stored
                    screen = .finished
                    await refreshSyncLink()
                } else {
                    finish(with: stored)
                }
            } else {
                attach(engine)
                screen = .progress
                try await engine.start()
            }
        } catch {
            startError = OpenShareError.wrap(error) { .destination($0) }.userMessage
        }
    }

    func clearURL() {
        urlText = ""
    }

    func clearName() {
        nameText = ""
    }

    func editSourceName() {
        if let sourcePlaylistName { nameText = sourcePlaylistName }
    }

    private func urlChanged() {
        previewTask?.cancel()
        startError = nil
        let input = urlText
        detection = client.detect(input)
        switch detection {
        case .empty, .invalid:
            preview = .none
        case .playlist, .shortLink:
            preview = .loading
            previewTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { return }
                await self?.loadPreview(for: input)
            }
        }
    }

    private func loadPreview(for input: String) async {
        let outcome: Preview
        do {
            let reference = try await client.resolve(input)
            switch await client.authorizationStatus(for: reference.provider) {
            case .notAuthorized:
                outcome = .needsAuthorization(reference.provider)
            case let .unavailable(reason):
                outcome = .unavailable(message: reason, blocksTransfer: true)
            case .authorized, .notRequired:
                if client.provider(for: reference.provider)?.capabilities.contains(.summaries) == true {
                    outcome = .loaded(try await client.summary(for: reference))
                } else {
                    outcome = .none
                }
            }
        } catch {
            let mapped = OpenShareError.wrap(error)
            if mapped == .cancelled { return }
            switch mapped {
            case .invalidURL, .unsupportedProvider, .notAPlaylist, .notFound, .privateOrInaccessible, .providerUnavailable:
                outcome = .unavailable(message: mapped.userMessage, blocksTransfer: true)
            case .authorizationRequired(let provider):
                outcome = .needsAuthorization(provider)
            default:
                outcome = .unavailable(message: mapped.userMessage, blocksTransfer: false)
            }
        }
        guard !Task.isCancelled, input == urlText else { return }
        preview = outcome
    }

    func connectProvider() async {
        guard let provider = detectedProvider else { return }
        do {
            try await client.authorize(provider, using: authorizationContext)
            preview = .loading
            await loadPreview(for: urlText)
        } catch {
            let mapped = OpenShareError.wrap(error)
            if mapped != .authorizationCancelled { startError = mapped.userMessage }
        }
    }

    func startTransfer() async {
        guard canStart, engine == nil else { return }
        isStarting = true
        startError = nil
        defer { isStarting = false }
        do {
            let id = UUID().uuidString
            let options = configuration.options
            var selection: OpenShareArtworkSelection = options.usesSourceArtwork ? .source : .none
            if case let .custom(data) = artwork, supportsCustomArtwork {
                selection = .custom(fileName: try client.storeArtwork(data, forTransfer: id))
                customArtworkData = data
            }
            let engine: TransferEngine
            if let fileDocument {
                engine = try await client.documentEngine(
                    fileDocument, id: id, destination: configuration.destination, options: options,
                    customName: nameText, artworkSelection: selection
                )
            } else {
                let reference = try await client.resolve(urlText)
                switch await client.authorizationStatus(for: reference.provider) {
                case .notAuthorized:
                    try await client.authorize(reference.provider, using: authorizationContext)
                case let .unavailable(reason):
                    throw OpenShareError.providerUnavailable(provider: reference.provider, reason: reason)
                case .authorized, .notRequired:
                    break
                }
                let session = client.makeSession(
                    reference: reference, destination: configuration.destination.identity, options: options,
                    customName: nameText, artworkSelection: selection, id: id
                )
                engine = try await client.engine(for: session, destination: configuration.destination, authorization: authorizationContext)
            }
            previewTask?.cancel()
            attach(engine)
            screen = .progress
            try await engine.start()
        } catch {
            let mapped = OpenShareError.wrap(error) { .destination($0) }
            if mapped != .authorizationCancelled { startError = mapped.userMessage }
        }
    }

    func resume(_ session: OpenShareTransferSession) async {
        guard engine == nil else { return }
        await restore(session.id)
    }

    private func attach(_ engine: TransferEngine) {
        self.engine = engine
        eventsTask?.cancel()
        let configuration = configuration
        eventsTask = Task { [weak self] in
            let events = await engine.events()
            for await event in events {
                if Task.isCancelled { return }
                if let self {
                    self.handle(event)
                    continue
                }
                if case let .finished(result) = event {
                    if await engine.session.completionDelivered {
                        configuration.onResultUpdated?(result)
                    } else {
                        configuration.onCompletion?(result)
                        await engine.acknowledgeCompletion()
                    }
                    return
                }
                if await !engine.isRunning { return }
            }
        }
    }

    private func handle(_ event: OpenShareTransferEvent) {
        switch event {
        case let .session(updated):
            let structureChanged = updated.items.count != rows.count
            session = updated
            if structureChanged {
                rebuildRows(from: updated.items)
            }
            if updated.status == .running, showsProgressForRun, screen != .progress {
                screen = .progress
            }
        case let .item(item, newCounts):
            stagedCounts = newCounts
            if let row = rowsByID[item.id] {
                let stateChanged = row.item.state != item.state
                row.update(item)
                if item.state == .inProgress { stagedActiveRowID = item.id }
                if stateChanged, filter != .all { scheduleVisibleRefresh() }
            }
            scheduleCountsPublish()
        case let .retrieval(progress):
            retrieval = progress
        case let .finished(newResult):
            flushStagedProgress()
            finish(with: newResult)
        }
    }

    private func scheduleCountsPublish() {
        guard countsCoalesceTask == nil else { return }
        countsCoalesceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard let self, !Task.isCancelled else { return }
            self.countsCoalesceTask = nil
            self.flushStagedProgress()
        }
    }

    private func flushStagedProgress() {
        countsCoalesceTask?.cancel()
        countsCoalesceTask = nil
        if let pendingCounts = stagedCounts {
            stagedCounts = nil
            if counts != pendingCounts { counts = pendingCounts }
        }
        if let pendingActive = stagedActiveRowID {
            stagedActiveRowID = nil
            if activeRowID != pendingActive { activeRowID = pendingActive }
        }
    }

    private func rebuildRows(from items: [OpenShareTransferItem]) {
        var byID: [String: OSQueueRow] = [:]
        byID.reserveCapacity(items.count)
        let rebuilt = items.map { item -> OSQueueRow in
            let row = rowsByID[item.id] ?? OSQueueRow(item: item)
            row.update(item)
            byID[item.id] = row
            return row
        }
        rowsByID = byID
        rows = rebuilt
        counts = OpenShareTransferCounts(items: items)
        refreshVisibleRows()
    }

    private func refreshVisibleRows() {
        visibleRows = filter == .all ? rows : rows.filter { filter.includes($0.item.state) }
    }

    private func scheduleVisibleRefresh() {
        guard visibleRefreshTask == nil else { return }
        visibleRefreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !Task.isCancelled else { return }
            self.visibleRefreshTask = nil
            self.refreshVisibleRows()
        }
    }

    func refreshSyncLink() async {
        guard let id = result?.transferID ?? session?.id else { return }
        let link = await client.syncLink(forTransfer: id)
        syncLink = link
        keepsInSync = await client.syncSettings().backgroundSyncEnabled && link?.includedInBackgroundSync == true
    }

    func setKeepsInSync(_ enabled: Bool) {
        guard let link = syncLink else { return }
        keepsInSync = enabled
        Task {
            do {
                if enabled { try await client.setSyncSettings(OpenShareSyncSettings(backgroundSyncEnabled: true)) }
                try await client.setIncludedInBackgroundSync(enabled, forLink: link.id)
            } catch {
                actionError = OpenShareError.wrap(error) { .storage($0) }.userMessage
            }
            await refreshSyncLink()
        }
    }

    private func finish(with newResult: OpenShareTransferResult) {
        result = newResult
        Task { await refreshSyncLink() }
        busyItemIDs.removeAll()
        showsProgressForRun = true
        activeRowID = nil
        refreshVisibleRows()
        screen = .finished
        if deliveredCompletion {
            configuration.onResultUpdated?(newResult)
        } else {
            deliveredCompletion = true
            configuration.onCompletion?(newResult)
            if let engine {
                Task { await engine.acknowledgeCompletion() }
            }
        }
    }

    func cancelTransfer() {
        guard let engine else { return }
        Task { await engine.cancel() }
    }

    func retryFailed() async {
        guard let engine else { return }
        showsProgressForRun = true
        await run { try await engine.retryFailed() }
    }

    var canLoadNextBatch: Bool { session?.hasNextBatch == true && !isRunning && engine != nil }

    var nextBatchRange: (first: Int, last: Int?)? {
        guard let session, session.hasNextBatch else { return nil }
        let first = session.items.count + 1
        guard let total = result?.reportedTotalTracks, total >= first else { return (first, nil) }
        return (first, min(total, session.items.count + OpenShareTransferSession.batchSize))
    }

    func nextBatch() async {
        guard let engine, canLoadNextBatch else { return }
        showsProgressForRun = true
        await run { try await engine.loadNextBatch() }
    }

    func retry(itemID: String) async {
        guard let engine else { return }
        if isRunning {
            await run { try await engine.retry(itemID: itemID) }
            return
        }
        guard busyItemIDs.isEmpty else { return }
        showsProgressForRun = false
        busyItemIDs = [itemID]
        await run { try await engine.retry(itemID: itemID) }
    }

    func resolve(itemID: String, with track: OpenShareCatalogTrack) async {
        guard let engine, busyItemIDs.isEmpty else { return }
        showsProgressForRun = false
        busyItemIDs = [itemID]
        await run { try await engine.resolve(itemID: itemID, with: track) }
    }

    private func run(_ command: () async throws -> Void) async {
        actionError = nil
        do {
            try await command()
        } catch {
            busyItemIDs.removeAll()
            showsProgressForRun = true
            actionError = OpenShareError.wrap(error) { .destination($0) }.userMessage
        }
    }

    func item(id: String) -> OpenShareTransferItem? {
        rowsByID[id]?.item
    }

    func exportDocument(as format: OpenShareFileFormat) async throws -> OpenShareEncodedFile {
        guard let session else { throw OpenShareError.invalidState("There is nothing to export yet.") }
        if let url = await client.documentURL(forTransfer: session.id) {
            return try await client.export(try await client.read(url), format: format)
        }
        throw OpenShareError.storage("The Open Share file for this transfer is no longer stored.")
    }

    var canExportDocument: Bool {
        configuration.capabilities.contains(.documentExport) && result?.documentURL != nil
    }

    var transferReport: String {
        guard let result else { return "" }
        return OSTransferReport.text(for: result, source: providerName(result.sourceProvider), destination: destinationName)
    }

    func interfaceDismissed() {
        guard let session, session.status == .completed,
              client.provider(for: session.provider)?.metadataRetention == .transferOnly else { return }
        let client = client
        Task { await client.deleteTransfer(id: session.id) }
    }
}

enum OSTransferReport {
    static func text(for result: OpenShareTransferResult, source: String, destination: String) -> String {
        var lines: [String] = []
        let name = result.destinationPlaylistName ?? "Playlist"
        lines.append("Open Share transfer report")
        lines.append("Playlist: \(name)")
        lines.append("From: \(source)  To: \(destination)")
        lines.append("Outcome: \(outcomeTitle(result.outcome))")
        lines.append("Transferred \(result.transferredTracks.count) of \(result.totalTracks) songs; \(result.failedTracks.count) failed; \(result.skippedTrackCount) not processed.")
        if let message = result.failureMessage { lines.append(message) }
        if !result.failedTracks.isEmpty {
            lines.append("")
            lines.append("Songs that couldn't be transferred:")
            for failed in result.failedTracks {
                let artist = failed.source.artistText
                lines.append("\(failed.source.position + 1). \(failed.source.title)\(artist.isEmpty ? "" : " – \(artist)"): \(failed.failure.message)")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func outcomeTitle(_ outcome: OpenShareTransferOutcome) -> String {
        switch outcome {
        case .completed: return "Transfer Complete"
        case .completedWithErrors: return "Completed with Errors"
        case .failed: return "Transfer Failed"
        case .cancelled: return "Transfer Cancelled"
        }
    }
}
#endif
