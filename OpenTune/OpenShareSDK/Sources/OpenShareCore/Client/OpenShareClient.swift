import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * The SDK's programmatic entry point: resolving links, reading and writing playlist files,
 * converting formats, matching, and running transfers without a user interface.
 *
 * Applications with a user interface present `OpenShareTransferView` (in the `OpenShare` module)
 * instead of driving transfers from here; see `Documentation/IntegrationPolicy.md`. The headless
 * transfer methods exist for command-line tools, automation, tests and platforms without SwiftUI.
 */
public final class OpenShareClient: Sendable {
    /** Source providers this client can use. Register more at any time. Kept in-package: applications use `register(_:)` and `provider(for:)`. */
    package let registry: OpenShareProviderRegistry
    package let storage: OpenShareStorage

    package let store: TransferSessionStore
    package let http: OpenShareHTTPClient
    private let resolver: OpenSharePlaylistResolver
    private let engines = EngineRegistry()

    /**
     * - Parameters:
     *   - providers: Source providers, e.g. `SpotifyEmbedProvider` and `AppleMusicPageProvider`.
     *   - storage: Where documents, checkpoints and history live. Defaults to `Application Support/OpenShare`.
     *   - urlSession: For short-link expansion and artwork downloads; nil uses an ephemeral session.
     */
    public init(providers: [any OpenShareProvider] = [], storage: OpenShareStorage = .applicationSupport, urlSession: URLSession? = nil) {
        registry = OpenShareProviderRegistry(providers: providers)
        self.storage = storage
        store = TransferSessionStore(storage: storage)
        let session = urlSession ?? URLSession(configuration: .ephemeral)
        http = OpenShareHTTPClient(session: session)
        resolver = OpenSharePlaylistResolver(registry: registry, session: urlSession)
        try? storage.prepare()
        storage.removeTemporaryFiles()
        Task { await store.pruneStorage() }
    }

    // MARK: - Providers

    /** Adds a source provider (or replaces the one with the same id). */
    public func register(_ provider: any OpenShareProvider) {
        registry.register(provider)
    }

    public func provider(for id: OpenShareProviderID) -> (any OpenShareProvider)? {
        registry.provider(for: id)
    }

    /** "Spotify and Apple Music"-style list of the registered providers, for messages. */
    public var supportedProvidersDescription: String { resolver.supportedProvidersDescription }

    public func authorizationStatus(for id: OpenShareProviderID) async -> OpenShareAuthorizationStatus {
        guard let provider = registry.provider(for: id) else {
            return .unavailable(reason: "\(id.displayName) isn't available in this app.")
        }
        return await provider.authorizationStatus()
    }

    /** Signs the user in to a provider that requires it. */
    public func authorize(_ id: OpenShareProviderID, using context: any OpenShareAuthorizationContext) async throws {
        guard let provider = registry.provider(for: id) else {
            throw OpenShareError.providerUnavailable(provider: id, reason: "\(id.displayName) isn't available in this app.")
        }
        guard provider.authorizationRequirement == .required else { return }
        guard let authenticator = provider.authenticator else {
            throw OpenShareError.providerUnavailable(provider: id, reason: "\(provider.displayName) sign-in isn't available in this app.")
        }
        try await authenticator.authorize(using: context)
    }

    public func signOut(of id: OpenShareProviderID) async {
        await registry.provider(for: id)?.authenticator?.signOut()
    }

    // MARK: - Resolution

    /** Classifies a pasted string without any network access. */
    public func detect(_ input: String) -> OpenShareLinkDetection {
        resolver.detect(input)
    }

    /** The provider a link belongs to, when it is a supported playlist or short link. */
    public func detectProvider(_ input: String) -> OpenShareProviderID? {
        switch resolver.detect(input) {
        case let .playlist(reference): return reference.provider
        case let .shortLink(provider, _): return provider
        case .empty, .invalid: return nil
        }
    }

    /** Validates a link and identifies its playlist, expanding supported short links safely. */
    public func resolve(_ input: String) async throws -> OpenSharePlaylistReference {
        try await resolver.resolve(input)
    }

