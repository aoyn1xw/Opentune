import Foundation

// Transfer contracts: options in, live state and a typed result out. The engine that moves
// a transfer through these states is internal to the SDK (see `TransferEngine`).

/** What to do when the destination already has a playlist with the chosen name. Existing playlists are never modified. */
public enum OpenShareConflictPolicy: String, Codable, Hashable, Sendable {
    /** Create the new playlist under a unique name: "Name (2)", "Name (3)", … */
    case uniqueName
    /** Create it with the same name alongside the existing one. */
    case allowSameName
    /** Stop the transfer with an error instead. */
    case fail
}

/** What happens to the generated `.openshare` document when the transfer ends. */
public enum OpenShareDocumentRetention: String, Codable, Hashable, Sendable {
    /** Keep it in SDK storage (history, export, resume). A provider's `metadataRetention` can still force deletion. */
    case keep
    /** Delete it as soon as the transfer reaches a terminal state. */
    case deleteWhenFinished
}

public struct OpenShareTransferOptions: Codable, Hashable, Sendable {
    public var matchingPolicy: OpenShareMatchingPolicy
    public var conflictPolicy: OpenShareConflictPolicy
    /** Copy the source description when the destination supports descriptions. */
    public var preservesDescription: Bool
    /** Use the source playlist's cover when the user didn't pick one and the destination supports artwork. */
    public var usesSourceArtwork: Bool
    public var documentRetention: OpenShareDocumentRetention
    /** Most catalog searches in flight at once (1...8). */
    public var maxConcurrentSearches: Int
    /** Delete the created playlist when the transfer is cancelled before any track was committed. */
    public var rollsBackEmptyPlaylistOnCancel: Bool

    public init(
        matchingPolicy: OpenShareMatchingPolicy = .default, conflictPolicy: OpenShareConflictPolicy = .uniqueName,
        preservesDescription: Bool = true, usesSourceArtwork: Bool = true, documentRetention: OpenShareDocumentRetention = .keep,
        maxConcurrentSearches: Int = 4, rollsBackEmptyPlaylistOnCancel: Bool = true
    ) {
        self.matchingPolicy = matchingPolicy
        self.conflictPolicy = conflictPolicy
        self.preservesDescription = preservesDescription
        self.usesSourceArtwork = usesSourceArtwork
        self.documentRetention = documentRetention
        self.maxConcurrentSearches = min(8, max(1, maxConcurrentSearches))
        self.rollsBackEmptyPlaylistOnCancel = rollsBackEmptyPlaylistOnCancel
    }

    /** Match automatically, accept exact and high-confidence matches, keep the generated document. */
    public static let automatic = OpenShareTransferOptions()
}

/** The four user-facing states of one playlist entry. */
public enum OpenShareTrackTransferState: String, Codable, Hashable, Sendable, CaseIterable {
    /** Waiting to be processed. */
    case queued
    /** Being searched, matched or committed right now. */
    case inProgress
    /** Matched and committed to the destination playlist. */
    case done
    /** Could not be matched or committed. */
    case error

    /** The label shown next to the symbol: "Queued", "In Progress", "Done", "Error". */
    public var label: String {
        switch self {
        case .queued: return "Queued"
        case .inProgress: return "In Progress"
        case .done: return "Done"
        case .error: return "Error"
        }
    }

    /**
     * The SF Symbol for the state. "clock", "checkmark.circle.fill" and
     * "exclamationmark.circle.fill" are available since iOS 14 / macOS 11;
     * "arrow.triangle.2.circlepath" needs iOS 16 / macOS 13.
     */
    public var symbolName: String {
        switch self {
        case .queued: return "clock"
        case .inProgress: return "arrow.triangle.2.circlepath"
        case .done: return "checkmark.circle.fill"
        case .error: return "exclamationmark.circle.fill"
        }
    }

    public var isTerminal: Bool { self == .done || self == .error }
}

/** What the SDK is doing with an in-progress track. */
public enum OpenShareTrackOperation: String, Codable, Hashable, Sendable {
    case searching, matching, committing

    public var label: String {
        switch self {
        case .searching: return "Searching catalog"
        case .matching: return "Matching"
        case .committing: return "Adding to playlist"
        }
    }
}

