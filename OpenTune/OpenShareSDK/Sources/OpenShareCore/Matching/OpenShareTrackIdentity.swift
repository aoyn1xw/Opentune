import Foundation

public struct OpenShareTrackComparison: Hashable, Sendable {
    public enum Relation: String, Codable, Hashable, Sendable, CaseIterable {
        case sameRecording
        case versionVariant
        case unverified
        case different
    }

    public var relation: Relation
    public var evidence: OpenShareVerificationEvidence?
    public var reasons: [String]

    public init(relation: Relation, evidence: OpenShareVerificationEvidence? = nil, reasons: [String] = []) {
        self.relation = relation
        self.evidence = evidence
        self.reasons = reasons
    }
}

public enum OpenShareTrackIdentity {
    public static func catalogTrack(describing track: OpenShareTrack) -> OpenShareCatalogTrack {
        OpenShareCatalogTrack(
            id: track.id, title: track.title, artists: track.artists.map(\.name), album: track.album?.title,
            durationMs: track.durationMs, isrc: track.isrc, isExplicit: track.isExplicit, artworkURL: track.artwork?.url,
            discNumber: nil, trackNumber: nil, releaseDate: nil
        )
    }

    public static func track(describing track: OpenShareCatalogTrack, provider: OpenShareProviderID, id: String? = nil, position: Int = 0) -> OpenShareTrack {
        OpenShareTrack(
            id: id ?? track.id, title: track.title, artists: track.artists.map { OpenShareArtist(name: $0) },
            album: track.album.map { OpenShareAlbum(title: $0) }, durationMs: track.durationMs.flatMap { $0 > 0 ? $0 : nil },
            isrc: track.isrc, sourceID: track.id, releaseDate: track.releaseDate, isExplicit: track.isExplicit,
            discNumber: track.discNumber, trackNumber: track.trackNumber,
            artwork: track.artworkURL.flatMap { $0.scheme == "https" ? OpenShareArtwork(url: $0) : nil },
            position: position, identifiers: [OpenShareIdentifier(provider: provider, value: track.id)]
        )
    }

    public static func compare(_ lhs: OpenShareTrack, _ rhs: OpenShareTrack, policy: OpenShareMatchingPolicy = .default) -> OpenShareTrackComparison {
        let source = OpenShareMatchScorer.SourceAnalysis(lhs)
        guard source.hasTitle, !rhs.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return OpenShareTrackComparison(relation: .different)
        }
        let scored = OpenShareMatchScorer.score(source, candidate: catalogTrack(describing: rhs), policy: policy)
        let evidence = scored.evidence
        let reasons = scored.candidate.reasons
        guard evidence.title == .match, evidence.artist != .mismatch else {
            return OpenShareTrackComparison(relation: .different, evidence: evidence, reasons: reasons)
        }
        if evidence.version == .mismatch {
            return OpenShareTrackComparison(relation: .versionVariant, evidence: evidence, reasons: reasons)
        }
        if scored.isRejected || evidence.duration == .mismatch {
            return OpenShareTrackComparison(relation: .different, evidence: evidence, reasons: reasons)
        }
        let artistVerified = evidence.artist == .match
        let recordingVerified = evidence.isrc == .match || (evidence.duration == .match && evidence.isrc != .mismatch)
        if evidence.version == .match, artistVerified, recordingVerified {
            return OpenShareTrackComparison(relation: .sameRecording, evidence: evidence, reasons: reasons)
        }
        return OpenShareTrackComparison(relation: .unverified, evidence: evidence, reasons: reasons)
    }

    public static func titleKey(for track: OpenShareTrack) -> String {
        OpenShareTrackNormalizer.parseTitle(track.title).core
    }

    public static func syncKey(for track: OpenShareTrack, provider: OpenShareProviderID) -> String {
        if let sourceID = track.sourceID?.trimmingCharacters(in: .whitespacesAndNewlines), !sourceID.isEmpty {
            return "id:\(provider.rawValue):\(sourceID)"
        }
        if let isrc = OpenShareTrackNormalizer.normalizedISRC(track.isrc) {
            return "isrc:\(isrc)"
        }
        let version = OpenShareTrackNormalizer.version(of: track.title, isExplicit: track.isExplicit).names.joined(separator: "+")
        let artist = track.artists.first.map { OpenShareTrackNormalizer.normalizedArtist($0.name) } ?? ""
        let seconds = track.durationMs.flatMap { $0 > 0 ? String(Int((Double($0) / 1000).rounded())) : nil } ?? ""
        return "meta:\(titleKey(for: track))|\(artist)|\(version)|\(seconds)"
    }
}

