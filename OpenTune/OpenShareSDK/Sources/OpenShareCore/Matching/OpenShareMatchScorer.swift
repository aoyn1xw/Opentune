import Foundation

enum OpenShareMatchScorer {

    static let hardVersionTags: OpenShareRecordingVersion = [
        .live, .remix, .acoustic, .instrumental, .cover, .karaoke, .spedUp, .slowed, .extended, .radioEdit, .demo,
    ]

    static let unofficialPenalty = 0.1

    static let strongRelativeDurationTolerance = 0.10
    static let weakRelativeDurationTolerance = 0.20

    enum Tier: Int, Comparable {
        case none, candidate, high, exact

        static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    struct Bands {
        let exact: Double
        let high: Double
        let candidate: Double

        init(_ policy: OpenShareMatchingPolicy) {
            exact = min(1, max(0, policy.exactThreshold))
            high = min(exact, max(0, policy.highConfidenceThreshold))
            candidate = min(high, max(0, policy.candidateThreshold))
        }

        func tier(for quality: Double) -> Tier {
            if quality >= exact { return .exact }
            if quality >= high { return .high }
            if quality >= candidate { return .candidate }
            return .none
        }

        func score(_ quality: Double, in tier: Tier) -> Double {
            let low: Double
            let upper: Double
            switch tier {
            case .exact: return min(1, max(exact, quality))
            case .high: (low, upper) = (high, exact)
            case .candidate: (low, upper) = (candidate, high)
            case .none: (low, upper) = (0, candidate)
            }
            let top = max(low, upper - 0.001)
            return max(low, min(quality, top - 0.02 * (1 - quality)))
        }
    }

    struct Scored {
        var candidate: OpenShareMatchCandidate
        var tier: Tier
        var support: Int
        var analysis: CandidateAnalysis
        var evidence: OpenShareVerificationEvidence
        var isRejected: Bool
    }

