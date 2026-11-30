import Foundation

// Matching contracts: the destination's catalog as the SDK sees it, and the shape of a match.

/** A track in the destination application's catalog. */
public struct OpenShareCatalogTrack: Codable, Hashable, Sendable, Identifiable {
    /** The destination's identifier; what `OpenShareDestination.insert` receives back. */
    public var id: String
    public var title: String
    public var artists: [String]
    public var album: String?
    public var durationMs: Int64?
    public var isrc: String?
    public var isExplicit: Bool?
    public var artworkURL: URL?
    /**
     * True when the catalog marks this result as something other than the official audio
     * recording (e.g. a user-uploaded video). Such results are never auto-accepted as exact.
     */
    public var isUnofficial: Bool
    /**
     * The adapter's own encoding of its native track model, handed back untouched on insert,
     * so the adapter doesn't need a second lookup. Opaque to the SDK.
     */
    public var payload: Data?
    /** Disc number within a multi-disc release, when the catalog knows it. */
    public var discNumber: Int?
    /** Track number within its disc, when the catalog knows it. */
    public var trackNumber: Int?
    /** Release date "YYYY", "YYYY-MM" or "YYYY-MM-DD", as the catalog gave it. */
    public var releaseDate: String?

    public init(
        id: String, title: String, artists: [String], album: String? = nil, durationMs: Int64? = nil, isrc: String? = nil,
        isExplicit: Bool? = nil, artworkURL: URL? = nil, isUnofficial: Bool = false, payload: Data? = nil,
        discNumber: Int? = nil, trackNumber: Int? = nil, releaseDate: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artists = artists
        self.album = album
        self.durationMs = durationMs
        self.isrc = isrc
        self.isExplicit = isExplicit
        self.artworkURL = artworkURL
        self.isUnofficial = isUnofficial
        self.payload = payload
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.releaseDate = releaseDate
    }

    /**
     * Decodes leniently: the disc, track-number and release-date fields are newer than the
     * rest, so sessions written before they existed still load (as "unknown").
     */
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        artists = try container.decode([String].self, forKey: .artists)
        album = try container.decodeIfPresent(String.self, forKey: .album)
        durationMs = try container.decodeIfPresent(Int64.self, forKey: .durationMs)
        isrc = try container.decodeIfPresent(String.self, forKey: .isrc)
        isExplicit = try container.decodeIfPresent(Bool.self, forKey: .isExplicit)
        artworkURL = try container.decodeIfPresent(URL.self, forKey: .artworkURL)
        isUnofficial = try container.decodeIfPresent(Bool.self, forKey: .isUnofficial) ?? false
        payload = try container.decodeIfPresent(Data.self, forKey: .payload)
        discNumber = try container.decodeIfPresent(Int.self, forKey: .discNumber)
        trackNumber = try container.decodeIfPresent(Int.self, forKey: .trackNumber)
        releaseDate = try container.decodeIfPresent(String.self, forKey: .releaseDate)
    }

    public var artistText: String { artists.joined(separator: ", ") }
}

/** What kind of catalog search a query is: free text, or a targeted identifier/field search. */
public enum OpenShareCatalogQueryKind: String, Codable, Hashable, Sendable, CaseIterable {
    /** Free text built from the source track, e.g. "Song Title Primary Artist". */
    case text
    /** Search by recording identifier; `text` is the normalized ISRC. */
    case isrc
    /** Free text built from title, primary artist and album, e.g. "Song Title Primary Artist Album". */
    case titleArtistAlbum
}

/** A catalog search the SDK asks the destination to run. */
public struct OpenShareCatalogQuery: Hashable, Sendable {
    /** Free text built from the source track, e.g. "Song Title Primary Artist". */
    public var text: String
    /** The source track being matched, for adapters that can search by ISRC or other fields. */
    public var track: OpenShareTrack
    /** The most results the SDK will look at. */
    public var limit: Int
    /** What the adapter should search by; `.text` unless the engine asked for a targeted search. */
    public var kind: OpenShareCatalogQueryKind

    public init(text: String, track: OpenShareTrack, limit: Int = 20, kind: OpenShareCatalogQueryKind = .text) {
        self.text = text
        self.track = track
        self.limit = limit
        self.kind = kind
    }
}

/**
 * The destination application's catalog search. Implement it by calling the same search
 * service the application's own search screen uses.
 */
public protocol OpenShareCatalogSearchProvider: Sendable {
    /**
     * Catalog tracks for [query], best first. Throw `OpenShareError.rateLimited` or `.network`
     * for transient failures (the SDK retries those) and return an empty array for "no results".
     * A query with `kind == .isrc` may be answered from the query track's ISRC instead of its
     * text; a query with `kind == .titleArtistAlbum` is a text search that includes the album.
     */
    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack]
}

