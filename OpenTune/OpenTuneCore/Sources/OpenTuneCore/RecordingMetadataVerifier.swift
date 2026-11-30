import Foundation

/**
 * One shared recording-metadata verification system for the whole app: Open Share
 * transfers, Library Intelligence, playlist creation/expansion, search results,
 * lyrics matching, downloads, playback metadata, and Sing.
 *
 * It answers one question, deterministically and without any model call: is this
 * catalog entry the same recording as the one that was asked for — and if not,
 * exactly how does it differ? Verification never invents metadata: a signal one
 * side doesn't carry is `.unknown`, never an agreement, and a duration that was
 * never verified caps the verdict below "same recording" unless the album or the
 * ISRC corroborates the match.
 *
 * Reuse map — this file deliberately reuses what already exists instead of
 * building a second system next to it:
 * - Duration tolerances, the hard-version-difference set, the explicit
 *   up/down-grade rules, the relative-duration tolerances, the ISRC rule and the
 *   evidence-signal vocabulary are the same as `OpenShareMatchingPolicy` /
 *   `OpenShareMatchScorer` / `OpenShareVerificationEvidence` in OpenShareSDK
 *   (2 s strong / 5 s weak / 10 s reject; 10% / 20% relative). The two systems
 *   must agree on those numbers; if the SDK's policy defaults change, change
 *   the constants below in the same commit.
 * - Text folding composes `FuzzyMatcher.normalize` (Core's existing case /
 *   diacritic / width fold) with the SDK normalizer's punctuation rules
 *   ("Don't" → "dont", "&" → "and"). It does not replace either of them.
 * - Similarity is `FuzzyMatcher.levenshtein` (Core) with the SDK scorer's
 *   best-of combination (edit ratio, sorted tokens, Dice, containment).
 *
 * The one piece this file mirrors rather than calls is the recording-version tag
 * parser (`RecordingMetadataVerifier.parseTitle` / `detectVersion`): the SDK's
 * `OpenShareTrackNormalizer` lives in `OpenShareCore`, its title parser is
 * `package`-internal, and `OpenTuneCore` has no dependency on the SDK — so the
 * normalizer cannot serve this package as it stands, and this slice's file list
 * forbids touching the SDK or the package manifests. The parser below follows
 * the SDK's rules tag-for-tag (same vocabulary, same bracket/dash/trailing-tag
 * handling, same "unknown parentheticals stay" rule) and is marked wherever it
 * must stay in sync. The consolidation is a follow-up for the principal, not a
 * silent fork: make `OpenShareTrackNormalizer.parseTitle` / `normalizedTitle` /
 * `normalizedArtist` public and have this verifier call them (or move the
 * normalizer into a module both packages share). Until then, do not let the two
 * parsers drift — a tag added in one belongs in the other the same day.
 *
 * Recording identity, in priority order:
 * 1. The same ISRC on both sides confirms the recording, but only when the
 *    title and primary artist agree, the recording isn't an unofficial upload,
 *    no hard version difference applies, the explicit flags don't conflict, and
 *    the duration doesn't contradict it. Conflicting metadata with the same
 *    ISRC rejects outright: an ISRC alone never confirms.
 * 2. Equal normalized core title + primary-artist agreement + equal version
 *    tags + duration within the strong tolerance → the same recording. A disc,
 *    track-number or release-year mismatch never makes it a different recording
 *    (a different pressing of the same recording), but it is recorded.
 * 3. The same without a known duration, within the weak tolerance, or with
 *    only a remaster difference and agreeing duration → the same recording.
 *    Without a verified duration, the album or the ISRC must corroborate it.
 * 4. A duration beyond the reject tolerance for an otherwise agreeing title
 *    and artist proves a different recording, as does a hard version difference
 *    (live / remix / acoustic / instrumental / cover / karaoke / sped-up /
 *    slowed / extended / radio-edit / demo), an explicit downgrade (the source
 *    is explicit, the candidate is clean), or no artist overlap. A clean source
 *    given the explicit recording is not confirmed and not rejected — it needs a
 *    human (`.unverifiable`), the same review stance the SDK's default policy
 *    takes. A remaster difference alone never makes it a different recording.
 * 5. A music-video upload (`isVideo` / `isUnofficial`) is never confirmed as
 *    the same recording on title/artist alone; the ISRC must corroborate it.
 */

/** The metadata one recording carries, from any source: a catalog `Song`, a library track, a transfer entry. */
public struct RecordingMetadata: Hashable, Sendable, Codable {
    /** The provider's id for this occurrence (a video id, a catalog id). Identity is never decided from it. */
    public var sourceId: String?
    public var title: String
    /** Performing artists in the source's order; the first is the primary artist. */
    public var artists: [String]
    public var album: String?
    /** Milliseconds; nil when the source doesn't give a duration. A `Song` with no duration parses to 0 and maps to nil here. */
    public var durationMs: Int64?
    /** Normalized on construction: 12 uppercase alphanumerics, or nil when the source gives no valid ISRC. */
    public var isrc: String?
    /** The source's explicit mark; nil where the source doesn't say. */
    public var isExplicit: Bool?
    /** A music-video upload rather than the catalogue audio recording. */
    public var isVideo: Bool
    /** Uploader content rather than the official catalogue recording; a music video counts as unofficial here, as in the OpenShare adapter. */
    public var isUnofficial: Bool
    /** Disc number within a multi-disc release, when the catalog knows it. */
    public var discNumber: Int?
    /** Track number within its disc, when the catalog knows it. */
    public var trackNumber: Int?
    public var releaseYear: Int?
    /** Version flags the source stated explicitly; nil when unknown (the verifier derives them from the title). */
    public var recordingVersion: RecordingVersion?

    public init(
        sourceId: String? = nil, title: String, artists: [String], album: String? = nil, durationMs: Int64? = nil,
        isrc: String? = nil, isExplicit: Bool? = nil, isVideo: Bool = false, isUnofficial: Bool = false,
        discNumber: Int? = nil, trackNumber: Int? = nil, releaseYear: Int? = nil, recordingVersion: RecordingVersion? = nil
    ) {
        self.sourceId = sourceId
        self.title = title
        self.artists = artists
        self.album = album
        if let durationMs, durationMs > 0 { self.durationMs = durationMs } else { self.durationMs = nil }
        self.isrc = RecordingMetadataVerifier.normalizedISRC(isrc)
        self.isExplicit = isExplicit
        self.isVideo = isVideo
        self.isUnofficial = isUnofficial
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.releaseYear = releaseYear
        self.recordingVersion = recordingVersion
    }

    /** A catalog or library song as recording metadata. `Song` carries no ISRC; disc/track numbers map through when the catalog provides them. */
    public init(song: Song) {
        self.init(
            sourceId: song.videoId,
            title: song.title,
            artists: [song.artist],
            album: song.albumName,
            durationMs: song.durationMs > 0 ? song.durationMs : nil,
            isExplicit: song.isExplicit,
            isVideo: song.isVideo,
            // The OpenShare adapter maps a music-video song to `isUnofficial` the same way.
            isUnofficial: song.isVideo,
            discNumber: song.discNumber,
            trackNumber: song.trackNumber,
            releaseYear: song.releaseYear
        )
    }

