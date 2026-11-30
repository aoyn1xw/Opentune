import Foundation

// OpenTune Transfer: the shared, provider-neutral models every import source
// produces and every stage (matching, review, persistence, reporting) consumes.
// Provider identifiers are kept in `TrackIdentifiers` and never mixed with
// OpenTune's own ids (`Song.videoId`, `LocalPlaylist.id`).

/** Where a transfer reads from. Raw values are persisted; never rename them. */
public enum TransferProviderID: String, Codable, Hashable, Sendable, CaseIterable {
    case appleMusic
    case spotify
    /** A Spotify "Account data" export the user requested from Spotify and picked from Files. */
    case spotifyExport
    /** CSV, JSON, TXT, M3U/M3U8, PLS, XSPF or an Apple Music / iTunes XML export. */
    case file
    case playlistLink
    case text
    case youtubeMusic
    case soundiiz
    case tuneMyMusic
}

/** What a provider can supply. */
public struct TransferProviderCapabilities: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let playlists = TransferProviderCapabilities(rawValue: 1 << 0)
    public static let librarySongs = TransferProviderCapabilities(rawValue: 1 << 1)
    public static let favorites = TransferProviderCapabilities(rawValue: 1 << 2)
    public static let savedAlbums = TransferProviderCapabilities(rawValue: 1 << 3)
    public static let playlistLinks = TransferProviderCapabilities(rawValue: 1 << 4)
    public static let isrc = TransferProviderCapabilities(rawValue: 1 << 5)
    public static let artwork = TransferProviderCapabilities(rawValue: 1 << 6)
    public static let descriptions = TransferProviderCapabilities(rawValue: 1 << 7)
    public static let trackOrder = TransferProviderCapabilities(rawValue: 1 << 8)
}

/** Whether a provider can be used right now, and if not, why — shown to the user verbatim. */
public enum TransferAvailability: Codable, Hashable, Sendable {
    /** Ready to use (already authorized, or needs nothing). */
    case available
    /** Usable after the user signs in or grants permission. */
    case requiresAuthorization
    /** Works only for some accounts (e.g. Spotify development mode allowlist). */
    case restricted(reason: String)
    /** Not usable in this build or on this device. */
    case unavailable(reason: String)

    public var isUsable: Bool {
        switch self {
        case .available, .requiresAuthorization, .restricted: return true
        case .unavailable: return false
        }
    }

    public var reason: String? {
        switch self {
        case let .restricted(reason), let .unavailable(reason): return reason
        case .available, .requiresAuthorization: return nil
        }
    }
}

/** How a provider presents itself in the source picker. */
public struct TransferProviderDescriptor: Codable, Hashable, Sendable, Identifiable {
    public var id: TransferProviderID
    public var displayName: String
    public var systemImage: String
    public var summary: String
    public var availability: TransferAvailability
    public var capabilities: TransferProviderCapabilities
    /** Connected account name, when the provider has one and is signed in. */
    public var accountName: String?
    /** A provider whose own unavailability has an alternative (e.g. Spotify → Spotify data export). */
    public var alternative: TransferProviderID?

    public init(
        id: TransferProviderID, displayName: String, systemImage: String, summary: String,
        availability: TransferAvailability, capabilities: TransferProviderCapabilities,
        accountName: String? = nil, alternative: TransferProviderID? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.systemImage = systemImage
        self.summary = summary
        self.availability = availability
        self.capabilities = capabilities
        self.accountName = accountName
        self.alternative = alternative
    }
}

/** Recording and provider identifiers for a source track. */
public struct TrackIdentifiers: Codable, Hashable, Sendable {
    /** International Standard Recording Code, uppercased without dashes, when the source supplies one. */
    public var isrc: String?
    /** Provider-specific ids keyed by provider, e.g. ["spotify": "4uLU6hMCjMI75M1A2tKUQC"]. */
    public var providerIds: [String: String]
    /** A link back to the item on its service, when known. */
    public var sourceURL: String?