/**
 * What an external recording verifier concluded about one candidate. The SDK never imports
 * the verifier: the destination supplies the verdict through `verifyRecording`, and the
 * matcher treats it as corroboration of its own rules — the same procedure Library
 * Intelligence, playlist creation and the rest of the host app already decide versions with.
 */
public struct OpenShareRecordingVerification: Hashable, Sendable {
    /** The external verifier's verdict for this source/candidate pair. */
    public enum Verdict: String, Hashable, Sendable, CaseIterable {
        /** The candidate is the same recording as the source. */
        case sameRecording
        /** The candidate is provably a different recording (version, duration, or identifier contradiction). */
        case differentRecording
        /** Identity is plausible but the metadata doesn't confirm it — the matcher's own rules decide. */
        case unverifiable
        /** There is no usable title on one side, so nothing could be verified at all. */
        case unsupported
    }

    public var verdict: Verdict
    /** Human-readable reasons, in the verifier's own words. */
    public var reasons: [String]

    public init(verdict: Verdict, reasons: [String] = []) {
        self.verdict = verdict
        self.reasons = reasons
    }
}

public extension OpenShareCatalogSearchProvider {
    /**
     * An external verifier's verdict for [candidate] against [source], when the destination has one.
     * The default is no opinion: the matcher's own rules decide. The matching engine calls it once
     * per scored candidate; it must be synchronous and cheap — a pure metadata comparison, never a
     * network call — because it runs on the matching path for every candidate.
     */
    func verifyRecording(source: OpenShareTrack, candidate: OpenShareCatalogTrack) -> OpenShareRecordingVerification? { nil }
}

/**
 * How sure the matcher is. These are tiers from deterministic rules, not statistical
 * probabilities, and must not be presented as percentages.
 */
public enum OpenShareMatchClassification: String, Codable, Hashable, Sendable, CaseIterable {
    /** Same recording identifier, or exact title + primary artist + version with agreeing duration. */
    case exact
    /** Strong agreement; accepted automatically under the default policy. */
    case highConfidence
    /** Plausible candidates exist but none is reliable enough to accept automatically. */
    case ambiguous
    /** Catalog results were found, but verification rejected them as the wrong recording. */
    case rejected
    /** The catalog search returned nothing suitable. */
    case unmatched
    /** The catalog has the recording but reports it can't be used. */
    case unavailable
    /** The source entry can't be matched at all (e.g. no title). */
    case unsupported
}

/** The outcome of one verification signal: it agrees, it contradicts, or it couldn't be checked. */
public enum OpenShareVerificationSignal: String, Codable, Hashable, Sendable, CaseIterable {
    /** Both sides carry the signal and agree. */
    case match
    /** Both sides carry the signal and disagree. */
    case mismatch
    /** At least one side doesn't carry the signal, or it agrees only loosely. */
    case unknown
}

/**
 * Structured verification evidence for one candidate: the per-signal outcome of every
 * check the matcher ran, so a result can be explained (and shown in the UI) without
 * parsing free-text reasons. A signal is `.unknown` when a side doesn't carry it —
 * an unknown duration, for example, is never presented as an agreement.
 */
public struct OpenShareVerificationEvidence: Codable, Hashable, Sendable {
    /** Normalized core titles are identical. */
    public var title: OpenShareVerificationSignal
    /** The primary artist agrees. */
    public var artist: OpenShareVerificationSignal
    /** The source track's duration in milliseconds, when the source gave one. */
    public var sourceDurationMs: Int64?
    /** The candidate's duration in milliseconds, when the catalog gave one. */
    public var destinationDurationMs: Int64?
    /** Absolute duration difference in milliseconds, when both durations are known. */
    public var durationDifferenceMs: Int64?
    /**
     * Absolute duration difference as a fraction of the longer duration (0...1),
     * when both durations are known. A 3 s difference matters more on a 20 s track than on a 200 s one.
     */
    package var durationRelativeDifference: Double?
    /** Whether the durations agree: strong agreement, loose agreement, contradiction, or unchecked. */
    public var duration: OpenShareVerificationSignal
    /** False when either side lacks a duration: nothing about the durations was verified. */
    public var durationVerified: Bool
    /** The recording identifiers agree. */
    public var isrc: OpenShareVerificationSignal
    /** The albums agree. */
    public var album: OpenShareVerificationSignal
    /** The recording versions agree (no hard version difference, no explicit mismatch). */
    public var version: OpenShareVerificationSignal
    /** The explicit flags agree. */
    public var explicit: OpenShareVerificationSignal
    /** The disc numbers agree. */
    public var discNumber: OpenShareVerificationSignal
    /** The track numbers agree. */
    public var trackNumber: OpenShareVerificationSignal
    /** The release years agree. */
    public var releaseYear: OpenShareVerificationSignal
    /** Human-readable reasons, the same list the candidate carries. */
    public var reasons: [String]

