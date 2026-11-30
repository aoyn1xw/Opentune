import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/** What a transfer needs from its surroundings. */
package struct TransferDependencies: Sendable {
    package var registry: OpenShareProviderRegistry
    package var destination: any OpenShareDestination
    package var storage: OpenShareStorage
    package var store: TransferSessionStore
    package var http: OpenShareHTTPClient
    /** Signs the user in when a provider needs it and nobody did so beforehand (headless transfers). */
    package var authorization: (any OpenShareAuthorizationContext)?
    package var now: @Sendable () -> Date

    package init(
        registry: OpenShareProviderRegistry, destination: any OpenShareDestination, storage: OpenShareStorage,
        store: TransferSessionStore, http: OpenShareHTTPClient, authorization: (any OpenShareAuthorizationContext)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.registry = registry
        self.destination = destination
        self.storage = storage
        self.store = store
        self.http = http
        self.authorization = authorization
        self.now = now
    }
}

/**
 * The transfer state machine: the only code that mutates an `OpenShareTransferSession`.
 *
 * One engine owns one session. At most one run is active at a time (`start`, `retryFailed`,
 * `retry(itemID:)` and `resolve` are refused while one is). Catalog searches run concurrently,
 * bounded; insertions are serialized and positional, so the destination playlist keeps the
 * source order however the searches finish. A track becomes Done only after the destination
 * accepted its insertion. Every terminal outcome is journaled before it is reported.
 */