    /** Title, artwork and track count of a playlist, where the provider offers them without the tracklist. */
    public func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary {
        try await requireProvider(reference.provider).summary(for: reference)
    }

    /** The playlist behind a link, with its complete accessible tracklist. The provider must already be authorized. */
    public func playlist(
        from input: String, progress: (@Sendable (OpenShareRetrievalProgress) -> Void)? = nil
    ) async throws -> OpenSharePlaylist {
        let reference = try await resolver.resolve(input)
        return try await playlist(for: reference, progress: progress)
    }

    public func playlist(
        for reference: OpenSharePlaylistReference, progress: (@Sendable (OpenShareRetrievalProgress) -> Void)? = nil
    ) async throws -> OpenSharePlaylist {
        let provider = try requireProvider(reference.provider)
        switch await provider.authorizationStatus() {
        case .notAuthorized: throw OpenShareError.authorizationRequired(provider: provider.id)
        case let .unavailable(reason): throw OpenShareError.providerUnavailable(provider: provider.id, reason: reason)
        case .notRequired, .authorized: break
        }
        return try await provider.playlist(for: reference, progress: progress).renumbered()
    }

    private func requireProvider(_ id: OpenShareProviderID) throws -> any OpenShareProvider {
        guard let provider = registry.provider(for: id) else {
            throw OpenShareError.providerUnavailable(provider: id, reason: "\(id.displayName) isn't available in this app.")
        }
        return provider
    }

    // MARK: - Documents

    /** Resolves a link and returns its playlist as a validated document, entirely in memory. */
    public func generateDocument(from input: String) async throws -> OpenShareDocument {
        let document = OpenShareDocument(playlist: try await playlist(from: input))
        try OpenShareDocumentValidator.requireValid(document)
        return document
    }

    /** Resolves a link and writes its playlist as a file of [format] into [directory]. */
    public func generateFile(
        from input: String, format: OpenShareFileFormat = .openShare, directory: URL
    ) async throws -> (document: OpenShareDocument, fileURL: URL) {
        let document = try await generateDocument(from: input)
        let encoded = try OpenShareSerialization.encode(document, format: format)
        return (document, try OpenShareFileIO.write(encoded, toDirectory: directory))
    }

    /** Reads a playlist file of any supported format; a file holding several playlists yields the first. */
    public func read(_ fileURL: URL) async throws -> OpenShareDocument {
        guard let first = try await readAll(fileURL).documents.first else {
            throw OpenShareError.malformedFile("The file doesn't contain a playlist.")
        }
        return first
    }

    /** Reads every playlist in a file, with the detected format and any warnings. */
    public func readAll(_ fileURL: URL) async throws -> OpenShareDecodedFile {
        let data = try OpenShareFileIO.read(fileURL)
        return try OpenShareSerialization.decode(data, filename: fileURL.lastPathComponent)
    }

    /** Encodes a document; the result's `lossReport` says what the format couldn't carry. */
    public func export(
        _ document: OpenShareDocument, format: OpenShareFileFormat, options: OpenShareEncodingOptions = .default
    ) async throws -> OpenShareEncodedFile {
        try OpenShareSerialization.encode(document, format: format, options: options)
    }

    /** Encodes a document and writes it into [directory] under a safe, unique file name. */
    public func export(
        _ document: OpenShareDocument, format: OpenShareFileFormat, toDirectory directory: URL,
        options: OpenShareEncodingOptions = .default
    ) async throws -> URL {
        try OpenShareFileIO.write(try OpenShareSerialization.encode(document, format: format, options: options), toDirectory: directory)
    }

    /** What converting [document] to [format] would lose, without converting. */
    public func conversionPreview(for document: OpenShareDocument, format: OpenShareFileFormat) -> OpenShareMetadataLossReport {
        OpenShareSerialization.lossReport(for: document, format: format)
    }

    /** Converts files to [format] in [directory]; one unreadable file doesn't stop the others. */
    public func convert(
        _ files: [URL], to format: OpenShareFileFormat, directory: URL, options: OpenShareEncodingOptions = .default
    ) async -> [OpenShareConversionResult] {
        await OpenShareConverter.convert(files: files, to: format, directory: directory, options: options)
    }

