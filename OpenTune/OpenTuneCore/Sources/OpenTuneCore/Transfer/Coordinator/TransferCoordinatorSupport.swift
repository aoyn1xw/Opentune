import Foundation

/** Errors from `TransferCoordinator`; `userMessage` is safe to show. */
public enum TransferCoordinatorError: Error, Hashable, Sendable, LocalizedError {
    case sessionNotFound(String)
    case trackNotFound(playlistID: String, trackID: String)
    /** `.autoAccepted` and `.failed` can't be chosen by the user. */
    case invalidDecision(MatchDecision)
    /** Accepting or picking manually needs a song. */
    case songRequired
    /** The playlist was already written; its decisions can't change any more. */
    case alreadyApplied(playlistID: String)
    /** Matching or applying is in progress for this session. */
    case sessionBusy
    case sessionCancelled
    /** The session has finished (completed or cancelled); this change isn't possible now. */
    case sessionFinished
    case invalidInput(String)
    /** Writing to the library failed; everything written by that attempt was rolled back. */
    case applyFailed(String)

    public var userMessage: String {
        switch self {
        case .sessionNotFound: return "This transfer no longer exists."
        case .trackNotFound: return "This track is no longer part of the transfer."
        case .invalidDecision: return "That choice isn't available for this track."
        case .songRequired: return "Choose a song first."
        case .alreadyApplied: return "This playlist has already been imported."
        case .sessionBusy: return "The transfer is still working. Try again when it has paused or finished."
        case .sessionCancelled: return "The transfer was cancelled."
        case .sessionFinished: return "The transfer has already finished."
        case let .invalidInput(detail): return detail
        case let .applyFailed(detail): return "The playlists couldn't be imported: \(detail) Nothing from this attempt was kept."
        }
    }

    public var errorDescription: String? { userMessage }
}

/** Fans transfer events out to any number of `AsyncStream` subscribers. */
final class TransferEventBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<TransferEvent>.Continuation] = [:]

    func stream() -> AsyncStream<TransferEvent> {
        let (stream, continuation) = AsyncStream<TransferEvent>.makeStream(bufferingPolicy: .bufferingNewest(1000))
        let id = UUID()
        lock.lock()
        continuations[id] = continuation
        lock.unlock()
        continuation.onTermination = { [weak self] _ in self?.remove(id) }
        return stream
    }

    func yield(_ event: TransferEvent) {
        lock.lock()
        let targets = Array(continuations.values)
        lock.unlock()
        for continuation in targets { continuation.yield(event) }
    }

    private func remove(_ id: UUID) {
        lock.lock()
        continuations[id] = nil
        lock.unlock()
    }

    deinit {
        for continuation in continuations.values { continuation.finish() }
    }
}

/** Pure rules shared by matching, applying and reporting. */
enum TransferRules {
    /** Turns a raw matcher result into a decision according to [options]. */
    static func decide(_ raw: TrackMatchResult, trackID: String, options: TransferOptions) -> TrackMatchResult {
        var r = raw
        r.sourceTrackID = trackID
        if r.decision == .failed { return r }
        switch r.classification {
        case .exact, .high:
            if let song = r.chosen ?? r.candidates.first?.song {
                r.chosen = song
                r.decision = .autoAccepted
            } else {
                // Nothing to import despite the tier: treat as unavailable.
                r.classification = .unavailable
                r.chosen = nil
                r.decision = options.skipUnavailableTracks ? .skipped : .pending
            }
        case .potential, .ambiguous:
            r.decision = options.reviewUncertainMatches ? .pending : .skipped
        case .unavailable, .unsupported:
            r.chosen = nil
            r.decision = options.skipUnavailableTracks ? .skipped : .pending
        }
        return r
    }

    struct Tally {
        var processed = 0, matched = 0, needsReview = 0, unavailable = 0, failed = 0
    }

    static func tally(_ r: TrackMatchResult?) -> Tally {
        guard let r else { return Tally() }
        var t = Tally()
        t.processed = 1
        if r.willImport { t.matched = 1 }
        if r.decision == .pending && r.classification.needsReview { t.needsReview = 1 }
        if r.decision != .failed && (r.classification == .unavailable || r.classification == .unsupported) { t.unavailable = 1 }
        if r.decision == .failed { t.failed = 1 }
        return t
    }

    /** Stores [result] and keeps the progress counters in step. */
    static func setResult(_ result: TrackMatchResult, playlistID: String, in s: inout TransferSession) {
        let old = tally(s.results[playlistID]?[result.sourceTrackID])
        let new = tally(result)
        s.results[playlistID, default: [:]][result.sourceTrackID] = result
        s.progress.processed += new.processed - old.processed
        s.progress.matched += new.matched - old.matched
        s.progress.needsReview += new.needsReview - old.needsReview
        s.progress.unavailable += new.unavailable - old.unavailable
        s.progress.failed += new.failed - old.failed
    }

    /** Recomputes every progress counter from the results. */
    static func recount(_ s: inout TransferSession) {
        var t = Tally()
        var total = 0
        for p in s.playlists {
            let tracks = p.tracks ?? []
            total += tracks.count
            for track in tracks {
                let x = tally(s.results[p.id]?[track.id])
                t.processed += x.processed
                t.matched += x.matched
                t.needsReview += x.needsReview
                t.unavailable += x.unavailable
                t.failed += x.failed
            }
        }
        s.progress.playlistCount = s.playlists.count
        s.progress.total = total
        s.progress.processed = t.processed
        s.progress.matched = t.matched
        s.progress.needsReview = t.needsReview
        s.progress.unavailable = t.unavailable
        s.progress.failed = t.failed
    }