    public init(isrc: String? = nil, providerIds: [String: String] = [:], sourceURL: String? = nil) {
        self.isrc = TrackIdentifiers.normalizeISRC(isrc)
        self.providerIds = providerIds
        self.sourceURL = sourceURL
    }

    /** "us-rc1-76-07839" → "USRC17607839"; nil unless it is 12 alphanumerics in ISRC shape. */
    public static func normalizeISRC(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        guard cleaned.count == 12 else { return nil }
        let chars = Array(cleaned)
        guard chars[0].isLetter, chars[1].isLetter, chars[2...4].allSatisfy({ $0.isLetter || $0.isNumber }),
              chars[5...11].allSatisfy(\.isNumber) else { return nil }
        return cleaned
    }
}

/** One track as the source describes it. Nothing here is guessed. */
public struct SourceTrack: Codable, Hashable, Sendable, Identifiable {
    /** Stable within its playlist: the provider's item id, or a deterministic hash of position+metadata. */
    public var id: String
    /** 0-based position in the source playlist; repeated songs keep distinct positions. */
    public var position: Int
    public var title: String
    public var artists: [String]
    public var album: String?
    public var durationMs: Int64?
    public var releaseDate: String?
    public var isExplicit: Bool?
    public var identifiers: TrackIdentifiers
    /** A local audio file the playlist referenced (file imports only); never fetched remotely. */
    public var localFilePath: String?
    /** A remote URL the playlist referenced; recorded as metadata, never downloaded. */
    public var remoteURL: String?

    public init(
        id: String, position: Int, title: String, artists: [String], album: String? = nil,
        durationMs: Int64? = nil, releaseDate: String? = nil, isExplicit: Bool? = nil,
        identifiers: TrackIdentifiers = TrackIdentifiers(), localFilePath: String? = nil, remoteURL: String? = nil
    ) {
        self.id = id
        self.position = position
        self.title = title
        self.artists = artists
        self.album = album
        self.durationMs = durationMs
        self.releaseDate = releaseDate
        self.isExplicit = isExplicit
        self.identifiers = identifiers
        self.localFilePath = localFilePath
        self.remoteURL = remoteURL
    }

    public var primaryArtist: String { artists.first ?? "" }
    public var artistLine: String { artists.joined(separator: ", ") }
}

/** A playlist or library collection from a source. */
public struct SourcePlaylist: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case playlist, likedSongs, librarySongs, album
    }

    /** The provider's id (or a file-derived id); unique within one provider. */
    public var id: String
    public var providerID: TransferProviderID
    public var kind: Kind
    public var name: String
    public var description: String?
    public var artworkURL: String?
    public var ownerName: String?
    /** What the source reported before tracks were fetched; nil if it didn't say. */
    public var reportedTrackCount: Int?
    /** Loaded tracks in source order, or nil until fetched. */
    public var tracks: [SourceTrack]?

    public init(
        id: String, providerID: TransferProviderID, kind: Kind = .playlist, name: String, description: String? = nil,
        artworkURL: String? = nil, ownerName: String? = nil, reportedTrackCount: Int? = nil, tracks: [SourceTrack]? = nil
    ) {
        self.id = id
        self.providerID = providerID
        self.kind = kind
        self.name = name
        self.description = description
        self.artworkURL = artworkURL
        self.ownerName = ownerName
        self.reportedTrackCount = reportedTrackCount
        self.tracks = tracks
    }

    public var trackCount: Int? { tracks?.count ?? reportedTrackCount }
}

/** What happens when an imported playlist's name matches an existing OpenTune playlist. */
public enum TransferConflictPolicy: String, Codable, Hashable, Sendable, CaseIterable {
    /** Create a new playlist alongside (named "Name (2)" etc. if needed). */
    case createSeparate
    /** Append matched tracks to the existing playlist. */
    case merge
    /** Replace the existing playlist's tracks; the UI must confirm explicitly first. Undoable. */
    case replace
    /** Leave the existing playlist alone and don't import this one. */
    case skip
    /** Create a new playlist with a user-chosen name (see `TransferOptions.renames`). */
    case rename
}