    public func validate(_ document: OpenShareDocument) -> OpenShareValidationReport {
        OpenShareDocumentValidator.validate(document)
    }

    /** Validates an `.openshare` file on disk. */
    public func validate(_ fileURL: URL) throws -> OpenShareValidationReport {
        OpenShareDocumentValidator.validate(data: try OpenShareFileIO.read(fileURL))
    }

    // MARK: - Matching

    /** Matches tracks against a catalog, in order, with bounded concurrency. Results line up with [tracks]. */
    public func match(
        _ tracks: [OpenShareTrack], in catalog: any OpenShareCatalogSearchProvider, policy: OpenShareMatchingPolicy = .default,
        maxConcurrentSearches: Int = 4
    ) async throws -> [OpenShareMatchResult] {
        let engine = OpenShareMatchingEngine(catalog: catalog, policy: policy, maxConcurrentSearches: maxConcurrentSearches)
        var results = [OpenShareMatchResult?](repeating: nil, count: tracks.count)
        try await withThrowingTaskGroup(of: (Int, OpenShareMatchResult).self) { group in
            var next = 0
            func add() {
                guard next < tracks.count else { return }
                let index = next
                next += 1
                group.addTask { (index, try await engine.match(tracks[index])) }
            }
            for _ in 0..<max(1, maxConcurrentSearches) { add() }
            while let (index, result) = try await group.next() {
                results[index] = result
                add()
            }
        }
        return results.map { $0 ?? OpenShareMatchResult(classification: .unmatched) }
    }

    // MARK: - Transfers (headless)

    /**
     * Transfers the playlist behind [input] into [destination] and returns when it has finished.
     * A transfer that ends without creating a playlist returns a result whose `outcome` is `.failed`;
     * only problems that prevent it from starting (an unsupported link, for example) are thrown.
     */
    public func transfer(
        from input: String, to destination: any OpenShareDestination, options: OpenShareTransferOptions = .automatic,
        playlistName: String? = nil, authorization: (any OpenShareAuthorizationContext)? = nil
    ) async throws -> OpenShareTransferResult {
        let handle = try await startTransfer(
            from: input, to: destination, options: options, playlistName: playlistName, authorization: authorization
        )
        return await handle.result()
    }

    /** Starts a transfer and returns a handle for observing progress, cancelling and awaiting the result. */
    public func startTransfer(
        from input: String, to destination: any OpenShareDestination, options: OpenShareTransferOptions = .automatic,
        playlistName: String? = nil, authorization: (any OpenShareAuthorizationContext)? = nil
    ) async throws -> OpenShareTransferHandle {
        let reference = try await resolver.resolve(input)
        let session = makeSession(
            reference: reference, destination: destination.identity, options: options, customName: playlistName,
            artworkSelection: options.usesSourceArtwork ? .source : .none
        )
        let engine = try await engine(for: session, destination: destination, authorization: authorization)
        let events = await engine.events()
        try await engine.start()
        return OpenShareTransferHandle(id: session.id, events: events, engine: engine)
    }

    /** Transfers a playlist document (for example one read from a file) into [destination]. */
    public func transfer(
        _ document: OpenShareDocument, to destination: any OpenShareDestination, options: OpenShareTransferOptions = .automatic,
        playlistName: String? = nil
    ) async throws -> OpenShareTransferResult {
        let handle = try await startTransfer(document, to: destination, options: options, playlistName: playlistName)
        return await handle.result()
    }

    public func startTransfer(
        _ document: OpenShareDocument, to destination: any OpenShareDestination, options: OpenShareTransferOptions = .automatic,
        playlistName: String? = nil
    ) async throws -> OpenShareTransferHandle {
        let engine = try await documentEngine(
            document, id: UUID().uuidString, destination: destination, options: options, customName: playlistName,
            artworkSelection: options.usesSourceArtwork ? .source : .none
        )
        let events = await engine.events()
        try await engine.start()
        return OpenShareTransferHandle(id: await engine.session.id, events: events, engine: engine)
    }