/** Why a track ended in the Error state. */
public struct OpenShareTrackFailure: Codable, Hashable, Sendable {
    public enum Reason: String, Codable, Hashable, Sendable {
        case notFound
        case ambiguousMatch
        case unavailable
        case networkFailure
        case providerRestriction
        case unsupportedTrack
        case insertionFailed
        case cancelled
    }

    public var reason: Reason
    /** A concise explanation for the user. */
    public var message: String

    public init(reason: Reason, message: String? = nil) {
        self.reason = reason
        self.message = message ?? Self.defaultMessage(for: reason)
    }

    /** Whether running the same automatic steps again could succeed (transient failures only). */
    public var isRetryable: Bool {
        switch reason {
        case .networkFailure, .insertionFailed, .providerRestriction, .cancelled: return true
        case .notFound, .ambiguousMatch, .unavailable, .unsupportedTrack: return false
        }
    }

    package static func defaultMessage(for reason: Reason) -> String {
        switch reason {
        case .notFound: return "Song not found in the catalog."
        case .ambiguousMatch: return "Several versions were found and none was a reliable match."
        case .unavailable: return "This song isn't available in the catalog."
        case .networkFailure: return "A network problem interrupted this song."
        case .providerRestriction: return "The service limited requests for this song."
        case .unsupportedTrack: return "This entry can't be transferred."
        case .insertionFailed: return "The song couldn't be added to the playlist."
        case .cancelled: return "The transfer was cancelled before this song was processed."
        }
    }
}

/** One entry of the transfer queue: a source track and what has happened to it. */
public struct OpenShareTransferItem: Codable, Hashable, Sendable, Identifiable {
    /** `OpenShareTrack.id`; unique per playlist entry, so repeated songs are separate items. */
    public var id: String { track.id }
    public package(set) var track: OpenShareTrack
    public package(set) var state: OpenShareTrackTransferState
    /** Set while `state` is `.inProgress`. */
    public package(set) var operation: OpenShareTrackOperation?
    /** The destination track committed for this entry; set only when `state` is `.done`. */
    public package(set) var destinationTrack: OpenShareCatalogTrack?
    public package(set) var classification: OpenShareMatchClassification?
    /** Set only when `state` is `.error`. */
    public package(set) var failure: OpenShareTrackFailure?
    /** Alternative catalog tracks the user can choose from when the match wasn't accepted. */
    public package(set) var candidates: [OpenShareMatchCandidate]
    /** Structured verification evidence for the accepted candidate, when one was accepted. */
    public package(set) var evidence: OpenShareVerificationEvidence?
    /** Candidates verification rejected as the wrong recording, with their evidence. Never offered for review. */
    public package(set) var rejected: [OpenShareMatchCandidate]

    package init(track: OpenShareTrack) {
        self.track = track
        self.state = .queued
        self.operation = nil
        self.destinationTrack = nil
        self.classification = nil
        self.failure = nil
        self.candidates = []
        self.evidence = nil
        self.rejected = []
    }

    /**
     * Lenient decoding: `evidence` and `rejected` postdate checkpoints that lack them,
     * so a missing key falls back to its default instead of failing the whole session.
     */
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        track = try container.decode(OpenShareTrack.self, forKey: .track)
        state = try container.decode(OpenShareTrackTransferState.self, forKey: .state)
        operation = try container.decodeIfPresent(OpenShareTrackOperation.self, forKey: .operation)
        destinationTrack = try container.decodeIfPresent(OpenShareCatalogTrack.self, forKey: .destinationTrack)
        classification = try container.decodeIfPresent(OpenShareMatchClassification.self, forKey: .classification)
        failure = try container.decodeIfPresent(OpenShareTrackFailure.self, forKey: .failure)
        candidates = try container.decodeIfPresent([OpenShareMatchCandidate].self, forKey: .candidates) ?? []
        evidence = try container.decodeIfPresent(OpenShareVerificationEvidence.self, forKey: .evidence)
        rejected = try container.decodeIfPresent([OpenShareMatchCandidate].self, forKey: .rejected) ?? []
    }

    /** 0-based position in the source playlist. */
    public var position: Int { track.position }
}

