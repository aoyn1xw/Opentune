import Foundation

/**
 * Deterministic scoring of OpenTune catalog songs against a source track.
 *
 * Rules, in priority order:
 * 1. Same recording id (ISRC / remembered provider id, supplied by the engine) → exact.
 * 2. Exact normalized core title + primary-artist agreement + equal version tags +
 *    duration within the strong tolerance → exact.
 * 3. The same without a known source duration, within the weak tolerance, or with only
 *    a remaster difference and agreeing duration → high.
 * 4. Everything else plausible is at most potential. Hard caps: a live / remix / acoustic /
 *    instrumental / cover / karaoke / sped-up / slowed / extended / radio-edit / demo
 *    difference, a clean candidate for an explicit source, no artist overlap, a fuzzy
 *    (non-identical) title without album + duration corroboration, or a duration beyond
 *    the weak tolerance.
 * Music-video uploads never reach exact and rank below catalog tracks that otherwise agree.
 */
public enum TrackMatchScorer {

    /** Tags whose difference means a different recording; never auto-accepted. */
    public static let hardVersionTags: RecordingVersion = [
        .live, .remix, .acoustic, .instrumental, .cover, .karaoke, .spedUp, .slowed, .extended, .radioEdit, .demo,
    ]

    /** Score position inside a band is lowered by this for music-video uploads. */
    static let videoPenalty = 0.1

    // MARK: - Scoring