    /** Stores [document] as the canonical input of a new session and returns its engine, not yet started. */
    package func documentEngine(
        _ document: OpenShareDocument, id: String, destination: any OpenShareDestination, options: OpenShareTransferOptions,
        customName: String?, artworkSelection: OpenShareArtworkSelection
    ) async throws -> TransferEngine {
        var session = OpenShareTransferSession(
            id: id, sourceURL: document.playlist.source.url, reference: nil, provider: document.playlist.source.provider,
            destination: destination.identity, options: options, customName: TransferEngine.cleanName(customName),
            artworkSelection: artworkSelection
        )
        try storage.prepare()
        var canonical = document
        canonical.playlist = canonical.playlist.renumbered()
        canonical.transfer = nil
        try OpenShareDocumentValidator.requireValid(canonical)
        let fileName = "\(session.id).\(OpenShareDocument.fileExtension)"
        guard let url = storage.documentURL(fileName: fileName) else { throw OpenShareError.storage("Invalid transfer identifier.") }
        do {
            try OpenShareSerialization.encode(canonical, format: .openShare).data.write(to: url, options: .atomic)
        } catch let error as OpenShareError {
            throw error
        } catch {
            throw OpenShareError.storage("The Open Share file couldn't be written.")
        }
        session.documentFileName = fileName
        return try await engine(for: session, destination: destination, authorization: nil)
    }

    /** Stops a running transfer. Tracks already committed stay in the destination playlist. */
    public func cancelTransfer(id: String) async {
        await engines.engine(id)?.cancel()
    }

    /**
     * Continues a transfer that was interrupted (the process ended while it ran), or retries the
     * failed and unprocessed tracks of one that finished. The playlist already created is reused.
     */
    public func resumeTransfer(
        id: String, to destination: any OpenShareDestination, authorization: (any OpenShareAuthorizationContext)? = nil
    ) async throws -> OpenShareTransferHandle {
        guard let engine = try await restoredEngine(id: id, destination: destination, authorization: authorization) else {
            throw OpenShareError.transferNotFound(id: id)
        }
        let events = await engine.events()
        if await engine.session.status.isTerminal {
            try await engine.retryFailed()
        } else {
            try await engine.start()
        }
        return OpenShareTransferHandle(id: id, events: events, engine: engine)
    }

    // MARK: - History

    /** Every transfer with a checkpoint on disk, newest first. */
    public func transfers() async -> [OpenShareTransferSession] {
        var sessions: [OpenShareTransferSession] = []
        for stored in await store.allSessions() {
            if let engine = await engines.engine(stored.id) {
                sessions.append(await engine.session)
            } else {
                sessions.append(Self.settled(stored))
            }
        }
        return sessions
    }

    /** Transfers that stopped before finishing and can be continued with `resumeTransfer`. */
    public func resumableTransfers() async -> [OpenShareTransferSession] {
        await transfers().filter { $0.status == .interrupted || $0.status == .pending }
    }

    /** Finished transfers, newest first. */
    public func history() async -> [OpenShareHistoryEntry] {
        await store.history()
    }

