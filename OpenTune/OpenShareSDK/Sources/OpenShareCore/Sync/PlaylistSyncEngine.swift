import Foundation

public struct OpenShareSyncPreview: Hashable, Sendable, Identifiable {
    public var id: String
    public var link: OpenShareSyncLink
    public var plan: OpenShareSyncPlan
    public var checkedAt: Date
    package var localCatalog: [OpenShareCatalogTrack]

    public var isUpToDate: Bool { plan.isEmpty }
}

public struct OpenShareSyncResult: Hashable, Sendable {
    public var link: OpenShareSyncLink
    public var outcome: OpenShareSyncOutcome
    public var changes: OpenShareSyncChangeSummary
    public var failedTracks: [OpenShareSyncTrack]
    public var message: String?
}

public struct OpenShareSyncProgress: Hashable, Sendable {
    public enum Stage: String, Hashable, Sendable {
        case readingSource
        case readingPlaylist
        case matching
        case applying
        case verifying

        public var label: String {
            switch self {
            case .readingSource: return "Reading source playlist"
            case .readingPlaylist: return "Reading your playlist"
            case .matching: return "Matching new songs"
            case .applying: return "Updating playlist"
            case .verifying: return "Verifying changes"
            }
        }
    }

    public var stage: Stage
    public var completed: Int
    public var total: Int?

    public init(stage: Stage, completed: Int = 0, total: Int? = nil) {
        self.stage = stage
        self.completed = completed
        self.total = total
    }
}