    /** True when there is a title worth verifying against at all. */
    public var hasUsableTitle: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /** True when at least one artist credit is non-blank. */
    public var hasUsableArtist: Bool {
        artists.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /**
     * Decodes leniently: every field added after the first version is optional,
     * so metadata written before it existed still loads. The ISRC is normalized
     * and a zero duration is coerced to unknown, exactly as the initializer does.
     */
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sourceId = try container.decodeIfPresent(String.self, forKey: .sourceId)
        title = try container.decode(String.self, forKey: .title)
        artists = try container.decode([String].self, forKey: .artists)
        album = try container.decodeIfPresent(String.self, forKey: .album)
        let duration = try container.decodeIfPresent(Int64.self, forKey: .durationMs)
        durationMs = duration.flatMap { $0 > 0 ? $0 : nil }
        isrc = RecordingMetadataVerifier.normalizedISRC(try container.decodeIfPresent(String.self, forKey: .isrc))
        isExplicit = try container.decodeIfPresent(Bool.self, forKey: .isExplicit)
        isVideo = try container.decodeIfPresent(Bool.self, forKey: .isVideo) ?? false
        isUnofficial = try container.decodeIfPresent(Bool.self, forKey: .isUnofficial) ?? false
        discNumber = try container.decodeIfPresent(Int.self, forKey: .discNumber)
        trackNumber = try container.decodeIfPresent(Int.self, forKey: .trackNumber)
        releaseYear = try container.decodeIfPresent(Int.self, forKey: .releaseYear)
        recordingVersion = try container.decodeIfPresent(RecordingVersion.self, forKey: .recordingVersion)
    }
}

/**
 * Recording variants that must not be swapped for one another. Raw values
 * intentionally match `OpenShareRecordingVersion` so flags translate 1:1 in the
 * wave-3 OpenShare adapter.
 */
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

    /** Lowercase names of the set flags, e.g. `["live", "remaster"]`, in a stable order. */
    public var names: [String] {
        let all: [(RecordingVersion, String)] = [
            (.live, "live"), (.remix, "remix"), (.acoustic, "acoustic"), (.instrumental, "instrumental"),
            (.remaster, "remaster"), (.explicit, "explicit"), (.clean, "clean"), (.radioEdit, "radioEdit"),
            (.extended, "extended"), (.cover, "cover"), (.karaoke, "karaoke"), (.spedUp, "spedUp"),
            (.slowed, "slowed"), (.demo, "demo"),
        ]
        return all.filter { contains($0.0) }.map(\.1)
    }
}

/** What kind of recording the metadata describes, from what the metadata actually says. */
public enum RecordingClassification: String, Codable, Hashable, Sendable, CaseIterable {
    case original
    case live
    case remix
    case instrumental
    case cover
    case cleanVersion
    case explicitVersion
    case musicVideo
    case extendedVersion
    case acoustic
    case radioEdit
    case karaoke
    case spedUp
    case slowed
    case demo
    case remaster
    /** Nothing in the metadata supports any classification — only when there is no usable title at all. */
    case unknown
}

/**
 * A material version difference between two recordings: the two are not
 * interchangeable, and one must never be automatically substituted for the other.
 * A non-nil `VersionDifference` is always material by construction; a remaster
 * difference or a music-video-vs-audio difference is not material and is
 * reported in the verification reasons instead.
 */
public struct VersionDifference: Hashable, Sendable {
    /** The hard version flags that differ (live / remix / acoustic / instrumental / cover / karaoke / sped-up / slowed / extended / radio-edit / demo). */
    public var differingFlags: RecordingVersion
    /** An explicit-flag conflict, when that is (part of) the difference. */
    public var explicitConflict: ExplicitConflict?
    /** Human-readable, e.g. "Live version differs" or "Clean version differs". */
    public var description: String

    public enum ExplicitConflict: String, Hashable, Sendable {
        /** The source is explicit and the candidate is clean: the clean version is a different recording. */
        case downgrade
        /** The source is clean and the candidate is explicit: the explicit version needs a human decision. */
        case upgrade
    }

    public init(differingFlags: RecordingVersion, explicitConflict: ExplicitConflict?, description: String) {
        self.differingFlags = differingFlags
        self.explicitConflict = explicitConflict
        self.description = description
    }
}

/** The outcome of one verification signal: it agrees, it contradicts, or it couldn't be checked. */
public enum RecordingVerificationSignal: String, Codable, Hashable, Sendable, CaseIterable {
    /** Both sides carry the signal and agree. */
    case match
    /** Both sides carry the signal and disagree. */
    case mismatch
    /** At least one side doesn't carry the signal, or it agrees only loosely. */
    case unknown
}

/**
 * Structured verification evidence for one candidate: the per-signal outcome of
 * every check the verifier ran, so a result can be explained (and shown in the
 * UI) without parsing free-text reasons. A signal is `.unknown` when a side
 * doesn't carry it — an unknown duration, for example, is never presented as
 * an agreement. Mirrors `OpenShareVerificationEvidence`, with `candidate` in
 * place of the transfer-specific `destination`.
 */
public struct RecordingVerificationEvidence: Codable, Hashable, Sendable {
    /** Normalized core titles are identical. */
    public var title: RecordingVerificationSignal
    /** The primary artist agrees. */
    public var artist: RecordingVerificationSignal
    /** The source recording's duration in milliseconds, when the source gave one. */
    public var sourceDurationMs: Int64?
    /** The candidate's duration in milliseconds, when the catalog gave one. */
    public var candidateDurationMs: Int64?
    /** Absolute duration difference in milliseconds, when both durations are known. */
    public var durationDifferenceMs: Int64?
    /**
     * Absolute duration difference as a fraction of the longer duration (0...1),
     * when both durations are known. A 3 s difference matters more on a 20 s track than on a 200 s one.
     */
    public var durationRelativeDifference: Double?
    /** Whether the durations agree: strong agreement, loose agreement, contradiction, or unchecked. */
    public var duration: RecordingVerificationSignal
    /** False when either side lacks a duration: nothing about the durations was verified. */
    public var durationVerified: Bool
    /** The recording identifiers agree. */
    public var isrc: RecordingVerificationSignal
    /** The albums agree. */
    public var album: RecordingVerificationSignal
    /** The recording versions agree (no hard version difference, no explicit mismatch). */
    public var version: RecordingVerificationSignal
    /** The explicit flags agree. */
    public var explicit: RecordingVerificationSignal
    /** The disc numbers agree. */
    public var discNumber: RecordingVerificationSignal
    /** The track numbers agree. */
    public var trackNumber: RecordingVerificationSignal
    /** The release years agree. */
    public var releaseYear: RecordingVerificationSignal
    /** Human-readable reasons, the same list the verification carries. */
    public var reasons: [String]