public struct TransferOptions: Codable, Hashable, Sendable {
    public var preservePlaylistNames: Bool
    public var preserveTrackOrder: Bool
    public var preserveDescriptions: Bool
    /** Keep a song that appears more than once in a source playlist as repeated entries. */
    public var preserveDuplicates: Bool
    public var skipUnavailableTracks: Bool
    /** Hold potential/ambiguous matches for review instead of skipping them. */
    public var reviewUncertainMatches: Bool
    public var conflictPolicy: TransferConflictPolicy
    /** Per-source-playlist overrides of the conflict policy, keyed by `SourcePlaylist.id`. */
    public var conflictOverrides: [String: TransferConflictPolicy]
    /** New names for `.rename`, keyed by `SourcePlaylist.id`. */
    public var renames: [String: String]
    /** When set, imported playlists go into a folder with this name (created if missing). */
    public var collectionFolderName: String?
    /** Also like (favorite) the matches of liked-songs collections. */
    public var importFavorites: Bool
    /**
     * "Import into this playlist": source playlist id → the OpenTune playlist id to merge into,
     * regardless of names. Takes precedence over the conflict policy for those playlists.
     */
    public var mergeTargetPlaylistIDs: [String: String]?

    public init(
        preservePlaylistNames: Bool = true, preserveTrackOrder: Bool = true, preserveDescriptions: Bool = true,
        preserveDuplicates: Bool = false, skipUnavailableTracks: Bool = true, reviewUncertainMatches: Bool = true,
        conflictPolicy: TransferConflictPolicy = .createSeparate, conflictOverrides: [String: TransferConflictPolicy] = [:],
        renames: [String: String] = [:], collectionFolderName: String? = nil, importFavorites: Bool = true
    ) {
        self.preservePlaylistNames = preservePlaylistNames
        self.preserveTrackOrder = preserveTrackOrder
        self.preserveDescriptions = preserveDescriptions
        self.preserveDuplicates = preserveDuplicates
        self.skipUnavailableTracks = skipUnavailableTracks
        self.reviewUncertainMatches = reviewUncertainMatches
        self.conflictPolicy = conflictPolicy
        self.conflictOverrides = conflictOverrides
        self.renames = renames
        self.collectionFolderName = collectionFolderName
        self.importFavorites = importFavorites
    }

    public func policy(for playlistID: String) -> TransferConflictPolicy {
        conflictOverrides[playlistID] ?? conflictPolicy
    }
}

/**
 * How sure the matcher is. These are heuristic tiers from deterministic rules,
 * not statistical probabilities, and the UI must not present them as such.
 */
public enum MatchClassification: String, Codable, Hashable, Sendable, CaseIterable {
    /** Same recording id (ISRC) or exact normalized title+artist+version with agreeing duration. */
    case exact
    /** Strong agreement; accepted automatically. */
    case high
    /** Plausible but needs a look. */
    case potential
    /** Several candidates are about equally plausible. */
    case ambiguous
    /** The catalog search found nothing suitable. */
    case unavailable
    /** The source item can't be matched at all (e.g. a podcast episode, a local file with no metadata). */
    case unsupported

    public var isAutoAccepted: Bool { self == .exact || self == .high }
    public var needsReview: Bool { self == .potential || self == .ambiguous }
}

