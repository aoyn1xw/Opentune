import Foundation

/**
 * Score bands and tolerances used by `TrackMatchScorer`.
 *
 * These are internal heuristics tuned against the scenario table in
 * `MatchingScenarioTests`, not probabilities, and must never be shown to the
 * user as a percentage. A candidate's score lands in a band chosen by
 * deterministic rules (title, artist, version tags, duration); its position
 * inside the band only orders candidates.
 *
 * - `exact`…1.0: same recording id (ISRC / remembered provider id), or exact
 *   normalized title + primary artist + equal version tags + duration within
 *   `durationToleranceMs`.
 * - `high`..<`exact`: strong agreement, auto-accepted (e.g. no source duration,
 *   or within `weakDurationToleranceMs`, or a remaster difference with agreeing duration).
 * - `potential`..<`high`: plausible, needs review (version mismatch, different
 *   artist, fuzzy title, duration beyond the weak tolerance…).
 * - below `potential`: not suitable; when nothing reaches it the track is unavailable.
 */
public struct MatchThresholds: Sendable, Hashable {
    public var exact: Double
    public var high: Double
    public var potential: Double
    /** Top two candidates closer than this (and differing in recording) make a match ambiguous. */
    public var ambiguityMargin: Double
    /** Strong duration agreement: needed for `exact`. */
    public var durationToleranceMs: Int64
    /** Weak duration agreement: still `high`; beyond it the candidate is capped at `potential`. */
    public var weakDurationToleranceMs: Int64

    public init(
        exact: Double = 0.97, high: Double = 0.85, potential: Double = 0.60, ambiguityMargin: Double = 0.05,
        durationToleranceMs: Int64 = 3_000, weakDurationToleranceMs: Int64 = 8_000
    ) {
        self.exact = exact
        self.high = high
        self.potential = potential
        self.ambiguityMargin = ambiguityMargin
        self.durationToleranceMs = durationToleranceMs
        self.weakDurationToleranceMs = max(durationToleranceMs, weakDurationToleranceMs)
    }

    public static let `default` = MatchThresholds()
}