    public init(
        title: RecordingVerificationSignal = .unknown, artist: RecordingVerificationSignal = .unknown,
        sourceDurationMs: Int64? = nil, candidateDurationMs: Int64? = nil, durationDifferenceMs: Int64? = nil,
        durationRelativeDifference: Double? = nil, duration: RecordingVerificationSignal = .unknown,
        durationVerified: Bool = false, isrc: RecordingVerificationSignal = .unknown,
        album: RecordingVerificationSignal = .unknown, version: RecordingVerificationSignal = .unknown,
        explicit: RecordingVerificationSignal = .unknown, discNumber: RecordingVerificationSignal = .unknown,
        trackNumber: RecordingVerificationSignal = .unknown, releaseYear: RecordingVerificationSignal = .unknown,
        reasons: [String] = []
    ) {
        self.title = title
        self.artist = artist
        self.sourceDurationMs = sourceDurationMs
        self.candidateDurationMs = candidateDurationMs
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

/** What verification concluded about a candidate. */
public enum RecordingVerificationVerdict: String, Codable, Hashable, Sendable {
    /** The candidate is the same recording as the source. */
    case sameRecording
    /** The candidate is provably a different recording (version, duration, or identifier contradiction). */
    case differentRecording
    /** Identity is plausible but the metadata doesn't confirm it — a human (or a corroborating signal) must decide. */
    case unverifiable
    /** There is no usable title on one side, so nothing could be verified at all. */
    case unsupported
}

/** The outcome of verifying one candidate against one source recording. */
public struct RecordingVerification: Hashable, Sendable {
    public var verdict: RecordingVerificationVerdict
    /** The source recording's classification. */
    public var sourceClassification: RecordingClassification
    /** The candidate's classification. */
    public var candidateClassification: RecordingClassification
    /** The material version difference, when the verdict rests on one. */
    public var versionDifference: VersionDifference?
    /** Structured per-signal evidence. */
    public var evidence: RecordingVerificationEvidence
    /** Human-readable reasons, the same list the evidence carries. */
    public var reasons: [String] { evidence.reasons }

    public init(
        verdict: RecordingVerificationVerdict, sourceClassification: RecordingClassification,
        candidateClassification: RecordingClassification, versionDifference: VersionDifference? = nil,
        evidence: RecordingVerificationEvidence
    ) {
        self.verdict = verdict
        self.sourceClassification = sourceClassification
        self.candidateClassification = candidateClassification
        self.versionDifference = versionDifference
        self.evidence = evidence
    }
}

/** A recommended song the verifier excluded, with the reason kept for diagnostics. */
public struct ExcludedRecommendation: Hashable, Sendable {
    public var song: Song
    public var reason: String

    public init(song: Song, reason: String) {
        self.song = song
        self.reason = reason
    }
}

/** Title parse result, with the cleaned title in its original casing for building search queries. */
public struct RecordingTitleAnalysis: Hashable, Sendable {
    /** The comparable "core" of the title: folded, with featured artists, recording-version tags and upload noise removed. */
    public var core: String
    /** The core in its original casing, tags removed. */
    public var displayCore: String
    /** The recording-version flags named in the title. */
    public var version: RecordingVersion
    /** Artists the title credits as featured. */
    public var featuredArtists: [String]

    public init(core: String, displayCore: String, version: RecordingVersion, featuredArtists: [String]) {
        self.core = core
        self.displayCore = displayCore
        self.version = version
        self.featuredArtists = featuredArtists
    }
}

public enum RecordingMetadataVerifier {

    // MARK: - Thresholds (identical to `OpenShareMatchingPolicy` defaults — keep them in sync)

    /** Duration difference still counted as the same recording. */
    public static let strongDurationToleranceMs: Int64 = 2_000
    /** Duration difference still plausible for the same recording. */
    public static let weakDurationToleranceMs: Int64 = 5_000
    /** Duration difference beyond which a candidate that otherwise agrees is a different recording. */
    public static let rejectDurationToleranceMs: Int64 = 10_000
    /** A strong duration agreement is also within this fraction of the longer duration. */
    public static let strongRelativeDurationTolerance = 0.10
    /** A weak duration agreement is also within this fraction of the longer duration. */
    public static let weakRelativeDurationTolerance = 0.20
    /** Fuzzy (non-identical) titles need at least this similarity to be the same song at all. */
    public static let titleSimilarityThreshold = 0.85

    /** Tags whose difference means a different recording; never auto-accepted. Mirrors `OpenShareMatchScorer.hardVersionTags`. */
    public static let hardVersionTags: RecordingVersion = [
        .live, .remix, .acoustic, .instrumental, .cover, .karaoke, .spedUp, .slowed, .extended, .radioEdit, .demo,
    ]

    // MARK: - Classification

    /**
     * The recording's classification from what its metadata actually says: the
     * version flags named in its title or stated explicitly, the explicit flag,
     * and whether it is a music-video upload. Precedence is material differences
     * first (a live cover is a cover before it is live), then explicit/clean,
     * then remaster, then music video. An unmarked title classifies as
     * `.original` — the absence of a version marker is itself the marker for
     * the standard release — and `.unknown` is returned only when there is no
     * usable title to classify at all. Callers that need to distinguish
     * "observed original" from "no signal" read `version(of:)`: empty flags
     * mean no version signal was observed.
     */
    public static func classify(_ metadata: RecordingMetadata) -> RecordingClassification {
        guard metadata.hasUsableTitle else { return .unknown }
        let version = self.version(of: metadata)
        if version.contains(.cover) { return .cover }
        if version.contains(.live) { return .live }
        if version.contains(.remix) { return .remix }
        if version.contains(.instrumental) { return .instrumental }
        if version.contains(.karaoke) { return .karaoke }
        if version.contains(.spedUp) { return .spedUp }
        if version.contains(.slowed) { return .slowed }
        if version.contains(.extended) { return .extendedVersion }
        if version.contains(.radioEdit) { return .radioEdit }
        if version.contains(.acoustic) { return .acoustic }
        if version.contains(.demo) { return .demo }
        // A title that says "(Explicit)" while the flag says clean (or the reverse)
        // carries both flags; the title's marking is what the user sees, so it wins.
        if version.contains(.explicit) { return .explicitVersion }
        if version.contains(.clean) { return .cleanVersion }
        if version.contains(.remaster) { return .remaster }
        if metadata.isVideo { return .musicVideo }
        return .original
    }

    /**
     * The recording-version flags for [metadata]: what the source stated
     * explicitly, plus what its title says, plus `.explicit` / `.clean` from
     * the explicit flag. Mirrors `OpenShareTrackNormalizer.version(of:isExplicit:)`.
     */
    public static func version(of metadata: RecordingMetadata) -> RecordingVersion {
        var version = titleAnalysis(of: metadata.title).version.union(metadata.recordingVersion ?? [])
        if metadata.isExplicit == true { version.insert(.explicit) }
        if metadata.isExplicit == false { version.insert(.clean) }
        return version
    }

    /** The title parsed into its comparable core, its version flags, and its featured artists. */
    public static func titleAnalysis(of title: String) -> RecordingTitleAnalysis {
        parseTitle(title)
    }

    /** An ISRC as 12 uppercase alphanumerics (hyphens and spaces dropped), or nil when it isn't one. Mirrors `OpenShareTrackNormalizer.normalizedISRC`. */
    public static func normalizedISRC(_ isrc: String?) -> String? {
        guard let isrc else { return nil }
        var out = ""
        for scalar in isrc.unicodeScalars {
            if scalar == "-" || scalar.properties.isWhitespace { continue }
            guard scalar.isASCII, let ascii = UInt8(exactly: scalar.value) else { return nil }
            switch ascii {
            case 48...57, 65...90: out.unicodeScalars.append(scalar)
            case 97...122: out.unicodeScalars.append(Unicode.Scalar(ascii - 32))
            default: return nil
            }
        }
        return out.count == 12 ? out : nil
    }

    // MARK: - Identity

    /**
     * True when [lhs] and [rhs] are the same song — equal normalized core title
     * and agreeing primary artist — regardless of version, duration, ISRC, or
     * explicit flag. That is what `verify` adds: this answers "the same song",
     * not "the same recording". A live version of a song and its studio version
     * are the same song; a song and another artist's same-titled song are not.
     */
    public static func isSameSong(_ lhs: RecordingMetadata, _ rhs: RecordingMetadata) -> Bool {
        guard lhs.hasUsableTitle, rhs.hasUsableTitle else { return false }
        let left = titleAnalysis(of: lhs.title)
        let right = titleAnalysis(of: rhs.title)
        guard !left.core.isEmpty, left.core == right.core else { return false }
        return primaryArtistAgrees(lhs: lhs, rhs: rhs)
    }

    /**
     * True when [candidate] is verified to be the same recording as [source]:
     * `verify(_:candidate:).verdict == .sameRecording`. Anything unverifiable
     * or different is false — callers that need the reason use `verify` itself.
     */
    public static func isSameRecording(_ source: RecordingMetadata, _ candidate: RecordingMetadata) -> Bool {
        verify(source, candidate: candidate).verdict == .sameRecording
    }

    /**
     * The material version difference between [lhs] and [rhs], or nil when the
     * two are the same version for substitution purposes: no hard-flag
     * difference and no explicit conflict. A remaster difference alone, or one
     * side being a music video, returns nil — those are not material differences,
     * and they are reported in the verification reasons instead.
     */
    public static func versionMismatch(_ lhs: RecordingMetadata, _ rhs: RecordingMetadata) -> VersionDifference? {
        let leftVersion = version(of: lhs)
        let rightVersion = version(of: rhs)
        let differing = leftVersion.intersection(hardVersionTags).symmetricDifference(rightVersion.intersection(hardVersionTags))
        let leftExplicit = explicit(of: lhs)
        let rightExplicit = explicit(of: rhs)
        var conflict: VersionDifference.ExplicitConflict?
        if leftExplicit == true, rightExplicit == false { conflict = .downgrade }
        if leftExplicit == false, rightExplicit == true { conflict = .upgrade }
        guard !differing.isEmpty || conflict != nil else { return nil }
        var parts: [String] = []
        for (flag, label) in versionLabels where differing.contains(flag) {
            parts.append("\(label) differs")
        }
        if conflict == .downgrade { parts.append("Clean version differs") }
        if conflict == .upgrade { parts.append("Explicit version differs") }
        return VersionDifference(differingFlags: differing, explicitConflict: conflict, description: parts.joined(separator: "; "))
    }

    /**
     * Verifies one candidate against [source]: the verdict, both classifications,
     * the material version difference when the verdict rests on one, and
     * structured evidence. Deterministic and dependency-free. The decision
     * procedure mirrors `OpenShareMatchScorer.score` — see the file header.
     */
    public static func verify(_ source: RecordingMetadata, candidate: RecordingMetadata) -> RecordingVerification {
        let sourceClassification = classify(source)
        let candidateClassification = classify(candidate)
        func result(_ verdict: RecordingVerificationVerdict, _ difference: VersionDifference?, _ evidence: RecordingVerificationEvidence) -> RecordingVerification {
            RecordingVerification(
                verdict: verdict, sourceClassification: sourceClassification,
                candidateClassification: candidateClassification, versionDifference: difference, evidence: evidence
            )
        }

        guard source.hasUsableTitle, candidate.hasUsableTitle else {
            return result(
                .unsupported, nil,
                RecordingVerificationEvidence(reasons: ["No usable title, so the recording couldn't be verified."])
            )
        }

        let sourceAnalysis = titleAnalysis(of: source.title)
        let candidateAnalysis = titleAnalysis(of: candidate.title)
        let sourceVersion = version(of: source)
        let candidateVersion = version(of: candidate)
        let sourceExplicit = explicit(of: source)
        let candidateExplicit = explicit(of: candidate)

        var reasons: [String] = []

        // Recording identifier.
        var sameISRC = false
        var differentISRC = false
        if let sourceISRC = source.isrc, let candidateISRC = candidate.isrc {
            sameISRC = sourceISRC == candidateISRC
            differentISRC = !sameISRC
            if sameISRC { reasons.append("Same ISRC") }
            if differentISRC { reasons.append("Different ISRC") }
        }

        // Title.
        let titleEqual = !sourceAnalysis.core.isEmpty && sourceAnalysis.core == candidateAnalysis.core
        let titleSimilarity = titleEqual ? 1 : similarity(sourceAnalysis.core, candidateAnalysis.core)

        // Artist.
        let primaryMatch = primaryArtistAgrees(lhs: source, rhs: candidate)
        let anyMatch = anyArtistAgrees(lhs: source, rhs: candidate)
        if titleEqual, primaryMatch {
            reasons.append("Title and artist match")
        } else {
            if titleEqual {
                reasons.append("Title matches")
            } else if titleSimilarity >= titleSimilarityThreshold {
                reasons.append("Similar title")
            } else {
                reasons.append("Different title")
            }
            if !source.hasUsableArtist {
                reasons.append("Source has no artist")
            } else if !candidate.hasUsableArtist {
                reasons.append("Artist unknown")
            } else if primaryMatch {
                reasons.append("Same artist")
            } else if anyMatch {
                reasons.append("Artist partly matches")
            } else {
                reasons.append("Different artist")
            }
        }

        // Duration: absolute and relative differences; an unknown duration is recorded, never invented.
        var durationKnown = false
        var durationStrong = false
        var durationWeak = false
        var durationDifferenceMs: Int64?
        var durationRelativeDifference: Double?
        if let sourceMs = source.durationMs, let candidateMs = candidate.durationMs, candidateMs > 0 {
            durationKnown = true
            let diff = abs(sourceMs - candidateMs)
            durationDifferenceMs = diff
            durationRelativeDifference = Double(diff) / Double(max(sourceMs, candidateMs))
            let relative = durationRelativeDifference ?? 0
            durationStrong = diff <= strongDurationToleranceMs && relative <= strongRelativeDurationTolerance
            durationWeak = diff <= weakDurationToleranceMs && relative <= weakRelativeDurationTolerance
            if durationStrong {
                reasons.append(diff < 500 ? "Same duration" : "Duration within \(Int((Double(diff) / 1000).rounded(.up))) s")
            } else {
                reasons.append("Duration differs by \(Int((Double(diff) / 1000).rounded())) s")
            }
        } else {
            reasons.append("Duration could not be verified")
        }
        /** A known duration far beyond the reject tolerance proves a different recording. */
        let durationRejects = durationKnown && (durationDifferenceMs ?? 0) > rejectDurationToleranceMs

        // Album: a supporting signal only.
        var albumMatch = false
        var albumDiffers = false
        if let sourceAlbum = source.album, let candidateAlbum = candidate.album {
            let left = titleAnalysis(of: sourceAlbum).core
            let right = titleAnalysis(of: candidateAlbum).core
            if !left.isEmpty, !right.isEmpty {
                albumMatch = left == right || similarity(left, right) >= 0.9
                albumDiffers = !albumMatch
                reasons.append(albumMatch ? "Album matches" : "Different album")
            }
        }

        // Disc number, track number and release year: supporting signals, only when both sides carry them.
        var discSignal = RecordingVerificationSignal.unknown
        if let sourceDisc = source.discNumber, let candidateDisc = candidate.discNumber {
            discSignal = sourceDisc == candidateDisc ? .match : .mismatch
            reasons.append(discSignal == .match ? "Same disc number" : "Different disc number")
        }
        var trackNumberSignal = RecordingVerificationSignal.unknown
        if let sourceTrack = source.trackNumber, let candidateTrack = candidate.trackNumber {
            trackNumberSignal = sourceTrack == candidateTrack ? .match : .mismatch
            reasons.append(trackNumberSignal == .match ? "Same track number" : "Different track number")
        }
        var releaseYearSignal = RecordingVerificationSignal.unknown
        if let sourceYear = source.releaseYear, let candidateYear = candidate.releaseYear {
            releaseYearSignal = sourceYear == candidateYear ? .match : .mismatch
            reasons.append(releaseYearSignal == .match ? "Same release year" : "Different release year")
        }

        // Versions.
        let difference = versionMismatch(source, candidate)
        if let difference {
            reasons.append(difference.description)
        }
        let remasterDifference = sourceVersion.contains(.remaster) != candidateVersion.contains(.remaster)
        if remasterDifference { reasons.append("Remaster differs") }
        let explicitDowngrade = sourceExplicit == true && candidateExplicit == false
        let explicitUpgrade = sourceExplicit == false && candidateExplicit == true
        let explicitAgrees = sourceExplicit != nil && sourceExplicit == candidateExplicit
        if explicitAgrees, sourceExplicit == true { reasons.append("Explicit, like the source") }
        if candidate.isUnofficial { reasons.append("Unofficial upload") }
        if candidate.isVideo, !source.isVideo { reasons.append("Music video, not the catalogue audio") }

        // Structured evidence.
        let artistSignal: RecordingVerificationSignal
        if !source.hasUsableArtist || !candidate.hasUsableArtist {
            artistSignal = .unknown
        } else if primaryMatch {
            artistSignal = .match
        } else if anyMatch {
            artistSignal = .unknown
        } else {
            artistSignal = .mismatch
        }
        let durationSignal: RecordingVerificationSignal
        if !durationKnown {
            durationSignal = .unknown
        } else if durationStrong {
            durationSignal = .match
        } else if durationWeak {
            durationSignal = .unknown
        } else {
            durationSignal = .mismatch
        }
        let versionSignal: RecordingVerificationSignal
        if difference != nil {
            versionSignal = .mismatch
        } else if remasterDifference {
            versionSignal = .unknown
        } else {
            versionSignal = .match
        }
        let evidence = RecordingVerificationEvidence(
            title: titleEqual ? .match : .mismatch,
            artist: artistSignal,
            sourceDurationMs: source.durationMs,
            candidateDurationMs: candidate.durationMs.flatMap { $0 > 0 ? $0 : nil },
            durationDifferenceMs: durationDifferenceMs,
            durationRelativeDifference: durationRelativeDifference,
            duration: durationSignal,
            durationVerified: durationKnown,
            isrc: sameISRC ? .match : (differentISRC ? .mismatch : .unknown),
            album: albumMatch ? .match : (albumDiffers ? .mismatch : .unknown),
            version: versionSignal,
            explicit: explicitAgrees ? .match : ((explicitDowngrade || explicitUpgrade) ? .mismatch : .unknown),
            discNumber: discSignal,
            trackNumber: trackNumberSignal,
            releaseYear: releaseYearSignal,
            reasons: reasons
        )

        // Verdict, in priority order.
        let metadataAgrees = titleEqual && primaryMatch
        if sameISRC, !metadataAgrees {
            return result(.differentRecording, difference, evidenceWith(evidence, "Same ISRC but title or artist disagree"))
        }
        // A clean source given the explicit recording is the one material
        // difference that needs a human, not a rejection — it is decided by the
        // review branch below, so it must not fall into the hard-difference branch.
        let upgradeOnlyDifference = difference?.differingFlags.isEmpty == true && difference?.explicitConflict == .upgrade
        if let difference, metadataAgrees, !upgradeOnlyDifference {
            // The same song in a materially different version is a different recording.
            return result(.differentRecording, difference, evidence)
        }
        if durationRejects, metadataAgrees {
            return result(
                .differentRecording, difference,
                evidenceWith(evidence, "Duration differs too far for the same recording")
            )
        }
        if (!titleEqual && titleSimilarity < titleSimilarityThreshold) || (!primaryMatch && !anyMatch) {
            // A different title, or the same title by a disjoint artist, is a different song.
            return result(.differentRecording, difference, evidence)
        }
        if explicitUpgrade, metadataAgrees {
            // A clean source given the explicit recording needs a human decision.
            return result(
                .unverifiable, difference,
                evidenceWith(evidence, "Explicit version differs — needs review")
            )
        }
        if candidate.isUnofficial, !sameISRC {
            return result(
                .unverifiable, difference,
                evidenceWith(evidence, "Unofficial upload needs review")
            )
        }
        if metadataAgrees {
            if durationKnown {
                if durationStrong || durationWeak {
                    return result(.sameRecording, nil, evidence)
                }
                // 5–10 s apart: plausible but not confirmed.
                return result(
                    .unverifiable, nil,
                    evidenceWith(evidence, "Duration differs too far to confirm the same recording")
                )
            }
            // No verified duration: the album or the ISRC must corroborate the match.
            if albumMatch || sameISRC {
                return result(.sameRecording, nil, evidence)
            }
            return result(
                .unverifiable, nil,
                evidenceWith(evidence, "Duration could not be verified")
            )
        }
        // Fuzzy title with agreeing artist and duration: the same recording only with album corroboration.
        if titleSimilarity >= titleSimilarityThreshold, primaryMatch, durationKnown, durationStrong {
            if albumMatch || sameISRC {
                return result(.sameRecording, nil, evidence)
            }
            return result(
                .unverifiable, nil,
                evidenceWith(evidence, "Similar title but no album or ISRC corroboration")
            )
        }
        return result(.unverifiable, nil, evidence)
    }

    // MARK: - Recommendations

    /**
     * Verifies fresh catalog recommendations against the seed songs they were
     * discovered from, and drops the ones that aren't fresh at all. A song is
     * excluded, with its reason, when it is the same song as a seed in a
     * materially different version (a live / remix / cover / clean version of a
     * song the user already owns is a version substitution, not a discovery),
     * when it is the same recording as a seed under a different id, or when it
     * is the same song as a seed whose identity couldn't be confirmed (a
     * different upload of a song they own is still not a discovery). A song by
     * a different artist, or a genuinely different song, is kept: only the
     * same song is gated, never the recommendation itself. Songs with no usable
     * title or artist are excluded because nothing about them could be verified.
     * Library-owned content is never passed through here — the user's own
     * recordings are not substitutions.
     */
    public static func verifyRecommendations(
        _ songs: [Song], againstSeeds seeds: [Song]
    ) -> (kept: [Song], excluded: [ExcludedRecommendation]) {
        var kept: [Song] = []
        var excluded: [ExcludedRecommendation] = []
        let seedMetadata = seeds.map(RecordingMetadata.init(song:))
        for song in songs {
            let metadata = RecordingMetadata(song: song)
            guard metadata.hasUsableTitle, metadata.hasUsableArtist else {
                excluded.append(ExcludedRecommendation(
                    song: song,
                    reason: "“\(song.title)” has no usable title or artist, so the recording couldn't be verified."
                ))
                continue
            }
            var reason: String?
            for seed in seedMetadata where isSameSong(seed, metadata) {
                if let difference = versionMismatch(seed, metadata) {
                    reason = "“\(song.title)” is a different version of “\(seed.title)” (\(difference.description.lowercased())) — not a new recommendation."
                } else if isSameRecording(seed, metadata) {
                    reason = "“\(song.title)” is the same recording as “\(seed.title)”, already in your library — not a new recommendation."
                } else {
                    reason = "“\(song.title)” is the same song as “\(seed.title)”, already in your library — not a new recommendation."
                }
                break
            }
            if let reason {
                excluded.append(ExcludedRecommendation(song: song, reason: reason))
            } else {
                kept.append(song)
            }
        }
        return (kept, excluded)
    }

    // MARK: - Private helpers

    /** The explicit flag as the verifier reads it: the source's mark, else what its title says. */
    private static func explicit(of metadata: RecordingMetadata) -> Bool? {
        if let isExplicit = metadata.isExplicit { return isExplicit }
        let version = version(of: metadata)
        if version.contains(.explicit) { return true }
        if version.contains(.clean) { return false }
        return nil
    }

    /** True when the primary artist of [lhs] agrees with any credited artist of [rhs]. */
    private static func primaryArtistAgrees(lhs: RecordingMetadata, rhs: RecordingMetadata) -> Bool {
        guard let primary = lhs.artists.first, !primary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let primaryKeys = artistKeys(for: primary)
        guard !primaryKeys.isEmpty else { return false }
        let otherKeys = rhs.artists.reduce(into: Set<String>()) { $0.formUnion(artistKeys(for: $1)) }
        return !primaryKeys.isDisjoint(with: otherKeys)
    }

    /** True when any credited artist on either side agrees with any on the other. */
    private static func anyArtistAgrees(lhs: RecordingMetadata, rhs: RecordingMetadata) -> Bool {
        let leftKeys = lhs.artists.reduce(into: Set<String>()) { $0.formUnion(artistKeys(for: $1)) }
        let rightKeys = rhs.artists.reduce(into: Set<String>()) { $0.formUnion(artistKeys(for: $1)) }
        return !leftKeys.isEmpty && !rightKeys.isEmpty && !leftKeys.isDisjoint(with: rightKeys)
    }

    /**
     * Every comparable key for one artist credit: the whole credit folded, each
     * split name folded, and the same without a leading "the " and without
     * spaces — the same key set the SDK normalizer builds, so "The Weeknd",
     * "Weeknd" and "theweeknd" agree. Splitting is deliberately eager, so a
     * band such as "Simon & Garfunkel" is split too; the whole credit is kept
     * as a key alongside the split names.
     */
    private static func artistKeys(for credit: String) -> Set<String> {
        var keys = Set<String>()
        func insert(_ name: String) {
            let folded = fold(name)
            guard !folded.isEmpty else { return }
            keys.insert(folded)
            if folded.hasPrefix("the "), folded.count > 4 {
                keys.insert(String(folded.dropFirst(4)))
            }
            keys.insert(folded.replacingOccurrences(of: " ", with: ""))
        }
        insert(credit)
        for name in splitArtists(credit) { insert(name) }
        return keys
    }

    /**
     * The individual names in an artist credit, in order: split on ",", ";",
     * "&", "×", " / ", and the words "x", "and", "feat.", "ft.", "featuring",
     * "with", "vs.". Mirrors the SDK normalizer's separator set.
     */
    private static func splitArtists(_ credit: String) -> [String] {
        var text = unifyStructure(credit)
        let separators = [
            #"\s+(feat\.?|ft\.?|featuring|with|vs\.?)\s+"#,
            #"\s+(feat\.|ft\.)"#,
            #"\s*[,;&\u00D7\uFF0C\u3001]\s*"#,
            #"\s+/\s+"#,
            #"\s+(x|and)\s+"#,
        ]
        let sentinel = "\u{1F}"
        for pattern in separators {
            text = text.replacingOccurrences(of: pattern, with: sentinel, options: [.regularExpression, .caseInsensitive])
        }
        let names = text.components(separatedBy: sentinel).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[]")))
        }.filter { !$0.isEmpty }
        return dedupeNames(names)
    }

    /**
     * A comparable form of [text]: `FuzzyMatcher.normalize` folds case,
     * diacritics and width, then the SDK normalizer's punctuation rules apply
     * ("Don't" → "dont", "R.E.M." → "rem", "$" and "!" inside words read as
     * letters, "&" and a free-standing "+" read as "and", any other punctuation
     * becomes a space, whitespace collapsed).
     */
    private static func fold(_ text: String) -> String {
        let lowered = Array(FuzzyMatcher.normalize(text))
        var out = ""
        out.reserveCapacity(lowered.count)
        for (index, char) in lowered.enumerated() {
            let previous: Character? = index > 0 ? lowered[index - 1] : nil
            let next: Character? = index + 1 < lowered.count ? lowered[index + 1] : nil
            let previousIsWord = previous.map { $0.isLetter || $0.isNumber } ?? false
            let nextIsWord = next.map { $0.isLetter || $0.isNumber } ?? false
            if char.isLetter || char.isNumber {
                out.append(char)
            } else if char == "'" || char == "." {
                continue
            } else if char == "$" && previousIsWord && nextIsWord {
                out.append("s")
            } else if char == "!" && (previous?.isLetter ?? false) && (next?.isLetter ?? false) {
                out.append("i")
            } else if char == "&" {
                out.append(" and ")
            } else if char == "+" && !previousIsWord && !nextIsWord {
                out.append(" and ")
            } else {
                out.append(" ")
            }
        }
        return collapseWhitespace(out)
    }

    /**
     * Fuzzy similarity of two already-folded strings in 0...1 (a heuristic for
     * ordering and thresholds, not a probability): the best of a Levenshtein
     * ratio on the text, the same on its sorted tokens, token overlap (Dice),
     * and token containment. Mirrors `OpenShareTrackNormalizer.similarity`,
     * computed with Core's `FuzzyMatcher.levenshtein`.
     */
    private static func similarity(_ lhs: String, _ rhs: String) -> Double {
        if lhs == rhs { return lhs.isEmpty ? 0 : 1 }
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        let leftTokens = lhs.split(separator: " ").map(String.init)
        let rightTokens = rhs.split(separator: " ").map(String.init)
        let sortedLeft = leftTokens.sorted().joined(separator: " ")
        let sortedRight = rightTokens.sorted().joined(separator: " ")
        if sortedLeft == sortedRight { return 0.98 }
        var best = levenshteinRatio(lhs, rhs)
        best = max(best, levenshteinRatio(sortedLeft, sortedRight))
        let leftSet = Set(leftTokens)
        let rightSet = Set(rightTokens)
        let shared = leftSet.intersection(rightSet).count
        best = max(best, 2 * Double(shared) / Double(leftSet.count + rightSet.count))
        let (shorter, longer) = leftSet.count <= rightSet.count ? (leftSet, rightSet) : (rightSet, leftSet)
        if !shorter.isEmpty, shorter.isSubset(of: longer) {
            best = max(best, 0.75 + 0.2 * Double(shorter.count) / Double(longer.count))
        }
        return min(1, best)
    }

    /** 1 − edit distance / longer length. */
    private static func levenshteinRatio(_ lhs: String, _ rhs: String) -> Double {
        let longest = max(lhs.count, rhs.count)
        guard longest > 0 else { return 1 }
        return 1 - Double(FuzzyMatcher.levenshtein(lhs, rhs)) / Double(longest)
    }

    private static func evidenceWith(_ evidence: RecordingVerificationEvidence, _ reason: String) -> RecordingVerificationEvidence {
        var copy = evidence
        if !copy.reasons.contains(reason) { copy.reasons.append(reason) }
        return copy
    }

    private static let versionLabels: [(RecordingVersion, String)] = [
        (.live, "Live version"), (.remix, "Remix"), (.acoustic, "Acoustic version"), (.instrumental, "Instrumental version"),
        (.cover, "Cover version"), (.karaoke, "Karaoke version"), (.spedUp, "Sped-up version"), (.slowed, "Slowed version"),
        (.extended, "Extended version"), (.radioEdit, "Radio edit"), (.demo, "Demo version"),
    ]

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func dedupeNames(_ names: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for name in names {
            let key = fold(name)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            out.append(name)
        }
        return out
    }

    // MARK: - Title parsing (mirrors `OpenShareTrackNormalizer.parseTitle` — keep in sync)

    /**
     * Splits [title] into its core (folded, without featured artists, version
     * tags or upload noise like "(Official Music Video)" / " - Lyric Video" /
     * "| Topic"), the recording-version tags it carried, and the featured artists
     * it named ("(feat. X)", "[ft. X]", "featuring X", "(with X)").
     * Unknown parentheticals stay part of the core: "(Taylor's Version)" or
     * "(I Can't Get No) Satisfaction" name a different recording or the title itself.
     */
    private static func parseTitle(_ title: String) -> RecordingTitleAnalysis {
        var version: RecordingVersion = []
        var featured: [String] = []
        let text = unifyStructure(title)

        // "Song | Topic", "Song | Official Video", "Song | Artist": pipes carry metadata.
        let pipeParts = text.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        var base = pipeParts.first ?? ""
        for extra in pipeParts.dropFirst() where !extra.isEmpty {
            if let names = featuredNames(in: extra) {
                featured += names
            } else {
                version.formUnion(detectVersion(in: extra))
            }
        }
        if base.isEmpty, let firstNonEmpty = pipeParts.first(where: { !$0.isEmpty }) { base = firstNonEmpty }

        // Bracketed segments.
        var kept = ""
        for piece in bracketPieces(base) {
            switch piece {
            case let .text(value):
                kept += value
            case let .bracketed(content):
                if let names = featuredNames(in: content) {
                    featured += names
                    kept += " "
                    continue
                }
                let detected = detectVersion(in: content)
                if !detected.isEmpty || isNoise(content) {
                    version.formUnion(detected)
                    kept += " "
                } else {
                    kept += " \(content) "
                }
            }
        }

        // " - Remastered 2011", " - Live at Wembley", " - From \"Movie\"".
        let dashParts = kept.components(separatedBy: " - ")
        var remaining = dashParts.first ?? ""
        for part in dashParts.dropFirst() {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if let names = featuredNames(in: trimmed) {
                featured += names
                continue
            }
            let detected = detectVersion(in: trimmed)
            if !detected.isEmpty || isNoise(trimmed) {
                version.formUnion(detected)
            } else {
                remaining += " - " + trimmed
            }
        }

        // Inline "Song feat. X" / "Song ft. X" / "Song featuring X".
        if let range = remaining.range(of: #"\s(feat\.?|ft\.?|featuring)\s+"#, options: [.regularExpression, .caseInsensitive]) {
            let names = String(remaining[range.upperBound...])
            featured += splitArtists(names)
            remaining = String(remaining[..<range.lowerBound])
        }

        // Bare trailing tags: "Song Remix", "Song Sped Up", "Song Slowed + Reverb".
        var tokens = remaining.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var stripped = true
        while stripped {
            stripped = false
            let normalizedTokens = tokens.map(fold)
            for (tail, flag) in trailingTags where tokens.count > tail.count {
                let suffix = normalizedTokens.suffix(tail.count).flatMap { $0.split(separator: " ").map(String.init) }
                if suffix == tail {
                    tokens.removeLast(tail.count)
                    version.formUnion(flag)
                    stripped = true
                    break
                }
            }
        }
        remaining = tokens.joined(separator: " ")

        var displayCore = collapseWhitespace(remaining)
        while let last = displayCore.last, "-–—:,;".contains(last) {
            displayCore.removeLast()
            displayCore = collapseWhitespace(displayCore)
        }
        var core = fold(displayCore)
        if core.isEmpty {
            // A title that is only a tag ("Live") or only symbols ("?", "🔥") is still a title.
            displayCore = collapseWhitespace(title)
            core = fold(title)
            if core.isEmpty { core = displayCore.lowercased() }
        }
        return RecordingTitleAnalysis(core: core, displayCore: displayCore, version: version, featuredArtists: dedupeNames(featured))
    }

    private enum Piece {
        case text(String)
        case bracketed(String)
    }

    /** Splits text into plain runs and top-level (…) / […] / {…} contents; an unclosed bracket runs to the end. */
    private static func bracketPieces(_ text: String) -> [Piece] {
        var pieces: [Piece] = []
        var plain = ""
        var inner = ""
        var depth = 0
        for char in text {
            if "([{".contains(char) {
                if depth == 0 {
                    if !plain.isEmpty { pieces.append(.text(plain)) }
                    plain = ""
                } else {
                    inner.append(char)
                }
                depth += 1
            } else if ")]}".contains(char), depth > 0 {
                depth -= 1
                if depth == 0 {
                    pieces.append(.bracketed(inner.trimmingCharacters(in: .whitespaces)))
                    inner = ""
                } else {
                    inner.append(char)
                }
            } else if depth > 0 {
                inner.append(char)
            } else {
                plain.append(char)
            }
        }
        if depth > 0, !inner.isEmpty { pieces.append(.bracketed(inner.trimmingCharacters(in: .whitespaces))) }
        if !plain.isEmpty { pieces.append(.text(plain)) }
        return pieces
    }

    /** Featured names when [segment] starts with feat./ft./featuring/with; otherwise nil. */
    private static func featuredNames(in segment: String) -> [String]? {
        let pattern = #"^\s*(feat\.?|ft\.?|featuring|with)\s+"#
        guard let range = segment.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let names = splitArtists(String(segment[range.upperBound...]))
        return names.isEmpty ? nil : names
    }

    /** NFKC (full-width brackets → ASCII) with dashes and quotes unified, case kept. */
    private static func unifyStructure(_ text: String) -> String {
        var out = ""
        for scalar in text.precomposedStringWithCompatibilityMapping.unicodeScalars {
            if dashes.contains(scalar) {
                out.append("-")
            } else if apostrophes.contains(scalar) {
                out.append("'")
            } else if doubleQuotes.contains(scalar) {
                out.append("\"")
            } else if scalar == "\u{FF5C}" || scalar == "\u{2502}" {
                out.append("|")
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out.replacingOccurrences(of: "\t", with: " ")
    }

    /** Version tags named in a bracketed or dash-separated title segment. Mirrors `OpenShareTrackNormalizer.detectVersion`. */
    private static func detectVersion(in segment: String) -> RecordingVersion {
        let normalized = fold(segment)
        let tokens = normalized.split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return [] }
        let tokenSet = Set(tokens)
        let padded = " \(normalized) "
        func has(_ phrase: String) -> Bool { padded.contains(" \(phrase) ") }

        var version: RecordingVersion = []
        if tokenSet.contains("live") || tokenSet.contains("unplugged") || has("en vivo") || has("ao vivo") || has("en directo") {
            version.insert(.live)
        }
        if !tokenSet.isDisjoint(with: ["remix", "remixed", "rmx", "rework", "reworked", "bootleg", "flip"]) {
            version.insert(.remix)
        }
        for (index, token) in tokens.enumerated() where token == "mix" {
            let before = index > 0 ? tokens[index - 1] : ""
            if !["original", "extended", "radio", "album", "single", "main"].contains(before) {
                version.insert(.remix)
            }
        }
        if !tokenSet.isDisjoint(with: ["acoustic", "unplugged", "acustico", "acustica"]) { version.insert(.acoustic) }
        if tokenSet.contains("instrumental") || has("off vocal") || tokens == ["inst"] { version.insert(.instrumental) }
        if tokens.contains(where: { $0.hasPrefix("remaster") }) { version.insert(.remaster) }
        if tokenSet.contains("explicit") || tokenSet.contains("dirty") { version.insert(.explicit) }
        if tokenSet.contains("clean") || tokenSet.contains("censored") { version.insert(.clean) }
        if has("radio edit") || has("radio version") || has("radio mix") || has("single edit") || has("short edit")
            || tokens == ["edit"] {
            version.insert(.radioEdit)
        }
        if tokenSet.contains("extended") { version.insert(.extended) }
        if tokenSet.contains("cover") || has("covered by") { version.insert(.cover) }
        if tokenSet.contains("karaoke") || has("backing track") || has("sing along") || tokenSet.contains("singalong") {
            version.insert(.karaoke)
        }
        if has("sped up") || has("speed up") || tokenSet.contains("spedup") || tokenSet.contains("nightcore") {
            version.insert(.spedUp)
        }
        if tokenSet.contains("slowed") { version.insert(.slowed) }
        if tokenSet.contains("demo") { version.insert(.demo) }
        return version
    }

    /** True for segments that only describe the upload or release, e.g. "(Official Music Video)", "(From \"Frozen\")". Mirrors `OpenShareTrackNormalizer.isNoise`. */
    private static func isNoise(_ segment: String) -> Bool {
        let normalized = fold(segment)
        guard !normalized.isEmpty else { return true }
        if normalized.hasPrefix("from ") || normalized.hasPrefix("taken from ") || normalized.hasPrefix("theme from ") {
            return true
        }
        let tokens = normalized.split(separator: " ").map(String.init)
        if tokens.contains("soundtrack") || tokens.contains("ost") || normalized.contains("motion picture") {
            return true
        }
        return tokens.allSatisfy { token in
            noiseWords.contains(token) || (token.count == 4 && token.allSatisfy(\.isNumber))
        }
    }

    private static let apostrophes: Set<Unicode.Scalar> = ["\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}", "\u{2032}", "\u{00B4}", "\u{0060}", "\u{02BC}", "\u{FF07}"]
    private static let doubleQuotes: Set<Unicode.Scalar> = ["\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}", "\u{2033}", "\u{00AB}", "\u{00BB}", "\u{FF02}"]
    private static let dashes: Set<Unicode.Scalar> = ["\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2015}", "\u{2212}", "\u{FE58}", "\u{FE63}", "\u{FF0D}"]

    /** Trailing unbracketed tags, longest first. Mirrors the SDK normalizer's table. */
    private static let trailingTags: [([String], RecordingVersion)] = [
        (["slowed", "and", "reverb"], .slowed),
        (["slowed", "reverb"], .slowed),
        (["karaoke", "version"], .karaoke),
        (["acoustic", "version"], .acoustic),
        (["live", "version"], .live),
        (["radio", "edit"], .radioEdit),
        (["extended", "mix"], .extended),
        (["sped", "up"], .spedUp),
        (["slowed"], .slowed),
        (["nightcore"], .spedUp),
        (["remix"], .remix),
        (["cover"], .cover),
        (["karaoke"], .karaoke),
        (["instrumental"], .instrumental),
    ]

    private static let noiseWords: Set<String> = [
        "official", "oficial", "music", "musical", "video", "videoclip", "clip", "audio", "lyric", "lyrics", "letra",
        "visualizer", "visualiser", "hd", "hq", "4k", "1080p", "720p", "mv", "m", "v", "topic", "original", "version",
        "album", "single", "mono", "stereo", "bonus", "track", "full", "explicit", "clean", "mix", "deluxe", "edition",
        "expanded", "anniversary", "special", "standard", "remastered", "remaster", "the", "with", "and", "in", "of",
        "a", "new", "vevo", "premiere", "animated", "color", "coded", "subtitled", "sub", "esp", "eng",
    ]
}
