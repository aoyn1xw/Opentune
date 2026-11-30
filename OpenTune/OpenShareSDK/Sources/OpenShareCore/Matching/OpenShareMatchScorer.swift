import Foundation

/**
 * Deterministic scoring of destination catalog tracks against a source track.
 *
 * Scores are internal heuristics for ordering and thresholds, not probabilities, and
 * must never be shown as a percentage. A candidate gets a tier from rules; the policy's
 * score thresholds can only lower that tier, never raise it. Every scored candidate also
 * carries structured `OpenShareVerificationEvidence`, so a result can be explained without
 * parsing free-text reasons.
 *
 * Rules, in priority order:
 * 1. Same ISRC on both sides → exact, but only when the title and primary artist agree,
 *    the recording isn't an unofficial upload, no hard version difference applies, the
 *    explicit flags don't conflict, and the duration doesn't contradict it. Conflicting
 *    metadata with the same ISRC rejects the candidate outright: an ISRC alone never
 *    auto-accepts.
 * 2. Exact normalized core title + primary-artist agreement + equal version tags +
 *    duration within the strong tolerance (2 s, and within 10% relatively) → exact.
 *    A disc, track-number or release-year mismatch caps the match at high confidence.
 * 3. The same without a known duration, within the weak tolerance (5 s, and within 20%
 *    relatively), or with only a remaster difference and agreeing duration → high
 *    confidence. A duration that was never verified caps the tier below auto-accept
 *    unless the album (or the ISRC) corroborates the match, and the result records
 *    "Duration could not be verified". A fuzzy (non-identical) title reaches high
 *    confidence only with album and duration corroboration.
 * 4. A duration beyond the reject tolerance (10 s) for an otherwise agreeing title and
 *    artist rejects the candidate as the wrong recording, as does a clean source given
 *    the explicit recording when the policy rejects explicit upgrades. Everything else
 *    plausible is at most a candidate for review. Hard caps: a live / remix / acoustic /
 *    instrumental / cover / karaoke / sped-up / slowed / extended / radio-edit / demo
 *    difference, a clean candidate for an explicit source, no artist overlap, or a
 *    duration beyond the weak tolerance.
 * Unofficial results (`isUnofficial`) and candidates whose ISRC differs from the source's
 * never reach exact; unofficial ones also rank below catalog tracks that otherwise agree.
 */
enum OpenShareMatchScorer {

    /** Tags whose difference means a different recording; never auto-accepted. */
    static let hardVersionTags: OpenShareRecordingVersion = [
        .live, .remix, .acoustic, .instrumental, .cover, .karaoke, .spedUp, .slowed, .extended, .radioEdit, .demo,
    ]

    /** Composite quality is lowered by this for unofficial results. */
    static let unofficialPenalty = 0.1

    /** A strong duration agreement is also within this fraction of the longer duration. */
    static let strongRelativeDurationTolerance = 0.10
    /** A weak duration agreement is also within this fraction of the longer duration. */
    static let weakRelativeDurationTolerance = 0.20

    /** Rule tiers, weakest first. */
    enum Tier: Int, Comparable {
        case none, candidate, high, exact

        static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /** The policy's score thresholds, forced into 0...1 and into order. */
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

        /** [quality] placed inside [tier]'s band, keeping the order of candidates the rules capped. */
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

    /** A scored candidate with what classification needs to know about it. */
    struct Scored {
        var candidate: OpenShareMatchCandidate
        var tier: Tier
        /** Agreeing identifier and supporting signals (ISRC, album, explicit flag); orders candidates with equal scores. */
        var support: Int
        var analysis: CandidateAnalysis
        /** Structured per-signal verification evidence for this candidate. */
        var evidence: OpenShareVerificationEvidence
        /** True when a hard verification gate proved this is the wrong recording. */
        var isRejected: Bool
    }

    // MARK: - Scoring