    /** What one source playlist contributes to its destination. */
    struct ImportPlan: Sendable {
        var songs: [Song] = []
        /** For every track that isn't imported: songs (incl. [offset]) that precede it in the destination. */
        var intendedIndex: [String: Int] = [:]
        var duplicatesPreserved = 0
        var duplicatesSkipped = 0
    }

    /**
     * The songs to write for [tracks], in source order. Without [preserveDuplicates] a song already
     * written (or already in [existing], when merging) is left out.
     */
    static func plan(
        tracks: [SourceTrack], results: [String: TrackMatchResult], preserveDuplicates: Bool, existing: [Song]?
    ) -> ImportPlan {
        var plan = ImportPlan()
        let offset = existing?.count ?? 0
        var seen = preserveDuplicates ? Set<String>() : Set(existing?.map(\.videoId) ?? [])
        for track in tracks {
            guard let r = results[track.id], r.willImport, let song = r.chosen else {
                plan.intendedIndex[track.id] = offset + plan.songs.count
                continue
            }
            if seen.insert(song.videoId).inserted {
                plan.songs.append(song)
            } else if preserveDuplicates {
                plan.duplicatesPreserved += 1
                plan.songs.append(song)
            } else {
                plan.duplicatesSkipped += 1
            }
        }
        return plan
    }

    /** The destination name for the playlist at [index], before conflict handling. */
    static func destinationName(for p: SourcePlaylist, index: Int, options: TransferOptions) -> String {
        if p.kind == .likedSongs { return "Liked Songs (from \(p.providerID.displayName))" }
        let trimmed = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if options.preservePlaylistNames, !trimmed.isEmpty { return trimmed }
        return "Imported Playlist \(index + 1)"
    }

    static func sameName(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare(b.trimmingCharacters(in: .whitespacesAndNewlines), options: [.caseInsensitive]) == .orderedSame
    }

    /** [name], or "name (2)", "name (3)"… — the first that no playlist in [existing] uses. */
    static func uniqueName(_ name: String, among existing: [String]) -> String {
        guard existing.contains(where: { sameName($0, name) }) else { return name }
        var n = 2
        while existing.contains(where: { sameName($0, "\(name) (\(n))") }) { n += 1 }
        return "\(name) (\(n))"
    }

    /** Unmatched Music entries for every track that wasn't imported, unless the listener skipped it on purpose. */
    static func unmatchedItems(for s: TransferSession) -> [UnmatchedTrack] {
        var items: [UnmatchedTrack] = []
        for p in s.playlists {
            let tracks = p.tracks ?? []
            let results = s.results[p.id] ?? [:]
            let record = s.applied[p.id]
            let destination = record?.playlistID
            let plan = plan(
                tracks: tracks, results: results, preserveDuplicates: s.options.preserveDuplicates,
                existing: record?.mode == .merged ? (record?.previousSongs ?? []) : nil)
            for track in tracks {
                let r = results[track.id]
                if let r, r.willImport || (r.decision == .skipped && r.skippedByUser == true) { continue }
                items.append(UnmatchedTrack(
                    id: "\(s.id)|\(p.id)|\(track.id)", sessionID: s.id, providerID: p.providerID, sourceTrack: track,
                    sourcePlaylistID: p.id, sourcePlaylistName: p.name, destinationPlaylistID: destination,
                    intendedIndex: destination == nil ? nil : plan.intendedIndex[track.id],
                    reason: r?.classification ?? .unavailable))
            }
        }
        return items
    }

    static func report(for s: TransferSession, activeDuration: TimeInterval, extraFailures: [String]) -> TransferReport {
        var report = TransferReport(activeDuration: activeDuration, completedAt: Date())
        for p in s.playlists {
            guard let record = s.applied[p.id] else { continue }
            report.favoritesAdded += record.likedSongIDs.count
            switch record.mode {
            case .created: report.playlistsCreated += 1
            case .merged: report.playlistsMerged += 1
            case .replaced: report.playlistsReplaced += 1
            case .skipped, .likedOnly: report.playlistsSkipped += 1
            }
            guard record.mode == .created || record.mode == .merged || record.mode == .replaced else { continue }
            report.tracksImported += record.addedSongIDs.count
            let plan = plan(
                tracks: p.tracks ?? [], results: s.results[p.id] ?? [:], preserveDuplicates: s.options.preserveDuplicates,
                existing: record.mode == .merged ? (record.previousSongs ?? []) : nil)
            report.duplicatesPreserved += plan.duplicatesPreserved
            report.duplicatesSkipped += plan.duplicatesSkipped
        }
        report.unmatched = unmatchedItems(for: s).count
        var failures: [String] = []
        var failedCount = 0
        for p in s.playlists {
            for track in p.tracks ?? [] {
                guard let r = s.results[p.id]?[track.id] else { continue }
                if r.decision == .skipped && r.skippedByUser == true { report.skipped += 1 }
                if r.decision == .failed {
                    failedCount += 1
                    if failures.count < 50 {
                        let who = track.artistLine.isEmpty ? track.title : "\(track.title) — \(track.artistLine)"
                        failures.append("\(who): \(r.failureMessage ?? "Matching failed.")")
                    }
                }
            }
        }
        if failedCount > failures.count { failures.append("…and \(failedCount - failures.count) more tracks that couldn't be matched.") }
        report.failures = failures + extraFailures
        return report
    }
}
