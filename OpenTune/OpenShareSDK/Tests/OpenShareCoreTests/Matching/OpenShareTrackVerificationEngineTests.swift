import Foundation
import XCTest
@testable import OpenShareCore

/** The dedicated verification type: one-shot verification with structured evidence. */
final class OpenShareTrackVerificationEngineTests: XCTestCase {
    private let engine = OpenShareTrackVerificationEngine()
    private let blinding = mtTrack("Blinding Lights", ["The Weeknd"], album: "After Hours", ms: 200_040)
    private let studio = mtCatalog("a", "Blinding Lights", ["The Weeknd"], 200_000, album: "After Hours")

    func testVerifySingleCandidateCarriesEvidence() throws {
        let candidate = engine.verify(blinding, candidate: studio)
        XCTAssertEqual(candidate.id, "a")
        XCTAssertGreaterThanOrEqual(candidate.score, OpenShareMatchingPolicy.default.exactThreshold)
        let evidence = try XCTUnwrap(candidate.evidence)
        XCTAssertEqual(evidence.title, .match)
        XCTAssertEqual(evidence.artist, .match)
        XCTAssertEqual(evidence.album, .match)
        XCTAssertEqual(evidence.duration, .match)
        XCTAssertEqual(evidence.durationVerified, true)
    }

    func testVerifyBatchClassifiesAndRejects() {
        let farOff = mtCatalog("f", "Blinding Lights", ["The Weeknd"], 260_000)
        let result = engine.verify(blinding, candidates: [farOff, studio])
        XCTAssertEqual(result.classification, .exact)
        XCTAssertEqual(result.accepted?.id, "a")
        XCTAssertEqual(result.rejected.map(\.id), ["f"])
        let rejectedOnly = engine.verify(blinding, candidates: [farOff])
        XCTAssertEqual(rejectedOnly.classification, .rejected)
        XCTAssertNil(rejectedOnly.accepted)
        XCTAssertTrue(rejectedOnly.candidates.isEmpty)
        XCTAssertEqual(rejectedOnly.rejected.map(\.id), ["f"])
        XCTAssertEqual(rejectedOnly.evidence?.duration, .mismatch)
    }

    func testVerifyBatchWithoutTitleIsUnsupported() {
        let result = engine.verify(mtTrack("", ["X"]), candidates: [studio])
        XCTAssertEqual(result.classification, .unsupported)
        XCTAssertNil(result.accepted)
        XCTAssertTrue(result.candidates.isEmpty)
        XCTAssertTrue(result.rejected.isEmpty)
    }

    func testVerifyBatchWithoutCandidatesIsUnmatched() {
        let result = engine.verify(blinding, candidates: [])
        XCTAssertEqual(result.classification, .unmatched)
        XCTAssertNil(result.accepted)
        XCTAssertNil(result.evidence)
    }

    func testVerifyHonoursPolicy() {
        let cleanTrack = mtTrack("HUMBLE.", ["Kendrick Lamar"], ms: 177_000, explicit: false)
        let explicitCut = mtCatalog("e", "HUMBLE.", ["Kendrick Lamar"], 177_000, explicit: true)
        XCTAssertEqual(engine.verify(cleanTrack, candidates: [explicitCut]).classification, .ambiguous)
        let rejecting = OpenShareTrackVerificationEngine(policy: OpenShareMatchingPolicy(explicitCompatibility: .reject))
        XCTAssertEqual(rejecting.verify(cleanTrack, candidates: [explicitCut]).classification, .rejected)
        let accepting = OpenShareTrackVerificationEngine(policy: OpenShareMatchingPolicy(explicitCompatibility: .accept))
        XCTAssertEqual(accepting.verify(cleanTrack, candidates: [explicitCut]).classification, .highConfidence)
    }
}
