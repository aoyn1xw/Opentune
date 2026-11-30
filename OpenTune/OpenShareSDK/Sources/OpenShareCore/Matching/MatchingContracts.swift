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

    public init(
        id: String, title: String, artists: [String], album: String? = nil, durationMs: Int64? = nil, isrc: String? = nil,
        isExplicit: Bool? = nil, artworkURL: URL? = nil, isUnofficial: Bool = false, payload: Data? = nil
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
    }

    public var artistText: String { artists.joined(separator: ", ") }
}

/** A catalog search the SDK asks the destination to run. */
public struct OpenShareCatalogQuery: Hashable, Sendable {
    /** Free text built from the source track, e.g. "Song Title Primary Artist". */
    public var text: String
    /** The source track being matched, for adapters that can search by ISRC or other fields. */
    public var track: OpenShareTrack
    /** The most results the SDK will look at. */
    public var limit: Int

    public init(text: String, track: OpenShareTrack, limit: Int = 20) {
        self.text = text
        self.track = track
        self.limit = limit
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
     */
    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack]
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
    /** The catalog search returned nothing suitable. */
    case unmatched
    /** The catalog has the recording but reports it can't be used. */
    case unavailable
    /** The source entry can't be matched at all (e.g. no title). */
    case unsupported
}

/** One catalog result considered for a source track. */
public struct OpenShareMatchCandidate: Codable, Hashable, Sendable, Identifiable {
    public var track: OpenShareCatalogTrack
    /** Internal heuristic score, 0...1, for ordering and thresholds only. Not a probability. */
    public var score: Double
    /** Human-readable reasons, e.g. "Same ISRC", "Duration within 2 s", "Live version differs". */
    public var reasons: [String]

    public var id: String { track.id }

    public init(track: OpenShareCatalogTrack, score: Double, reasons: [String] = []) {
        self.track = track
        self.score = score
        self.reasons = reasons
    }
}

public struct OpenShareMatchResult: Codable, Hashable, Sendable {
    public var classification: OpenShareMatchClassification
    /** The accepted candidate; non-nil only when the policy accepts `classification` automatically. */
    public var accepted: OpenShareMatchCandidate?
    /** Candidates best first (including the accepted one), for manual review. */
    public var candidates: [OpenShareMatchCandidate]

    public init(classification: OpenShareMatchClassification, accepted: OpenShareMatchCandidate? = nil, candidates: [OpenShareMatchCandidate] = []) {
        self.classification = classification
        self.accepted = accepted
        self.candidates = candidates
    }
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
    /** Most candidates kept per track. */
    public var maxCandidates: Int

    public init(
        acceptsHighConfidence: Bool = true, exactThreshold: Double = 0.97, highConfidenceThreshold: Double = 0.85,
        candidateThreshold: Double = 0.60, ambiguityMargin: Double = 0.05, durationToleranceMs: Int64 = 3_000,
        weakDurationToleranceMs: Int64 = 8_000, maxCandidates: Int = 5
    ) {
        self.acceptsHighConfidence = acceptsHighConfidence
        self.exactThreshold = exactThreshold
        self.highConfidenceThreshold = highConfidenceThreshold
        self.candidateThreshold = candidateThreshold
        self.ambiguityMargin = ambiguityMargin
        self.durationToleranceMs = durationToleranceMs
        self.weakDurationToleranceMs = max(durationToleranceMs, weakDurationToleranceMs)
        self.maxCandidates = maxCandidates
    }

    public static let `default` = OpenShareMatchingPolicy()
    /** Only exact matches are accepted; everything else is left for review. */
    public static let strict = OpenShareMatchingPolicy(acceptsHighConfidence: false)
}