    public init(
        title: OpenShareVerificationSignal = .unknown, artist: OpenShareVerificationSignal = .unknown,
        sourceDurationMs: Int64? = nil, destinationDurationMs: Int64? = nil, durationDifferenceMs: Int64? = nil,
        durationRelativeDifference: Double? = nil, duration: OpenShareVerificationSignal = .unknown,
        durationVerified: Bool = false, isrc: OpenShareVerificationSignal = .unknown,
        album: OpenShareVerificationSignal = .unknown, version: OpenShareVerificationSignal = .unknown,
        explicit: OpenShareVerificationSignal = .unknown, discNumber: OpenShareVerificationSignal = .unknown,
        trackNumber: OpenShareVerificationSignal = .unknown, releaseYear: OpenShareVerificationSignal = .unknown,
        reasons: [String] = []
    ) {
        self.title = title
        self.artist = artist
        self.sourceDurationMs = sourceDurationMs
        self.destinationDurationMs = destinationDurationMs
        self.durationDifferenceMs = durationDifferenceMs
        self.durationRelativeDifference = durationRelativeDifference
        self.duration = duration
        self.durationVerified = durationVerified
        self.isrc = isrc
        self.album = album
        self.version = version
        self.explicit = explicit
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.releaseYear = releaseYear
        self.reasons = reasons
    }
}

/** One catalog result considered for a source track. */
public struct OpenShareMatchCandidate: Codable, Hashable, Sendable, Identifiable {
    public var track: OpenShareCatalogTrack
    /** Internal heuristic score, 0...1, for ordering and thresholds only. Not a probability. */
    public var score: Double
    /** Human-readable reasons, e.g. "Same ISRC", "Duration within 2 s", "Live version differs". */
    public var reasons: [String]
    /** Structured per-signal verification evidence for this candidate, when the matcher scored it. */
    public var evidence: OpenShareVerificationEvidence?

    public var id: String { track.id }

    public init(track: OpenShareCatalogTrack, score: Double, reasons: [String] = [], evidence: OpenShareVerificationEvidence? = nil) {
        self.track = track
        self.score = score
        self.reasons = reasons
        self.evidence = evidence
    }

    /**
     * Decodes leniently: `evidence` is newer than the rest, so candidates written before it
     * existed still load (without evidence).
     */
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        track = try container.decode(OpenShareCatalogTrack.self, forKey: .track)
        score = try container.decode(Double.self, forKey: .score)
        reasons = try container.decodeIfPresent([String].self, forKey: .reasons) ?? []
        evidence = try container.decodeIfPresent(OpenShareVerificationEvidence.self, forKey: .evidence)
    }
}

public struct OpenShareMatchResult: Codable, Hashable, Sendable {
    public var classification: OpenShareMatchClassification
    /** The accepted candidate; non-nil only when the policy accepts `classification` automatically. */
    public var accepted: OpenShareMatchCandidate?
    /** Candidates best first (including the accepted one), for manual review. */
    public var candidates: [OpenShareMatchCandidate]
    /**
     * Evidence for the accepted candidate, or for the best candidate otherwise; nil when
     * nothing was found. The same evidence also rides on each candidate.
     */
    public var evidence: OpenShareVerificationEvidence?
    /**
     * Candidates verification rejected as the wrong recording, best first, with their
     * evidence. They are not in `candidates` and are never offered for review.
     */
    public var rejected: [OpenShareMatchCandidate]

    public init(
        classification: OpenShareMatchClassification, accepted: OpenShareMatchCandidate? = nil,
        candidates: [OpenShareMatchCandidate] = [], evidence: OpenShareVerificationEvidence? = nil,
        rejected: [OpenShareMatchCandidate] = []
    ) {
        self.classification = classification
        self.accepted = accepted
        self.candidates = candidates
        self.evidence = evidence
        self.rejected = rejected
    }

    /**
     * Decodes leniently: `evidence` and `rejected` are newer than the rest, so results
     * written before they existed still load.
     */
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        classification = try container.decode(OpenShareMatchClassification.self, forKey: .classification)
        accepted = try container.decodeIfPresent(OpenShareMatchCandidate.self, forKey: .accepted)
        candidates = try container.decodeIfPresent([OpenShareMatchCandidate].self, forKey: .candidates) ?? []
        evidence = try container.decodeIfPresent(OpenShareVerificationEvidence.self, forKey: .evidence)
        rejected = try container.decodeIfPresent([OpenShareMatchCandidate].self, forKey: .rejected) ?? []
    }
}