/** Recording variants that must not be swapped for one another. */
public struct RecordingVersion: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let live = RecordingVersion(rawValue: 1 << 0)
    public static let remix = RecordingVersion(rawValue: 1 << 1)
    public static let acoustic = RecordingVersion(rawValue: 1 << 2)
    public static let instrumental = RecordingVersion(rawValue: 1 << 3)
    public static let remaster = RecordingVersion(rawValue: 1 << 4)
    public static let explicit = RecordingVersion(rawValue: 1 << 5)
    public static let clean = RecordingVersion(rawValue: 1 << 6)
    public static let radioEdit = RecordingVersion(rawValue: 1 << 7)
    public static let extended = RecordingVersion(rawValue: 1 << 8)
    public static let cover = RecordingVersion(rawValue: 1 << 9)
    public static let karaoke = RecordingVersion(rawValue: 1 << 10)
    public static let spedUp = RecordingVersion(rawValue: 1 << 11)
    public static let slowed = RecordingVersion(rawValue: 1 << 12)
    public static let demo = RecordingVersion(rawValue: 1 << 13)
}

/** One OpenTune catalog result considered for a source track. */
public struct MatchCandidate: Codable, Hashable, Sendable, Identifiable {
    public var song: Song
    /** Internal heuristic score 0...1; for ordering and thresholds only, not a probability. */
    public var score: Double
    /** Human-readable reasons, e.g. "Same ISRC", "Duration within 2 s", "Live version differs". */
    public var reasons: [String]
    public var version: RecordingVersion

    public var id: String { song.videoId }

    public init(song: Song, score: Double, reasons: [String] = [], version: RecordingVersion = []) {
        self.song = song
        self.score = score
        self.reasons = reasons
        self.version = version
    }
}

/** What the user (or the automatic rules) decided for a source track. */
public enum MatchDecision: String, Codable, Hashable, Sendable {
    /** Waiting for matching or for review. */
    case pending
    /** Accepted automatically by the rules. */
    case autoAccepted
    /** The user accepted the suggested or an alternative candidate. */
    case accepted
    /** The user picked a song from a manual search. */
    case manual
    /** The user rejected all candidates; the track goes to Unmatched Music. */
    case rejected
    /** The user (or skip-unavailable) chose to leave it out. */
    case skipped
    /** Matching failed (network etc.); can be retried. */
    case failed
}

public struct TrackMatchResult: Codable, Hashable, Sendable {
    public var sourceTrackID: String
    public var classification: MatchClassification
    public var candidates: [MatchCandidate]
    public var decision: MatchDecision
    /** The song that will be imported, once decided. */
    public var chosen: Song?
    public var failureMessage: String?
    /**
     * True when the listener chose to leave this track out. Tracks skipped by the
     * options (unavailable, or uncertain with review off) still go to Unmatched Music.
     */
    public var skippedByUser: Bool?

    public init(
        sourceTrackID: String, classification: MatchClassification, candidates: [MatchCandidate] = [],
        decision: MatchDecision = .pending, chosen: Song? = nil, failureMessage: String? = nil
    ) {
        self.sourceTrackID = sourceTrackID
        self.classification = classification
        self.candidates = candidates
        self.decision = decision
        self.chosen = chosen
        self.failureMessage = failureMessage
    }

    /** True when this track will be written to the destination playlist. */
    public var willImport: Bool {
        chosen != nil && (decision == .autoAccepted || decision == .accepted || decision == .manual)
    }
}

public enum TransferPhase: String, Codable, Hashable, Sendable {
    case loadingSource, matching, awaitingReview, applying, finished
}

/** Live progress from real work; ETA only from measured throughput. */
public struct TransferProgress: Codable, Hashable, Sendable {
    public var phase: TransferPhase
    public var playlistIndex: Int
    public var playlistCount: Int
    public var currentPlaylistName: String?
    public var currentTrackTitle: String?
    public var processed: Int
    public var total: Int
    public var matched: Int
    public var needsReview: Int
    public var unavailable: Int
    public var failed: Int
    /** When matching of this run began (measured; excludes time spent paused). */
    public var startedAt: Date?

