import Foundation

public struct RecordingMetadata: Hashable, Sendable, Codable {
    public var sourceId: String?
    public var title: String
    public var artists: [String]
    public var album: String?
    public var durationMs: Int64?
    public var isrc: String?
    public var isExplicit: Bool?
    public var isVideo: Bool
    public var isUnofficial: Bool
    public var discNumber: Int?
    public var trackNumber: Int?
    public var releaseYear: Int?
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

    public init(song: Song) {
        self.init(
            sourceId: song.videoId,
            title: song.title,
            artists: [song.artist],
            album: song.albumName,
            durationMs: song.durationMs > 0 ? song.durationMs : nil,
            isExplicit: song.isExplicit,
            isVideo: song.isVideo,
            isUnofficial: song.isVideo,
            discNumber: song.discNumber,
            trackNumber: song.trackNumber,
            releaseYear: song.releaseYear
        )
    }

    public var hasUsableTitle: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public var hasUsableArtist: Bool {
        artists.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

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
    case unknown
}

public struct VersionDifference: Hashable, Sendable {
    public var differingFlags: RecordingVersion
    public var explicitConflict: ExplicitConflict?
    public var description: String

    public enum ExplicitConflict: String, Hashable, Sendable {
        case downgrade
        case upgrade
    }

    public init(differingFlags: RecordingVersion, explicitConflict: ExplicitConflict?, description: String) {
        self.differingFlags = differingFlags
        self.explicitConflict = explicitConflict
        self.description = description
    }
}

public enum RecordingVerificationSignal: String, Codable, Hashable, Sendable, CaseIterable {
    case match
    case mismatch
    case unknown
}

public struct RecordingVerificationEvidence: Codable, Hashable, Sendable {
    public var title: RecordingVerificationSignal
    public var artist: RecordingVerificationSignal
    public var sourceDurationMs: Int64?
    public var candidateDurationMs: Int64?
    public var durationDifferenceMs: Int64?
    public var durationRelativeDifference: Double?
    public var duration: RecordingVerificationSignal
    public var durationVerified: Bool
    public var isrc: RecordingVerificationSignal
    public var album: RecordingVerificationSignal
    public var version: RecordingVerificationSignal
    public var explicit: RecordingVerificationSignal
    public var discNumber: RecordingVerificationSignal
    public var trackNumber: RecordingVerificationSignal
    public var releaseYear: RecordingVerificationSignal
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

public enum RecordingVerificationVerdict: String, Codable, Hashable, Sendable {
    case sameRecording
    case differentRecording
    case unverifiable
    case unsupported
}

public struct RecordingVerification: Hashable, Sendable {
    public var verdict: RecordingVerificationVerdict
    public var sourceClassification: RecordingClassification
    public var candidateClassification: RecordingClassification
    public var versionDifference: VersionDifference?
    public var evidence: RecordingVerificationEvidence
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

public struct ExcludedRecommendation: Codable, Hashable, Sendable {
    public var song: Song
    public var reason: String

    public init(song: Song, reason: String) {
        self.song = song
        self.reason = reason
    }
}

public struct RecordingTitleAnalysis: Hashable, Sendable {
    public var core: String
    public var displayCore: String
    public var version: RecordingVersion
    public var featuredArtists: [String]

    public init(core: String, displayCore: String, version: RecordingVersion, featuredArtists: [String]) {
        self.core = core
        self.displayCore = displayCore
        self.version = version
        self.featuredArtists = featuredArtists
    }
}

public enum RecordingMetadataVerifier {

    public static let strongDurationToleranceMs: Int64 = 2_000
    public static let weakDurationToleranceMs: Int64 = 5_000
    public static let rejectDurationToleranceMs: Int64 = 10_000
    public static let strongRelativeDurationTolerance = 0.10
    public static let weakRelativeDurationTolerance = 0.20
    public static let titleSimilarityThreshold = 0.85

    public static let hardVersionTags: RecordingVersion = [
        .live, .remix, .acoustic, .instrumental, .cover, .karaoke, .spedUp, .slowed, .extended, .radioEdit, .demo,
    ]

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
        if version.contains(.explicit) { return .explicitVersion }
        if version.contains(.clean) { return .cleanVersion }
        if version.contains(.remaster) { return .remaster }
        if metadata.isVideo { return .musicVideo }
        return .original
    }