package enum OpenShareBulkMatcher {
    package static func match(
        _ tracks: [OpenShareTrack], in catalog: any OpenShareCatalogSearchProvider, policy: OpenShareMatchingPolicy,
        maxConcurrentSearches: Int, limiter: OpenShareSearchLimiter,
        progress: (@Sendable (_ completed: Int, _ total: Int) -> Void)? = nil
    ) async throws -> [Result<OpenShareMatchResult, OpenShareError>] {
        guard !tracks.isEmpty else { return [] }
        let width = min(8, max(1, maxConcurrentSearches))
        let engine = OpenShareMatchingEngine(catalog: catalog, policy: policy, maxConcurrentSearches: width, limiter: limiter)
        var results = [Result<OpenShareMatchResult, OpenShareError>?](repeating: nil, count: tracks.count)
        try await withThrowingTaskGroup(of: (Int, Result<OpenShareMatchResult, OpenShareError>).self) { group in
            var next = 0
            var completed = 0
            func add() {
                guard next < tracks.count else { return }
                let index = next
                next += 1
                group.addTask {
                    do {
                        return (index, .success(try await engine.match(tracks[index])))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        let mapped = OpenShareError.wrap(error) { .destination($0) }
                        if mapped == .cancelled { throw CancellationError() }
                        return (index, .failure(mapped))
                    }
                }
            }
            for _ in 0..<width { add() }
            while let (index, result) = try await group.next() {
                results[index] = result
                completed += 1
                progress?(completed, tracks.count)
                try Task.checkCancellation()
                add()
            }
        }
        return results.map { $0 ?? .failure(.cancelled) }
    }

    package static func failure(for result: Result<OpenShareMatchResult, OpenShareError>) -> OpenShareTrackFailure? {
        switch result {
        case let .success(match):
            if match.accepted != nil { return nil }
            switch match.classification {
            case .unmatched: return OpenShareTrackFailure(reason: .notFound)
            case .ambiguous: return OpenShareTrackFailure(reason: .ambiguousMatch)
            case .rejected: return OpenShareTrackFailure(reason: .ambiguousMatch, message: "The closest matches failed verification.")
            case .unavailable: return OpenShareTrackFailure(reason: .unavailable)
            case .unsupported: return OpenShareTrackFailure(reason: .unsupportedTrack)
            case .exact, .highConfidence:
                return OpenShareTrackFailure(reason: .ambiguousMatch, message: "A likely match was found and needs your confirmation.")
            }
        case let .failure(error):
            switch error {
            case .rateLimited: return OpenShareTrackFailure(reason: .providerRestriction)
            case .network: return OpenShareTrackFailure(reason: .networkFailure)
            default: return OpenShareTrackFailure(reason: .networkFailure, message: error.userMessage)
            }
        }
    }
}

public struct OpenShareSourceSnapshot: Hashable, Sendable {
    public var playlist: OpenSharePlaylist
    public var reportedTotalTracks: Int?
    public var isComplete: Bool
    public var incompleteReason: String?

    public init(playlist: OpenSharePlaylist, reportedTotalTracks: Int? = nil, isComplete: Bool = true, incompleteReason: String? = nil) {
        self.playlist = playlist
        self.reportedTotalTracks = reportedTotalTracks
        self.isComplete = isComplete
        self.incompleteReason = incompleteReason
    }
}