/** The stage of the whole transfer, reported from the operation actually running. */
public enum OpenShareTransferStage: String, Codable, Hashable, Sendable, CaseIterable {
    case connectingToProvider
    case retrievingPlaylist
    case retrievingTracks
    case generatingDocument
    case preparingTransfer
    case searchingCatalog
    case matchingTracks
    case creatingPlaylist
    case addingTracks
    case finalizing
    case finished

    public var label: String {
        switch self {
        case .connectingToProvider: return "Connecting to provider"
        case .retrievingPlaylist: return "Retrieving playlist"
        case .retrievingTracks: return "Retrieving tracks"
        case .generatingDocument: return "Generating Open Share file"
        case .preparingTransfer: return "Preparing transfer"
        case .searchingCatalog: return "Searching music catalog"
        case .matchingTracks: return "Matching tracks"
        case .creatingPlaylist: return "Creating playlist"
        case .addingTracks: return "Adding tracks"
        case .finalizing: return "Finalizing transfer"
        case .finished: return "Finished"
        }
    }
}

/** Where a transfer session is in its life. */
public enum OpenShareTransferStatus: String, Codable, Hashable, Sendable {
    /** Created, not started. */
    case pending
    case running
    /** The process ended (or the app was suspended and terminated) while it was running; it can be resumed. */
    case interrupted
    case completed
    case completedWithErrors
    case failed
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .completed, .completedWithErrors, .failed, .cancelled: return true
        case .pending, .running, .interrupted: return false
        }
    }
}

/** How a finished transfer ended. */
public enum OpenShareTransferOutcome: String, Codable, Hashable, Sendable {
    /** A playlist was created and every source track was committed. */
    case completed
    /** A playlist was created with some tracks; others failed. */
    case completedWithErrors
    /** No playlist was created, or none of the tracks could be committed. */
    case failed
    case cancelled
}

/** Counts derived from the items; always consistent with them. */
public struct OpenShareTransferCounts: Codable, Hashable, Sendable {
    public var total: Int
    public var queued: Int
    public var inProgress: Int
    public var done: Int
    public var failed: Int

    public init(total: Int = 0, queued: Int = 0, inProgress: Int = 0, done: Int = 0, failed: Int = 0) {
        self.total = total
        self.queued = queued
        self.inProgress = inProgress
        self.done = done
        self.failed = failed
    }

    public init(items: [OpenShareTransferItem]) {
        self.init(total: items.count)
        for item in items {
            switch item.state {
            case .queued: queued += 1
            case .inProgress: inProgress += 1
            case .done: done += 1
            case .error: failed += 1
            }
        }
    }

    /** Tracks that reached Done or Error. */
    public var processed: Int { done + failed }
    /** Fraction processed, or nil while the total is unknown (0 tracks loaded). */
    public var fraction: Double? { total > 0 ? Double(processed) / Double(total) : nil }
}

/** Which cover the new playlist gets. */
public enum OpenShareArtworkSelection: Codable, Hashable, Sendable {
    /** The source playlist's cover, where available and permitted. */
    case source
    /** An image the user picked, stored under this file name in the session's SDK storage. */
    case custom(fileName: String)
    /** No cover. */
    case none
}

/**
 * The single source of truth for one transfer, persisted as a checkpoint after every change
 * that matters. Read-only outside the SDK. Only the fields the official UI reads are public;
 * the rest are package — the engine owns them.
 */
