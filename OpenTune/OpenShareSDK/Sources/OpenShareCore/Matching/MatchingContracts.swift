import Foundation

public struct OpenShareCatalogTrack: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var artists: [String]
    public var album: String?
    public var durationMs: Int64?
    public var isrc: String?
    public var isExplicit: Bool?
    public var artworkURL: URL?
    public var isUnofficial: Bool
    public var payload: Data?
    public var discNumber: Int?
    public var trackNumber: Int?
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

public enum OpenShareCatalogQueryKind: String, Codable, Hashable, Sendable, CaseIterable {
    case text
    case isrc
    case titleArtistAlbum
}

public struct OpenShareCatalogQuery: Hashable, Sendable {
    public var text: String
    public var track: OpenShareTrack
    public var limit: Int
    public var kind: OpenShareCatalogQueryKind

    public init(text: String, track: OpenShareTrack, limit: Int = 20, kind: OpenShareCatalogQueryKind = .text) {
        self.text = text
        self.track = track
        self.limit = limit
        self.kind = kind
    }
}

public protocol OpenShareCatalogSearchProvider: Sendable {
    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack]
}

public struct OpenShareRecordingVerification: Hashable, Sendable {
    public enum Verdict: String, Hashable, Sendable, CaseIterable {
        case sameRecording
        case differentRecording
        case unverifiable
        case unsupported
    }

    public var verdict: Verdict
    public var reasons: [String]

    public init(verdict: Verdict, reasons: [String] = []) {
        self.verdict = verdict
        self.reasons = reasons
    }
}

public extension OpenShareCatalogSearchProvider {
    func verifyRecording(source: OpenShareTrack, candidate: OpenShareCatalogTrack) -> OpenShareRecordingVerification? { nil }
}

public enum OpenShareMatchClassification: String, Codable, Hashable, Sendable, CaseIterable {
    case exact
    case highConfidence
    case ambiguous
    case rejected
    case unmatched
    case unavailable
    case unsupported
}

public enum OpenShareVerificationSignal: String, Codable, Hashable, Sendable, CaseIterable {
    case match
    case mismatch
    case unknown
}

public struct OpenShareVerificationEvidence: Codable, Hashable, Sendable {
    public var title: OpenShareVerificationSignal
    public var artist: OpenShareVerificationSignal
    public var sourceDurationMs: Int64?
    public var destinationDurationMs: Int64?
    public var durationDifferenceMs: Int64?
    package var durationRelativeDifference: Double?
    public var duration: OpenShareVerificationSignal
    public var durationVerified: Bool
    public var isrc: OpenShareVerificationSignal
    public var album: OpenShareVerificationSignal
    public var version: OpenShareVerificationSignal
    public var explicit: OpenShareVerificationSignal
    public var discNumber: OpenShareVerificationSignal
    public var trackNumber: OpenShareVerificationSignal
    public var releaseYear: OpenShareVerificationSignal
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

public struct OpenShareMatchCandidate: Codable, Hashable, Sendable, Identifiable {
    public var track: OpenShareCatalogTrack
    public var score: Double
    public var reasons: [String]
    public var evidence: OpenShareVerificationEvidence?

    public var id: String { track.id }

    public init(track: OpenShareCatalogTrack, score: Double, reasons: [String] = [], evidence: OpenShareVerificationEvidence? = nil) {
        self.track = track
        self.score = score
        self.reasons = reasons
        self.evidence = evidence
    }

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
    public var accepted: OpenShareMatchCandidate?
    public var candidates: [OpenShareMatchCandidate]
    public var evidence: OpenShareVerificationEvidence?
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

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        classification = try container.decode(OpenShareMatchClassification.self, forKey: .classification)
        accepted = try container.decodeIfPresent(OpenShareMatchCandidate.self, forKey: .accepted)
        candidates = try container.decodeIfPresent([OpenShareMatchCandidate].self, forKey: .candidates) ?? []
        evidence = try container.decodeIfPresent(OpenShareVerificationEvidence.self, forKey: .evidence)
        rejected = try container.decodeIfPresent([OpenShareMatchCandidate].self, forKey: .rejected) ?? []
    }
}

public enum OpenShareExplicitCompatibility: String, Codable, Hashable, Sendable, CaseIterable {
    case review
    case accept
    case reject
}

public struct OpenShareMatchingPolicy: Codable, Hashable, Sendable {
    public var acceptsHighConfidence: Bool
    public var exactThreshold: Double
    public var highConfidenceThreshold: Double
    public var candidateThreshold: Double
    public var ambiguityMargin: Double
    public var durationToleranceMs: Int64
    public var weakDurationToleranceMs: Int64
    public var rejectDurationToleranceMs: Int64
    public var explicitCompatibility: OpenShareExplicitCompatibility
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
    package static let strict = OpenShareMatchingPolicy(acceptsHighConfidence: false)
}