package actor PlaylistSyncEngine {
    package static let maxBackgroundLinks = 12
    private static let maxArtworkBytes = 8 * 1024 * 1024

    private let registry: OpenShareProviderRegistry
    private let store: SyncLinkStore
    private let http: OpenShareHTTPClient?
    private let searchLimiter: OpenShareSearchLimiter
    private let retry: OpenShareRetryPolicy
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var active: Set<String> = []
    private var backgroundRunning = false

    package init(
        registry: OpenShareProviderRegistry, store: SyncLinkStore, http: OpenShareHTTPClient?,
        searchLimiter: OpenShareSearchLimiter = .shared, retry: OpenShareRetryPolicy = .default,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) }
    ) {
        self.registry = registry
        self.store = store
        self.http = http
        self.searchLimiter = searchLimiter
        self.retry = retry
        self.now = now
        self.sleep = sleep
    }

    private func begin(_ linkID: String) throws {
        guard active.insert(linkID).inserted else {
            throw OpenShareError.invalidState("This playlist is already syncing.")
        }
    }

    private func end(_ linkID: String) {
        active.remove(linkID)
    }

    package func isSyncing(_ linkID: String) -> Bool { active.contains(linkID) }

    package func createLink(
        reference: OpenSharePlaylistReference, destinationPlaylistID: String, destination: any OpenShareDestination,
        policy: OpenShareSyncPolicy, matchingPolicy: OpenShareMatchingPolicy = .default
    ) async throws -> OpenShareSyncLink {
        guard reference.kind != .album else {
            throw OpenShareError.unsupportedOperation("Albums don't change, so they can't be kept in sync.")
        }
        let library = try destination.requirePlaylistLibrary()
        if await store.link(destination: destination.identity, playlistID: destinationPlaylistID) != nil {
            throw OpenShareError.invalidState("This playlist is already linked to a source.")
        }
        let source = try await OpenShareSourceLoader(registry: registry, retry: retry, sleep: sleep, now: now).load(reference)
        let contents = try await localContents(destinationPlaylistID, library: library, fallbackName: source.playlist.title)
        let state = OpenShareSyncSourceState(snapshot: source, provider: reference.provider)

        let verifier = OpenShareTrackVerificationEngine(policy: matchingPolicy)
        var buckets: [String: [Int]] = [:]
        for (index, track) in contents.catalogTracks.enumerated() {
            buckets[OpenShareTrackNormalizer.normalizedTitle(track.title), default: []].append(index)
        }
        var used = Set<Int>()
        var tracks: [OpenShareSyncTrack] = []
        for entry in state.entries {
            let candidates = (buckets[OpenShareTrackIdentity.titleKey(for: entry.track)] ?? []).filter { !used.contains($0) }
            guard !candidates.isEmpty else { continue }
            let result = verifier.verify(entry.track, candidates: candidates.map { contents.catalogTracks[$0] })
            guard let accepted = result.accepted, let index = candidates.first(where: { contents.catalogTracks[$0].id == accepted.track.id }) else { continue }
            used.insert(index)
            var track = entry.snapshotTrack
            track.destinationTrackID = accepted.track.id
            tracks.append(track)
        }
        let date = now()
        let link = OpenShareSyncLink(
            createdAt: date, reference: reference, sourceURL: reference.canonicalURL ?? source.playlist.source.url,
            destination: destination.identity, destinationPlaylistID: destinationPlaylistID, playlistName: contents.playlist.title,
            policy: policy,
            snapshot: OpenShareSyncSnapshot(
                name: state.name, description: OpenSharePlaylistDiff.clean(contents.playlist.description), artworkURL: state.artworkURL,
                tracks: tracks, isComplete: state.isComplete, reportedTotalTracks: state.reportedTotalTracks, takenAt: date
            ),
            acknowledgedLocalTrackIDs: contents.catalogTracks.indices.filter { !used.contains($0) }.map { contents.catalogTracks[$0].id }
        )
        try await store.save(link)
        return link
    }

    private func localContents(
        _ playlistID: String, library: any OpenSharePlaylistLibrary, fallbackName: String
    ) async throws -> OpenShareLibraryPlaylistContents {
        do {
            let contents = try await library.libraryPlaylist(id: playlistID)
            guard contents.catalogTracks.count == contents.playlist.tracks.count else {
                throw OpenShareError.destination("\(library.identity.displayName) returned an inconsistent playlist.")
            }
            return contents
        } catch {
            if error is CancellationError { throw error }
            if let playlists = try? await library.libraryPlaylists(), !playlists.contains(where: { $0.id == playlistID }) {
                throw OpenShareError.destinationPlaylistMissing(name: fallbackName)
            }
            throw OpenShareError.wrap(error) { .destination($0) }
        }
    }

    package func preview(
        linkID: String, destination: any OpenShareDestination, trigger: OpenShareSyncTrigger = .manual, deadline: Date? = nil,
        progress: (@Sendable (OpenShareSyncProgress) -> Void)? = nil
    ) async throws -> OpenShareSyncPreview {
        guard var link = await store.link(id: linkID) else { throw OpenShareError.syncLinkNotFound(id: linkID) }
        try begin(linkID)
        defer { end(linkID) }
        do {
            let library = try destination.requirePlaylistLibrary()
            guard link.destination == destination.identity else {
                throw OpenShareError.invalidState("This playlist belongs to a different library.")
            }
            progress?(OpenShareSyncProgress(stage: .readingSource))
            let loader = OpenShareSourceLoader(registry: registry, retry: trigger == .background ? .none : retry, sleep: sleep, now: now)
            let source = try await loader.load(link.reference, deadline: deadline) { retrieval in
                progress?(OpenShareSyncProgress(stage: .readingSource, completed: retrieval.loadedTracks, total: retrieval.totalTracks))
            }
            try Task.checkCancellation()
            progress?(OpenShareSyncProgress(stage: .readingPlaylist))
            let contents = try await localContents(link.destinationPlaylistID, library: library, fallbackName: link.playlistName)
            let local = OpenShareSyncLocalState(
                name: contents.playlist.title, description: contents.playlist.description,
                tracks: contents.catalogTracks.map { OpenShareSyncLocalTrack(id: $0.id, title: $0.title, artist: $0.artistText) }
            )
            let plan = OpenSharePlaylistDiff.plan(
                base: link.snapshot, baseLocalName: link.playlistName,
                source: OpenShareSyncSourceState(snapshot: source, provider: link.reference.provider), local: local,
                policy: link.policy, acknowledgedLocalTrackIDs: link.acknowledgedLocalTrackIDs,
                supportsArtwork: destination.capabilities.contains(.playlistArtwork),
                supportsDescriptions: destination.capabilities.contains(.playlistDescriptions)
            )
            let date = now()
            link.lastCheckedAt = date
            if plan.isEmpty {
                link.lastOutcome = .upToDate
                link.lastMessage = plan.incompleteReason
                link.pendingReview = nil
                if plan.sourceIsComplete { link.snapshot.isComplete = true }
            }
            try await store.save(link)
            return OpenShareSyncPreview(id: UUID().uuidString, link: link, plan: plan, checkedAt: date, localCatalog: contents.catalogTracks)
        } catch {
            let mapped = OpenShareError.wrap(error) { .network($0) }
            if mapped != .cancelled, !Task.isCancelled {
                await recordFailure(mapped, linkID: linkID, trigger: trigger)
            }
            throw mapped
        }
    }

    private func recordFailure(_ error: OpenShareError, linkID: String, trigger: OpenShareSyncTrigger) async {
        guard var link = await store.link(id: linkID) else { return }
        let outcome = OpenShareSyncOutcome.outcome(for: error)
        link.lastCheckedAt = now()
        link.lastOutcome = outcome
        link.lastMessage = error.userMessage
        try? await store.save(link)
        await store.appendHistory(OpenShareSyncHistoryEntry(
            linkID: linkID, playlistName: link.playlistName, date: now(), trigger: trigger, outcome: outcome, message: error.userMessage
        ))
    }

    package func apply(
        _ preview: OpenShareSyncPreview, decisions: OpenShareSyncDecisions, destination: any OpenShareDestination,
        trigger: OpenShareSyncTrigger = .manual, matchingPolicy: OpenShareMatchingPolicy = .default, maxConcurrentSearches: Int = 4,
        progress: (@Sendable (OpenShareSyncProgress) -> Void)? = nil
    ) async throws -> OpenShareSyncResult {
        let linkID = preview.link.id
        guard var link = await store.link(id: linkID) else { throw OpenShareError.syncLinkNotFound(id: linkID) }
        try begin(linkID)
        defer { end(linkID) }
        do {
            let result = try await performApply(
                preview, link: &link, decisions: decisions, destination: destination, trigger: trigger,
                matchingPolicy: matchingPolicy, maxConcurrentSearches: maxConcurrentSearches, progress: progress
            )
            return result
        } catch {
            let mapped = OpenShareError.wrap(error) { .destination($0) }
            if mapped != .cancelled, !Task.isCancelled {
                if case .syncConflictsUnresolved = mapped {} else { await recordFailure(mapped, linkID: linkID, trigger: trigger) }
            }
            throw mapped
        }
    }

    private func performApply(
        _ preview: OpenShareSyncPreview, link: inout OpenShareSyncLink, decisions: OpenShareSyncDecisions,
        destination: any OpenShareDestination, trigger: OpenShareSyncTrigger, matchingPolicy: OpenShareMatchingPolicy,
        maxConcurrentSearches: Int, progress: (@Sendable (OpenShareSyncProgress) -> Void)?
    ) async throws -> OpenShareSyncResult {
        let library = try destination.requirePlaylistLibrary()
        guard link.destination == destination.identity, link.snapshot == preview.link.snapshot, link.policy == preview.link.policy else {
            throw OpenShareError.invalidState("The sync link changed after the preview was made. Check for changes again.")
        }
        let plan = preview.plan
        let playlistID = link.destinationPlaylistID
        let composition = try OpenSharePlaylistDiff.compose(plan, decisions: decisions)

        progress?(OpenShareSyncProgress(stage: .readingPlaylist))
        let newIndices = composition.newSourceIndices
        let newTracks = newIndices.map { plan.source.entries[$0].track }
        progress?(OpenShareSyncProgress(stage: .matching, completed: 0, total: newTracks.count))
        let matches = try await OpenShareBulkMatcher.match(
            newTracks, in: destination, policy: matchingPolicy, maxConcurrentSearches: maxConcurrentSearches, limiter: searchLimiter
        ) { completed, total in
            progress?(OpenShareSyncProgress(stage: .matching, completed: completed, total: total))
        }
        try Task.checkCancellation()

        var matched: [Int: OpenShareCatalogTrack] = [:]
        var failures: [Int: OpenShareTrackFailure] = [:]
        for (offset, sourceIndex) in newIndices.enumerated() {
            if case let .success(result) = matches[offset], let accepted = result.accepted {
                matched[sourceIndex] = accepted.track
            } else {
                failures[sourceIndex] = OpenShareBulkMatcher.failure(for: matches[offset]) ?? OpenShareTrackFailure(reason: .notFound)
            }
        }

        let current = try await localContents(playlistID, library: library, fallbackName: link.playlistName)
        guard current.catalogTracks.map(\.id) == plan.local.tracks.map(\.id),
              current.playlist.title == plan.local.name, current.playlist.description == plan.local.description else {
            throw OpenShareError.invalidState("The playlist changed after the preview was made. Check for changes again.")
        }
        let original = current.catalogTracks

        let allowsDuplicates = destination.capabilities.contains(.duplicateTracks)
        var seen = Set<String>()
        var final: [OpenShareCatalogTrack] = []
        var finalSlots: [OpenShareSyncComposition.Slot] = []
        for slot in composition.slots {
            switch slot {
            case let .existing(localIndex):
                let track = original[localIndex]
                if !allowsDuplicates, !seen.insert(track.id).inserted { continue }
                final.append(track)
                finalSlots.append(slot)
            case let .new(sourceIndex):
                guard let track = matched[sourceIndex] else { continue }
                if !allowsDuplicates, !seen.insert(track.id).inserted {
                    matched[sourceIndex] = nil
                    failures[sourceIndex] = OpenShareTrackFailure(
                        reason: .insertionFailed, message: "\(destination.identity.displayName) doesn't allow the same song twice in a playlist."
                    )
                    continue
                }
                final.append(track)
                finalSlots.append(slot)
            }
        }

        let expected = final.map(\.id)
        let originalIDs = original.map(\.id)
        if expected != originalIDs {
            progress?(OpenShareSyncProgress(stage: .applying))
            try await write(final, slots: finalSlots, original: original, playlistID: playlistID, library: library)
            progress?(OpenShareSyncProgress(stage: .verifying))
            let actual = try? await library.trackIDs(inPlaylist: playlistID)
            if actual != expected {
                try await restore(original, playlistID: playlistID, library: library, reason: "\(library.identity.displayName) didn't keep the changes.")
            }
        }

        var notes: [String] = []
        var metadataFailed = false
        var artworkFailed = false
        var appliedMetadata = 0
        link.playlistName = current.playlist.title
        if composition.changesMetadata {
            var update = OpenSharePlaylistUpdate(
                name: composition.name, description: composition.description, updatesDescription: composition.updatesDescription
            )
            if let url = composition.artworkURL {
                if let data = try? await http?.fetch(url, maxBytes: Self.maxArtworkBytes), !data.isEmpty {
                    update.artwork = OpenSharePlaylistArtwork(imageData: data, origin: .source)
                } else {
                    artworkFailed = true
                    notes.append("The new cover couldn't be downloaded.")
                }
            }
            if !update.isEmpty {
                do {
                    try await library.updatePlaylist(id: playlistID, update)
                    appliedMetadata = (update.name != nil ? 1 : 0) + (update.updatesDescription ? 1 : 0) + (update.artwork != nil ? 1 : 0)
                    if let name = update.name { link.playlistName = name }
                } catch {
                    metadataFailed = true
                    notes.append("The playlist details couldn't be updated. \(OpenShareError.wrap(error) { .destination($0) }.userMessage)")
                }
            }
        }
        if decisions.mode == .full, !metadataFailed {
            link.snapshot.name = plan.source.name ?? link.snapshot.name
            link.snapshot.description = plan.source.description
            if !artworkFailed { link.snapshot.artworkURL = plan.source.artworkURL ?? link.snapshot.artworkURL }
        }
        if expected != originalIDs {
            try? await library.commit(playlistID: playlistID)
        }

        let baseByID = Dictionary(plan.base.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var entryForLocal: [Int: String] = [:]
        for (id, localIndex) in plan.pairedLocalIndex { entryForLocal[localIndex] = id }
        let sourceByID = Dictionary(plan.source.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var snapshot: [OpenShareSyncTrack] = []
        var placed = Set<String>()
        for slot in finalSlots {
            switch slot {
            case let .existing(localIndex):
                guard let id = entryForLocal[localIndex], var entry = baseByID[id] else { continue }
                if let fresh = sourceByID[id] {
                    entry.title = fresh.track.title
                    entry.artist = fresh.track.artistText
                    entry.durationMs = fresh.track.durationMs
                }
                snapshot.append(entry)
                placed.insert(id)
            case let .new(sourceIndex):
                var entry = plan.source.entries[sourceIndex].snapshotTrack
                entry.destinationTrackID = matched[sourceIndex]?.id
                snapshot.append(entry)
                placed.insert(entry.id)
            }
        }
        for sourceIndex in newIndices where failures[sourceIndex] != nil {
            var entry = plan.source.entries[sourceIndex].snapshotTrack
            guard placed.insert(entry.id).inserted else { continue }
            entry.failure = failures[sourceIndex]
            snapshot.append(entry)
        }
        let removedIDs = Set(decisions.mode == .full ? plan.removals.map(\.id) : [])
        for entry in plan.base where !placed.contains(entry.id) {
            if removedIDs.contains(entry.id) { continue }
            var kept = entry
            if composition.excludedEntryIDs.contains(entry.id) {
                kept.excludedLocally = true
                kept.destinationTrackID = nil
            } else if decisions.mode == .full, plan.sourceIsComplete, sourceByID[entry.id] == nil {
                continue
            }
            snapshot.append(kept)
            placed.insert(entry.id)
        }

        let date = now()
        link.snapshot.tracks = snapshot
        link.snapshot.takenAt = date
        link.snapshot.reportedTotalTracks = plan.source.reportedTotalTracks
        if decisions.mode == .full {
            link.snapshot.isComplete = plan.sourceIsComplete
            link.acknowledgedLocalTrackIDs = composition.keptLocalAdditionIndices.map { original[$0].id }
        }
        let addedCount = matched.count
        let removedCount = composition.removedLocalIndices.count
        let failedCount = failures.count
        var changes = OpenShareSyncChangeSummary(
            added: addedCount, removed: removedCount, moved: composition.movedCount,
            metadata: appliedMetadata, failed: failedCount
        )
        if failedCount > 0 {
            notes.append(failedCount == 1 ? "1 new song couldn't be matched." : "\(failedCount) new songs couldn't be matched.")
        }
        if let reason = plan.incompleteReason {
            notes.append("\(reason) Removed and reordered songs can't be detected until the whole playlist can be read.")
        }

        var outcome: OpenShareSyncOutcome = failedCount > 0 || !notes.isEmpty ? .appliedWithFailures : .applied
        if decisions.mode != .full {
            var remaining = plan.summary
            remaining.added = 0
            if remaining.isEmpty {
                link.pendingReview = nil
            } else {
                link.pendingReview = remaining
                if addedCount == 0, failedCount == 0 { outcome = .pendingReview }
                changes.conflicts = remaining.conflicts
            }
        } else {
            link.pendingReview = nil
        }
        if changes.isEmpty, failedCount == 0, outcome == .applied { outcome = .upToDate }
        link.lastSyncedAt = date
        link.lastCheckedAt = date
        link.lastOutcome = outcome
        link.lastMessage = notes.isEmpty ? nil : notes.joined(separator: " ")
        try await store.save(link)
        await store.appendHistory(OpenShareSyncHistoryEntry(
            linkID: link.id, playlistName: link.playlistName, date: date, trigger: trigger, outcome: outcome, changes: changes,
            message: link.lastMessage
        ))
        return OpenShareSyncResult(
            link: link, outcome: outcome, changes: changes, failedTracks: link.snapshot.failedTracks, message: link.lastMessage
        )
    }

    private func write(
        _ final: [OpenShareCatalogTrack], slots: [OpenShareSyncComposition.Slot], original: [OpenShareCatalogTrack],
        playlistID: String, library: any OpenSharePlaylistLibrary
    ) async throws {
        do {
            try await library.replaceTracks(inPlaylist: playlistID, with: final)
        } catch let error as OpenShareError {
            guard case .unsupportedOperation = error else {
                try await restore(original, playlistID: playlistID, library: library, reason: error.userMessage)
                return
            }
            let existing = slots.compactMap { slot -> Int? in
                if case let .existing(localIndex) = slot { return localIndex }
                return nil
            }
            guard existing == Array(original.indices) else { throw error }
            var position = 0
            var run: [OpenShareCatalogTrack] = []
            var runStart = 0
            do {
                for (slot, track) in zip(slots, final) {
                    if case .new = slot {
                        if run.isEmpty { runStart = position }
                        run.append(track)
                    } else if !run.isEmpty {
                        try await library.insert(run, at: runStart, intoPlaylist: playlistID)
                        run.removeAll()
                    }
                    position += 1
                }
                if !run.isEmpty { try await library.insert(run, at: runStart, intoPlaylist: playlistID) }
            } catch {
                let actual = try? await library.trackIDs(inPlaylist: playlistID)
                let detail = OpenShareError.wrap(error) { .destination($0) }.userMessage
                if actual == original.map(\.id) { throw OpenShareError.syncFailed(detail) }
                throw OpenShareError.destination("Some songs were added before an error stopped the sync. \(detail)")
            }
        } catch {
            if error is CancellationError { throw error }
            try await restore(
                original, playlistID: playlistID, library: library, reason: OpenShareError.wrap(error) { .destination($0) }.userMessage
            )
        }
    }

    private func restore(
        _ original: [OpenShareCatalogTrack], playlistID: String, library: any OpenSharePlaylistLibrary, reason: String
    ) async throws {
        let originalIDs = original.map(\.id)
        if let actual = try? await library.trackIDs(inPlaylist: playlistID), actual == originalIDs {
            throw OpenShareError.syncFailed(reason)
        }
        if library.capabilities.contains(.rollback), (try? await library.replaceTracks(inPlaylist: playlistID, with: original)) != nil,
           let actual = try? await library.trackIDs(inPlaylist: playlistID), actual == originalIDs {
            throw OpenShareError.syncFailed(reason)
        }
        throw OpenShareError.destination("The sync stopped partway and the playlist couldn't be restored. \(reason)")
    }

    package func runBackground(
        destination: any OpenShareDestination, deadline: Date, isCancelled: @escaping @Sendable () -> Bool,
        matchingPolicy: OpenShareMatchingPolicy = .default
    ) async -> [OpenShareSyncHistoryEntry] {
        guard !backgroundRunning, await store.settings().backgroundSyncEnabled else { return [] }
        backgroundRunning = true
        defer { backgroundRunning = false }
        let started = now()
        let links = await store.links()
            .filter { $0.includedInBackgroundSync && $0.destination == destination.identity }
            .sorted { ($0.lastCheckedAt ?? .distantPast) < ($1.lastCheckedAt ?? .distantPast) }
            .prefix(Self.maxBackgroundLinks)
        for link in links {
            if isCancelled() || Task.isCancelled || now() >= deadline { break }
            do {
                let preview = try await preview(linkID: link.id, destination: destination, trigger: .background, deadline: deadline)
                if preview.plan.isEmpty { continue }
                if isCancelled() || Task.isCancelled || now() >= deadline { break }
                if link.policy != .ask, !preview.plan.additions.isEmpty {
                    _ = try await apply(
                        preview, decisions: .additionsOnly, destination: destination, trigger: .background,
                        matchingPolicy: matchingPolicy, maxConcurrentSearches: 2
                    )
                } else {
                    try await markPending(preview)
                }
            } catch {
                let mapped = OpenShareError.wrap(error) { .network($0) }
                if mapped == .cancelled { break }
                if case .rateLimited = mapped { break }
                if case .network = mapped { break }
            }
        }
        return await store.history().filter { $0.trigger == .background && $0.date >= started }
    }

    private func markPending(_ preview: OpenShareSyncPreview) async throws {
        guard var link = await store.link(id: preview.link.id) else { return }
        let summary = preview.plan.summary
        let changed = link.pendingReview != summary
        link.pendingReview = summary
        link.lastOutcome = .pendingReview
        link.lastMessage = preview.plan.incompleteReason
        link.lastCheckedAt = now()
        try await store.save(link)
        if changed {
            await store.appendHistory(OpenShareSyncHistoryEntry(
                linkID: link.id, playlistName: link.playlistName, date: now(), trigger: .background, outcome: .pendingReview,
                changes: summary, message: "Waiting for your review."
            ))
        }
    }
}