    public init(
        phase: TransferPhase = .loadingSource, playlistIndex: Int = 0, playlistCount: Int = 0,
        currentPlaylistName: String? = nil, currentTrackTitle: String? = nil, processed: Int = 0, total: Int = 0,
        matched: Int = 0, needsReview: Int = 0, unavailable: Int = 0, failed: Int = 0, startedAt: Date? = nil
    ) {
        self.phase = phase
        self.playlistIndex = playlistIndex
        self.playlistCount = playlistCount
        self.currentPlaylistName = currentPlaylistName
        self.currentTrackTitle = currentTrackTitle
        self.processed = processed
        self.total = total
        self.matched = matched
        self.needsReview = needsReview
        self.unavailable = unavailable
        self.failed = failed
        self.startedAt = startedAt
    }

    public var fraction: Double { total > 0 ? min(1, Double(processed) / Double(total)) : 0 }

    /**
     * Remaining seconds from the measured rate, or nil until at least
     * `minimumSamples` tracks and 5 seconds have been measured.
     */
    public func estimatedRemaining(now: Date = Date(), minimumSamples: Int = 10) -> TimeInterval? {
        guard let startedAt, processed >= minimumSamples, total > processed else { return nil }
        let elapsed = now.timeIntervalSince(startedAt)
        guard elapsed >= 5 else { return nil }
        return elapsed / Double(processed) * Double(total - processed)
    }
}

public enum TransferStatus: String, Codable, Hashable, Sendable, CaseIterable {
    case pending, running, paused, interrupted, awaitingReview, completed, failed, cancelled

    public var isActive: Bool { self == .running }
    public var isResumable: Bool { self == .paused || self == .interrupted || self == .failed || self == .pending }
}

/** What was written to the library for one source playlist, for idempotency and undo. */
public struct AppliedPlaylistRecord: Codable, Hashable, Sendable {
    public enum Mode: String, Codable, Hashable, Sendable {
        case created, merged, replaced, skipped, likedOnly
    }

    public var sourcePlaylistID: String
    public var mode: Mode
    /** The OpenTune playlist written to; nil for skipped / likedOnly. */
    public var playlistID: String?
    public var playlistName: String?
    /** Songs this import added, in order (for undoing a merge). */
    public var addedSongIDs: [String]
    /** The destination's songs before a merge/replace, to restore on undo. */
    public var previousSongs: [Song]?
    /** Songs newly liked by this import (for undo). */
    public var likedSongIDs: [String]
    public var appliedAt: Date

    public init(
        sourcePlaylistID: String, mode: Mode, playlistID: String? = nil, playlistName: String? = nil,
        addedSongIDs: [String] = [], previousSongs: [Song]? = nil, likedSongIDs: [String] = [], appliedAt: Date = Date()
    ) {
        self.sourcePlaylistID = sourcePlaylistID
        self.mode = mode
        self.playlistID = playlistID
        self.playlistName = playlistName
        self.addedSongIDs = addedSongIDs
        self.previousSongs = previousSongs
        self.likedSongIDs = likedSongIDs
        self.appliedAt = appliedAt
    }
}

/**
 * Saved just before a playlist is written, so a crash between the write and
 * its `AppliedPlaylistRecord` can be recognised on retry instead of writing twice.
 */
public struct PendingPlaylistWrite: Codable, Hashable, Sendable {
    public var sourcePlaylistID: String
    /** Playlists that existed before the write; a created playlist is one not in this list. */
    public var existingPlaylistIDs: [String]
    /** The playlist merged into or replaced; nil when a new playlist is created (or nothing is written). */
    public var targetPlaylistID: String?
    /** The destination's song ids as they will be once the write succeeds. */
    public var expectedSongIDs: [String]
    public var addedSongIDs: [String]
    public var previousSongs: [Song]?
    public var mode: AppliedPlaylistRecord.Mode
    public var startedAt: Date