    public static func score(_ track: SourceTrack, candidate song: Song, thresholds: MatchThresholds = .default) -> MatchCandidate {
        let source = SourceAnalysis(track)
        let target = CandidateAnalysis(song, sourceArtistKeys: source.allArtistKeys)
        var reasons: [String] = []

        // Title.
        let titleEqual = source.title.core == target.title.core
        let titleSimilarity = titleEqual ? 1 : TrackNormalizationService.similarity(source.title.core, target.title.core)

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
                for key in source.allArtistKeys {
                    for other in target.artistKeys {
                        best = max(best, TrackNormalizationService.levenshteinRatio(key, other))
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
        let featuredWanted = source.secondaryKeys
        if !featuredWanted.isEmpty, featuredWanted.allSatisfy({ !$0.isDisjoint(with: target.artistKeys) }) {
            reasons.append("Featured artists match")
        }

        // Duration.
        var durationScore = 0.6
        var durationKnown = false
        var durationStrong = false
        var durationWeak = false
        if let sourceMs = track.durationMs, sourceMs > 0, song.durationMs > 0 {
            durationKnown = true
            let diff = abs(sourceMs - song.durationMs)
            durationStrong = diff <= thresholds.durationToleranceMs
            durationWeak = diff <= thresholds.weakDurationToleranceMs
            if durationStrong {
                durationScore = 1
                reasons.append(diff < 500 ? "Same duration" : "Duration within \(Int((Double(diff) / 1000).rounded(.up))) s")
            } else {
                durationScore = durationWeak ? 0.75 : (diff <= 20_000 ? 0.3 : 0)
                reasons.append("Duration differs by \(Int((Double(diff) / 1000).rounded())) s")
            }
        }

        // Album.
        var albumMatch = false
        if let sourceAlbum = track.album, let candidateAlbum = song.albumName {
            let a = TrackNormalizationService.normalizedTitle(sourceAlbum).core
            let b = TrackNormalizationService.normalizedTitle(candidateAlbum).core
            if !a.isEmpty, !b.isEmpty {
                albumMatch = a == b || TrackNormalizationService.similarity(a, b) >= 0.9
                reasons.append(albumMatch ? "Album matches" : "Different album")
            }
        }

        // Versions.
        let sourceHard = source.version.intersection(hardVersionTags)
        let candidateHard = target.version.intersection(hardVersionTags)
        let hardDifference = sourceHard.symmetricDifference(candidateHard)
        for (flag, label) in versionLabels where hardDifference.contains(flag) {
            if candidateHard.contains(flag) {
                reasons.append(flag == .live ? "Live version — source is studio" : "\(label) — source is not")
            } else {
                reasons.append(flag == .live ? "Studio version — source is live" : "Not \(label.lowercased()) — source is")
            }
        }
        let remasterDifference = source.version.contains(.remaster) != target.version.contains(.remaster)
        if remasterDifference {
            reasons.append(target.version.contains(.remaster) ? "Remastered version" : "Source is remastered")
        }
        let explicitDowngrade = source.explicit == true && target.explicit == false
        let explicitUpgrade = source.explicit == false && target.explicit == true
        if explicitDowngrade { reasons.append("Clean version — source is explicit") }
        if explicitUpgrade { reasons.append("Explicit version — source is clean") }
        let explicitAgrees = source.explicit != nil && source.explicit == target.explicit
        if explicitAgrees, source.explicit == true { reasons.append("Explicit, like the source") }
        if song.isVideo { reasons.append("Music video upload") }

        // Composite quality, used for the position inside a band.
        let base = min(1, 0.48 * titleSimilarity + 0.28 * artistSimilarity + 0.18 * durationScore
            + (albumMatch ? 0.03 : 0) + (explicitAgrees ? 0.03 : 0))
        let quality = max(0, min(1, base - (song.isVideo ? videoPenalty : 0)))

        // Tier from the rules.
        enum Tier { case exact, high, potential, none }
        var tier = Tier.none
        if titleSimilarity >= 0.6, base >= 0.55 {
            tier = .potential
            let versionsAgree = hardDifference.isEmpty && !explicitDowngrade
            if titleEqual, primaryMatch, versionsAgree {
                if durationKnown, durationStrong, !remasterDifference, !explicitUpgrade, !song.isVideo {
                    tier = .exact
                } else if durationKnown ? (durationStrong || (durationWeak && !remasterDifference)) : !remasterDifference {
                    tier = .high
                }
            } else if !titleEqual, titleSimilarity >= 0.9, primaryMatch, versionsAgree, durationKnown, durationStrong,
                      albumMatch, !remasterDifference {
                tier = .high
            }
        }

        let score: Double
        switch tier {
        case .exact: score = band(thresholds.exact, 1, quality)
        case .high: score = band(thresholds.high, thresholds.exact, quality)
        case .potential: score = band(thresholds.potential, thresholds.high, quality)
        case .none: score = band(0, thresholds.potential, quality * 0.9)
        }
        return MatchCandidate(song: song, score: score, reasons: reasons, version: target.version)
    }

    /** A candidate known to be the same recording (ISRC or a remembered provider id). */
    public static func recordingMatch(_ song: Song, reason: String) -> MatchCandidate {
        let analysis = CandidateAnalysis(song, sourceArtistKeys: [])
        return MatchCandidate(song: song, score: 1, reasons: [reason], version: analysis.version)
    }

    // MARK: - Classification

    /**
     * Classifies the best of [candidates]: unsupported for a track without a title,
     * unavailable when nothing reaches `potential` (best is nil), ambiguous when the
     * top two are both at least `potential`, within `ambiguityMargin`, and are different
     * recordings (different version tags, durations beyond the strong tolerance, core
     * titles or artists). An exact top candidate is never ambiguous.
     */
    public static func classify(
        _ track: SourceTrack, candidates: [MatchCandidate], thresholds: MatchThresholds = .default
    ) -> (MatchClassification, best: MatchCandidate?) {
        guard !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (.unsupported, nil) }
        let ranked = rank(candidates)
        guard let top = ranked.first, top.score >= thresholds.potential else { return (.unavailable, nil) }
        if top.score >= thresholds.exact { return (.exact, top) }
        if let second = ranked.dropFirst().first(where: { $0.song.videoId != top.song.videoId }),
           second.score >= thresholds.potential,
           top.score - second.score <= thresholds.ambiguityMargin,
           differentRecordings(top, second, thresholds: thresholds) {
            return (.ambiguous, top)
        }
        return (top.score >= thresholds.high ? .high : .potential, top)
    }

    /** Best first; equal scores keep their input order. */
    public static func rank(_ candidates: [MatchCandidate]) -> [MatchCandidate] {
        candidates.enumerated().sorted { lhs, rhs in
            lhs.element.score != rhs.element.score ? lhs.element.score > rhs.element.score : lhs.offset < rhs.offset
        }.map(\.element)
    }

    static func differentRecordings(_ a: MatchCandidate, _ b: MatchCandidate, thresholds: MatchThresholds) -> Bool {
        if a.version.intersection(hardVersionTags) != b.version.intersection(hardVersionTags) { return true }
        if a.song.durationMs > 0, b.song.durationMs > 0,
           abs(a.song.durationMs - b.song.durationMs) > thresholds.durationToleranceMs {
            return true
        }
        let left = CandidateAnalysis(a.song, sourceArtistKeys: [])
        let right = CandidateAnalysis(b.song, sourceArtistKeys: [])
        if left.title.core != right.title.core { return true }
        if !left.artistKeys.isEmpty, !right.artistKeys.isEmpty, left.artistKeys.isDisjoint(with: right.artistKeys) {
            return true
        }
        return false
    }

    // MARK: - Analysis

    private static func band(_ low: Double, _ high: Double, _ quality: Double) -> Double {
        let top = high >= 1 ? 1 : high - 0.001
        return low + (top - low) * max(0, min(1, quality))
    }

    private static let versionLabels: [(RecordingVersion, String)] = [
        (.live, "Live version"), (.remix, "Remix"), (.acoustic, "Acoustic version"), (.instrumental, "Instrumental"),
        (.cover, "Cover"), (.karaoke, "Karaoke version"), (.spedUp, "Sped-up version"), (.slowed, "Slowed version"),
        (.extended, "Extended version"), (.radioEdit, "Radio edit"), (.demo, "Demo"),
    ]

    struct SourceAnalysis {
        let title: TrackNormalizationService.ParsedTitle
        let version: RecordingVersion
        let explicit: Bool?
        /** Keys per credited artist, primary first. */
        let artistKeys: [Set<String>]
        /** Keys of artists featured in the title. */
        let featuredKeys: Set<String>
        /** Keys of every non-primary artist (credited or featured). */
        let secondaryKeys: [Set<String>]
        let allArtistKeys: Set<String>

        init(_ track: SourceTrack) {
            title = TrackNormalizationService.parseTitle(track.title)
            var version = title.version
            if track.isExplicit == true { version.insert(.explicit) }
            self.version = version
            explicit = track.isExplicit ?? (title.version.contains(.explicit) ? true : title.version.contains(.clean) ? false : nil)
            let credits = track.artists.flatMap { credit -> [String] in
                let parts = TrackNormalizationService.splitArtists(credit)
                return parts.count > 1 ? [credit] + parts : [credit]
            }
            var perArtist: [Set<String>] = []
            if let first = track.artists.first {
                perArtist.append(TrackNormalizationService.normalizedArtistSet([first]))
                for credit in track.artists.dropFirst() {
                    let keys = TrackNormalizationService.normalizedArtistSet([credit])
                    if !keys.isEmpty { perArtist.append(keys) }
                }
            }
            artistKeys = perArtist.filter { !$0.isEmpty }
            let featured = title.featured.map { TrackNormalizationService.normalizedArtistSet([$0]) }.filter { !$0.isEmpty }
            featuredKeys = featured.reduce(into: Set<String>()) { $0.formUnion($1) }
            secondaryKeys = Array(artistKeys.dropFirst()) + featured
            allArtistKeys = TrackNormalizationService.normalizedArtistSet(credits).union(featuredKeys)
        }
    }

    struct CandidateAnalysis {
        let title: TrackNormalizationService.ParsedTitle
        let version: RecordingVersion
        let explicit: Bool?
        let artistKeys: Set<String>

        init(_ song: Song, sourceArtistKeys: Set<String>) {
            let artist = Self.cleanUploaderName(song.artist)
            var credits = artist.isEmpty ? [] : [artist]
            var rawTitle = song.title
            // "Artist - Title (Official Video)": the prefix names the artist, not the song.
            if let range = rawTitle.range(of: " - ") ?? rawTitle.range(of: " – ") ?? rawTitle.range(of: " — ") {
                let prefix = String(rawTitle[..<range.lowerBound])
                let rest = String(rawTitle[range.upperBound...])
                let prefixKeys = TrackNormalizationService.normalizedArtistSet([prefix])
                let knownKeys = TrackNormalizationService.normalizedArtistSet(credits).union(sourceArtistKeys)
                if !rest.trimmingCharacters(in: .whitespaces).isEmpty, !prefixKeys.isDisjoint(with: knownKeys) {
                    rawTitle = rest
                    credits.append(prefix)
                }
            }
            title = TrackNormalizationService.parseTitle(rawTitle)
            var version = title.version
            if song.isExplicit == true { version.insert(.explicit) }
            self.version = version
            if title.version.contains(.clean) {
                explicit = false
            } else {
                explicit = song.isExplicit ?? (title.version.contains(.explicit) ? true : nil)
            }
            artistKeys = TrackNormalizationService.normalizedArtistSet(credits + title.featured)
        }

        /** "Artist - Topic" and "ArtistVEVO" channel names → "Artist". */
        static func cleanUploaderName(_ name: String) -> String {
            var value = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = value.range(of: #"\s*-\s*topic$"#, options: [.regularExpression, .caseInsensitive]) {
                value.removeSubrange(range)
            }
            if value.count > 4, value.hasSuffix("VEVO") { value.removeLast(4) }
            return value.trimmingCharacters(in: .whitespaces)
        }
    }
}
