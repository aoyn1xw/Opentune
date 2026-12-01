import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public final class OpenShareClient: Sendable {
    package let registry: OpenShareProviderRegistry
    package let storage: OpenShareStorage

    package let store: TransferSessionStore
    package let http: OpenShareHTTPClient
    package let searchLimiter: OpenShareSearchLimiter
    package let syncStore: SyncLinkStore
    package let syncEngine: PlaylistSyncEngine
    private let resolver: OpenSharePlaylistResolver
    private let engines = EngineRegistry()

    public init(providers: [any OpenShareProvider] = [], storage: OpenShareStorage = .applicationSupport, urlSession: URLSession? = nil) {
        registry = OpenShareProviderRegistry(providers: providers)
        self.storage = storage
        store = TransferSessionStore(storage: storage)
        let session = urlSession ?? URLSession(configuration: .ephemeral)
        http = OpenShareHTTPClient(session: session)
        searchLimiter = .shared
        syncStore = SyncLinkStore(storage: storage)
        syncEngine = PlaylistSyncEngine(registry: registry, store: syncStore, http: http, searchLimiter: .shared)
        resolver = OpenSharePlaylistResolver(registry: registry, session: urlSession)
        try? storage.prepare()
        storage.removeTemporaryFiles()
        Task { await store.pruneStorage() }
    }

    public func register(_ provider: any OpenShareProvider) {
        registry.register(provider)
    }

    public func provider(for id: OpenShareProviderID) -> (any OpenShareProvider)? {
        registry.provider(for: id)
    }

    public var supportedProvidersDescription: String { resolver.supportedProvidersDescription }

    public func authorizationStatus(for id: OpenShareProviderID) async -> OpenShareAuthorizationStatus {
        guard let provider = registry.provider(for: id) else {
            return .unavailable(reason: "\(id.displayName) isn't available in this app.")
        }
        return await provider.authorizationStatus()
    }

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

    public func detect(_ input: String) -> OpenShareLinkDetection {
        resolver.detect(input)
    }

    public func detectProvider(_ input: String) -> OpenShareProviderID? {
        switch resolver.detect(input) {
        case let .playlist(reference): return reference.provider
        case let .shortLink(provider, _): return provider
        case .empty, .invalid: return nil
        }
    }

    public func resolve(_ input: String) async throws -> OpenSharePlaylistReference {
        try await resolver.resolve(input)
    }

    public func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary {
        try await requireProvider(reference.provider).summary(for: reference)
    }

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

    public func generateDocument(from input: String) async throws -> OpenShareDocument {
        let document = OpenShareDocument(playlist: try await playlist(from: input))
        try OpenShareDocumentValidator.requireValid(document)
        return document
    }

    public func generateFile(
        from input: String, format: OpenShareFileFormat = .openShare, directory: URL
    ) async throws -> (document: OpenShareDocument, fileURL: URL) {
        let document = try await generateDocument(from: input)
        let encoded = try OpenShareSerialization.encode(document, format: format)
        return (document, try OpenShareFileIO.write(encoded, toDirectory: directory))
    }

    public func read(_ fileURL: URL) async throws -> OpenShareDocument {
        guard let first = try await readAll(fileURL).documents.first else {
            throw OpenShareError.malformedFile("The file doesn't contain a playlist.")
        }
        return first
    }

    public func readAll(_ fileURL: URL) async throws -> OpenShareDecodedFile {
        let data = try OpenShareFileIO.read(fileURL)
        return try OpenShareSerialization.decode(data, filename: fileURL.lastPathComponent)
    }

    public func export(
        _ document: OpenShareDocument, format: OpenShareFileFormat, options: OpenShareEncodingOptions = .default
    ) async throws -> OpenShareEncodedFile {
        try OpenShareSerialization.encode(document, format: format, options: options)
    }

    public func export(
        _ document: OpenShareDocument, format: OpenShareFileFormat, toDirectory directory: URL,
        options: OpenShareEncodingOptions = .default
    ) async throws -> URL {
        try OpenShareFileIO.write(try OpenShareSerialization.encode(document, format: format, options: options), toDirectory: directory)
    }

    public func conversionPreview(for document: OpenShareDocument, format: OpenShareFileFormat) -> OpenShareMetadataLossReport {
        OpenShareSerialization.lossReport(for: document, format: format)
    }

    public func convert(
        _ files: [URL], to format: OpenShareFileFormat, directory: URL, options: OpenShareEncodingOptions = .default
    ) async -> [OpenShareConversionResult] {
        await OpenShareConverter.convert(files: files, to: format, directory: directory, options: options)
    }

    public func validate(_ document: OpenShareDocument) -> OpenShareValidationReport {
        OpenShareDocumentValidator.validate(document)
    }

    public func validate(_ fileURL: URL) throws -> OpenShareValidationReport {
        OpenShareDocumentValidator.validate(data: try OpenShareFileIO.read(fileURL))
    }

    public func match(
        _ tracks: [OpenShareTrack], in catalog: any OpenShareCatalogSearchProvider, policy: OpenShareMatchingPolicy = .default,
        maxConcurrentSearches: Int = 4
    ) async throws -> [OpenShareMatchResult] {
        let engine = OpenShareMatchingEngine(
            catalog: catalog, policy: policy, maxConcurrentSearches: maxConcurrentSearches, limiter: searchLimiter
        )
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

    public func transfer(
        from input: String, to destination: any OpenShareDestination, options: OpenShareTransferOptions = .automatic,
        playlistName: String? = nil, authorization: (any OpenShareAuthorizationContext)? = nil
    ) async throws -> OpenShareTransferResult {
        let handle = try await startTransfer(
            from: input, to: destination, options: options, playlistName: playlistName, authorization: authorization
        )
        return await handle.result()
    }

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

    public func cancelTransfer(id: String) async {
        await engines.engine(id)?.cancel()
    }

    public func transferNextBatch(
        id: String, to destination: any OpenShareDestination, authorization: (any OpenShareAuthorizationContext)? = nil
    ) async throws -> OpenShareTransferHandle {
        guard let engine = try await restoredEngine(id: id, destination: destination, authorization: authorization) else {
            throw OpenShareError.transferNotFound(id: id)
        }
        let events = await engine.events()
        try await engine.loadNextBatch()
        return OpenShareTransferHandle(id: id, events: events, engine: engine)
    }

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

    public func resumableTransfers() async -> [OpenShareTransferSession] {
        await transfers().filter { $0.status == .interrupted || $0.status == .pending }
    }

    public func history() async -> [OpenShareHistoryEntry] {
        await store.history()
    }

    public func documentURL(forTransfer id: String) async -> URL? {
        guard let name = await session(id: id)?.documentFileName, let url = storage.documentURL(fileName: name),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    public func deleteDocument(forTransfer id: String) async {
        if let url = await documentURL(forTransfer: id) { try? FileManager.default.removeItem(at: url) }
        var entries = await store.history()
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index].hasDocument = false
            await store.saveHistory(entries[index])
        }
    }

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

    private static func settled(_ session: OpenShareTransferSession) -> OpenShareTransferSession {
        var session = session
        if session.status == .running { session.status = .interrupted }
        for index in session.items.indices where session.items[index].state == .inProgress {
            session.items[index].state = .queued
            session.items[index].operation = nil
        }
        return session
    }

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

    package func engine(
        for session: OpenShareTransferSession, destination: any OpenShareDestination,
        authorization: (any OpenShareAuthorizationContext)?
    ) async throws -> TransferEngine {
        let dependencies = TransferDependencies(
            registry: registry, destination: destination, storage: storage, store: store, http: http,
            searchLimiter: searchLimiter, authorization: authorization, syncStore: syncStore
        )
        return try await engines.register(TransferEngine(session: session, dependencies: dependencies))
    }

    package func restoredEngine(
        id: String, destination: any OpenShareDestination, authorization: (any OpenShareAuthorizationContext)?
    ) async throws -> TransferEngine? {
        if let live = await engines.engine(id) { return live }
        guard let loaded = await store.load(id) else { return nil }
        let dependencies = TransferDependencies(
            registry: registry, destination: destination, storage: storage, store: store, http: http,
            searchLimiter: searchLimiter, authorization: authorization, syncStore: syncStore
        )
        return try await engines.register(
            TransferEngine(session: loaded.session, unconfirmedIntent: loaded.unconfirmed, dependencies: dependencies)
        )
    }
}

public struct OpenShareTransferHandle: Sendable {
    public let id: String
    public let events: AsyncStream<OpenShareTransferEvent>
    private let engine: TransferEngine

    init(id: String, events: AsyncStream<OpenShareTransferEvent>, engine: TransferEngine) {
        self.id = id
        self.events = events
        self.engine = engine
    }

    public func result() async -> OpenShareTransferResult {
        await engine.waitUntilIdle()
        await engine.acknowledgeCompletion()
        return await engine.result
    }

    public func cancel() async {
        await engine.cancel()
    }
}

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