    public static func version(of metadata: RecordingMetadata) -> RecordingVersion {
        var version = titleAnalysis(of: metadata.title).version.union(metadata.recordingVersion ?? [])
        if metadata.isExplicit == true { version.insert(.explicit) }
        if metadata.isExplicit == false { version.insert(.clean) }
        return version
    }

    private static let memoLock = NSLock()
    private nonisolated(unsafe) static var titleCache: [String: RecordingTitleAnalysis] = [:]
    private nonisolated(unsafe) static var artistKeyCache: [String: Set<String>] = [:]
    private nonisolated(unsafe) static var foldCache: [String: String] = [:]

    public static func purgeCaches() {
        memoLock.withLock {
            titleCache.removeAll()
            artistKeyCache.removeAll()
            foldCache.removeAll()
        }
    }

    public static func titleAnalysis(of title: String) -> RecordingTitleAnalysis {
        if let hit = memoLock.withLock({ titleCache[title] }) {
            return hit
        }
        let parsed = parseTitle(title)
        memoLock.withLock {
            if titleCache.count >= 4_096 {
                titleCache.removeAll(keepingCapacity: true)
            }
            titleCache[title] = parsed
        }
        return parsed
    }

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

    public static func isSameSong(_ lhs: RecordingMetadata, _ rhs: RecordingMetadata) -> Bool {
        guard lhs.hasUsableTitle, rhs.hasUsableTitle else { return false }
        let left = titleAnalysis(of: lhs.title)
        let right = titleAnalysis(of: rhs.title)
        guard !left.core.isEmpty, left.core == right.core else { return false }
        return primaryArtistAgrees(lhs: lhs, rhs: rhs)
    }

    public static func isSameRecording(_ source: RecordingMetadata, _ candidate: RecordingMetadata) -> Bool {
        verify(source, candidate: candidate).verdict == .sameRecording
    }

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

        var sameISRC = false
        var differentISRC = false
        if let sourceISRC = source.isrc, let candidateISRC = candidate.isrc {
            sameISRC = sourceISRC == candidateISRC
            differentISRC = !sameISRC
            if sameISRC { reasons.append("Same ISRC") }
            if differentISRC { reasons.append("Different ISRC") }
        }

        let titleEqual = !sourceAnalysis.core.isEmpty && sourceAnalysis.core == candidateAnalysis.core
        let titleSimilarity = titleEqual ? 1 : similarity(sourceAnalysis.core, candidateAnalysis.core)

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
        let durationRejects = durationKnown && (durationDifferenceMs ?? 0) > rejectDurationToleranceMs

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

        let metadataAgrees = titleEqual && primaryMatch
        if sameISRC, !metadataAgrees {
            return result(.differentRecording, difference, evidenceWith(evidence, "Same ISRC but title or artist disagree"))
        }
        let upgradeOnlyDifference = difference?.differingFlags.isEmpty == true && difference?.explicitConflict == .upgrade
        if let difference, metadataAgrees, !upgradeOnlyDifference {
            return result(.differentRecording, difference, evidence)
        }
        if durationRejects, metadataAgrees {
            return result(
                .differentRecording, difference,
                evidenceWith(evidence, "Duration differs too far for the same recording")
            )
        }
        if (!titleEqual && titleSimilarity < titleSimilarityThreshold) || (!primaryMatch && !anyMatch) {
            return result(.differentRecording, difference, evidence)
        }
        if explicitUpgrade, metadataAgrees {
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
                return result(
                    .unverifiable, nil,
                    evidenceWith(evidence, "Duration differs too far to confirm the same recording")
                )
            }
            if albumMatch || sameISRC {
                return result(.sameRecording, nil, evidence)
            }
            return result(
                .unverifiable, nil,
                evidenceWith(evidence, "Duration could not be verified")
            )
        }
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

    private static func explicit(of metadata: RecordingMetadata) -> Bool? {
        if let isExplicit = metadata.isExplicit { return isExplicit }
        let version = version(of: metadata)
        if version.contains(.explicit) { return true }
        if version.contains(.clean) { return false }
        return nil
    }

