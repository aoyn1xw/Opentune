import Foundation

public enum OpenShareConflictPolicy: String, Codable, Hashable, Sendable {
    case uniqueName
    case allowSameName
    case fail
}

public enum OpenShareDocumentRetention: String, Codable, Hashable, Sendable {
    case keep
    case deleteWhenFinished
}

public struct OpenShareTransferOptions: Codable, Hashable, Sendable {
    public var matchingPolicy: OpenShareMatchingPolicy
    public var conflictPolicy: OpenShareConflictPolicy
    public var preservesDescription: Bool
    public var usesSourceArtwork: Bool
    public var documentRetention: OpenShareDocumentRetention
    public var maxConcurrentSearches: Int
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

    public static let automatic = OpenShareTransferOptions()
}

public enum OpenShareTrackTransferState: String, Codable, Hashable, Sendable, CaseIterable {
    case queued
    case inProgress
    case done
    case error

    public var label: String {
        switch self {
        case .queued: return "Queued"
        case .inProgress: return "In Progress"
        case .done: return "Done"
        case .error: return "Error"
        }
    }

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
    public var message: String

    public init(reason: Reason, message: String? = nil) {
        self.reason = reason
        self.message = message ?? Self.defaultMessage(for: reason)
    }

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

public struct OpenShareTransferItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String { track.id }
    public package(set) var track: OpenShareTrack
    public package(set) var state: OpenShareTrackTransferState
    public package(set) var operation: OpenShareTrackOperation?
    public package(set) var destinationTrack: OpenShareCatalogTrack?
    public package(set) var classification: OpenShareMatchClassification?
    public package(set) var failure: OpenShareTrackFailure?
    public package(set) var candidates: [OpenShareMatchCandidate]
    public package(set) var evidence: OpenShareVerificationEvidence?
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

    public var position: Int { track.position }
}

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

public enum OpenShareTransferStatus: String, Codable, Hashable, Sendable {
    case pending
    case running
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

public enum OpenShareTransferOutcome: String, Codable, Hashable, Sendable {
    case completed
    case completedWithErrors
    case failed
    case cancelled
}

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

    public var processed: Int { done + failed }
    public var fraction: Double? { total > 0 ? Double(processed) / Double(total) : nil }
}

public enum OpenShareArtworkSelection: Codable, Hashable, Sendable {
    case source
    case custom(fileName: String)
    case none
}

public struct OpenShareTransferSession: Codable, Hashable, Sendable, Identifiable {
    public package(set) var id: String
    package var createdAt: Date
    package var updatedAt: Date
    public package(set) var status: OpenShareTransferStatus
    public package(set) var stage: OpenShareTransferStage
    package var sourceURL: URL?
    package var reference: OpenSharePlaylistReference?
    public package(set) var provider: OpenShareProviderID
    public package(set) var destination: OpenShareDestinationIdentity
    public package(set) var options: OpenShareTransferOptions
    package var customName: String?
    public package(set) var artworkSelection: OpenShareArtworkSelection
    package var playlistTitle: String?
    package var playlistDescription: String?
    public package(set) var playlistArtwork: OpenShareArtwork?
    package var source: OpenShareSource?
    package var documentFileName: String?
    public package(set) var items: [OpenShareTransferItem]
    package var destinationPlaylist: OpenShareDestinationPlaylist?
    package var playlistIDsBeforeCreation: [String]?
    package var attemptedPlaylistName: String?
    public package(set) var failureMessage: String?
    package var activeDuration: TimeInterval
    public package(set) var completedAt: Date?
    public package(set) var completionDelivered: Bool
    package var retryCount: Int
    package var reportedTotalTracks: Int? = nil
    package var skippedEpisodeCount: Int = 0
    package var skippedUnavailableCount: Int = 0
    package var truncatedTrackCount: Int = 0
    package var reconciliationUnverified: Bool = false
    package var possiblyTruncated: Bool = false
    package var nextBatchOffset: Int? = nil

    public static let batchSize = 100

    public var hasNextBatch: Bool { nextBatchOffset != nil && status.isTerminal && destinationPlaylist != nil }

    public var retrievalIncomplete: Bool {
        if possiblyTruncated || truncatedTrackCount > 0 || nextBatchOffset != nil { return true }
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
        nextBatchOffset = try container.decodeIfPresent(Int.self, forKey: .nextBatchOffset)
    }

    public var counts: OpenShareTransferCounts { OpenShareTransferCounts(items: items) }

    public var resolvedPlaylistName: String? {
        if let destinationPlaylist { return destinationPlaylist.name }
        if let customName, !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return customName }
        return playlistTitle
    }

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

public struct OpenShareTransferredTrack: Codable, Hashable, Sendable, Identifiable {
    public var id: String { source.id }
    public var source: OpenShareTrack
    public var destination: OpenShareCatalogTrack
    public var classification: OpenShareMatchClassification?
    public var evidence: OpenShareVerificationEvidence?

    public init(source: OpenShareTrack, destination: OpenShareCatalogTrack, classification: OpenShareMatchClassification? = nil, evidence: OpenShareVerificationEvidence? = nil) {
        self.source = source
        self.destination = destination
        self.classification = classification
        self.evidence = evidence
    }
}

public struct OpenShareFailedTrack: Codable, Hashable, Sendable, Identifiable {
    public var id: String { source.id }
    public var source: OpenShareTrack
    public var failure: OpenShareTrackFailure
    public var candidates: [OpenShareMatchCandidate]
    public var classification: OpenShareMatchClassification?
    public var rejected: [OpenShareMatchCandidate]

    public init(source: OpenShareTrack, failure: OpenShareTrackFailure, candidates: [OpenShareMatchCandidate] = [], classification: OpenShareMatchClassification? = nil, rejected: [OpenShareMatchCandidate] = []) {
        self.source = source
        self.failure = failure
        self.candidates = candidates
        self.classification = classification
        self.rejected = rejected
    }
}

public struct OpenShareTransferResult: Codable, Hashable, Sendable, Identifiable {
    public var id: String { transferID }
    public var transferID: String
    public var outcome: OpenShareTransferOutcome
    public var destinationPlaylistID: String?
    public var destinationPlaylistName: String?
    public var sourceProvider: OpenShareProviderID
    public var sourceURL: URL?
    public var totalTracks: Int
    public var reportedTotalTracks: Int?
    public var truncatedTrackCount: Int
    public var skippedEpisodeCount: Int
    public var skippedUnavailableCount: Int
    public var retrievalIncomplete: Bool
    public var possiblyTruncated: Bool
    public var reconciliationUnverified: Bool
    public var transferredTracks: [OpenShareTransferredTrack]
    public var failedTracks: [OpenShareFailedTrack]
    public var skippedTrackCount: Int
    public var documentURL: URL?
    public var duration: TimeInterval
    public var completedAt: Date
    public var failureMessage: String?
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

public enum OpenShareTransferEvent: Sendable {
    case session(OpenShareTransferSession)
    case item(OpenShareTransferItem, counts: OpenShareTransferCounts)
    case retrieval(OpenShareRetrievalProgress)
    case finished(OpenShareTransferResult)
}
