import Foundation

/**
 * The dedicated home for track verification: one source track against destination
 * catalog tracks, decided by the same deterministic rules the matching engine uses
 * (`OpenShareMatchScorer`), with structured `OpenShareVerificationEvidence` on every
 * candidate. `OpenShareMatchingEngine` uses the scorer directly for its incremental,
 * multi-search matching; this type is the one-shot entry point for verifying a track
 * (or a batch of candidates) without searching.
 *
 * Verification never invents metadata: a signal both sides don't carry is `.unknown`,
 * never an agreement, and a duration that was never verified caps the tier below
 * auto-accept unless the album or the ISRC corroborates the match.
 */
package struct OpenShareTrackVerificationEngine: Sendable {
    /** The policy every verification is decided with. */
    package let policy: OpenShareMatchingPolicy

    package init(policy: OpenShareMatchingPolicy = .default) {
        self.policy = policy
    }

    /**
     * Verifies one catalog track against [source]: the scored candidate, with its
     * evidence and reasons. The candidate is scored as given; a source without a
     * title still scores (use the batch form for the `.unsupported` outcome).
     */
    package func verify(_ source: OpenShareTrack, candidate: OpenShareCatalogTrack) -> OpenShareMatchCandidate {
        let analysis = OpenShareMatchScorer.SourceAnalysis(source)
        return OpenShareMatchScorer.score(analysis, candidate: candidate, policy: policy).candidate
    }

    /**
     * Verifies a batch of catalog tracks against [source]: ranked best first and
     * classified, with candidates verification rejected as the wrong recording listed
     * separately in `result.rejected`. A source without a title is `.unsupported`
     * and no candidate is scored.
     */
    package func verify(_ source: OpenShareTrack, candidates: [OpenShareCatalogTrack]) -> OpenShareMatchResult {
        let analysis = OpenShareMatchScorer.SourceAnalysis(source)
        guard analysis.hasTitle else { return OpenShareMatchResult(classification: .unsupported) }
        return OpenShareMatchScorer.result(OpenShareMatchScorer.rank(candidates, for: analysis, policy: policy), policy: policy)
    }
}