    static func score(_ source: SourceAnalysis, candidate track: OpenShareCatalogTrack, policy: OpenShareMatchingPolicy, externalVerification: OpenShareRecordingVerification? = nil) -> Scored {
        let target = CandidateAnalysis(track, sourceArtistKeys: source.allArtistKeys)
        let bands = Bands(policy)
        var reasons: [String] = []

        // Recording identifier.
        var sameISRC = false
        var differentISRC = false
        if let sourceISRC = source.isrc, let candidateISRC = target.isrc {
            sameISRC = sourceISRC == candidateISRC
            differentISRC = !sameISRC
            if sameISRC { reasons.append("Same ISRC") }
        }

        // Title.
        let titleEqual = source.title.core == target.title.core
        let titleSimilarity = titleEqual ? 1 : OpenShareTrackNormalizer.similarity(source.title.core, target.title.core)

        // Artist.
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

        // Duration: absolute and relative differences; an unknown duration is recorded, never invented.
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
        /** A known duration far beyond the reject tolerance proves a different recording. */
        let durationRejects = durationKnown && (durationDifferenceMs ?? 0) > policy.rejectDurationToleranceMs

        // Album: a supporting signal only.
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

        // Disc number, track number and release year: supporting signals, only when both sides carry them.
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

        // Versions.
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

        // Tier from the rules.
        var tier = Tier.none
        var rejected = false
        let metadataAgrees = titleEqual && primaryMatch
        if sameISRC {
            // An ISRC alone never auto-accepts: the metadata has to agree with it.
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
                // A duration far beyond the reject tolerance proves a different recording.
                if durationRejects, titleEqual, primaryMatch {
                    rejected = true
                    tier = .none
                    reasons.append("Duration differs too far for the same recording")
                }
                // Without a verified duration, high confidence needs album or ISRC corroboration.
                if !durationKnown, tier == .high, !albumMatch {
                    tier = .candidate
                }
                // A clean source given the explicit recording needs review under the default policy.
                if explicitUpgrade, policy.explicitCompatibility == .review, tier == .high {
                    tier = .candidate
                }
            }
        }
        if rejected {
            tier = .none
        }
        // A disc, track-number or release-year mismatch means it may be a different
        // pressing of the recording: never exact, however well the rest agrees.
        if tier == .exact, discSignal == .mismatch || trackNumberSignal == .mismatch || releaseYearSignal == .mismatch {
            tier = .high
        }

        // An external verifier's verdict corroborates the rules above. A proven different
        // recording is rejected outright — it is never offered for review — and a proven
        // same recording orders above equal unverified candidates. It never raises a tier
        // on its own: the matcher's own rules still decide acceptance.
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

        // Composite quality: title, artist and duration, nudged by the supporting signals.
        var quality = 0.5 * titleSimilarity + 0.3 * artistSimilarity + 0.2 * durationScore
        quality += (albumMatch ? 0.02 : 0) + (explicitAgrees ? 0.02 : 0)
        if sameISRC, metadataAgrees, !rejected { quality = 1 }
        quality = max(0, min(1, quality) - (track.isUnofficial ? unofficialPenalty : 0))

        // Structured evidence for this candidate.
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

        // The thresholds may lower the tier the rules allow, never raise it.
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

    /** Scores [tracks] (the first occurrence of each id) and orders them best first. */
    static func rank(_ tracks: [OpenShareCatalogTrack], for source: SourceAnalysis, policy: OpenShareMatchingPolicy, verify: ((OpenShareCatalogTrack) -> OpenShareRecordingVerification?)? = nil) -> [Scored] {
        var seen = Set<String>()
        var scored: [Scored] = []
        scored.reserveCapacity(tracks.count)
        for track in tracks where seen.insert(track.id).inserted {
            scored.append(score(source, candidate: track, policy: policy, externalVerification: verify?(track)))
        }
        return rank(scored)
    }

