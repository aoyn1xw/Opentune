import Foundation

/**
 * Runs transfers: matches source tracks with bounded concurrency, checkpoints
 * every session to `TransferSessionStore`, holds uncertain matches for review,
 * writes playlists through `TransferLibraryWriting` exactly once each, records
 * what it couldn't import in `UnmatchedTrackStore`, and can undo what it wrote.
 *
 * Events: `.progress` (throttled to about 5 per second while matching or applying),
 * `.sessionUpdated` after state changes, and `.finished` when a run ends in
 * `.awaitingReview`, `.failed`, `.completed` or `.cancelled` (a pause sends `.sessionUpdated`).
 */
public actor TransferCoordinator {
    /** Matching results between checkpoints. */
    static let checkpointInterval = 25
    /** Minimum seconds between progress events. */
    static let progressInterval: TimeInterval = 0.2

    private enum StopReason { case pause, cancel }

    private struct Run {
        let token: UUID
        var task: Task<Void, Never>?
        var stop: StopReason?
    }

    private enum MatchOutcome: Sendable {
        case matched(playlistID: String, track: SourceTrack, result: TrackMatchResult)
        case failed(playlistID: String, track: SourceTrack, message: String)
        case cancelled
    }

    private let store: TransferSessionStore
    private let unmatched: UnmatchedTrackStore
    private let matcher: any TrackMatching
    private let writer: any TransferLibraryWriting
    private let memory: (any TransferMatchMemory)?
    private let maxConcurrentMatches: Int
    private nonisolated let broadcaster = TransferEventBroadcaster()

    /** Sessions this coordinator has loaded or changed; may hold work newer than the last checkpoint. */
    private var live: [String: TransferSession] = [:]
    private var runs: [String: Run] = [:]
    private var applying: Set<String> = []
    private var lastProgressEvent: [String: Date] = [:]

    public init(
        store: TransferSessionStore, unmatched: UnmatchedTrackStore, matcher: any TrackMatching,
        writer: any TransferLibraryWriting, memory: (any TransferMatchMemory)? = nil, maxConcurrentMatches: Int = 4
    ) {
        self.store = store
        self.unmatched = unmatched
        self.matcher = matcher
        self.writer = writer
        self.memory = memory
        self.maxConcurrentMatches = max(1, maxConcurrentMatches)
    }

    /** A new stream of events; any number of subscribers may listen at once. */
    public nonisolated func events() -> AsyncStream<TransferEvent> { broadcaster.stream() }

    // MARK: Sessions

    public func sessions() -> [TransferSession] {
        store.files.all().map { live[$0.id] ?? $0 }
    }

    public func session(_ id: String) -> TransferSession? { current(id) }

    public func createSession(
        provider: TransferProviderID, title: String, playlists: [SourcePlaylist], options: TransferOptions
    ) throws -> TransferSession {
        guard !playlists.isEmpty else { throw TransferCoordinatorError.invalidInput("Choose at least one playlist to transfer.") }
        guard playlists.count <= TransferLimits.maxPlaylists else {
            throw TransferCoordinatorError.invalidInput("A transfer can include at most \(TransferLimits.maxPlaylists) playlists.")
        }
        if let big = playlists.first(where: { ($0.tracks?.count ?? 0) > TransferLimits.maxTracksPerPlaylist }) {
            throw TransferCoordinatorError.invalidInput(
                "“\(big.name)” has more than \(TransferLimits.maxTracksPerPlaylist) tracks, the most OpenTune can import at once.")
        }
        var session = TransferSession(providerID: provider, title: title, options: options, playlists: Self.uniquingIDs(playlists))
        TransferRules.recount(&session)
        let stored = try store.files.persist(session)
        live[stored.id] = stored
        broadcaster.yield(.sessionUpdated(stored))
        return stored
    }

    /** Begins or continues matching in a child task; returns immediately. */
    public func start(_ sessionID: String) {
        guard let s = current(sessionID), !applying.contains(sessionID) else { return }
        switch s.status {
        case .completed, .cancelled: return
        default: break
        }
        if let run = runs[sessionID], run.stop == nil { return } // Already running.
        let previous = runs[sessionID]?.task
        let token = UUID()
        runs[sessionID] = Run(token: token)
        modify(sessionID) {
            $0.status = .running
            $0.errorMessage = nil
        }
        try? saveNow(sessionID)
        emitUpdated(sessionID)
        let task = Task { [weak self] in
            await previous?.value // A pausing run settles its in-flight matches first.
            await self?.runMatching(sessionID, token: token)
        }
        runs[sessionID]?.task = task
    }

    /** Stops after in-flight matches settle; the session becomes `.paused` and is checkpointed. */
    public func pause(_ sessionID: String) {
        guard var run = runs[sessionID], run.stop == nil else { return }
        run.stop = .pause
        runs[sessionID] = run
        modify(sessionID) { $0.status = .paused }
        try? saveNow(sessionID)
        emitUpdated(sessionID)
    }

    /** Same as `start` for paused, interrupted or failed sessions. */
    public func resume(_ sessionID: String) { start(sessionID) }

    /** Stops matching (and any apply in progress) for good. Playlists already written stay; `undo` reverts them. */
    public func cancel(_ sessionID: String) {
        guard let s = current(sessionID), s.status != .completed, s.status != .cancelled else { return }
        modify(sessionID) {
            $0.status = .cancelled
            $0.progress.currentTrackTitle = nil
        }
        try? saveNow(sessionID)
        if var run = runs[sessionID] {
            run.stop = .cancel
            runs[sessionID] = run
            run.task?.cancel()
            emitUpdated(sessionID)
        } else if applying.contains(sessionID) {
            emitUpdated(sessionID)
        } else {
            emitFinished(sessionID)
        }
    }

    /** Records a review decision: `.accepted`/`.manual` with a song, `.rejected`, `.skipped`, or `.pending` to reopen. */
    public func resolve(_ sessionID: String, playlistID: String, trackID: String, decision: MatchDecision, song: Song?) throws {
        let (s, track) = try editableTrack(sessionID, playlistID: playlistID, trackID: trackID)
        var r = s.results[playlistID]?[trackID] ?? TrackMatchResult(sourceTrackID: trackID, classification: .unavailable)
        switch decision {
        case .accepted, .manual:
            guard let chosen = song ?? (decision == .accepted ? (r.chosen ?? r.candidates.first?.song) : nil) else {
                throw TransferCoordinatorError.songRequired
            }
            r.chosen = chosen
            r.decision = decision
            r.failureMessage = nil
        case .rejected, .skipped:
            r.chosen = nil
            r.decision = decision
            r.skippedByUser = decision == .skipped ? true : nil
        case .pending:
            r.decision = .pending
            r.skippedByUser = nil
        case .autoAccepted, .failed:
            throw TransferCoordinatorError.invalidDecision(decision)
        }
        modify(sessionID) { TransferRules.setResult(r, playlistID: playlistID, in: &$0) }
        try saveNow(sessionID)
        emitUpdated(sessionID)
        emitProgress(sessionID, force: true)
        if (decision == .accepted || decision == .manual), let memory, let chosen = r.chosen {
            Task { await memory.remember(chosen, for: track) }
        }
    }

    /** Matches one track again now; throws the matcher's error (the track is then marked failed). */
    public func retry(_ sessionID: String, playlistID: String, trackID: String) async throws {
        let (s, track) = try editableTrack(sessionID, playlistID: playlistID, trackID: trackID)
        let options = s.options
        let raw: TrackMatchResult
        do {
            raw = try await matcher.match(track)
        } catch {
            if error is CancellationError || (error as? TransferError) == .cancelled { throw error }
            let failed = TrackMatchResult(
                sourceTrackID: trackID, classification: .unavailable, decision: .failed, failureMessage: Self.message(for: error))
            modify(sessionID) { TransferRules.setResult(failed, playlistID: playlistID, in: &$0) }
            try? saveNow(sessionID)
            emitUpdated(sessionID)
            throw error
        }
        guard current(sessionID)?.applied[playlistID] == nil else { throw TransferCoordinatorError.alreadyApplied(playlistID: playlistID) }
        let r = TransferRules.decide(raw, trackID: trackID, options: options)
        modify(sessionID) { TransferRules.setResult(r, playlistID: playlistID, in: &$0) }
        try saveNow(sessionID)
        emitUpdated(sessionID)
        emitProgress(sessionID, force: true)
        if r.decision == .autoAccepted, let memory, let song = r.chosen { await memory.remember(song, for: track) }
        if current(sessionID)?.status == .failed, runs[sessionID] == nil, (current(sessionID)?.progress.failed ?? 0) == 0 {
            await finishMatching(sessionID)
        }
    }

    /** Matches every failed track again (completed tracks are never repeated) and continues as `start` does. */
    public func retryFailed(_ sessionID: String) { start(sessionID) }

    /**
     * Writes every playlist not written yet, records what couldn't be imported in Unmatched Music,
     * and completes the session. Safe to call again: a written playlist is never written twice. If a
     * write fails, the playlists written by this call are rolled back and the session is `.failed`.
     */
    public func apply(_ sessionID: String) async throws -> TransferReport {
        guard let start = current(sessionID) else { throw TransferCoordinatorError.sessionNotFound(sessionID) }
        guard start.status != .cancelled else { throw TransferCoordinatorError.sessionCancelled }
        guard runs[sessionID] == nil, !applying.contains(sessionID) else { throw TransferCoordinatorError.sessionBusy }
        applying.insert(sessionID)
        defer { applying.remove(sessionID) }

        let wasCompleted = start.status == .completed
        let applyStarted = Date()
        let baseActive = start.accumulatedActiveSeconds
        modify(sessionID) {
            if !wasCompleted { $0.status = .running }
            $0.errorMessage = nil
            $0.progress.phase = .applying
            $0.progress.currentTrackTitle = nil
        }
        try? saveNow(sessionID)
        emitUpdated(sessionID)
        emitProgress(sessionID, force: true)

        var written: [AppliedPlaylistRecord] = []
        var failure: String?
        var cancelled = false
        for (index, p) in start.playlists.enumerated() {
            guard let s = current(sessionID) else { throw TransferCoordinatorError.sessionNotFound(sessionID) }
            if s.status == .cancelled { cancelled = true; break }
            if s.applied[p.id] != nil { continue }
            modify(sessionID) {
                $0.progress.playlistIndex = index
                $0.progress.currentPlaylistName = p.name
            }
            emitProgress(sessionID, force: false)
            let input = WriteInput(
                playlist: p,
                name: TransferRules.destinationName(for: p, index: index, options: s.options),
                renameTo: s.options.renames[p.id].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 },
                description: s.options.preserveDescriptions ? p.description : nil,
                folderName: s.options.collectionFolderName,
                policy: s.options.policy(for: p.id),
                preserveDuplicates: s.options.preserveDuplicates,
                likeSongs: p.kind == .likedSongs && s.options.importFavorites && s.options.mergeTargetPlaylistIDs?[p.id] == nil,
                results: s.results[p.id] ?? [:],
                mergeTargetID: s.options.mergeTargetPlaylistIDs?[p.id])
            // A write interrupted by a crash last time is adopted, not repeated.
            if let pending = s.pendingWrites?[p.id], let adopted = await Self.adopt(pending, writer: writer) {
                modify(sessionID) {
                    $0.applied[p.id] = adopted
                    $0.pendingWrites?[p.id] = nil
                }
                written.append(adopted)
                do { try saveNow(sessionID) } catch { failure = Self.message(for: error); break }
                continue
            }
            let intent = await Self.intent(for: input, writer: writer)
            modify(sessionID) { $0.pendingWrites = ($0.pendingWrites ?? [:]).merging([p.id: intent]) { $1 } }
            do {
                try saveNow(sessionID)
            } catch {
                failure = Self.message(for: error)
                break
            }
            let outcome = await Self.write(input, writer: writer)
            modify(sessionID) { $0.pendingWrites?[p.id] = nil }
            switch outcome {
            case let .success(record):
                modify(sessionID) { $0.applied[p.id] = record }
                written.append(record)
                do {
                    try saveNow(sessionID) // Recorded before the next write, so a retry never writes it again.
                } catch {
                    failure = Self.message(for: error)
                }
            case let .failure(message):
                failure = "“\(input.name)”: \(message)"
            }
            if failure != nil { break }
        }

        if let failure {
            let songs = Self.songsByID(start)
            for record in written.reversed() {
                await Self.revert(record, writer: writer, songsByID: songs)
                modify(sessionID) { $0.applied[record.sourcePlaylistID] = nil }
            }
            modify(sessionID) {
                $0.status = wasCompleted ? .completed : .failed
                $0.errorMessage = TransferCoordinatorError.applyFailed(failure).userMessage
                $0.progress.phase = .finished
                $0.accumulatedActiveSeconds = baseActive + Date().timeIntervalSince(applyStarted)
            }
            try? saveNow(sessionID)
            emitProgress(sessionID, force: true)
            emitFinished(sessionID)
            throw TransferCoordinatorError.applyFailed(failure)
        }
        if cancelled {
            modify(sessionID) {
                $0.accumulatedActiveSeconds = baseActive + Date().timeIntervalSince(applyStarted)
                $0.progress.phase = .finished
            }
            try? saveNow(sessionID)
            emitFinished(sessionID)
            throw TransferCoordinatorError.sessionCancelled
        }

        guard let done = current(sessionID) else { throw TransferCoordinatorError.sessionNotFound(sessionID) }
        var extraFailures: [String] = []
        if !wasCompleted {
            do {
                try await unmatched.add(TransferRules.unmatchedItems(for: done))
            } catch {
                extraFailures.append("Unmatched tracks couldn't be saved: \(Self.message(for: error))")
            }
        }
        let active = baseActive + Date().timeIntervalSince(applyStarted)
        let report = TransferRules.report(for: done, activeDuration: active, extraFailures: extraFailures)
        modify(sessionID) {
            $0.report = report
            $0.status = .completed
            $0.errorMessage = nil
            $0.accumulatedActiveSeconds = active
            $0.progress.phase = .finished
            $0.progress.currentPlaylistName = nil
            $0.progress.currentTrackTitle = nil
        }
        try saveNow(sessionID)
        emitProgress(sessionID, force: true)
        emitFinished(sessionID)
        return report
    }

    /**
     * Reverts everything the session wrote: deletes created playlists, restores the previous songs of
     * merged and replaced ones, and unlikes songs it liked. The session becomes `.cancelled`, its applied
     * records and report are cleared, and its Unmatched Music entries are removed.
     */
    public func undo(_ sessionID: String) async throws {
        guard let s = current(sessionID) else { throw TransferCoordinatorError.sessionNotFound(sessionID) }
        guard runs[sessionID] == nil, !applying.contains(sessionID) else { throw TransferCoordinatorError.sessionBusy }
        applying.insert(sessionID)
        defer { applying.remove(sessionID) }
        let songs = Self.songsByID(s)
        for record in s.applied.values.sorted(by: { $0.appliedAt > $1.appliedAt }) {
            await Self.revert(record, writer: writer, songsByID: songs)
            modify(sessionID) { $0.applied[record.sourcePlaylistID] = nil }
            try? saveNow(sessionID)
        }
        modify(sessionID) {
            $0.applied = [:]
            $0.report = nil
            $0.status = .cancelled
            $0.errorMessage = nil
            $0.progress.phase = .finished
        }
        try saveNow(sessionID)
        try? await unmatched.removeAll(sessionID: sessionID)
        emitFinished(sessionID)
    }

    /** Deletes the session record (stopping it first). Written playlists and Unmatched Music entries stay. */
    public func remove(_ sessionID: String) async throws {
        if let run = runs[sessionID] {
            run.task?.cancel()
            runs[sessionID] = nil
        }
        live[sessionID] = nil
        lastProgressEvent[sessionID] = nil
        try store.files.delete(sessionID)
    }

    /** Marks sessions persisted as `.running` (the app quit mid-run) as `.interrupted`. */
    public func markInterruptedSessionsOnLaunch() {
        for s in store.files.all() where (live[s.id] ?? s).status == .running {
            guard runs[s.id] == nil, !applying.contains(s.id) else { continue }
            modify(s.id) { $0.status = .interrupted }
            try? saveNow(s.id)
            emitUpdated(s.id)
        }
    }

    /** Changes options before anything is written. Decisions already made by the rules are kept. */
    public func setOptions(_ sessionID: String, _ options: TransferOptions) throws {
        guard let s = current(sessionID) else { throw TransferCoordinatorError.sessionNotFound(sessionID) }
        guard s.status != .completed, s.status != .cancelled else { throw TransferCoordinatorError.sessionFinished }
        guard s.applied.isEmpty, !applying.contains(sessionID) else { throw TransferCoordinatorError.sessionBusy }
        modify(sessionID) { $0.options = options }
        try saveNow(sessionID)
        emitUpdated(sessionID)
    }

    // MARK: Matching

    private func runMatching(_ id: String, token: UUID) async {
        guard runs[id]?.token == token else { return }
        guard let s = current(id), s.status == .running, runs[id]?.stop == nil else {
            await endRun(id, token: token)
            return
        }
        let runStarted = Date()
        let baseActive = s.accumulatedActiveSeconds
        var work: [(playlistIndex: Int, playlistID: String, track: SourceTrack)] = []
        for (index, p) in s.playlists.enumerated() where s.applied[p.id] == nil {
            for track in p.tracks ?? [] {
                if let r = s.results[p.id]?[track.id], r.decision != .failed { continue }
                work.append((index, p.id, track))
            }
        }
        modify(id) {
            TransferRules.recount(&$0)
            $0.progress.phase = .matching
            // The rate behind the ETA spans active time only: earlier runs count, pauses don't.
            $0.progress.startedAt = runStarted.addingTimeInterval(-baseActive)
        }
        emitProgress(id, force: true)

        let matcher = self.matcher
        let limit = maxConcurrentMatches
        var next = 0
        var sinceCheckpoint = 0
        await withTaskGroup(of: MatchOutcome.self) { group in
            var inFlight = 0
            while true {
                while inFlight < limit, next < work.count, shouldContinue(id, token: token) {
                    let item = work[next]
                    next += 1
                    noteCurrent(id, playlistIndex: item.playlistIndex, track: item.track)
                    group.addTask { await Self.matchOne(matcher, playlistID: item.playlistID, track: item.track) }
                    inFlight += 1
                }
                guard inFlight > 0, let outcome = await group.next() else { break }
                inFlight -= 1
                if let remembered = record(outcome, id, token: token) {
                    sinceCheckpoint += 1
                    if let remembered, let memory { await memory.remember(remembered.song, for: remembered.track) }
                }
                if sinceCheckpoint >= Self.checkpointInterval {
                    sinceCheckpoint = 0
                    modify(id) { $0.accumulatedActiveSeconds = baseActive + Date().timeIntervalSince(runStarted) }
                    try? saveNow(id)
                }
                emitProgress(id, force: false)
            }
        }
        modify(id) {
            $0.accumulatedActiveSeconds = baseActive + Date().timeIntervalSince(runStarted)
            $0.progress.currentTrackTitle = nil
        }
        await endRun(id, token: token)
    }

    private func endRun(_ id: String, token: UUID) async {
        guard live[id] != nil || current(id) != nil else {
            if runs[id]?.token == token { runs[id] = nil }
            return
        }
        guard runs[id]?.token == token else {
            try? saveNow(id) // Superseded by a newer run; just keep the checkpoint.
            return
        }
        let stop = runs[id]?.stop
        runs[id] = nil
        let status = current(id)?.status
        if stop == .cancel || status == .cancelled || Task.isCancelled {
            modify(id) {
                $0.status = .cancelled
                $0.progress.phase = .finished
            }
            try? saveNow(id)
            emitProgress(id, force: true)
            emitFinished(id)
        } else if stop == .pause || status == .paused {
            modify(id) { $0.status = .paused }
            try? saveNow(id)
            emitProgress(id, force: true)
            emitUpdated(id)
        } else {
            await finishMatching(id)
        }
    }

    /** After matching: wait for review, report failures, or import right away. */
    private func finishMatching(_ id: String) async {
        guard let s = current(id) else { return }
        if s.pendingReviewCount > 0 {
            modify(id) {
                $0.status = .awaitingReview
                $0.progress.phase = .awaitingReview
                $0.errorMessage = nil
            }
            try? saveNow(id)
            emitProgress(id, force: true)
            emitFinished(id)
        } else if s.progress.failed > 0 {
            let n = s.progress.failed
            modify(id) {
                $0.status = .failed
                $0.errorMessage = "\(n) \(n == 1 ? "track" : "tracks") couldn't be matched because of an error. Retry them, or import the rest."
            }
            try? saveNow(id)
            emitProgress(id, force: true)
            emitFinished(id)
        } else {
            _ = try? await apply(id)
        }
    }

    private func shouldContinue(_ id: String, token: UUID) -> Bool {
        guard let run = runs[id], run.token == token, run.stop == nil, !Task.isCancelled else { return false }
        return current(id)?.status == .running
    }

    private func noteCurrent(_ id: String, playlistIndex: Int, track: SourceTrack) {
        modify(id) {
            $0.progress.playlistIndex = playlistIndex
            if $0.playlists.indices.contains(playlistIndex) { $0.progress.currentPlaylistName = $0.playlists[playlistIndex].name }
            $0.progress.currentTrackTitle = track.title
        }
    }

    /**
     * Stores one outcome. Returns nil when nothing was recorded, `.some(nil)` when recorded,
     * and `.some(pair)` when the match should also be remembered.
     */
    private func record(_ outcome: MatchOutcome, _ id: String, token: UUID) -> (song: Song, track: SourceTrack)?? {
        guard let s = current(id), runs[id]?.stop != .cancel, s.status != .cancelled else { return nil }
        switch outcome {
        case .cancelled:
            return nil
        case let .matched(playlistID, track, raw):
            guard s.applied[playlistID] == nil else { return nil }
            let r = TransferRules.decide(raw, trackID: track.id, options: s.options)
            modify(id) { TransferRules.setResult(r, playlistID: playlistID, in: &$0) }
            if r.decision == .autoAccepted, let song = r.chosen { return .some((song, track)) }
            return .some(nil)
        case let .failed(playlistID, track, message):
            guard s.applied[playlistID] == nil else { return nil }
            let r = TrackMatchResult(sourceTrackID: track.id, classification: .unavailable, decision: .failed, failureMessage: message)
            modify(id) { TransferRules.setResult(r, playlistID: playlistID, in: &$0) }
            return .some(nil)
        }
    }

    private static func matchOne(_ matcher: any TrackMatching, playlistID: String, track: SourceTrack) async -> MatchOutcome {
        if Task.isCancelled { return .cancelled }
        do {
            let result = try await matcher.match(track)
            return .matched(playlistID: playlistID, track: track, result: result)
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? TransferError) == .cancelled { return .cancelled }
            return .failed(playlistID: playlistID, track: track, message: message(for: error))
        }
    }

    // MARK: Library writes

    private struct WriteInput: Sendable {
        var playlist: SourcePlaylist
        var name: String
        var renameTo: String?
        var description: String?
        var folderName: String?
        var policy: TransferConflictPolicy
        var preserveDuplicates: Bool
        var likeSongs: Bool
        var results: [String: TrackMatchResult]
        /** Merge into exactly this playlist ("Import into this playlist"), whatever its name. */
        var mergeTargetID: String?
    }

    private enum WriteOutcome: Sendable {
        case success(AppliedPlaylistRecord)
        case failure(String)
    }

    /** Writes one playlist on the main actor in one step, verifying the write took effect. */
    @MainActor
    private static func write(_ input: WriteInput, writer: any TransferLibraryWriting) -> WriteOutcome {
        let tracks = input.playlist.tracks ?? []
        let existingNames = writer.allPlaylists.map(\.name)
        let target = input.mergeTargetID.flatMap { writer.playlist(withID: $0) }
        if input.mergeTargetID != nil, target == nil { return .failure("the playlist to import into no longer exists.") }
        let policy = target != nil ? .merge : input.policy
        let targetName = policy == .rename ? (input.renameTo ?? input.name) : input.name
        let conflict = target ?? writer.allPlaylists.first { TransferRules.sameName($0.name, targetName) }

        func like(_ songs: [Song]) -> [String] {
            guard input.likeSongs else { return [] }
            var seen = Set<String>()
            var liked: [String] = []
            // Liking puts the newest on top, so like from the end to keep the source order.
            for song in songs.reversed() where seen.insert(song.videoId).inserted && !writer.isLiked(song) {
                writer.setLiked(true, song: song)
                liked.append(song.videoId)
            }
            return liked.reversed()
        }

        func create(named name: String) -> WriteOutcome {
            let plan = TransferRules.plan(tracks: tracks, results: input.results, preserveDuplicates: input.preserveDuplicates, existing: nil)
            let newID = writer.createImportedPlaylist(
                name: name, description: input.description, songs: plan.songs, folderName: input.folderName)
            guard let created = writer.playlist(withID: newID), created.songs.map(\.videoId) == plan.songs.map(\.videoId) else {
                if writer.playlist(withID: newID) != nil { writer.deleteImportedPlaylist(id: newID) }
                return .failure("the playlist couldn't be created.")
            }
            return .success(AppliedPlaylistRecord(
                sourcePlaylistID: input.playlist.id, mode: .created, playlistID: newID, playlistName: created.name,
                addedSongIDs: plan.songs.map(\.videoId), likedSongIDs: like(plan.songs)))
        }

        guard let existing = conflict else { return create(named: targetName) }
        switch policy {
        case .createSeparate:
            return create(named: TransferRules.uniqueName(input.name, among: existingNames))
        case .rename:
            let name = input.renameTo ?? "\(input.name) (Imported)"
            return create(named: TransferRules.uniqueName(name, among: existingNames))
        case .skip:
            let plan = TransferRules.plan(tracks: tracks, results: input.results, preserveDuplicates: input.preserveDuplicates, existing: nil)
            let liked = like(plan.songs)
            return .success(AppliedPlaylistRecord(
                sourcePlaylistID: input.playlist.id, mode: liked.isEmpty ? .skipped : .likedOnly,
                playlistName: existing.name, likedSongIDs: liked))
        case .merge, .replace:
            let previous = existing.songs
            let plan = TransferRules.plan(
                tracks: tracks, results: input.results, preserveDuplicates: input.preserveDuplicates,
                existing: policy == .merge ? previous : nil)
            let newSongs = policy == .merge ? previous + plan.songs : plan.songs
            writer.setSongs(newSongs, forPlaylist: existing.id)
            guard writer.playlist(withID: existing.id)?.songs.map(\.videoId) == newSongs.map(\.videoId) else {
                if writer.playlist(withID: existing.id) != nil { writer.setSongs(previous, forPlaylist: existing.id) }
                return .failure("the playlist couldn't be updated.")
            }
            return .success(AppliedPlaylistRecord(
                sourcePlaylistID: input.playlist.id, mode: policy == .merge ? .merged : .replaced,
                playlistID: existing.id, playlistName: existing.name, addedSongIDs: plan.songs.map(\.videoId),
                previousSongs: previous, likedSongIDs: like(plan.songs)))
        }
    }

    /** What [write] is about to do, recorded before doing it. */
    @MainActor
    private static func intent(for input: WriteInput, writer: any TransferLibraryWriting) -> PendingPlaylistWrite {
        let tracks = input.playlist.tracks ?? []
        let existingIDs = writer.allPlaylists.map(\.id)
        let target = input.mergeTargetID.flatMap { writer.playlist(withID: $0) }
        let policy: TransferConflictPolicy = target != nil ? .merge : input.policy
        let targetName = policy == .rename ? (input.renameTo ?? input.name) : input.name
        let conflict = target ?? writer.allPlaylists.first { TransferRules.sameName($0.name, targetName) }
        let fresh = TransferRules.plan(tracks: tracks, results: input.results, preserveDuplicates: input.preserveDuplicates, existing: nil)
        func creating() -> PendingPlaylistWrite {
            let ids = fresh.songs.map(\.videoId)
            return PendingPlaylistWrite(
                sourcePlaylistID: input.playlist.id, existingPlaylistIDs: existingIDs, targetPlaylistID: nil,
                expectedSongIDs: ids, addedSongIDs: ids, previousSongs: nil, mode: .created)
        }
        guard let existing = conflict else { return creating() }
        switch policy {
        case .createSeparate, .rename:
            return creating()
        case .skip:
            return PendingPlaylistWrite(
                sourcePlaylistID: input.playlist.id, existingPlaylistIDs: existingIDs, targetPlaylistID: nil,
                expectedSongIDs: [], addedSongIDs: [], previousSongs: nil, mode: .skipped)
        case .merge, .replace:
            let previous = existing.songs
            let plan = TransferRules.plan(
                tracks: tracks, results: input.results, preserveDuplicates: input.preserveDuplicates,
                existing: policy == .merge ? previous : nil)
            let final = policy == .merge ? previous + plan.songs : plan.songs
            return PendingPlaylistWrite(
                sourcePlaylistID: input.playlist.id, existingPlaylistIDs: existingIDs, targetPlaylistID: existing.id,
                expectedSongIDs: final.map(\.videoId), addedSongIDs: plan.songs.map(\.videoId), previousSongs: previous,
                mode: policy == .merge ? .merged : .replaced)
        }
    }

    /**
     * The record for a write that completed before a crash, if the library shows it did;
     * nil means it didn't happen and should be written normally. Likes made by an
     * interrupted write can't be told apart from earlier ones, so they aren't undone later.
     */
    @MainActor
    private static func adopt(_ pending: PendingPlaylistWrite, writer: any TransferLibraryWriting) -> AppliedPlaylistRecord? {
        switch pending.mode {
        case .created:
            let before = Set(pending.existingPlaylistIDs)
            guard let made = writer.allPlaylists.first(where: {
                !before.contains($0.id) && $0.songs.map(\.videoId) == pending.expectedSongIDs && $0.createdAt >= pending.startedAt.addingTimeInterval(-1)
            }) else { return nil }
            return AppliedPlaylistRecord(
                sourcePlaylistID: pending.sourcePlaylistID, mode: .created, playlistID: made.id, playlistName: made.name,
                addedSongIDs: pending.addedSongIDs)
        case .merged, .replaced:
            guard let id = pending.targetPlaylistID, let target = writer.playlist(withID: id),
                  target.songs.map(\.videoId) == pending.expectedSongIDs,
                  pending.previousSongs?.map(\.videoId) != pending.expectedSongIDs else { return nil }
            return AppliedPlaylistRecord(
                sourcePlaylistID: pending.sourcePlaylistID, mode: pending.mode, playlistID: id, playlistName: target.name,
                addedSongIDs: pending.addedSongIDs, previousSongs: pending.previousSongs)
        case .skipped, .likedOnly:
            return nil
        }
    }

    @MainActor
    private static func revert(_ record: AppliedPlaylistRecord, writer: any TransferLibraryWriting, songsByID: [String: Song]) {
        switch record.mode {
        case .created:
            if let id = record.playlistID, writer.playlist(withID: id) != nil { writer.deleteImportedPlaylist(id: id) }
        case .merged, .replaced:
            if let id = record.playlistID, let previous = record.previousSongs, writer.playlist(withID: id) != nil {
                writer.setSongs(previous, forPlaylist: id)
            }
        case .skipped, .likedOnly:
            break
        }
        for videoID in record.likedSongIDs {
            if let song = songsByID[videoID], writer.isLiked(song) { writer.setLiked(false, song: song) }
        }
    }

    private static func songsByID(_ s: TransferSession) -> [String: Song] {
        var songs: [String: Song] = [:]
        for results in s.results.values {
            for r in results.values { if let song = r.chosen { songs[song.videoId] = song } }
        }
        return songs
    }

    // MARK: Helpers

    private func current(_ id: String) -> TransferSession? {
        guard let stored = store.files.session(id) else {
            live[id] = nil
            return nil
        }
        return live[id] ?? stored
    }

    private func modify(_ id: String, _ body: (inout TransferSession) -> Void) {
        guard var s = current(id) else { return }
        body(&s)
        live[id] = s
    }

    private func saveNow(_ id: String) throws {
        guard let s = current(id) else { return }
        live[id] = try store.files.persist(s)
    }

    private func editableTrack(_ sessionID: String, playlistID: String, trackID: String) throws -> (TransferSession, SourceTrack) {
        guard let s = current(sessionID) else { throw TransferCoordinatorError.sessionNotFound(sessionID) }
        guard s.status != .completed, s.status != .cancelled else { throw TransferCoordinatorError.sessionFinished }
        guard let track = s.playlists.first(where: { $0.id == playlistID })?.tracks?.first(where: { $0.id == trackID }) else {
            throw TransferCoordinatorError.trackNotFound(playlistID: playlistID, trackID: trackID)
        }
        guard s.applied[playlistID] == nil else { throw TransferCoordinatorError.alreadyApplied(playlistID: playlistID) }
        return (s, track)
    }

    private func emitUpdated(_ id: String) {
        if let s = current(id) { broadcaster.yield(.sessionUpdated(s)) }
    }

    private func emitFinished(_ id: String) {
        if let s = current(id) { broadcaster.yield(.finished(s)) }
    }

    private func emitProgress(_ id: String, force: Bool) {
        guard let s = current(id) else { return }
        let now = Date()
        if !force, let last = lastProgressEvent[id], now.timeIntervalSince(last) < Self.progressInterval { return }
        lastProgressEvent[id] = now
        broadcaster.yield(.progress(sessionID: id, s.progress))
    }

    private static func message(for error: any Error) -> String {
        if let e = error as? TransferError { return e.userMessage }
        if let e = error as? TransferCoordinatorError { return e.userMessage }
        return error.localizedDescription
    }

    /** Playlist ids unique within the session and track ids unique within each playlist (repeats get "#2"…). */
    private static func uniquingIDs(_ playlists: [SourcePlaylist]) -> [SourcePlaylist] {
        func unique(_ id: String, _ seen: inout Set<String>) -> String {
            if seen.insert(id).inserted { return id }
            var n = 2
            while !seen.insert("\(id)#\(n)").inserted { n += 1 }
            return "\(id)#\(n)"
        }
        var playlistIDs = Set<String>()
        return playlists.map { p in
            var p = p
            p.id = unique(p.id, &playlistIDs)
            var trackIDs = Set<String>()
            p.tracks = p.tracks?.map { t in
                var t = t
                t.id = unique(t.id, &trackIDs)
                return t
            }
            return p
        }
    }
}
