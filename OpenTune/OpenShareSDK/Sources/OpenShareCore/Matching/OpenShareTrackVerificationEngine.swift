import Foundation

package struct OpenShareTrackVerificationEngine: Sendable {
    package let policy: OpenShareMatchingPolicy

    package init(policy: OpenShareMatchingPolicy = .default) {
        self.policy = policy
    }

    package func verify(_ source: OpenShareTrack, candidate: OpenShareCatalogTrack) -> OpenShareMatchCandidate {
        let analysis = OpenShareMatchScorer.SourceAnalysis(source)
        return OpenShareMatchScorer.score(analysis, candidate: candidate, policy: policy).candidate
    }

    package func verify(_ source: OpenShareTrack, candidates: [OpenShareCatalogTrack]) -> OpenShareMatchResult {
        let analysis = OpenShareMatchScorer.SourceAnalysis(source)
        guard analysis.hasTitle else { return OpenShareMatchResult(classification: .unsupported) }
        return OpenShareMatchScorer.result(OpenShareMatchScorer.rank(candidates, for: analysis, policy: policy), policy: policy)
    }
}
