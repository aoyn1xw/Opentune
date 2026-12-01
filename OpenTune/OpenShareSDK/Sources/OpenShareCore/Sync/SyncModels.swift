import Foundation

public enum OpenShareSyncPolicy: String, Codable, Hashable, Sendable, CaseIterable {
    case mirrorSource
    case keepLocalAdditions
    case ask

    public var title: String {
        switch self {
        case .mirrorSource: return "Mirror Source"
        case .keepLocalAdditions: return "Keep My Changes"
        case .ask: return "Always Ask"
        }
    }

    public var explanation: String {
        switch self {
        case .mirrorSource: return "The playlist follows its source. Songs you added or removed yourself are proposed for undoing in the preview."
        case .keepLocalAdditions: return "Songs you added stay, and songs you removed stay removed. New and removed source songs still sync."
        case .ask: return "Every difference between your changes and the source is left for you to decide."
        }
    }
}

public enum OpenShareSyncOutcome: String, Codable, Hashable, Sendable {
    case upToDate
    case applied
    case appliedWithFailures
    case pendingReview
    case failed
    case inaccessible
    case rateLimited
    case offline
    case destinationMissing
    case cancelled

    public var title: String {
        switch self {
        case .upToDate: return "Up to Date"
        case .applied: return "Synced"
        case .appliedWithFailures: return "Synced with Issues"
        case .pendingReview: return "Changes to Review"
        case .failed: return "Sync Failed"
        case .inaccessible: return "Source Unavailable"
        case .rateLimited: return "Rate Limited"
        case .offline: return "Offline"
        case .destinationMissing: return "Playlist Missing"
        case .cancelled: return "Cancelled"
        }
    }

    public var isFailure: Bool {
        switch self {
        case .failed, .inaccessible, .rateLimited, .offline, .destinationMissing: return true
        case .upToDate, .applied, .appliedWithFailures, .pendingReview, .cancelled: return false
        }
    }

    package static func outcome(for error: OpenShareError) -> OpenShareSyncOutcome {
        switch error {
        case .notFound, .privateOrInaccessible, .authorizationRequired, .authorizationDenied, .notAPlaylist, .providerUnavailable:
            return .inaccessible
        case .rateLimited: return .rateLimited
        case .network: return .offline
        case .destinationPlaylistMissing: return .destinationMissing
        case .cancelled: return .cancelled
        default: return .failed
        }
    }
}

public enum OpenShareSyncTrigger: String, Codable, Hashable, Sendable {
    case manual
    case background
    case retry
}

public struct OpenShareSyncTrack: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var key: String
    public var title: String
    public var artist: String
    public var durationMs: Int64?
    public var destinationTrackID: String?
    public var failure: OpenShareTrackFailure?
    public var excludedLocally: Bool

    public init(
        id: String, key: String, title: String, artist: String, durationMs: Int64? = nil, destinationTrackID: String? = nil,
        failure: OpenShareTrackFailure? = nil, excludedLocally: Bool = false
    ) {
        self.id = id
        self.key = key
        self.title = title
        self.artist = artist
        self.durationMs = durationMs
        self.destinationTrackID = destinationTrackID
        self.failure = failure
        self.excludedLocally = excludedLocally
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        key = try container.decodeIfPresent(String.self, forKey: .key) ?? id
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        artist = try container.decodeIfPresent(String.self, forKey: .artist) ?? ""
        durationMs = try container.decodeIfPresent(Int64.self, forKey: .durationMs)
        destinationTrackID = try container.decodeIfPresent(String.self, forKey: .destinationTrackID)
        failure = try container.decodeIfPresent(OpenShareTrackFailure.self, forKey: .failure)
        excludedLocally = try container.decodeIfPresent(Bool.self, forKey: .excludedLocally) ?? false
    }

    public var isApplied: Bool { destinationTrackID != nil }
    public var isRetryable: Bool { destinationTrackID == nil && !excludedLocally }
}

public struct OpenShareSyncSnapshot: Codable, Hashable, Sendable {
    public var name: String?
    public var description: String?
    public var artworkURL: URL?
    public var tracks: [OpenShareSyncTrack]
    public var isComplete: Bool
    public var reportedTotalTracks: Int?
    public var takenAt: Date