    /** Best first: tier, then score, then agreeing supporting signals; ties keep their input order. */
    static func rank(_ scored: [Scored]) -> [Scored] {
        scored.enumerated().sorted { lhs, rhs in
            let (a, b) = (lhs.element, rhs.element)
            if a.tier != b.tier { return a.tier > b.tier }
            if a.candidate.score != b.candidate.score { return a.candidate.score > b.candidate.score }
            if a.support != b.support { return a.support > b.support }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    // MARK: - Classification

    /**
     * The match result for [ranked] (best first, unique ids): unmatched when nothing reaches
     * the candidate tier and nothing was rejected; rejected when candidates were found but
     * verification rejected them all as the wrong recording; ambiguous when the top two are
     * within `ambiguityMargin` and are different recordings (different version tags, durations
     * beyond the strong tolerance, core titles or artists), or when the best isn't reliable
     * enough. An exact top candidate is never ambiguous. Only candidates at or above the
     * candidate threshold are kept; rejected candidates are listed separately, never offered
     * for review. The result carries the accepted or best candidate's evidence.
     */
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

    // MARK: - Analysis

    private static let versionLabels: [(OpenShareRecordingVersion, String)] = [
        (.live, "Live version"), (.remix, "Remix"), (.acoustic, "Acoustic version"), (.instrumental, "Instrumental version"),
        (.cover, "Cover version"), (.karaoke, "Karaoke version"), (.spedUp, "Sped-up version"), (.slowed, "Slowed version"),
        (.extended, "Extended version"), (.radioEdit, "Radio edit"), (.demo, "Demo version"),
    ]

    /** The release year in a "YYYY", "YYYY-MM" or "YYYY-MM-DD" date, or nil when it has none. */
    static func releaseYear(from releaseDate: String?) -> Int? {
        guard let releaseDate, releaseDate.count >= 4, let year = Int(releaseDate.prefix(4)) else { return nil }
        return year
    }

    /** Everything derived from the source track, computed once per match rather than per candidate. */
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
        /** Release year from the track's own date, else its album's. */
        let releaseYear: Int?
        /** Keys per credited artist, primary first. */
        let artistKeys: [Set<String>]
        /** Keys of artists featured in the title. */
        let featuredKeys: Set<String>
        /** Keys of every non-primary artist (credited or featured). */
        let secondaryKeys: [Set<String>]
        let allArtistKeys: Set<String>
        /** `allArtistKeys` in a stable order. */
        let sortedArtistKeys: [String]

        init(_ track: OpenShareTrack) {
            hasTitle = !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            title = OpenShareTrackNormalizer.parseTitle(track.title)
            // What the source states, plus what its title says.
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

    /** Everything derived from one catalog track. */
    struct CandidateAnalysis {
        let title: OpenShareTrackNormalizer.ParsedTitle
        let version: OpenShareRecordingVersion
        let explicit: Bool?
        let isrc: String?
        let artistKeys: Set<String>
        let discNumber: Int?
        let trackNumber: Int?
        let releaseYear: Int?

        init(_ track: OpenShareCatalogTrack, sourceArtistKeys: Set<String>) {
            var credits = track.artists.map(Self.cleanUploaderName).filter { !$0.isEmpty }
            var rawTitle = track.title
            // "Artist - Title (Official Video)": the prefix names the artist, not the song.
            if let range = rawTitle.range(of: " - ") ?? rawTitle.range(of: " – ") ?? rawTitle.range(of: " — ") {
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
        }

        /** "Artist - Topic" and "ArtistVEVO" channel names → "Artist". */
        static func cleanUploaderName(_ name: String) -> String {
            var value = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.count > 5, value.lowercased().hasSuffix("topic"),
               let range = value.range(of: #"\s*-\s*topic$"#, options: [.regularExpression, .caseInsensitive]) {
                value.removeSubrange(range)
            }
            if value.count > 4, value.hasSuffix("VEVO") { value.removeLast(4) }
            return value.trimmingCharacters(in: .whitespaces)
        }
    }
}