    public init(
        sourcePlaylistID: String, existingPlaylistIDs: [String], targetPlaylistID: String?, expectedSongIDs: [String],
        addedSongIDs: [String], previousSongs: [Song]?, mode: AppliedPlaylistRecord.Mode, startedAt: Date = Date()
    ) {
        self.sourcePlaylistID = sourcePlaylistID
        self.existingPlaylistIDs = existingPlaylistIDs
        self.targetPlaylistID = targetPlaylistID
        self.expectedSongIDs = expectedSongIDs
        self.addedSongIDs = addedSongIDs
        self.previousSongs = previousSongs
        self.mode = mode
        self.startedAt = startedAt
    }
}

/** The final, factual outcome of a transfer. */
public struct TransferReport: Codable, Hashable, Sendable {
    public var playlistsCreated: Int
    public var playlistsMerged: Int
    public var playlistsReplaced: Int
    public var playlistsSkipped: Int
    public var tracksImported: Int
    public var duplicatesPreserved: Int
    public var duplicatesSkipped: Int
    public var unmatched: Int
    public var skipped: Int
    public var favoritesAdded: Int
    public var failures: [String]
    /** Wall-clock seconds the transfer actively ran (matching + applying). */
    public var activeDuration: TimeInterval
    public var completedAt: Date

    public init(
        playlistsCreated: Int = 0, playlistsMerged: Int = 0, playlistsReplaced: Int = 0, playlistsSkipped: Int = 0,
        tracksImported: Int = 0, duplicatesPreserved: Int = 0, duplicatesSkipped: Int = 0, unmatched: Int = 0,
        skipped: Int = 0, favoritesAdded: Int = 0, failures: [String] = [], activeDuration: TimeInterval = 0,
        completedAt: Date = Date()
    ) {
        self.playlistsCreated = playlistsCreated
        self.playlistsMerged = playlistsMerged
        self.playlistsReplaced = playlistsReplaced
        self.playlistsSkipped = playlistsSkipped
        self.tracksImported = tracksImported
        self.duplicatesPreserved = duplicatesPreserved
        self.duplicatesSkipped = duplicatesSkipped
        self.unmatched = unmatched
        self.skipped = skipped
        self.favoritesAdded = favoritesAdded
        self.failures = failures
        self.activeDuration = activeDuration
        self.completedAt = completedAt
    }
}

/** A persisted transfer: its inputs, checkpointed match results, what was applied, and the report. */
public struct TransferSession: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var providerID: TransferProviderID
    /** A short label for lists, e.g. "Spotify · 3 playlists" or a file name. */
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    public var status: TransferStatus
    public var options: TransferOptions
    /** Selected playlists with their tracks loaded, in the order chosen. */
    public var playlists: [SourcePlaylist]
    /** Checkpointed results: `results[sourcePlaylistID][sourceTrackID]`. */
    public var results: [String: [String: TrackMatchResult]]
    /** Written playlists, keyed by `SourcePlaylist.id`; a playlist present here is never written again. */
    public var applied: [String: AppliedPlaylistRecord]
    public var progress: TransferProgress
    public var report: TransferReport?
    public var errorMessage: String?
    /** Seconds actively spent before the current run (resumes add to it). */
    public var accumulatedActiveSeconds: TimeInterval
    /** Write-ahead intents for playlists being written; normally empty between writes. */
    public var pendingWrites: [String: PendingPlaylistWrite]?

    public init(
        id: String = UUID().uuidString, providerID: TransferProviderID, title: String, createdAt: Date = Date(),
        status: TransferStatus = .pending, options: TransferOptions = TransferOptions(), playlists: [SourcePlaylist]
    ) {
        self.id = id
        self.providerID = providerID
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.status = status
        self.options = options
        self.playlists = playlists
        self.results = [:]
        self.applied = [:]
        self.progress = TransferProgress(playlistCount: playlists.count, total: playlists.reduce(0) { $0 + ($1.tracks?.count ?? 0) })
        self.report = nil
        self.errorMessage = nil
        self.accumulatedActiveSeconds = 0
    }

    public func result(playlistID: String, trackID: String) -> TrackMatchResult? {
        results[playlistID]?[trackID]
    }

    /** Tracks waiting for the user, across all playlists. */
    public var pendingReviewCount: Int {
        results.values.reduce(0) { $0 + $1.values.filter { $0.decision == .pending && $0.classification.needsReview }.count }
    }
}