package actor TransferEngine {
    private enum Run: Sendable {
        /** Start, or continue after an interruption. */
        case full
        /** Run the automatic steps again for these item indices. */
        case retry([Int])
        /** Commit a catalog track the user picked for one item. */
        case manual(index: Int, track: OpenShareCatalogTrack)
    }

    private struct Ready {
        var track: OpenShareCatalogTrack
        var classification: OpenShareMatchClassification?
    }

    package private(set) var session: OpenShareTransferSession
    private let dependencies: TransferDependencies
    private var destination: any OpenShareDestination { dependencies.destination }

    private var subscribers: [UUID: AsyncStream<OpenShareTransferEvent>.Continuation] = [:]
    private var runTask: Task<Void, Never>?
    private var commitTask: Task<Void, Never>?
    private var counts: OpenShareTransferCounts
    private var ready: [Int: Ready] = [:]
    /** A failure that ends the whole run (playlist creation failed, storage failed). */
    private var fatalError: OpenShareError?
    private var unconfirmedIntent: TransferJournalEntry?
    private var journaledSinceCheckpoint = 0
    private var outstandingMatches = 0
    private var needsRecovery: Bool
    /** Queue indices waiting for a search slot in the active run, in the order they will be taken. */
    private var pendingTargets: [Int] = []
    /** True while the active run can still take songs sent back to the queue. */
    private var acceptsRequeue = false
    /** Queue indices of the active run that have no match outcome yet. */
    private var unsettledInRun: Set<Int> = []
    private var lastRetrieval = 0

    /** Journal entries between full checkpoints. */
    private static let checkpointInterval = 400
    /** Most tracks handed to the destination in one insertion. */
    private static let maxInsertBatch = 100
    private static let maxSourceArtworkBytes = 8 * 1024 * 1024

    package init(session: OpenShareTransferSession, unconfirmedIntent: TransferJournalEntry? = nil, dependencies: TransferDependencies) {
        var session = session
        // Nothing is in flight when an engine is created: whatever was is waiting again.
        for index in session.items.indices where session.items[index].state == .inProgress {
            session.items[index].state = .queued
            session.items[index].operation = nil
        }
        if session.status == .running { session.status = .interrupted }
        self.session = session
        self.dependencies = dependencies
        self.unconfirmedIntent = unconfirmedIntent
        self.counts = OpenShareTransferCounts(items: session.items)
        self.needsRecovery = session.destinationPlaylist != nil || session.playlistIDsBeforeCreation != nil
    }

    // MARK: - Observation

    /** Events from now on, preceded by the current session. Each caller gets its own stream. */
    package func events() -> AsyncStream<OpenShareTransferEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<OpenShareTransferEvent>.makeStream(bufferingPolicy: .unbounded)
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        continuation.yield(.session(session))
        return stream
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }

    private func emit(_ event: OpenShareTransferEvent) {
        for continuation in subscribers.values { continuation.yield(event) }
    }

    private func emitSession() {
        session.updatedAt = dependencies.now()
        emit(.session(session))
    }

    package var isRunning: Bool { runTask != nil }

    /** The result as of now; meaningful once the session is terminal. */
    package var result: OpenShareTransferResult { makeResult() }

    /** Waits for the active run, if any, to end. */
    package func waitUntilIdle() async {
        while let task = runTask { await task.value }
    }

    // MARK: - Commands

    /** Starts the transfer, or continues an interrupted one. Does nothing while a run is active. */
    package func start() throws {
        guard runTask == nil else { return }
        guard !session.status.isTerminal else {
            throw OpenShareError.invalidState("This transfer has already finished.")
        }
        launch(.full)
    }

    /**
     * Runs the automatic steps again for every track in the Error state, and for tracks never
     * processed because the transfer was cancelled or failed. A transfer that failed before its
     * tracklist was retrieved starts over from the provider.
     */
    package func retryFailed() throws {
        if runTask != nil {
            try requeueDuringRun(session.items.indices.filter { session.items[$0].state == .error })
            return
        }
        try requireIdleAndFinished()
        if session.items.isEmpty {
            session.retryCount += 1
            launch(.full)
            return
        }
        let targets = session.items.indices.filter { session.items[$0].state != .done }
        guard !targets.isEmpty else { throw OpenShareError.invalidState("There are no songs to retry.") }
        session.retryCount += 1
        launch(.retry(targets))
    }

    /** Runs the automatic steps again for one track in the Error state. */
    package func retry(itemID: String) throws {
        guard let index = session.items.firstIndex(where: { $0.id == itemID }), session.items[index].state != .done else {
            throw OpenShareError.invalidState("That song can't be retried.")
        }
        if runTask != nil {
            try requeueDuringRun(session.items[index].state == .error ? [index] : [])
            return
        }
        try requireIdleAndFinished()
        session.retryCount += 1
        launch(.retry([index]))
    }

    /** Commits [track], chosen by the user, for an item that isn't Done, at its original playlist position. */
    package func resolve(itemID: String, with track: OpenShareCatalogTrack) throws {
        try requireIdleAndFinished()
        guard let index = session.items.firstIndex(where: { $0.id == itemID }), session.items[index].state != .done else {
            throw OpenShareError.invalidState("That song has already been transferred.")
        }
        session.retryCount += 1
        launch(.manual(index: index, track: track))
    }

    /** Stops the active run. Committed tracks stay; unprocessed ones are reported as skipped. */
    package func cancel() {
        runTask?.cancel()
        commitTask?.cancel()
    }

    /** Records that the application has been told about the first completion. */
    package func acknowledgeCompletion() async {
        guard !session.completionDelivered else { return }
        session.completionDelivered = true
        await checkpoint()
        await preserveUnconfirmedIntent()
    }

    /** Sends failed songs back to the queue of the run that is still matching, so they are tried again in this run. */
    private func requeueDuringRun(_ indices: [Int]) throws {
        guard acceptsRequeue else {
            throw OpenShareError.invalidState("The transfer is finishing. Retry the failed songs when it is done.")
        }
        guard !indices.isEmpty else { throw OpenShareError.invalidState("There are no failed songs to retry.") }
        for index in indices {
            requeue(index)
            pendingTargets.append(index)
            unsettledInRun.insert(index)
        }
        outstandingMatches += indices.count
    }

    private func requireIdleAndFinished() throws {
        guard runTask == nil else { throw OpenShareError.invalidState("The transfer is still running.") }
        guard session.status.isTerminal else { throw OpenShareError.invalidState("The transfer hasn't finished yet.") }
    }

    private func launch(_ run: Run) {
        session.status = .running
        session.failureMessage = nil
        session.completedAt = nil
        fatalError = nil
        ready.removeAll()
        runTask = Task { await self.execute(run) }
    }

    // MARK: - Run

    private func execute(_ run: Run) async {
        let started = dependencies.now()
        emitSession()
        do {
            try dependencies.storage.prepare()
            // On disk from the first moment, so a run that never gets further is still listed as interrupted.
            await checkpoint()
            switch run {
            case .full:
                try await prepareSource()
                try await recoverIfNeeded()
                let targets = session.items.indices.filter { session.items[$0].state == .queued }
                try await process(targets)
            case let .retry(indices):
                try await recoverIfNeeded()
                for index in indices where session.items[index].state != .done {
                    mutate(index) { item in
                        item.state = .queued
                        item.operation = nil
                        item.failure = nil
                    }
                }
                try await process(indices.filter { session.items[$0].state == .queued })
            case let .manual(index, track):
                try await recoverIfNeeded()
                mutate(index) { item in
                    item.state = .inProgress
                    item.operation = .committing
                    item.failure = nil
                }
                ready[index] = Ready(track: track, classification: session.items[index].classification)
                await drainCommits()
                if let fatalError { throw fatalError }
            }
            try Task.checkCancellation()
            try await finalize()
        } catch {
            await commitTask?.value
            let mapped = OpenShareError.wrap(error) { .destination($0) }
            if let fatalError {
                await finishFailed(fatalError)
            } else if mapped == .cancelled || Task.isCancelled {
                await finishCancelled()
            } else {
                await finishFailed(mapped)
            }
        }
        session.activeDuration += max(0, dependencies.now().timeIntervalSince(started))
        await finishTerminal()
        runTask = nil
    }

    // MARK: Source

    private func prepareSource() async throws {
        guard session.items.isEmpty else { return }
        if let document = loadDocument() {
            adopt(document)
            return
        }
        guard let reference = session.reference, let provider = dependencies.registry.provider(for: session.provider) else {
            throw OpenShareError.providerUnavailable(
                provider: session.provider, reason: "\(session.provider.displayName) isn't available in this app."
            )
        }
        setStage(.connectingToProvider)
        var status = await provider.authorizationStatus()
        if status == .notAuthorized, let authenticator = provider.authenticator, let context = dependencies.authorization {
            try await authenticator.authorize(using: context)
            status = await provider.authorizationStatus()
        }
        switch status {
        case .notAuthorized: throw OpenShareError.authorizationRequired(provider: provider.id)
        case let .unavailable(reason): throw OpenShareError.providerUnavailable(provider: provider.id, reason: reason)
        case .notRequired, .authorized: break
        }
        try Task.checkCancellation()

        setStage(.retrievingPlaylist)
        let playlist = try await provider.playlist(for: reference) { [weak self] progress in
            Task { await self?.noteRetrieval(progress) }
        }
        try Task.checkCancellation()
        guard !playlist.tracks.isEmpty else {
            throw OpenShareError.notFound("Any song in this playlist that can be transferred")
        }

        setStage(.generatingDocument)
        adopt(try writeDocument(for: playlist))
        await checkpoint()
    }

    private func noteRetrieval(_ progress: OpenShareRetrievalProgress) {
        // Page callbacks hop onto the actor one by one; a late one must not move the count backwards.
        guard session.items.isEmpty, progress.loadedTracks >= lastRetrieval else { return }
        lastRetrieval = progress.loadedTracks
        if let total = progress.totalTracks, total > (session.reportedTotalTracks ?? 0) {
            session.reportedTotalTracks = total
        }
        if session.stage == .retrievingPlaylist { setStage(.retrievingTracks) }
        emit(.retrieval(progress))
    }

    /** Normalizes, validates and writes the playlist as this transfer's `.openshare` document, then reads it back. */
    private func writeDocument(for playlist: OpenSharePlaylist) throws -> OpenShareDocument {
        var playlist = playlist
        var seen = Set<String>()
        for index in playlist.tracks.indices {
            playlist.tracks[index].position = index
            if playlist.tracks[index].id.isEmpty || !seen.insert(playlist.tracks[index].id).inserted {
                // A repeated entry keeps its source identifier, so the generated document
                // still says which source track each occurrence is.
                if playlist.tracks[index].sourceID == nil, !playlist.tracks[index].id.isEmpty {
                    playlist.tracks[index].sourceID = playlist.tracks[index].id
                }
                playlist.tracks[index].id = UUID().uuidString
                seen.insert(playlist.tracks[index].id)
            }
        }
        if playlist.tracks.count > OpenShareLimits.maxTracksPerPlaylist {
            // The validator's track-count error decides this: cap only when being over
            // the limit is the playlist's only problem; anything else still fails.
            let report = OpenShareDocumentValidator.validate(OpenShareDocument(playlist: playlist, exportedAt: dependencies.now()))
            let blocking = report.errors.filter { $0.path != "playlist.tracks" }
            if !blocking.isEmpty {
                throw OpenShareError.validationFailed(blocking.map(OpenShareDocumentValidator.describe))
            }
            session.truncatedTrackCount = playlist.tracks.count - OpenShareLimits.maxTracksPerPlaylist
            playlist.tracks = Array(playlist.tracks.prefix(OpenShareLimits.maxTracksPerPlaylist))
        }
        let document = OpenShareDocument(playlist: playlist, exportedAt: dependencies.now())
        try OpenShareDocumentValidator.requireValid(document)
        let encoded = try OpenShareSerialization.encode(document, format: .openShare)
        let fileName = "\(session.id).\(OpenShareDocument.fileExtension)"
        guard let url = dependencies.storage.documentURL(fileName: fileName) else {
            throw OpenShareError.storage("Invalid transfer identifier.")
        }
        do {
            try encoded.data.write(to: url, options: .atomic)
        } catch {
            throw OpenShareError.storage("The Open Share file couldn't be written.")
        }
        session.documentFileName = fileName
        // The file on disk, not the provider response, is the canonical input from here on.
        guard let canonical = loadDocument() else {
            throw OpenShareError.storage("The Open Share file couldn't be read back.")
        }
        return canonical
    }

    private func loadDocument() -> OpenShareDocument? {
        guard let name = session.documentFileName, let url = dependencies.storage.documentURL(fileName: name),
              let data = try? OpenShareFileIO.read(url),
              let decoded = try? OpenShareSerialization.decode(data, filename: name, format: .openShare) else { return nil }
        return decoded.documents.first
    }

    private func adopt(_ document: OpenShareDocument) {
        let playlist = document.playlist
        session.playlistTitle = playlist.title
        session.playlistDescription = playlist.description
        session.playlistArtwork = playlist.artwork
        session.source = playlist.source
        session.possiblyTruncated = Self.metadataBool(playlist.metadata, key: "possiblyTruncated")
        let expectedTotal = Self.metadataCount(playlist.metadata, key: "expectedTotal")
        if expectedTotal > 0, expectedTotal > (session.reportedTotalTracks ?? 0) {
            session.reportedTotalTracks = expectedTotal
        }
        if session.reportedTotalTracks == nil, !session.possiblyTruncated {
            // A file is its own authority: what it holds is the whole source. A provider
            // playlist that stopped at its own page limit states no total, so it must not
            // be recorded as complete at the retrieved count.
            session.reportedTotalTracks = playlist.tracks.count
        }
        session.skippedEpisodeCount = Self.metadataCount(playlist.metadata, key: "skippedEpisodes")
        session.skippedUnavailableCount = Self.metadataCount(playlist.metadata, key: "skippedUnavailable")
        session.items = playlist.tracks.map(OpenShareTransferItem.init(track:))
        counts = OpenShareTransferCounts(items: session.items)
        emitSession()
    }

    // MARK: Recovery

    /**
     * After an interruption (or before a retry), makes the session agree with what the destination
     * really holds: adopts a playlist whose creation was never recorded, settles an insertion that was
     * announced but never confirmed, and re-queues tracks reported Done that the playlist doesn't contain.
     */
    private func recoverIfNeeded() async throws {
        guard needsRecovery || session.destinationPlaylist != nil else { return }
        needsRecovery = false
        let existing = try await wrapDestination { try await self.destination.playlists() }
        if session.destinationPlaylist == nil, let before = session.playlistIDsBeforeCreation {
            // Adopted only by the transfer id the creation request carried: a playlist that
            // merely shares the attempted name may belong to the user, not this transfer.
            let known = Set(before)
            session.destinationPlaylist = existing.first { $0.transferID == session.id && !known.contains($0.id) }
        }
        guard let playlist = session.destinationPlaylist else {
            unconfirmedIntent = nil
            return
        }
        guard existing.contains(where: { $0.id == playlist.id }) else {
            // The user deleted the playlist: everything it held has to be transferred again.
            session.destinationPlaylist = nil
            session.playlistIDsBeforeCreation = nil
            session.attemptedPlaylistName = nil
            unconfirmedIntent = nil
            for index in session.items.indices where session.items[index].state == .done { requeue(index) }
            await checkpoint()
            return
        }
        let actual = try await wrapDestination { try await self.destination.trackIDs(inPlaylist: playlist.id) }
        if case let .intent(itemIDs, tracks, classifications, index)? = unconfirmedIntent {
            // The insertion landed when the intent's tracks are where it put them, or when
            // the playlist holds exactly the committed tracks plus the intent's.
            let intentIDs = tracks.map(\.id)
            let inPlace = index + intentIDs.count <= actual.count
                && Array(actual[index..<(index + intentIDs.count)]) == intentIDs
            var expected = session.items.filter { $0.state == .done }.compactMap { $0.destinationTrack?.id }
            var exact = false
            if index <= expected.count {
                expected.insert(contentsOf: intentIDs, at: index)
                exact = expected == actual
            }
            if inPlace || exact {
                for (offset, itemID) in itemIDs.enumerated() {
                    guard let itemIndex = session.items.firstIndex(where: { $0.id == itemID }), offset < tracks.count else { continue }
                    mutate(itemIndex) { item in
                        item.state = .done
                        item.operation = nil
                        item.failure = nil
                        item.destinationTrack = tracks[offset]
                        item.classification = offset < classifications.count ? classifications[offset] : nil
                    }
                }
            }
        }
        unconfirmedIntent = nil
        reconcile(with: actual) { index in self.requeue(index) }
        await checkpoint()
    }

    /** Checks every Done item against the playlist's real contents (as a multiset); [missing] handles those not there. */
    private func reconcile(with actual: [String], missing: (Int) -> Void) {
        var available: [String: Int] = [:]
        for id in actual { available[id, default: 0] += 1 }
        for index in session.items.indices where session.items[index].state == .done {
            guard let id = session.items[index].destinationTrack?.id, let count = available[id], count > 0 else {
                missing(index)
                continue
            }
            available[id] = count - 1
        }
    }

    private func requeue(_ index: Int) {
        mutate(index) { item in
            item.state = .queued
            item.operation = nil
            item.failure = nil
            item.destinationTrack = nil
        }
    }

    // MARK: Matching

    private func process(_ targets: [Int]) async throws {
        guard !targets.isEmpty else { return }
        setStage(.preparingTransfer)
        let options = session.options
        let matcher = OpenShareMatchingEngine(
            catalog: destination, policy: options.matchingPolicy, maxConcurrentSearches: options.maxConcurrentSearches
        )
        setStage(.searchingCatalog)
        outstandingMatches = targets.count

        pendingTargets = targets
        unsettledInRun = Set(targets)
        acceptsRequeue = true
        defer {
            acceptsRequeue = false
            pendingTargets.removeAll()
            unsettledInRun.removeAll()
        }

        try await withThrowingTaskGroup(of: (Int, Result<OpenShareMatchResult, OpenShareError>).self) { group in
            var inFlight = 0
            func addNext() {
                guard !pendingTargets.isEmpty else { return }
                let index = pendingTargets.removeFirst()
                inFlight += 1
                let track = session.items[index].track
                group.addTask { [weak self] in
                    await self?.begin(index)
                    do {
                        let result = try await matcher.match(track, onSearchStarted: nil, onScoring: { [weak self] in
                            Task { await self?.noteScoring(index) }
                        })
                        return (index, .success(result))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        let mapped = OpenShareError.wrap(error) { .destination($0) }
                        if mapped == .cancelled { throw CancellationError() }
                        return (index, .failure(mapped))
                    }
                }
            }
            for _ in 0..<options.maxConcurrentSearches { addNext() }
            while let (index, outcome) = try await group.next() {
                inFlight -= 1
                outstandingMatches -= 1
                await handle(outcome, at: index)
                if let fatalError { throw fatalError }
                try Task.checkCancellation()
                // Songs sent back to the queue while this run is active are picked up here too.
                while inFlight < options.maxConcurrentSearches, !pendingTargets.isEmpty { addNext() }
            }
        }
        while let task = commitTask { await task.value }
        if let fatalError { throw fatalError }
    }

    private func begin(_ index: Int) {
        guard session.items[index].state == .queued, !Task.isCancelled else { return }
        mutate(index) { item in
            item.state = .inProgress
            item.operation = .searching
        }
    }

    private func noteScoring(_ index: Int) {
        // Arrives on its own task: ignore it once the item has moved on.
        guard session.items[index].state == .inProgress, session.items[index].operation == .searching else { return }
        if session.stage == .searchingCatalog { setStage(.matchingTracks) }
        mutate(index) { $0.operation = .matching }
    }

    private func handle(_ outcome: Result<OpenShareMatchResult, OpenShareError>, at index: Int) async {
        unsettledInRun.remove(index)
        defer { if !ready.isEmpty { startCommitting() } }
        guard session.items[index].state == .inProgress else { return }
        switch outcome {
        case let .success(result):
            if let accepted = result.accepted {
                ready[index] = Ready(track: accepted.track, classification: result.classification)
                mutate(index) { item in
                    item.operation = .committing
                    item.classification = result.classification
                    item.candidates = result.candidates
                    item.evidence = result.evidence
                }
                startCommitting()
            } else {
                await fail(index, Self.failure(for: result.classification), candidates: result.candidates, classification: result.classification, rejected: result.rejected)
            }
        case let .failure(error):
            let failure: OpenShareTrackFailure
            switch error {
            case .rateLimited: failure = OpenShareTrackFailure(reason: .providerRestriction)
            case .network: failure = OpenShareTrackFailure(reason: .networkFailure)
            default: failure = OpenShareTrackFailure(reason: .networkFailure, message: error.userMessage)
            }
            await fail(index, failure, candidates: [], classification: nil, rejected: [])
        }
        updateRunStage()
    }

    private static func failure(for classification: OpenShareMatchClassification) -> OpenShareTrackFailure {
        switch classification {
        case .unmatched: return OpenShareTrackFailure(reason: .notFound)
        case .ambiguous: return OpenShareTrackFailure(reason: .ambiguousMatch)
        case .rejected: return OpenShareTrackFailure(reason: .ambiguousMatch, message: "The closest matches failed verification.")
        case .unavailable: return OpenShareTrackFailure(reason: .unavailable)
        case .unsupported: return OpenShareTrackFailure(reason: .unsupportedTrack)
        case .exact, .highConfidence:
            return OpenShareTrackFailure(reason: .ambiguousMatch, message: "A likely match was found and needs your confirmation.")
        }
    }

    private func fail(
        _ index: Int, _ failure: OpenShareTrackFailure, candidates: [OpenShareMatchCandidate]?, classification: OpenShareMatchClassification?,
        rejected: [OpenShareMatchCandidate] = []
    ) async {
        mutate(index) { item in
            item.state = .error
            item.operation = nil
            item.failure = failure
            item.destinationTrack = nil
            if let candidates { item.candidates = candidates }
            if let classification { item.classification = classification }
            item.rejected = rejected
        }
        await journal([.failed(itemID: session.items[index].id, failure: failure)])
    }

    private func updateRunStage() {
        guard session.status == .running, session.stage != .creatingPlaylist else { return }
        if outstandingMatches > 0 {
            if session.stage != .matchingTracks { setStage(.matchingTracks) }
        } else if !ready.isEmpty, session.stage != .addingTracks {
            setStage(.addingTracks)
        }
    }

    // MARK: Committing

    private func startCommitting() {
        guard commitTask == nil else { return }
        commitTask = Task {
            await self.drainCommits()
            self.commitTask = nil
        }
    }

    /** Inserts everything that is ready, in playlist order, one insertion at a time. */
    private func drainCommits() async {
        let allowsDuplicates = destination.capabilities.contains(.duplicateTracks)
        while fatalError == nil, !Task.isCancelled, let first = ready.keys.min() {
            if !allowsDuplicates {
                // Which occurrence of a repeated song is kept must not depend on search timing: wait until
                // every earlier song of this run has an outcome, then let the earliest occurrence win.
                if let earliest = unsettledInRun.min(), earliest < first { return }
                let trackID = ready[first]?.track.id
                if session.items.contains(where: { $0.state == .done && $0.destinationTrack?.id == trackID }) {
                    ready[first] = nil
                    await fail(first, OpenShareTrackFailure(
                        reason: .insertionFailed,
                        message: "\(destination.identity.displayName) doesn't allow the same song twice in a playlist."
                    ), candidates: nil, classification: nil)
                    continue
                }
            }
            let playlistID: String
            do {
                playlistID = try await ensurePlaylist()
            } catch {
                fatalError = OpenShareError.wrap(error) { .destination($0) }
                runTask?.cancel()
                return
            }
            // A run: ready items in order with no committed item between them, so they land consecutively.
            var run = [first]
            var cursor = first + 1
            while allowsDuplicates, run.count < Self.maxInsertBatch, cursor < session.items.count, session.items[cursor].state != .done {
                if ready[cursor] != nil { run.append(cursor) }
                cursor += 1
            }
            await insert(run, into: playlistID)
            updateRunStage()
        }
    }

    private func insert(_ run: [Int], into playlistID: String) async {
        guard let first = run.first else { return }
        let entries = run.compactMap { index in ready[index].map { (index, $0) } }
        let position = committedCount(before: first)
        let tracks = entries.map(\.1.track)
        let itemIDs = entries.map { session.items[$0.0].id }
        let intentEntry = TransferJournalEntry.intent(
            itemIDs: itemIDs, tracks: tracks, classifications: entries.map(\.1.classification), index: position
        )
        let intentJournaled = await journal([intentEntry], mayCheckpoint: false)
        if !intentJournaled {
            // The journal is the only record of this insertion; keep it in memory so the
            // terminal checkpoint can still put it back on disk.
            unconfirmedIntent = intentEntry
        }
        do {
            try await destination.insert(tracks, at: position, intoPlaylist: playlistID)
            for (index, entry) in entries {
                ready[index] = nil
                mutate(index) { item in
                    item.state = .done
                    item.operation = nil
                    item.failure = nil
                    item.destinationTrack = entry.track
                    item.classification = entry.classification
                }
            }
            await journal([.committed(itemIDs: itemIDs)])
        } catch {
            if error is CancellationError || Task.isCancelled {
                // The destination may already have written these tracks, and the terminal
                // checkpoint is about to clear the journal that proves it: keep the intent
                // so recovery can recognise the inserted tracks instead of adding them again.
                unconfirmedIntent = intentEntry
                return
            }
            if entries.count > 1 {
                // Find the track the destination refused: the rest still go in.
                for (index, _) in entries where !Task.isCancelled { await insert([index], into: playlistID) }
                return
            }
            let message = OpenShareError.wrap(error) { .destination($0) }.userMessage
            ready[first] = nil
            await fail(first, OpenShareTrackFailure(reason: .insertionFailed, message: message), candidates: nil, classification: nil)
        }
    }

    /** How many committed tracks precede item [index]: where its track belongs in the destination playlist. */
    private func committedCount(before index: Int) -> Int {
        var count = 0
        for item in session.items[..<index] where item.state == .done { count += 1 }
        return count
    }

    private func ensurePlaylist() async throws -> String {
        if let playlist = session.destinationPlaylist { return playlist.id }
        let previousStage = session.stage
        setStage(.creatingPlaylist)
        let existing = try await wrapDestination { try await self.destination.playlists() }
        let base = Self.cleanName(session.customName) ?? Self.cleanName(session.playlistTitle) ?? "Transferred Playlist"
        let name = try Self.resolveName(base, existing: existing.map(\.name), policy: session.options.conflictPolicy)
        // Write-ahead: if the process dies inside createPlaylist, the next run can tell which playlist is ours.
        session.playlistIDsBeforeCreation = existing.map(\.id)
        session.attemptedPlaylistName = name
        await checkpoint()

        let capabilities = destination.capabilities
        let request = OpenSharePlaylistCreationRequest(
            transferID: session.id, name: name,
            description: session.options.preservesDescription && capabilities.contains(.playlistDescriptions) ? session.playlistDescription : nil,
            artwork: capabilities.contains(.playlistArtwork) ? await loadArtwork() : nil,
            source: session.source ?? OpenShareSource(provider: session.provider, url: session.sourceURL)
        )
        try Task.checkCancellation()
        let created = try await wrapDestination { try await self.destination.createPlaylist(request) }
        session.destinationPlaylist = created
        await checkpoint()
        setStage(previousStage == .creatingPlaylist ? .addingTracks : previousStage)
        return created.id
    }

    private func loadArtwork() async -> OpenSharePlaylistArtwork? {
        switch session.artworkSelection {
        case .none:
            return nil
        case let .custom(fileName):
            guard let url = dependencies.storage.artworkURL(fileName: fileName), let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
            return OpenSharePlaylistArtwork(imageData: data, origin: .custom)
        case .source:
            guard session.options.usesSourceArtwork, let url = session.playlistArtwork?.url,
                  let data = try? await dependencies.http.fetch(url, maxBytes: Self.maxSourceArtworkBytes), !data.isEmpty else { return nil }
            return OpenSharePlaylistArtwork(imageData: data, origin: .source)
        }
    }

    static func cleanName(_ name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(200))
    }

    /** [base], or "base (2)", "base (3)"… when taken and the policy asks for a unique name. */
    static func resolveName(_ base: String, existing: [String], policy: OpenShareConflictPolicy) throws -> String {
        func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let taken = Set(existing.map(key))
        guard taken.contains(key(base)) else { return base }
        switch policy {
        case .allowSameName:
            return base
        case .fail:
            throw OpenShareError.destination("A playlist named “\(base)” already exists.")
        case .uniqueName:
            var number = 2
            while taken.contains(key("\(base) (\(number))")) { number += 1 }
            return "\(base) (\(number))"
        }
    }

    // MARK: Finishing

    private func finalize() async throws {
        setStage(.finalizing)
        session.reconciliationUnverified = false
        if let playlist = session.destinationPlaylist {
            // Trust the destination over our own bookkeeping.
            do {
                let actual = try await destination.trackIDs(inPlaylist: playlist.id)
                var lost: [Int] = []
                reconcile(with: actual) { lost.append($0) }
                for index in lost {
                    await fail(index, OpenShareTrackFailure(
                        reason: .insertionFailed, message: "\(destination.identity.displayName) didn't keep this song in the playlist."
                    ), candidates: nil, classification: nil)
                }
            } catch {
                // The destination couldn't say what the playlist holds: the Done states
                // below are unconfirmed, and the result says so instead of claiming a check ran.
                session.reconciliationUnverified = true
            }
            if counts.done > 0 {
                try await wrapDestination { try await self.destination.commit(playlistID: playlist.id) }
            }
        }
        if counts.done == 0 {
            await removeEmptyPlaylist()
            session.status = .failed
            session.failureMessage = [partialRetrievalMessage(), "None of the songs could be matched in \(destination.identity.displayName)."]
                .compactMap { $0 }.joined(separator: " ")
        } else if counts.done == counts.total, !session.retrievalIncomplete {
            session.status = .completed
        } else {
            session.status = .completedWithErrors
            // A playlist that arrived incomplete must never read as a clean success:
            // the outcome and the message both say what is missing.
            if let message = partialRetrievalMessage() { session.failureMessage = message }
        }
    }

    private func finishCancelled() async {
        settleInFlight()
        if session.options.rollsBackEmptyPlaylistOnCancel, counts.done == 0 { await removeEmptyPlaylist() }
        session.status = .cancelled
    }

    private func finishFailed(_ error: OpenShareError) async {
        // A failed run must not list Done tracks it never confirmed: check what the
        // destination actually holds, and send back to the queue anything it doesn't.
        // When the destination can't answer, the Done states stay but are flagged
        // unverified on the result rather than reported as confirmed.
        if let playlist = session.destinationPlaylist {
            do {
                let actual = try await destination.trackIDs(inPlaylist: playlist.id)
                reconcile(with: actual) { index in self.requeue(index) }
            } catch {
                session.reconciliationUnverified = true
            }
        }
        settleInFlight()
        if counts.done == 0 { await removeEmptyPlaylist() }
        session.status = .failed
        session.failureMessage = error.userMessage
    }

    /** Whatever was in flight when the run stopped is waiting again; nothing stays "In Progress". */
    private func settleInFlight() {
        ready.removeAll()
        outstandingMatches = 0
        for index in session.items.indices where session.items[index].state == .inProgress {
            mutate(index) { item in
                item.state = .queued
                item.operation = nil
            }
        }
    }

    /** Rolls back a playlist this transfer created when nothing was committed to it. */
    private func removeEmptyPlaylist() async {
        guard let playlist = session.destinationPlaylist, destination.capabilities.contains(.rollback) else { return }
        guard (try? await destination.deletePlaylist(id: playlist.id)) != nil else { return }
        session.destinationPlaylist = nil
        session.playlistIDsBeforeCreation = nil
        session.attemptedPlaylistName = nil
    }

    private func finishTerminal() async {
        session.stage = .finished
        session.completedAt = dependencies.now()
        updateDocument()
        await checkpoint()
        await preserveUnconfirmedIntent()
        let result = makeResult()
        await dependencies.store.saveHistory(OpenShareHistoryEntry(result: result))
        emitSession()
        emit(.finished(result))
    }

    /** Records the outcome inside the generated document, or deletes the document when it may not be kept. */
    private func updateDocument() {
        guard let name = session.documentFileName, let url = dependencies.storage.documentURL(fileName: name) else { return }
        let providerRetention = dependencies.registry.provider(for: session.provider)?.metadataRetention ?? .allowed
        // Retries don't need the file (the queue is in the checkpoint), so it goes as soon as it may not be kept.
        guard providerRetention == .allowed, session.options.documentRetention == .keep else {
            try? FileManager.default.removeItem(at: url)
            session.documentFileName = nil
            return
        }
        guard var document = loadDocument() else { return }
        document.transfer = OpenShareTransferRecord(
            transferID: session.id, destination: destination.identity.displayName,
            destinationPlaylistID: session.destinationPlaylist?.id, destinationPlaylistName: session.destinationPlaylist?.name,
            completedAt: session.completedAt, outcome: session.outcome?.rawValue,
            transferredTrackIDs: session.items.filter { $0.state == .done }.map(\.id),
            unmatched: session.items.compactMap { item in
                guard item.state == .error, let failure = item.failure else { return nil }
                return OpenShareUnmatchedRecord(trackID: item.id, reason: failure.reason.rawValue, message: failure.message)
            }
        )
        if let encoded = try? OpenShareSerialization.encode(document, format: .openShare) {
            try? encoded.data.write(to: url, options: .atomic)
        }
    }

    private func makeResult() -> OpenShareTransferResult {
        var transferred: [OpenShareTransferredTrack] = []
        var failed: [OpenShareFailedTrack] = []
        var skipped = 0
        for item in session.items {
            switch item.state {
            case .done:
                if let destinationTrack = item.destinationTrack {
                    transferred.append(OpenShareTransferredTrack(source: item.track, destination: destinationTrack, classification: item.classification, evidence: item.evidence))
                }
            case .error:
                failed.append(OpenShareFailedTrack(
                    source: item.track, failure: item.failure ?? OpenShareTrackFailure(reason: .notFound), candidates: item.candidates,
                    classification: item.classification, rejected: item.rejected
                ))
            case .queued, .inProgress:
                skipped += 1
            }
        }
        var documentURL: URL?
        if let name = session.documentFileName, let url = dependencies.storage.documentURL(fileName: name),
           FileManager.default.fileExists(atPath: url.path) {
            documentURL = url
        }
        return OpenShareTransferResult(
            transferID: session.id, outcome: session.outcome ?? .failed,
            destinationPlaylistID: session.destinationPlaylist?.id,
            destinationPlaylistName: session.destinationPlaylist?.name ?? session.resolvedPlaylistName,
            sourceProvider: session.provider, sourceURL: session.sourceURL, totalTracks: session.items.count,
            transferredTracks: transferred, failedTracks: failed, skippedTrackCount: skipped, documentURL: documentURL,
            duration: session.activeDuration, completedAt: session.completedAt ?? dependencies.now(),
            failureMessage: session.failureMessage, revision: session.retryCount,
            reportedTotalTracks: session.reportedTotalTracks, truncatedTrackCount: session.truncatedTrackCount,
            skippedEpisodeCount: session.skippedEpisodeCount, skippedUnavailableCount: session.skippedUnavailableCount,
            retrievalIncomplete: session.retrievalIncomplete, reconciliationUnverified: session.reconciliationUnverified,
            possiblyTruncated: session.possiblyTruncated
        )
    }

    // MARK: - State helpers

    /** The single place an item changes: keeps the counts in step and reports the change. */
    private func mutate(_ index: Int, _ change: (inout OpenShareTransferItem) -> Void) {
        let before = session.items[index].state
        change(&session.items[index])
        let after = session.items[index].state
        if before != after {
            adjust(before, by: -1)
            adjust(after, by: 1)
        }
        emit(.item(session.items[index], counts: counts))
    }

    private func adjust(_ state: OpenShareTrackTransferState, by delta: Int) {
        switch state {
        case .queued: counts.queued += delta
        case .inProgress: counts.inProgress += delta
        case .done: counts.done += delta
        case .error: counts.failed += delta
        }
    }

    private func setStage(_ stage: OpenShareTransferStage) {
        guard session.stage != stage else { return }
        session.stage = stage
        emitSession()
    }

    /**
     * A checkpoint clears the journal, including the intent of an insertion that was
     * interrupted before it could be confirmed. Put that intent back on disk: without
     * it the next run cannot tell the track was already inserted and would add it again.
     */
    private func preserveUnconfirmedIntent() async {
        guard let intent = unconfirmedIntent else { return }
        try? await dependencies.store.append([intent], to: session.id)
    }

    /** What the user needs to know when the source held more than the transfer retrieved; nil when retrieval was complete. */
    private func partialRetrievalMessage() -> String? {
        var parts: [String] = []
        if let reported = session.reportedTotalTracks {
            let accounted = session.items.count + session.skippedEpisodeCount + session.skippedUnavailableCount
            if reported > accounted {
                parts.append("The playlist on \(session.provider.displayName) lists \(reported) songs, but only \(session.items.count) could be read.")
            }
        } else if session.skippedEpisodeCount > 0 || session.skippedUnavailableCount > 0 {
            let skipped = session.skippedEpisodeCount + session.skippedUnavailableCount
            parts.append("\(skipped) \(skipped == 1 ? "entry" : "entries") in the source playlist couldn't be read.")
        }
        if session.possiblyTruncated {
            parts.append("\(session.items.count) songs were retrieved — this playlist may contain more.")
        }
        if session.truncatedTrackCount > 0 {
            let dropped = session.truncatedTrackCount
            parts.append("\(dropped) \(dropped == 1 ? "song" : "songs") past the \(OpenShareLimits.maxTracksPerPlaylist)-song limit \(dropped == 1 ? "was" : "were") left out.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /** A whole-number count from playlist metadata (a provider's `skippedEpisodes`, …); 0 when absent. */
    private static func metadataCount(_ metadata: OpenShareMetadata?, key: String) -> Int {
        guard let value = metadata?[key], case let .number(number) = value else { return 0 }
        return max(0, Int(number))
    }

    /** A boolean flag from playlist metadata (a provider's `possiblyTruncated`, …); false when absent. */
    private static func metadataBool(_ metadata: OpenShareMetadata?, key: String) -> Bool {
        guard let value = metadata?[key], case let .bool(flag) = value else { return false }
        return flag
    }

    /** Appends to the journal; false when the entries couldn't be written. A full checkpoint (which clears the journal) never separates an intent from its confirmation. */
    @discardableResult
    private func journal(_ entries: [TransferJournalEntry], mayCheckpoint: Bool = true) async -> Bool {
        do {
            try await dependencies.store.append(entries, to: session.id)
        } catch {
            fatalError = fatalError ?? OpenShareError.wrap(error) { .storage($0) }
            return false
        }
        journaledSinceCheckpoint += entries.count
        if mayCheckpoint, journaledSinceCheckpoint >= Self.checkpointInterval { await checkpoint() }
        return true
    }

    private func checkpoint() async {
        session.updatedAt = dependencies.now()
        journaledSinceCheckpoint = 0
        do {
            try await dependencies.store.save(session)
        } catch {
            fatalError = fatalError ?? OpenShareError.wrap(error) { .storage($0) }
        }
    }

    private func wrapDestination<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw OpenShareError.wrap(error) { .destination($0) }
        }
    }
}