public struct OpenShareTransferSession: Codable, Hashable, Sendable, Identifiable {
    public package(set) var id: String
    package var createdAt: Date
    package var updatedAt: Date
    public package(set) var status: OpenShareTransferStatus
    public package(set) var stage: OpenShareTransferStage
    /** The link the user submitted (tracking parameters removed); nil for file imports. */
    package var sourceURL: URL?
    package var reference: OpenSharePlaylistReference?
    public package(set) var provider: OpenShareProviderID
    public package(set) var destination: OpenShareDestinationIdentity
    public package(set) var options: OpenShareTransferOptions
    /** The name the user typed; nil means "use the source playlist's name". */
    package var customName: String?
    public package(set) var artworkSelection: OpenShareArtworkSelection
    /** Source playlist metadata, once retrieved. */
    package var playlistTitle: String?
    package var playlistDescription: String?
    public package(set) var playlistArtwork: OpenShareArtwork?
    package var source: OpenShareSource?
    /** File name of the generated `.openshare` document in SDK storage; nil before generation and after deletion. */
    package var documentFileName: String?
    /** The queue, in source order. Empty until the tracklist is retrieved. */
    public package(set) var items: [OpenShareTransferItem]
    /** The playlist created in the destination, once it exists. */
    package var destinationPlaylist: OpenShareDestinationPlaylist?
    /** Destination playlist ids that existed just before creation was attempted (write-ahead, to recognise an interrupted creation). */
    package var playlistIDsBeforeCreation: [String]?
    /** The name creation was attempted with. */
    package var attemptedPlaylistName: String?
    /** Why the transfer as a whole failed, when it did. */
    public package(set) var failureMessage: String?
    /** Seconds actively spent transferring, across resumes. */
    package var activeDuration: TimeInterval
    public package(set) var completedAt: Date?
    /** Set once the completion callback has been delivered, so it is never delivered twice. */
    public package(set) var completionDelivered: Bool
    /** Retries run after the first completion. */
    package var retryCount: Int
    /** The number of entries the provider said the source playlist has; nil when it never said, so completeness can't be checked. */
    package var reportedTotalTracks: Int? = nil
    /** Entries the provider reported but skipped as non-tracks (episodes, unavailable entries). */
    package var skippedEpisodeCount: Int = 0
    package var skippedUnavailableCount: Int = 0
    /** Tracks dropped by the 20,000-track cap before the transfer started. */
    package var truncatedTrackCount: Int = 0
    /** True when the final check against the destination couldn't run, so Done states are unconfirmed. */
    package var reconciliationUnverified: Bool = false
    /** True when the provider stopped at its own page limit (Spotify's 100-track embed cap) without stating a total, so the true size is unknown. */
    package var possiblyTruncated: Bool = false

    /** True when the source held more than was retrieved: the provider reported a larger total, the track cap dropped some, or the provider stopped at its own page limit. */
    public var retrievalIncomplete: Bool {
        if possiblyTruncated || truncatedTrackCount > 0 { return true }
        guard let reported = reportedTotalTracks else { return false }
        return reported > items.count + skippedEpisodeCount + skippedUnavailableCount
    }

    package init(
        id: String = UUID().uuidString, createdAt: Date = Date(), sourceURL: URL?, reference: OpenSharePlaylistReference?,
        provider: OpenShareProviderID, destination: OpenShareDestinationIdentity, options: OpenShareTransferOptions,
        customName: String?, artworkSelection: OpenShareArtworkSelection
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.status = .pending
        self.stage = .connectingToProvider
        self.sourceURL = sourceURL
        self.reference = reference
        self.provider = provider
        self.destination = destination
        self.options = options
        self.customName = customName
        self.artworkSelection = artworkSelection
        self.items = []
        self.activeDuration = 0
        self.completionDelivered = false
        self.retryCount = 0
    }