    static func score(_ source: SourceAnalysis, candidate track: OpenShareCatalogTrack, policy: OpenShareMatchingPolicy, externalVerification: OpenShareRecordingVerification? = nil) -> Scored {
        let target = CandidateAnalysis(track, sourceArtistKeys: source.allArtistKeys)
        let bands = Bands(policy)
        var reasons: [String] = []

        var sameISRC = false
        var differentISRC = false
        if let sourceISRC = source.isrc, let candidateISRC = target.isrc {
            sameISRC = sourceISRC == candidateISRC
            differentISRC = !sameISRC
            if sameISRC { reasons.append("Same ISRC") }
        }

        let titleEqual = source.title.core == target.title.core
        let titleSimilarity = titleEqual ? 1 : OpenShareTrackNormalizer.similarity(source.title.core, target.title.core)

        var artistSimilarity = 0.0
        var primaryMatch = false
        var anyMatch = false
        if source.artistKeys.isEmpty {
            artistSimilarity = 0.5
        } else if target.artistKeys.isEmpty {
            artistSimilarity = 0.4
        } else {
            primaryMatch = !source.artistKeys[0].isDisjoint(with: target.artistKeys)
            let matchedCount = source.artistKeys.filter { !$0.isDisjoint(with: target.artistKeys) }.count
            anyMatch = matchedCount > 0 || !source.featuredKeys.isDisjoint(with: target.artistKeys)
            if primaryMatch {
                artistSimilarity = 0.9 + 0.1 * Double(matchedCount) / Double(source.artistKeys.count)
            } else if anyMatch {
                artistSimilarity = 0.8
            } else {
                var best = 0.0
                for key in source.sortedArtistKeys {
                    for other in target.artistKeys {
                        best = max(best, OpenShareTrackNormalizer.levenshteinRatio(key, other))
                    }
                }
                artistSimilarity = best >= 0.85 ? best * 0.9 : best * 0.6
            }
        }

        if titleEqual && primaryMatch {
            reasons.append("Title and artist match")
        } else {
            if titleEqual {
                reasons.append("Title matches")
            } else if titleSimilarity >= 0.85 {
                reasons.append("Similar title")
            } else {
                reasons.append("Different title")
            }
            if source.artistKeys.isEmpty {
                reasons.append("Source has no artist")
            } else if target.artistKeys.isEmpty {
                reasons.append("Artist unknown")
            } else if primaryMatch {
                reasons.append("Same artist")
            } else if anyMatch {
                reasons.append("Artist partly matches")
            } else if artistSimilarity >= 0.75 {
                reasons.append("Similar artist name")
            } else {
                reasons.append("Different artist")
            }
        }
        if !source.secondaryKeys.isEmpty, source.secondaryKeys.allSatisfy({ !$0.isDisjoint(with: target.artistKeys) }) {
            reasons.append("Featured artists match")
        }
        if differentISRC { reasons.append("Different ISRC") }

        var durationScore = 0.6
        var durationKnown = false
        var durationStrong = false
        var durationWeak = false
        var durationDifferenceMs: Int64?
        var durationRelativeDifference: Double?
        if let sourceMs = source.durationMs, let candidateMs = track.durationMs, candidateMs > 0 {
            durationKnown = true
            let diff = abs(sourceMs - candidateMs)
            durationDifferenceMs = diff
            durationRelativeDifference = Double(diff) / Double(max(sourceMs, candidateMs))
            let relative = durationRelativeDifference ?? 0
            durationStrong = diff <= policy.durationToleranceMs && relative <= strongRelativeDurationTolerance
            durationWeak = diff <= policy.weakDurationToleranceMs && relative <= weakRelativeDurationTolerance
            if durationStrong {
                durationScore = 1
                reasons.append(diff < 500 ? "Same duration" : "Duration within \(Int((Double(diff) / 1000).rounded(.up))) s")
            } else {
                durationScore = durationWeak ? 0.75 : (diff <= 20_000 ? 0.3 : 0)
                reasons.append("Duration differs by \(Int((Double(diff) / 1000).rounded())) s")
            }
        } else {
            reasons.append("Duration could not be verified")
        }
        let durationRejects = durationKnown && (durationDifferenceMs ?? 0) > policy.rejectDurationToleranceMs

        var albumMatch = false
        var albumDiffers = false
        if let sourceAlbum = source.albumCore, let candidateAlbum = track.album {
            let other = OpenShareTrackNormalizer.parseTitle(candidateAlbum).core
            if !other.isEmpty {
                albumMatch = sourceAlbum == other || OpenShareTrackNormalizer.similarity(sourceAlbum, other) >= 0.9
                albumDiffers = !albumMatch
                reasons.append(albumMatch ? "Album matches" : "Different album")
            }
        }

        var discSignal = OpenShareVerificationSignal.unknown
        if let sourceDisc = source.discNumber, let candidateDisc = track.discNumber {
            discSignal = sourceDisc == candidateDisc ? .match : .mismatch
            reasons.append(discSignal == .match ? "Same disc number" : "Different disc number")
        }
        var trackNumberSignal = OpenShareVerificationSignal.unknown
        if let sourceTrack = source.trackNumber, let candidateTrack = track.trackNumber {
            trackNumberSignal = sourceTrack == candidateTrack ? .match : .mismatch
            reasons.append(trackNumberSignal == .match ? "Same track number" : "Different track number")
        }
        var releaseYearSignal = OpenShareVerificationSignal.unknown
        if let sourceYear = source.releaseYear, let candidateYear = target.releaseYear {
            releaseYearSignal = sourceYear == candidateYear ? .match : .mismatch
            reasons.append(releaseYearSignal == .match ? "Same release year" : "Different release year")
        }

        let sourceHard = source.version.intersection(hardVersionTags)
        let candidateHard = target.version.intersection(hardVersionTags)
        let hardDifference = sourceHard.symmetricDifference(candidateHard)
        for (flag, label) in versionLabels where hardDifference.contains(flag) {
            reasons.append("\(label) differs")
        }
        let remasterDifference = source.version.contains(.remaster) != target.version.contains(.remaster)
        if remasterDifference { reasons.append("Remaster differs") }
        let explicitDowngrade = source.explicit == true && target.explicit == false
        let explicitUpgrade = source.explicit == false && target.explicit == true
        if explicitDowngrade { reasons.append("Clean version differs") }
        if explicitUpgrade { reasons.append("Explicit version differs") }
        let explicitAgrees = source.explicit != nil && source.explicit == target.explicit
        if explicitAgrees, source.explicit == true { reasons.append("Explicit, like the source") }
        if track.isUnofficial { reasons.append("Unofficial upload") }

        var tier = Tier.none
        var rejected = false
        let metadataAgrees = titleEqual && primaryMatch
        if sameISRC {
            if !metadataAgrees {
                rejected = true
                reasons.append("Same ISRC but title or artist disagree")
            } else if track.isUnofficial {
                tier = .candidate
                reasons.append("Same ISRC, but an unofficial upload needs review")
            } else if !hardDifference.isEmpty || explicitDowngrade {
                tier = .candidate
            } else if explicitUpgrade {
                switch policy.explicitCompatibility {
                case .review: tier = .candidate
                case .accept: tier = .high
                case .reject:
                    rejected = true
                    reasons.append("Explicit version rejected by policy")
                }
            } else if durationRejects {
                rejected = true
                reasons.append("Duration differs too far for the same recording")
            } else if durationKnown, !durationStrong {
                tier = durationWeak ? .high : .candidate
            } else {
                tier = .exact
            }
        } else if titleSimilarity >= 0.6 {
            tier = .candidate
            let versionsAgree = hardDifference.isEmpty && !explicitDowngrade
            if explicitUpgrade, policy.explicitCompatibility == .reject {
                rejected = true
                reasons.append("Explicit version rejected by policy")
            }
            if !rejected {
                if titleEqual, primaryMatch, versionsAgree {
                    if durationKnown, durationStrong, !remasterDifference, !explicitUpgrade, !track.isUnofficial, !differentISRC {
                        tier = .exact
                    } else if durationKnown ? (durationStrong || (durationWeak && !remasterDifference)) : !remasterDifference {
                        tier = .high
                    }
                } else if !titleEqual, titleSimilarity >= 0.9, primaryMatch, versionsAgree, durationKnown, durationStrong,
                          albumMatch, !remasterDifference {
                    tier = .high
                }
                if durationRejects, titleEqual, primaryMatch {
                    rejected = true
                    tier = .none
                    reasons.append("Duration differs too far for the same recording")
                }
                if !durationKnown, tier == .high, !albumMatch {
                    tier = .candidate
                }
                if explicitUpgrade, policy.explicitCompatibility == .review, tier == .high {
                    tier = .candidate
                }
            }
        }
        if rejected {
            tier = .none
        }
        if tier == .exact, discSignal == .mismatch || trackNumberSignal == .mismatch || releaseYearSignal == .mismatch {
            tier = .high
        }

        var externalSupport = 0
        if let external = externalVerification {
            reasons.append(contentsOf: external.reasons)
            switch external.verdict {
            case .differentRecording:
                rejected = true
                tier = .none
            case .sameRecording:
                externalSupport = 1
            case .unverifiable, .unsupported:
                break
            }
        }

        var quality = 0.5 * titleSimilarity + 0.3 * artistSimilarity + 0.2 * durationScore
        quality += (albumMatch ? 0.02 : 0) + (explicitAgrees ? 0.02 : 0)
        if sameISRC, metadataAgrees, !rejected { quality = 1 }
        quality = max(0, min(1, quality) - (track.isUnofficial ? unofficialPenalty : 0))

        let artistSignal: OpenShareVerificationSignal
        if source.artistKeys.isEmpty || target.artistKeys.isEmpty {
            artistSignal = .unknown
        } else if primaryMatch {
            artistSignal = .match
        } else if anyMatch {
            artistSignal = .unknown
        } else {
            artistSignal = .mismatch
        }
        let durationSignal: OpenShareVerificationSignal
        if !durationKnown {
            durationSignal = .unknown
        } else if durationStrong {
            durationSignal = .match
        } else if durationWeak {
            durationSignal = .unknown
        } else {
            durationSignal = .mismatch
        }
        let versionSignal: OpenShareVerificationSignal
        if !hardDifference.isEmpty || explicitDowngrade || explicitUpgrade {
            versionSignal = .mismatch
        } else if remasterDifference {
            versionSignal = .unknown
        } else {
            versionSignal = .match
        }
        let evidence = OpenShareVerificationEvidence(
            title: titleEqual ? .match : .mismatch,
            artist: artistSignal,
            sourceDurationMs: source.durationMs,
            destinationDurationMs: track.durationMs.flatMap { $0 > 0 ? $0 : nil },
            durationDifferenceMs: durationDifferenceMs,
            durationRelativeDifference: durationRelativeDifference,
            duration: durationSignal,
            durationVerified: durationKnown,
            isrc: sameISRC ? .match : (differentISRC ? .mismatch : .unknown),
            album: albumMatch ? .match : (albumDiffers ? .mismatch : .unknown),
            version: versionSignal,
            explicit: explicitAgrees ? .match : (explicitDowngrade || explicitUpgrade ? .mismatch : .unknown),
            discNumber: discSignal,
            trackNumber: trackNumberSignal,
            releaseYear: releaseYearSignal,
            reasons: reasons
        )

        let effective = min(tier, bands.tier(for: quality))
        return Scored(
            candidate: OpenShareMatchCandidate(
                track: track, score: bands.score(quality, in: effective), reasons: reasons, evidence: evidence
            ),
            tier: effective,
            support: (sameISRC && metadataAgrees ? 4 : 0) + (albumMatch ? 1 : 0) + (explicitAgrees ? 1 : 0)
                + (discSignal == .match ? 1 : 0) + (trackNumberSignal == .match ? 1 : 0)
                + (releaseYearSignal == .match ? 1 : 0) + externalSupport,
            analysis: target, evidence: evidence, isRejected: rejected
        )
    }