/** A source track that couldn't be matched, kept so it can be resolved later. */
public struct UnmatchedTrack: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var sessionID: String
    public var providerID: TransferProviderID
    public var sourceTrack: SourceTrack
    public var sourcePlaylistID: String
    public var sourcePlaylistName: String
    /** The OpenTune playlist it was meant for, if one was written. */
    public var destinationPlaylistID: String?
    /** Where it belonged in the destination, counting only tracks that were imported before it. */
    public var intendedIndex: Int?
    public var reason: MatchClassification
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString, sessionID: String, providerID: TransferProviderID, sourceTrack: SourceTrack,
        sourcePlaylistID: String, sourcePlaylistName: String, destinationPlaylistID: String? = nil,
        intendedIndex: Int? = nil, reason: MatchClassification, createdAt: Date = Date()
    ) {
        self.id = id
        self.sessionID = sessionID
        self.providerID = providerID
        self.sourceTrack = sourceTrack
        self.sourcePlaylistID = sourcePlaylistID
        self.sourcePlaylistName = sourcePlaylistName
        self.destinationPlaylistID = destinationPlaylistID
        self.intendedIndex = intendedIndex
        self.reason = reason
        self.createdAt = createdAt
    }
}

/** Errors any transfer stage can raise; `userMessage` is safe to show (never contains tokens). */
public enum TransferError: Error, Hashable, Sendable, LocalizedError {
    case notAuthorized(provider: TransferProviderID)
    case authorizationDenied(provider: TransferProviderID)
    case authorizationCancelled
    case providerUnavailable(provider: TransferProviderID, reason: String)
    case subscriptionRequired(provider: TransferProviderID)
    case rateLimited(retryAfterSeconds: Int?)
    case network(String)
    case notFound(String)
    case privateOrInaccessible(String)
    case unsupportedURL(String)
    case unsupportedFormat(String)
    case fileTooLarge(limitBytes: Int64)
    case malformedFile(String)
    case cancelled
    case storage(String)

    public var userMessage: String {
        switch self {
        case let .notAuthorized(p): return "Connect \(p.displayName) to continue."
        case let .authorizationDenied(p): return "\(p.displayName) access was denied. You can allow it in Settings, or import from a file instead."
        case .authorizationCancelled: return "Sign-in was cancelled."
        case let .providerUnavailable(_, reason): return reason
        case let .subscriptionRequired(p): return "This needs an active \(p.displayName) subscription."
        case let .rateLimited(s): return s.map { "The service asked OpenTune to slow down. Try again in \($0) seconds." } ?? "The service is limiting requests. Try again shortly."
        case let .network(detail): return detail.isEmpty ? "A network error occurred." : detail
        case let .notFound(what): return "\(what) couldn't be found."
        case let .privateOrInaccessible(what): return "\(what) is private or not available to this account."
        case let .unsupportedURL(detail): return detail
        case let .unsupportedFormat(detail): return detail
        case let .fileTooLarge(limit): return "The file is larger than the \(ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)) OpenTune can import."
        case let .malformedFile(detail): return "The file couldn't be read: \(detail)"
        case .cancelled: return "The transfer was cancelled."
        case let .storage(detail): return "Couldn't save the transfer: \(detail)"
        }
    }

    public var errorDescription: String? { userMessage }
}

public extension TransferProviderID {
    var displayName: String {
        switch self {
        case .appleMusic: return "Apple Music"
        case .spotify: return "Spotify"
        case .spotifyExport: return "Spotify data export"
        case .file: return "File"
        case .playlistLink: return "Playlist link"
        case .text: return "Text"
        case .youtubeMusic: return "YouTube Music"
        case .soundiiz: return "Soundiiz"
        case .tuneMyMusic: return "TuneMyMusic"
        }
    }
}