    public init(
        name: String? = nil, description: String? = nil, artworkURL: URL? = nil, tracks: [OpenShareSyncTrack] = [],
        isComplete: Bool = true, reportedTotalTracks: Int? = nil, takenAt: Date = Date()
    ) {
        self.name = name
        self.description = description
        self.artworkURL = artworkURL
        self.tracks = tracks
        self.isComplete = isComplete
        self.reportedTotalTracks = reportedTotalTracks
        self.takenAt = takenAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        artworkURL = try container.decodeIfPresent(URL.self, forKey: .artworkURL)
        tracks = try container.decodeIfPresent([OpenShareSyncTrack].self, forKey: .tracks) ?? []
        isComplete = try container.decodeIfPresent(Bool.self, forKey: .isComplete) ?? true
        reportedTotalTracks = try container.decodeIfPresent(Int.self, forKey: .reportedTotalTracks)
        takenAt = try container.decodeIfPresent(Date.self, forKey: .takenAt) ?? Date(timeIntervalSince1970: 0)
    }

    public var failedTracks: [OpenShareSyncTrack] { tracks.filter(\.isRetryable) }
}

public struct OpenShareSyncChangeSummary: Codable, Hashable, Sendable {
    public var added: Int
    public var removed: Int
    public var moved: Int
    public var metadata: Int
    public var conflicts: Int
    public var failed: Int

    public init(added: Int = 0, removed: Int = 0, moved: Int = 0, metadata: Int = 0, conflicts: Int = 0, failed: Int = 0) {
        self.added = added
        self.removed = removed
        self.moved = moved
        self.metadata = metadata
        self.conflicts = conflicts
        self.failed = failed
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        added = try container.decodeIfPresent(Int.self, forKey: .added) ?? 0
        removed = try container.decodeIfPresent(Int.self, forKey: .removed) ?? 0
        moved = try container.decodeIfPresent(Int.self, forKey: .moved) ?? 0
        metadata = try container.decodeIfPresent(Int.self, forKey: .metadata) ?? 0
        conflicts = try container.decodeIfPresent(Int.self, forKey: .conflicts) ?? 0
        failed = try container.decodeIfPresent(Int.self, forKey: .failed) ?? 0
    }

    public var isEmpty: Bool { added == 0 && removed == 0 && moved == 0 && metadata == 0 && conflicts == 0 }

    public var text: String {
        var parts: [String] = []
        if added > 0 { parts.append("\(added) added") }
        if removed > 0 { parts.append("\(removed) removed") }
        if moved > 0 { parts.append("\(moved) moved") }
        if metadata > 0 { parts.append(metadata == 1 ? "1 detail changed" : "\(metadata) details changed") }
        if conflicts > 0 { parts.append(conflicts == 1 ? "1 conflict" : "\(conflicts) conflicts") }
        if failed > 0 { parts.append("\(failed) not matched") }
        return parts.isEmpty ? "No changes" : parts.joined(separator: ", ")
    }
}