    static func rank(_ tracks: [OpenShareCatalogTrack], for source: SourceAnalysis, policy: OpenShareMatchingPolicy, verify: ((OpenShareCatalogTrack) -> OpenShareRecordingVerification?)? = nil) -> [Scored] {
        var seen = Set<String>()
        var scored: [Scored] = []
        scored.reserveCapacity(tracks.count)
        for track in tracks where seen.insert(track.id).inserted {
            scored.append(score(source, candidate: track, policy: policy, externalVerification: verify?(track)))
        }
        return rank(scored)
    }

    static func rank(_ scored: [Scored]) -> [Scored] {
        scored.enumerated().sorted { lhs, rhs in
            let (a, b) = (lhs.element, rhs.element)
            if a.tier != b.tier { return a.tier > b.tier }
            if a.candidate.score != b.candidate.score { return a.candidate.score > b.candidate.score }
            if a.support != b.support { return a.support > b.support }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    static func result(_ ranked: [Scored], policy: OpenShareMatchingPolicy) -> OpenShareMatchResult {
        let kept = ranked.filter { $0.tier > .none }
        let rejected = Array(ranked.filter(\.isRejected).prefix(max(1, policy.maxCandidates)).map(\.candidate))
        guard let top = kept.first else {
            if let firstRejected = rejected.first {
                return OpenShareMatchResult(
                    classification: .rejected, candidates: [], evidence: firstRejected.evidence, rejected: rejected
                )
            }
            return OpenShareMatchResult(classification: .unmatched)
        }
        let candidates = kept.prefix(max(1, policy.maxCandidates)).map(\.candidate)
        let classification: OpenShareMatchClassification
        if top.tier == .exact {
            classification = .exact
        } else if kept.count > 1, top.candidate.score - kept[1].candidate.score <= policy.ambiguityMargin,
                  differentRecordings(top, kept[1], policy: policy) {
            classification = .ambiguous
        } else {
            classification = top.tier == .high ? .highConfidence : .ambiguous
        }
        let accepts = classification == .exact || (classification == .highConfidence && policy.acceptsHighConfidence)
        let accepted = accepts ? top.candidate : nil
        return OpenShareMatchResult(
            classification: classification, accepted: accepted, candidates: candidates,
            evidence: (accepted ?? top.candidate).evidence, rejected: rejected
        )
    }

    static func differentRecordings(_ a: Scored, _ b: Scored, policy: OpenShareMatchingPolicy) -> Bool {
        if let left = a.analysis.isrc, left == b.analysis.isrc { return false }
        if a.analysis.version.intersection(hardVersionTags) != b.analysis.version.intersection(hardVersionTags) { return true }
        if let left = a.candidate.track.durationMs, let right = b.candidate.track.durationMs, left > 0, right > 0,
           abs(left - right) > policy.durationToleranceMs {
            return true
        }
        if a.analysis.title.core != b.analysis.title.core { return true }
        if !a.analysis.artistKeys.isEmpty, !b.analysis.artistKeys.isEmpty,
           a.analysis.artistKeys.isDisjoint(with: b.analysis.artistKeys) {
            return true
        }
        return false
    }

    private static let versionLabels: [(OpenShareRecordingVersion, String)] = [
        (.live, "Live version"), (.remix, "Remix"), (.acoustic, "Acoustic version"), (.instrumental, "Instrumental version"),
        (.cover, "Cover version"), (.karaoke, "Karaoke version"), (.spedUp, "Sped-up version"), (.slowed, "Slowed version"),
        (.extended, "Extended version"), (.radioEdit, "Radio edit"), (.demo, "Demo version"),
    ]

    static func releaseYear(from releaseDate: String?) -> Int? {
        guard let releaseDate, releaseDate.count >= 4, let year = Int(releaseDate.prefix(4)) else { return nil }
        return year
    }

    struct SourceAnalysis {
        let hasTitle: Bool
        let title: OpenShareTrackNormalizer.ParsedTitle
        let version: OpenShareRecordingVersion
        let explicit: Bool?
        let isrc: String?
        let durationMs: Int64?
        let albumCore: String?
        let discNumber: Int?
        let trackNumber: Int?
        let releaseYear: Int?
        let artistKeys: [Set<String>]
        let featuredKeys: Set<String>
        let secondaryKeys: [Set<String>]
        let allArtistKeys: Set<String>
        let sortedArtistKeys: [String]

        init(_ track: OpenShareTrack) {
            hasTitle = !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            title = OpenShareTrackNormalizer.parseTitle(track.title)
            var version = title.version.union(track.recordingVersion ?? [])
            if track.isExplicit == true { version.insert(.explicit) }
            self.version = version
            explicit = track.isExplicit ?? (version.contains(.explicit) ? true : version.contains(.clean) ? false : nil)
            isrc = OpenShareTrackNormalizer.normalizedISRC(track.isrc)
            durationMs = track.durationMs.flatMap { $0 > 0 ? $0 : nil }
            let album = track.album.map { OpenShareTrackNormalizer.parseTitle($0.title).core } ?? ""
            albumCore = album.isEmpty ? nil : album
            discNumber = track.discNumber
            trackNumber = track.trackNumber
            releaseYear = OpenShareMatchScorer.releaseYear(from: track.releaseDate)
                ?? OpenShareMatchScorer.releaseYear(from: track.album?.releaseDate)

            let names = track.artists.map(\.name)
            artistKeys = names.map { OpenShareTrackNormalizer.artistKeySet([$0]) }.filter { !$0.isEmpty }
            let featured = title.featured.map { OpenShareTrackNormalizer.artistKeySet([$0]) }.filter { !$0.isEmpty }
            featuredKeys = featured.reduce(into: Set<String>()) { $0.formUnion($1) }
            secondaryKeys = Array(artistKeys.dropFirst()) + featured
            allArtistKeys = artistKeys.reduce(into: featuredKeys) { $0.formUnion($1) }
            sortedArtistKeys = allArtistKeys.sorted()
        }
    }

    struct CandidateAnalysis: Sendable {
        private struct CacheKey: Hashable, Sendable {
            let title: String
            let artists: [String]
            let isExplicit: Bool?
            let isrc: String?
            let discNumber: Int?
            let trackNumber: Int?
            let releaseDate: String?

            init(_ track: OpenShareCatalogTrack) {
                title = track.title
                artists = track.artists
                isExplicit = track.isExplicit
                isrc = track.isrc
                discNumber = track.discNumber
                trackNumber = track.trackNumber
                releaseDate = track.releaseDate
            }
        }

        private static let analysisCache = OpenShareMemoCache<CacheKey, CandidateAnalysis>(capacity: 2_048)
        private static let uploaderCache = OpenShareMemoCache<String, String>(capacity: 2_048)
        private static let topicSuffixRegex = try! NSRegularExpression(pattern: #"\s*-\s*topic$"#, options: [.caseInsensitive])

        let title: OpenShareTrackNormalizer.ParsedTitle
        let version: OpenShareRecordingVersion
        let explicit: Bool?
        let isrc: String?
        let artistKeys: Set<String>
        let discNumber: Int?
        let trackNumber: Int?
        let releaseYear: Int?

        init(_ track: OpenShareCatalogTrack, sourceArtistKeys: Set<String>) {
            let dashRange = track.title.range(of: " - ") ?? track.title.range(of: " – ") ?? track.title.range(of: " — ")
            let cacheKey: CacheKey? = (dashRange == nil && track.title.utf8.count <= 512 && track.artists.count <= 16)
                ? CacheKey(track)
                : nil
            if let cacheKey, let cached = Self.analysisCache.value(for: cacheKey) {
                self = cached
                return
            }

            var credits = track.artists.map(Self.cleanUploaderName).filter { !$0.isEmpty }
            var rawTitle = track.title
            if let range = dashRange {
                let prefix = String(rawTitle[..<range.lowerBound])
                let rest = String(rawTitle[range.upperBound...])
                let prefixKeys = OpenShareTrackNormalizer.artistKeySet([prefix])
                let knownKeys = OpenShareTrackNormalizer.artistKeySet(credits).union(sourceArtistKeys)
                if !rest.trimmingCharacters(in: .whitespaces).isEmpty, !prefixKeys.isDisjoint(with: knownKeys) {
                    rawTitle = rest
                    credits.append(prefix)
                }
            }
            title = OpenShareTrackNormalizer.parseTitle(rawTitle)
            var version = title.version
            if track.isExplicit == true { version.insert(.explicit) }
            self.version = version
            if title.version.contains(.clean) {
                explicit = false
            } else {
                explicit = track.isExplicit ?? (title.version.contains(.explicit) ? true : nil)
            }
            isrc = OpenShareTrackNormalizer.normalizedISRC(track.isrc)
            artistKeys = OpenShareTrackNormalizer.artistKeySet(credits + title.featured)
            discNumber = track.discNumber
            trackNumber = track.trackNumber
            releaseYear = OpenShareMatchScorer.releaseYear(from: track.releaseDate)
            if let cacheKey {
                Self.analysisCache.insert(self, for: cacheKey)
            }
        }

        static func cleanUploaderName(_ name: String) -> String {
            let cacheable = name.utf8.count <= 256
            if cacheable, let cached = uploaderCache.value(for: name) { return cached }
            var value = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.count > 5, value.lowercased().hasSuffix("topic") {
                let nsRange = NSRange(value.startIndex..<value.endIndex, in: value)
                if let match = topicSuffixRegex.firstMatch(in: value, options: [], range: nsRange),
                   let range = Range(match.range, in: value) {
                    value.removeSubrange(range)
                }
            }
            if value.count > 4, value.hasSuffix("VEVO") { value.removeLast(4) }
            let cleaned = value.trimmingCharacters(in: .whitespaces)
            if cacheable { uploaderCache.insert(cleaned, for: name) }
            return cleaned
        }
    }
}