package struct OpenShareSourceLoader: Sendable {
    package var registry: OpenShareProviderRegistry
    package var retry: OpenShareRetryPolicy
    package var sleep: @Sendable (TimeInterval) async throws -> Void
    package var now: @Sendable () -> Date

    package init(
        registry: OpenShareProviderRegistry, retry: OpenShareRetryPolicy = .default,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.registry = registry
        self.retry = retry
        self.sleep = sleep
        self.now = now
    }

    package func load(
        _ reference: OpenSharePlaylistReference, deadline: Date? = nil,
        progress: (@Sendable (OpenShareRetrievalProgress) -> Void)? = nil
    ) async throws -> OpenShareSourceSnapshot {
        guard let provider = registry.provider(for: reference.provider) else {
            throw OpenShareError.providerUnavailable(
                provider: reference.provider, reason: "\(reference.provider.displayName) isn't available in this app."
            )
        }
        switch await provider.authorizationStatus() {
        case .notAuthorized: throw OpenShareError.authorizationRequired(provider: provider.id)
        case let .unavailable(reason): throw OpenShareError.providerUnavailable(provider: provider.id, reason: reason)
        case .notRequired, .authorized: break
        }
        var playlist = try await attempt { try await provider.playlist(for: reference, progress: progress) }
        try Task.checkCancellation()

        let metadata = playlist.metadata
        var reported = Self.count(metadata, "expectedTotal")
        let skipped = (Self.count(metadata, "skippedEpisodes") ?? 0) + (Self.count(metadata, "skippedUnavailable") ?? 0)
        var possiblyTruncated = Self.flag(metadata, "possiblyTruncated")
        // Sync and merge read Spotify's public page only; its transfer continuation is not a public page.
        let canPage = provider.capabilities.contains(.batches) && !(provider is SpotifyEmbedProvider)
        var nextOffset = canPage ? Self.count(metadata, "nextBatchOffset").flatMap { $0 > 0 ? $0 : nil } : nil
        var reason: String?

        while let offset = nextOffset, playlist.tracks.count < OpenShareLimits.maxTracksPerPlaylist {
            try Task.checkCancellation()
            if let deadline, now() >= deadline {
                reason = "There wasn't enough time to read the whole playlist."
                break
            }
            do {
                let batch = try await attempt {
                    try await provider.playlistBatch(for: reference, offset: offset, limit: OpenShareTransferSession.batchSize)
                }
                if let next = batch.nextOffset, next <= offset {
                    reason = "The provider returned the same playlist page again."
                    break
                }
                playlist.tracks.append(contentsOf: batch.tracks)
                if let total = batch.totalTracks { reported = total }
                possiblyTruncated = false
                nextOffset = batch.nextOffset
                progress?(OpenShareRetrievalProgress(loadedTracks: playlist.tracks.count, totalTracks: reported))
            } catch {
                let mapped = OpenShareError.wrap(error) { .network($0) }
                if mapped == .cancelled { throw CancellationError() }
                reason = "Only the first \(playlist.tracks.count) songs could be read. \(mapped.userMessage)"
                break
            }
        }
        if playlist.tracks.count > OpenShareLimits.maxTracksPerPlaylist {
            playlist.tracks = Array(playlist.tracks.prefix(OpenShareLimits.maxTracksPerPlaylist))
            reason = reason ?? "Only the first \(OpenShareLimits.maxTracksPerPlaylist) songs are read."
        }
        if reason == nil, nextOffset != nil {
            reason = "Only the first \(playlist.tracks.count) songs could be read."
        }
        if reason == nil, possiblyTruncated {
            reason = "\(provider.displayName) returned \(playlist.tracks.count) songs — this playlist may contain more."
        }
        if reason == nil, let reported, reported > playlist.tracks.count + skipped {
            reason = "\(provider.displayName) lists \(reported) songs, but only \(playlist.tracks.count) could be read."
        }
        var metadataCopy = playlist.metadata ?? [:]
        metadataCopy["nextBatchOffset"] = nil
        metadataCopy["possiblyTruncated"] = nil
        playlist.metadata = metadataCopy.isEmpty ? nil : metadataCopy
        return OpenShareSourceSnapshot(
            playlist: playlist.renumbered(), reportedTotalTracks: reported, isComplete: reason == nil, incompleteReason: reason
        )
    }

    private func attempt<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await operation()
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                attempt += 1
                var retryAfter: TimeInterval?
                if case let .rateLimited(seconds)? = error as? OpenShareError { retryAfter = seconds.map(TimeInterval.init) }
                guard retry.isRetryable(error), let delay = retry.delay(forAttempt: attempt, retryAfter: retryAfter) else { throw error }
                try await sleep(delay)
            }
        }
    }

    private static func count(_ metadata: OpenShareMetadata?, _ key: String) -> Int? {
        guard let value = metadata?[key], case let .number(number) = value else { return nil }
        return max(0, Int(number))
    }

    private static func flag(_ metadata: OpenShareMetadata?, _ key: String) -> Bool {
        guard let value = metadata?[key], case let .bool(flag) = value else { return false }
        return flag
    }
}