    /** The generated `.openshare` document of a transfer, while it is still stored. */
    public func documentURL(forTransfer id: String) async -> URL? {
        guard let name = await session(id: id)?.documentFileName, let url = storage.documentURL(fileName: name),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /** Deletes a transfer's generated document but keeps its history. */
    public func deleteDocument(forTransfer id: String) async {
        if let url = await documentURL(forTransfer: id) { try? FileManager.default.removeItem(at: url) }
        var entries = await store.history()
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index].hasDocument = false
            await store.saveHistory(entries[index])
        }
    }

    /** Removes a transfer from history together with its checkpoint, artwork and generated document. Running transfers are cancelled first. */
    public func deleteTransfer(id: String) async {
        if let engine = await engines.engine(id) {
            await engine.cancel()
            await engine.waitUntilIdle()
            await engines.remove(id)
        }
        await store.delete(id)
    }

    public func session(id: String) async -> OpenShareTransferSession? {
        if let engine = await engines.engine(id) { return await engine.session }
        return (await store.load(id)?.session).map(Self.settled)
    }

    /** A stored session as it should be shown when nothing is running it: "running" on disk means it was interrupted. */
    private static func settled(_ session: OpenShareTransferSession) -> OpenShareTransferSession {
        var session = session
        if session.status == .running { session.status = .interrupted }
        for index in session.items.indices where session.items[index].state == .inProgress {
            session.items[index].state = .queued
            session.items[index].operation = nil
        }
        return session
    }

    // MARK: - Package interface for the official UI

    package func makeSession(
        reference: OpenSharePlaylistReference, destination: OpenShareDestinationIdentity, options: OpenShareTransferOptions,
        customName: String?, artworkSelection: OpenShareArtworkSelection, id: String = UUID().uuidString
    ) -> OpenShareTransferSession {
        OpenShareTransferSession(
            id: id, sourceURL: reference.canonicalURL, reference: reference, provider: reference.provider,
            destination: destination, options: options, customName: TransferEngine.cleanName(customName),
            artworkSelection: artworkSelection
        )
    }

    /** Stores a picked cover for a transfer about to start; returns the file name for `OpenShareArtworkSelection.custom`. */
    package func storeArtwork(_ data: Data, forTransfer id: String) throws -> String {
        try storage.prepare()
        let name = "\(id)-artwork"
        guard let url = storage.artworkURL(fileName: name) else { throw OpenShareError.storage("Invalid transfer identifier.") }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw OpenShareError.storage("The playlist cover couldn't be saved.")
        }
        return name
    }

    /**
     * The engine for a new session. Refuses a second transfer of the same playlist into the same
     * destination while one is running.
     */
    package func engine(
        for session: OpenShareTransferSession, destination: any OpenShareDestination,
        authorization: (any OpenShareAuthorizationContext)?
    ) async throws -> TransferEngine {
        let dependencies = TransferDependencies(
            registry: registry, destination: destination, storage: storage, store: store, http: http, authorization: authorization
        )
        return try await engines.register(TransferEngine(session: session, dependencies: dependencies))
    }

    /** The engine of a stored session: the live one when it exists, otherwise rebuilt from its checkpoint and journal. */
    package func restoredEngine(
        id: String, destination: any OpenShareDestination, authorization: (any OpenShareAuthorizationContext)?
    ) async throws -> TransferEngine? {
        if let live = await engines.engine(id) { return live }
        guard let loaded = await store.load(id) else { return nil }
        let dependencies = TransferDependencies(
            registry: registry, destination: destination, storage: storage, store: store, http: http, authorization: authorization
        )
        return try await engines.register(
            TransferEngine(session: loaded.session, unconfirmedIntent: loaded.unconfirmed, dependencies: dependencies)
        )
    }
}

/** A running (or finished) headless transfer. */
public struct OpenShareTransferHandle: Sendable {
    /** The transfer's identifier, for `cancelTransfer`, `resumeTransfer` and history. */
    public let id: String
    /** Live updates, starting with the current session. Iterate it from one task. */
    public let events: AsyncStream<OpenShareTransferEvent>
    private let engine: TransferEngine

    init(id: String, events: AsyncStream<OpenShareTransferEvent>, engine: TransferEngine) {
        self.id = id
        self.events = events
        self.engine = engine
    }

    /** Waits for the transfer to reach a terminal state and returns its result. */
    public func result() async -> OpenShareTransferResult {
        await engine.waitUntilIdle()
        await engine.acknowledgeCompletion()
        return await engine.result
    }

    public func cancel() async {
        await engine.cancel()
    }
}

/** Live engines by transfer id; guarantees one engine per session and one running transfer per playlist and destination. */
private actor EngineRegistry {
    private var engines: [String: TransferEngine] = [:]

    func engine(_ id: String) -> TransferEngine? { engines[id] }

    func remove(_ id: String) { engines[id] = nil }

    func register(_ engine: TransferEngine) async throws -> TransferEngine {
        let session = await engine.session
        if let existing = engines[session.id] { return existing }
        if let reference = session.reference {
            for other in engines.values {
                let running = await other.session
                if running.reference == reference, running.destination == session.destination, await other.isRunning {
                    throw OpenShareError.invalidState("This playlist is already being transferred.")
                }
            }
        }
        engines[session.id] = engine
        return engine
    }
}