    private static func primaryArtistAgrees(lhs: RecordingMetadata, rhs: RecordingMetadata) -> Bool {
        guard let primary = lhs.artists.first, !primary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let primaryKeys = artistKeys(for: primary)
        guard !primaryKeys.isEmpty else { return false }
        let otherKeys = rhs.artists.reduce(into: Set<String>()) { $0.formUnion(artistKeys(for: $1)) }
        return !primaryKeys.isDisjoint(with: otherKeys)
    }

    private static func anyArtistAgrees(lhs: RecordingMetadata, rhs: RecordingMetadata) -> Bool {
        let leftKeys = lhs.artists.reduce(into: Set<String>()) { $0.formUnion(artistKeys(for: $1)) }
        let rightKeys = rhs.artists.reduce(into: Set<String>()) { $0.formUnion(artistKeys(for: $1)) }
        return !leftKeys.isEmpty && !rightKeys.isEmpty && !leftKeys.isDisjoint(with: rightKeys)
    }

    private static let artistSeparatorRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"\s+(feat\.?|ft\.?|featuring|with|vs\.?)\s+"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\s+(feat\.|ft\.)"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\s*[,;&\u00D7\uFF0C\u3001]\s*"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\s+/\s+"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\s+(x|and)\s+"#, options: [.caseInsensitive]),
    ]
    private static let trailingFeatRegex = try! NSRegularExpression(
        pattern: #"\s(feat\.?|ft\.?|featuring)\s+"#,
        options: [.caseInsensitive]
    )
    private static let leadingFeatRegex = try! NSRegularExpression(
        pattern: #"^\s*(feat\.?|ft\.?|featuring|with)\s+"#,
        options: [.caseInsensitive]
    )
    private static let trimBracketsAndWhitespace = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[]"))

    private static func artistKeys(for credit: String) -> Set<String> {
        if let hit = memoLock.withLock({ artistKeyCache[credit] }) {
            return hit
        }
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
        memoLock.withLock {
            if artistKeyCache.count >= 4_096 {
                artistKeyCache.removeAll(keepingCapacity: true)
            }
            artistKeyCache[credit] = keys
        }
        return keys
    }

    private static func splitArtists(_ credit: String) -> [String] {
        var text = unifyStructure(credit)
        let sentinel = "\u{1F}"
        for regex in artistSeparatorRegexes {
            text = regex.stringByReplacingMatches(
                in: text,
                range: NSRange(location: 0, length: (text as NSString).length),
                withTemplate: sentinel
            )
        }
        let names = text.components(separatedBy: sentinel).map {
            $0.trimmingCharacters(in: trimBracketsAndWhitespace)
        }.filter { !$0.isEmpty }
        return dedupeNames(names)
    }

    private static func fold(_ text: String) -> String {
        if let hit = memoLock.withLock({ foldCache[text] }) {
            return hit
        }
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
        let collapsed = collapseWhitespace(out)
        memoLock.withLock {
            if foldCache.count >= 8_192 {
                foldCache.removeAll(keepingCapacity: true)
            }
            foldCache[text] = collapsed
        }
        return collapsed
    }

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

    private static func parseTitle(_ title: String) -> RecordingTitleAnalysis {
        var version: RecordingVersion = []
        var featured: [String] = []
        let text = unifyStructure(title)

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

        let nsRemaining = remaining as NSString
        if let match = trailingFeatRegex.firstMatch(in: remaining, range: NSRange(location: 0, length: nsRemaining.length)),
           let range = Range(match.range, in: remaining) {
            let names = String(remaining[range.upperBound...])
            featured += splitArtists(names)
            remaining = String(remaining[..<range.lowerBound])
        }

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

    private static func featuredNames(in segment: String) -> [String]? {
        let nsSegment = segment as NSString
        guard let match = leadingFeatRegex.firstMatch(in: segment, range: NSRange(location: 0, length: nsSegment.length)),
              let range = Range(match.range, in: segment) else { return nil }
        let names = splitArtists(String(segment[range.upperBound...]))
        return names.isEmpty ? nil : names
    }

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