public struct OpenShareSyncLink: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var createdAt: Date
    public var reference: OpenSharePlaylistReference
    public var sourceURL: URL?
    public var destination: OpenShareDestinationIdentity
    public var destinationPlaylistID: String
    public var playlistName: String
    public var policy: OpenShareSyncPolicy
    public var includedInBackgroundSync: Bool
    public var snapshot: OpenShareSyncSnapshot
    public var acknowledgedLocalTrackIDs: [String]
    public var lastSyncedAt: Date?
    public var lastCheckedAt: Date?
    public var lastOutcome: OpenShareSyncOutcome?
    public var lastMessage: String?
    public var pendingReview: OpenShareSyncChangeSummary?
    public var transferID: String?

    public init(
        id: String = UUID().uuidString, createdAt: Date = Date(), reference: OpenSharePlaylistReference, sourceURL: URL? = nil,
        destination: OpenShareDestinationIdentity, destinationPlaylistID: String, playlistName: String,
        policy: OpenShareSyncPolicy = .ask, includedInBackgroundSync: Bool = true, snapshot: OpenShareSyncSnapshot,
        acknowledgedLocalTrackIDs: [String] = [], lastSyncedAt: Date? = nil, lastCheckedAt: Date? = nil,
        lastOutcome: OpenShareSyncOutcome? = nil, lastMessage: String? = nil, pendingReview: OpenShareSyncChangeSummary? = nil,
        transferID: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.reference = reference
        self.sourceURL = sourceURL
        self.destination = destination
        self.destinationPlaylistID = destinationPlaylistID
        self.playlistName = playlistName
        self.policy = policy
        self.includedInBackgroundSync = includedInBackgroundSync
        self.snapshot = snapshot
        self.acknowledgedLocalTrackIDs = acknowledgedLocalTrackIDs
        self.lastSyncedAt = lastSyncedAt
        self.lastCheckedAt = lastCheckedAt
        self.lastOutcome = lastOutcome
        self.lastMessage = lastMessage
        self.pendingReview = pendingReview
        self.transferID = transferID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        reference = try container.decode(OpenSharePlaylistReference.self, forKey: .reference)
        sourceURL = try container.decodeIfPresent(URL.self, forKey: .sourceURL)
        destination = try container.decode(OpenShareDestinationIdentity.self, forKey: .destination)
        destinationPlaylistID = try container.decode(String.self, forKey: .destinationPlaylistID)
        playlistName = try container.decodeIfPresent(String.self, forKey: .playlistName) ?? ""
        policy = try container.decodeIfPresent(OpenShareSyncPolicy.self, forKey: .policy) ?? .ask
        includedInBackgroundSync = try container.decodeIfPresent(Bool.self, forKey: .includedInBackgroundSync) ?? true
        snapshot = try container.decodeIfPresent(OpenShareSyncSnapshot.self, forKey: .snapshot) ?? OpenShareSyncSnapshot()
        acknowledgedLocalTrackIDs = try container.decodeIfPresent([String].self, forKey: .acknowledgedLocalTrackIDs) ?? []
        lastSyncedAt = try container.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
        lastCheckedAt = try container.decodeIfPresent(Date.self, forKey: .lastCheckedAt)
        lastOutcome = try container.decodeIfPresent(OpenShareSyncOutcome.self, forKey: .lastOutcome)
        lastMessage = try container.decodeIfPresent(String.self, forKey: .lastMessage)
        pendingReview = try container.decodeIfPresent(OpenShareSyncChangeSummary.self, forKey: .pendingReview)
        transferID = try container.decodeIfPresent(String.self, forKey: .transferID)
    }

    public var provider: OpenShareProviderID { reference.provider }
    public var failedTrackCount: Int { snapshot.failedTracks.count }
}

public struct OpenShareSyncHistoryEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var linkID: String
    public var playlistName: String
    public var date: Date
    public var trigger: OpenShareSyncTrigger
    public var outcome: OpenShareSyncOutcome
    public var changes: OpenShareSyncChangeSummary
    public var message: String?

    public init(
        id: String = UUID().uuidString, linkID: String, playlistName: String, date: Date = Date(), trigger: OpenShareSyncTrigger,
        outcome: OpenShareSyncOutcome, changes: OpenShareSyncChangeSummary = OpenShareSyncChangeSummary(), message: String? = nil
    ) {
        self.id = id
        self.linkID = linkID
        self.playlistName = playlistName
        self.date = date
        self.trigger = trigger
        self.outcome = outcome
        self.changes = changes
        self.message = message
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        linkID = try container.decode(String.self, forKey: .linkID)
        playlistName = try container.decodeIfPresent(String.self, forKey: .playlistName) ?? ""
        date = try container.decode(Date.self, forKey: .date)
        trigger = try container.decodeIfPresent(OpenShareSyncTrigger.self, forKey: .trigger) ?? .manual
        outcome = try container.decode(OpenShareSyncOutcome.self, forKey: .outcome)
        changes = try container.decodeIfPresent(OpenShareSyncChangeSummary.self, forKey: .changes) ?? OpenShareSyncChangeSummary()
        message = try container.decodeIfPresent(String.self, forKey: .message)
    }
}

public struct OpenShareSyncSettings: Codable, Hashable, Sendable {
    public var backgroundSyncEnabled: Bool

    public init(backgroundSyncEnabled: Bool = false) {
        self.backgroundSyncEnabled = backgroundSyncEnabled
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        backgroundSyncEnabled = try container.decodeIfPresent(Bool.self, forKey: .backgroundSyncEnabled) ?? false
    }
}