    /**
     * Lenient decoding: the checkpoint on disk predates fields added later
     * (`reportedTotalTracks`, the skipped/truncated counts, `reconciliationUnverified`,
     * `possiblyTruncated`), and a missing key must fall back to its default instead of
     * failing the whole session — the store drops a session it cannot decode. New fields
     * on this type always get a `decodeIfPresent` line here, never a bare `decode`.
     */
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        status = try container.decode(OpenShareTransferStatus.self, forKey: .status)
        stage = try container.decode(OpenShareTransferStage.self, forKey: .stage)
        sourceURL = try container.decodeIfPresent(URL.self, forKey: .sourceURL)
        reference = try container.decodeIfPresent(OpenSharePlaylistReference.self, forKey: .reference)
        provider = try container.decode(OpenShareProviderID.self, forKey: .provider)
        destination = try container.decode(OpenShareDestinationIdentity.self, forKey: .destination)
        options = try container.decode(OpenShareTransferOptions.self, forKey: .options)
        customName = try container.decodeIfPresent(String.self, forKey: .customName)
        artworkSelection = try container.decode(OpenShareArtworkSelection.self, forKey: .artworkSelection)
        playlistTitle = try container.decodeIfPresent(String.self, forKey: .playlistTitle)
        playlistDescription = try container.decodeIfPresent(String.self, forKey: .playlistDescription)
        playlistArtwork = try container.decodeIfPresent(OpenShareArtwork.self, forKey: .playlistArtwork)
        source = try container.decodeIfPresent(OpenShareSource.self, forKey: .source)
        documentFileName = try container.decodeIfPresent(String.self, forKey: .documentFileName)
        items = try container.decodeIfPresent([OpenShareTransferItem].self, forKey: .items) ?? []
        destinationPlaylist = try container.decodeIfPresent(OpenShareDestinationPlaylist.self, forKey: .destinationPlaylist)
        playlistIDsBeforeCreation = try container.decodeIfPresent([String].self, forKey: .playlistIDsBeforeCreation)
        attemptedPlaylistName = try container.decodeIfPresent(String.self, forKey: .attemptedPlaylistName)
        failureMessage = try container.decodeIfPresent(String.self, forKey: .failureMessage)
        activeDuration = try container.decodeIfPresent(TimeInterval.self, forKey: .activeDuration) ?? 0
        completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
        completionDelivered = try container.decodeIfPresent(Bool.self, forKey: .completionDelivered) ?? false
        retryCount = try container.decodeIfPresent(Int.self, forKey: .retryCount) ?? 0
        reportedTotalTracks = try container.decodeIfPresent(Int.self, forKey: .reportedTotalTracks)
        skippedEpisodeCount = try container.decodeIfPresent(Int.self, forKey: .skippedEpisodeCount) ?? 0
        skippedUnavailableCount = try container.decodeIfPresent(Int.self, forKey: .skippedUnavailableCount) ?? 0
        truncatedTrackCount = try container.decodeIfPresent(Int.self, forKey: .truncatedTrackCount) ?? 0
        reconciliationUnverified = try container.decodeIfPresent(Bool.self, forKey: .reconciliationUnverified) ?? false
        possiblyTruncated = try container.decodeIfPresent(Bool.self, forKey: .possiblyTruncated) ?? false
    }

    public var counts: OpenShareTransferCounts { OpenShareTransferCounts(items: items) }

    /** The name the destination playlist has or will get: the user's, else the source's. */
    public var resolvedPlaylistName: String? {
        if let destinationPlaylist { return destinationPlaylist.name }
        if let customName, !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return customName }
        return playlistTitle
    }

    /** The outcome, defined only once the session is terminal. */
    package var outcome: OpenShareTransferOutcome? {
        switch status {
        case .completed: return .completed
        case .completedWithErrors: return .completedWithErrors
        case .failed: return .failed
        case .cancelled: return .cancelled
        case .pending, .running, .interrupted: return nil
        }
    }
}

/** A track that was committed, with what it became in the destination. */
public struct OpenShareTransferredTrack: Codable, Hashable, Sendable, Identifiable {
    public var id: String { source.id }
    public var source: OpenShareTrack
    public var destination: OpenShareCatalogTrack
    public var classification: OpenShareMatchClassification?
    /** Structured verification evidence for the accepted candidate, when it was scored. */
    public var evidence: OpenShareVerificationEvidence?

    public init(source: OpenShareTrack, destination: OpenShareCatalogTrack, classification: OpenShareMatchClassification? = nil, evidence: OpenShareVerificationEvidence? = nil) {
        self.source = source
        self.destination = destination
        self.classification = classification
        self.evidence = evidence
    }
}

/** A track that wasn't committed, and why. */
public struct OpenShareFailedTrack: Codable, Hashable, Sendable, Identifiable {
    public var id: String { source.id }
    public var source: OpenShareTrack
    public var failure: OpenShareTrackFailure
    public var candidates: [OpenShareMatchCandidate]
    /** The match classification, when the matcher classified the track (nil for provider/network failures). */
    public var classification: OpenShareMatchClassification?
    /** Candidates verification rejected as the wrong recording, with their evidence. */
    public var rejected: [OpenShareMatchCandidate]

    public init(source: OpenShareTrack, failure: OpenShareTrackFailure, candidates: [OpenShareMatchCandidate] = [], classification: OpenShareMatchClassification? = nil, rejected: [OpenShareMatchCandidate] = []) {
        self.source = source
        self.failure = failure
        self.candidates = candidates
        self.classification = classification
        self.rejected = rejected
    }
}