/** What a clean source track does when the catalog offers the explicit recording. */
public enum OpenShareExplicitCompatibility: String, Codable, Hashable, Sendable, CaseIterable {
    /** The explicit recording needs a human decision (the default). */
    case review
    /** Accept the explicit recording automatically at high confidence, never as exact. */
    case accept
    /** Treat the explicit recording as the wrong recording. */
    case reject
}

/** How the matcher decides. Destination applications may tighten or loosen it. */
public struct OpenShareMatchingPolicy: Codable, Hashable, Sendable {
    /** Accept `.highConfidence` matches automatically (exact ones always are). */
    public var acceptsHighConfidence: Bool
    /** Score at or above which a candidate is exact (given the exactness rules also hold). */
    public var exactThreshold: Double
    /** Score at or above which a candidate is high confidence. */
    public var highConfidenceThreshold: Double
    /** Score below which a candidate isn't kept at all. */
    public var candidateThreshold: Double
    /** Two top candidates closer than this, for different recordings, make the match ambiguous. */
    public var ambiguityMargin: Double
    /** Duration difference still counted as the same recording. */
    public var durationToleranceMs: Int64
    /** Duration difference beyond which a candidate can't be auto-accepted. */
    public var weakDurationToleranceMs: Int64
    /**
     * Duration difference beyond which a candidate that otherwise agrees on title and
     * artist is rejected as the wrong recording. A duration that was never verified
     * never rejects: it caps the tier instead.
     */
    public var rejectDurationToleranceMs: Int64
    /** What happens when a clean source track meets the explicit recording. */
    public var explicitCompatibility: OpenShareExplicitCompatibility
    /** Most candidates kept per track. */
    public var maxCandidates: Int

    public init(
        acceptsHighConfidence: Bool = true, exactThreshold: Double = 0.97, highConfidenceThreshold: Double = 0.85,
        candidateThreshold: Double = 0.60, ambiguityMargin: Double = 0.05, durationToleranceMs: Int64 = 2_000,
        weakDurationToleranceMs: Int64 = 5_000, rejectDurationToleranceMs: Int64 = 10_000,
        explicitCompatibility: OpenShareExplicitCompatibility = .review, maxCandidates: Int = 5
    ) {
        self.acceptsHighConfidence = acceptsHighConfidence
        self.exactThreshold = exactThreshold
        self.highConfidenceThreshold = highConfidenceThreshold
        self.candidateThreshold = candidateThreshold
        self.ambiguityMargin = ambiguityMargin
        self.durationToleranceMs = durationToleranceMs
        self.weakDurationToleranceMs = max(durationToleranceMs, weakDurationToleranceMs)
        self.rejectDurationToleranceMs = max(weakDurationToleranceMs, rejectDurationToleranceMs)
        self.explicitCompatibility = explicitCompatibility
        self.maxCandidates = maxCandidates
    }

    /**
     * Decodes leniently: `rejectDurationToleranceMs` and `explicitCompatibility` are
     * newer than the rest, so policies written before they existed load with the new defaults.
     */
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        acceptsHighConfidence = try container.decodeIfPresent(Bool.self, forKey: .acceptsHighConfidence) ?? true
        exactThreshold = try container.decodeIfPresent(Double.self, forKey: .exactThreshold) ?? 0.97
        highConfidenceThreshold = try container.decodeIfPresent(Double.self, forKey: .highConfidenceThreshold) ?? 0.85
        candidateThreshold = try container.decodeIfPresent(Double.self, forKey: .candidateThreshold) ?? 0.60
        ambiguityMargin = try container.decodeIfPresent(Double.self, forKey: .ambiguityMargin) ?? 0.05
        durationToleranceMs = try container.decodeIfPresent(Int64.self, forKey: .durationToleranceMs) ?? 2_000
        weakDurationToleranceMs = try container.decodeIfPresent(Int64.self, forKey: .weakDurationToleranceMs) ?? 5_000
        rejectDurationToleranceMs = try container.decodeIfPresent(Int64.self, forKey: .rejectDurationToleranceMs) ?? 10_000
        explicitCompatibility = try container.decodeIfPresent(OpenShareExplicitCompatibility.self, forKey: .explicitCompatibility) ?? .review
        maxCandidates = try container.decodeIfPresent(Int.self, forKey: .maxCandidates) ?? 5
        weakDurationToleranceMs = max(durationToleranceMs, weakDurationToleranceMs)
        rejectDurationToleranceMs = max(weakDurationToleranceMs, rejectDurationToleranceMs)
    }

    public static let `default` = OpenShareMatchingPolicy()
    /** Only exact matches are accepted; everything else is left for review. */
    package static let strict = OpenShareMatchingPolicy(acceptsHighConfidence: false)
}