/** The final, factual result of a transfer, computed from the persisted session. */
public struct OpenShareTransferResult: Codable, Hashable, Sendable, Identifiable {
    public var id: String { transferID }
    public var transferID: String
    public var outcome: OpenShareTransferOutcome
    /** The created playlist's identifier in the destination; nil when none was created. */
    public var destinationPlaylistID: String?
    public var destinationPlaylistName: String?
    public var sourceProvider: OpenShareProviderID
    public var sourceURL: URL?
    public var totalTracks: Int
    /** The number of entries the provider said the source playlist has; nil when it never said. */
    public var reportedTotalTracks: Int?
    /** Tracks dropped by the 20,000-track cap before the transfer started. */
    public var truncatedTrackCount: Int
    /** Entries the provider reported but skipped as non-tracks. */
    public var skippedEpisodeCount: Int
    public var skippedUnavailableCount: Int
    /** True when the source playlist held more than the transfer retrieved. */
    public var retrievalIncomplete: Bool
    /** True when the provider stopped at its own page limit without stating a total, so the true size is unknown. */
    public var possiblyTruncated: Bool
    /** True when the final check against the destination couldn't run, so Done states are unconfirmed. */
    public var reconciliationUnverified: Bool
    public var transferredTracks: [OpenShareTransferredTrack]
    public var failedTracks: [OpenShareFailedTrack]
    /** Entries never processed because the transfer was cancelled or failed first. */
    public var skippedTrackCount: Int
    /** The generated `.openshare` document, when it was kept. */
    public var documentURL: URL?
    /** Seconds actively spent transferring. */
    public var duration: TimeInterval
    public var completedAt: Date
    /** Why the transfer failed as a whole, when `outcome` is `.failed`. */
    public var failureMessage: String?
    /** 0 for the first completion; incremented by each retry or manual-match run after it. */
    public var revision: Int

    public init(
        transferID: String, outcome: OpenShareTransferOutcome, destinationPlaylistID: String?, destinationPlaylistName: String?,
        sourceProvider: OpenShareProviderID, sourceURL: URL?, totalTracks: Int, transferredTracks: [OpenShareTransferredTrack],
        failedTracks: [OpenShareFailedTrack], skippedTrackCount: Int, documentURL: URL?, duration: TimeInterval,
        completedAt: Date, failureMessage: String?, revision: Int,
        reportedTotalTracks: Int? = nil, truncatedTrackCount: Int = 0, skippedEpisodeCount: Int = 0,
        skippedUnavailableCount: Int = 0, retrievalIncomplete: Bool = false, reconciliationUnverified: Bool = false,
        possiblyTruncated: Bool = false
    ) {
        self.transferID = transferID
        self.outcome = outcome
        self.destinationPlaylistID = destinationPlaylistID
        self.destinationPlaylistName = destinationPlaylistName
        self.sourceProvider = sourceProvider
        self.sourceURL = sourceURL
        self.totalTracks = totalTracks
        self.reportedTotalTracks = reportedTotalTracks
        self.truncatedTrackCount = truncatedTrackCount
        self.skippedEpisodeCount = skippedEpisodeCount
        self.skippedUnavailableCount = skippedUnavailableCount
        self.retrievalIncomplete = retrievalIncomplete
        self.reconciliationUnverified = reconciliationUnverified
        self.possiblyTruncated = possiblyTruncated
        self.transferredTracks = transferredTracks
        self.failedTracks = failedTracks
        self.skippedTrackCount = skippedTrackCount
        self.documentURL = documentURL
        self.duration = duration
        self.completedAt = completedAt
        self.failureMessage = failureMessage
        self.revision = revision
    }
}

/** Live updates from a transfer, in the order they happened. */
public enum OpenShareTransferEvent: Sendable {
    /** The session changed as a whole (stage, status, metadata, tracklist loaded, playlist created). */
    case session(OpenShareTransferSession)
    /** One queue item changed; `counts` are the totals after the change. */
    case item(OpenShareTransferItem, counts: OpenShareTransferCounts)
    /** Tracklist download progress, before the queue exists. */
    case retrieval(OpenShareRetrievalProgress)
    /** The transfer reached a terminal state (first completion or after a retry). */
    case finished(OpenShareTransferResult)
}
