import Foundation
import XCTest
@testable import OpenShareCore

/** Classification rules, exercised through the engine with a catalog that answers every query the same way. */
final class OpenShareMatchScoringTests: XCTestCase {
    private let policy = OpenShareMatchingPolicy.default
    private let blinding = mtTrack("Blinding Lights", ["The Weeknd"], album: "After Hours", ms: 200_040)
    private let studio = mtCatalog("a", "Blinding Lights", ["The Weeknd"], 200_000, album: "After Hours")

    private func classification(
        _ track: OpenShareTrack, _ tracks: [OpenShareCatalogTrack], policy: OpenShareMatchingPolicy = .default
    ) async throws -> OpenShareMatchClassification {
        try await mtMatch(track, tracks, policy: policy).classification
    }

    // MARK: - Exact and high confidence

    func testSameISRCIsExact() async throws {
        let track = mtTrack("Blinding Lights", ["The Weeknd"], isrc: "us-ug1-19-04206")
        let result = try await mtMatch(track, [mtCatalog("x", "Blinding Lights - 2019 Single Mix", ["Weeknd"], 201_000, isrc: "USUG11904206")])
        XCTAssertEqual(result.classification, .exact)
        XCTAssertEqual(result.accepted?.id, "x")
        XCTAssertEqual(result.accepted?.score, 1)
        XCTAssertEqual(result.accepted?.reasons.first, "Same ISRC")
        XCTAssertEqual(result.candidates.map(\.id), ["x"])
    }

    func testSameISRCBeatsALookalike() async throws {
        let track = mtTrack("Hello", ["Adele"], ms: 295_000, isrc: "GBBKS1500214")
        let result = try await mtMatch(track, [
            mtCatalog("other", "Hello", ["Adele"], 295_000), mtCatalog("same", "Hello", ["Adele"], 295_000, isrc: "GB-BKS-15-00214"),
        ])
        XCTAssertEqual(result.classification, .exact)
        XCTAssertEqual(result.accepted?.id, "same")
    }

    func testDifferentISRCIsNeverExact() async throws {
        let track = mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040, isrc: "USUG11904206")
        let candidate = mtCatalog("a", "Blinding Lights", ["The Weeknd"], 200_000, isrc: "USUG12000001")
        let result = try await mtMatch(track, [candidate])
        XCTAssertEqual(result.classification, .highConfidence)
        XCTAssertEqual(result.accepted?.id, "a")
        XCTAssertTrue(result.candidates[0].reasons.contains("Different ISRC"), "\(result.candidates[0].reasons)")
        XCTAssertLessThan(result.candidates[0].score, policy.exactThreshold)
        let strict = try await mtMatch(track, [candidate], policy: .strict)
        XCTAssertNil(strict.accepted)
    }

    func testExactTitleArtistDuration() async throws {
        let result = try await mtMatch(blinding, [studio])
        XCTAssertEqual(result.classification, .exact)
        XCTAssertEqual(result.accepted?.id, "a")
        let candidate = try XCTUnwrap(result.candidates.first)
        XCTAssertGreaterThanOrEqual(candidate.score, policy.exactThreshold)
        XCTAssertLessThanOrEqual(candidate.score, 1)
        XCTAssertTrue(candidate.reasons.contains("Title and artist match"))
        XCTAssertTrue(candidate.reasons.contains("Album matches"))
        XCTAssertTrue(candidate.reasons.contains("Same duration"))
    }

    func testDurationToleranceEdges() async throws {
        let song = mtCatalog("a", "Blinding Lights", ["The Weeknd"], 200_000)
        func cls(_ ms: Int64) async throws -> OpenShareMatchClassification {
            try await classification(mtTrack("Blinding Lights", ["The Weeknd"], ms: ms), [song])
        }
        let exactHigh = try await cls(203_000)
        let exactLow = try await cls(197_000)
        let justOver = try await cls(203_001)
        let weakEdge = try await cls(208_000)
        let beyondWeak = try await cls(208_001)
        let farOff = try await cls(260_000)
        XCTAssertEqual(exactHigh, .exact)
        XCTAssertEqual(exactLow, .exact)
        XCTAssertEqual(justOver, .highConfidence)
        XCTAssertEqual(weakEdge, .highConfidence)
        XCTAssertEqual(beyondWeak, .ambiguous)
        XCTAssertEqual(farOff, .ambiguous)
        let reasons = try await mtMatch(mtTrack("Blinding Lights", ["The Weeknd"], ms: 201_500), [song]).candidates[0].reasons
        XCTAssertTrue(reasons.contains("Duration within 2 s"), "\(reasons)")
    }

    func testNoSourceDurationIsHighConfidenceNotExact() async throws {
        let result = try await mtMatch(mtTrack("Blinding Lights", ["The Weeknd"]), [studio])
        XCTAssertEqual(result.classification, .highConfidence)
        XCTAssertEqual(result.accepted?.id, "a")
        XCTAssertEqual(result.candidates.map(\.id), ["a"])
    }

    func testFuzzyTitle() async throws {
        // A typo alone needs review…
        let typo = try await mtMatch(mtTrack("Blindng Lights", ["The Weeknd"], ms: 200_040), [studio])
        XCTAssertEqual(typo.classification, .ambiguous)
        XCTAssertNil(typo.accepted)
        XCTAssertTrue(typo.candidates[0].reasons.contains("Similar title"), "\(typo.candidates[0].reasons)")
        // …album and duration corroboration make it high confidence, never exact.
        let corroborated = try await mtMatch(mtTrack("Blindng Lights", ["The Weeknd"], album: "After Hours", ms: 200_040), [studio])
        XCTAssertEqual(corroborated.classification, .highConfidence)
        XCTAssertEqual(corroborated.accepted?.id, "a")
        // A misspelt artist is never auto-accepted.
        let artistTypo = try await mtMatch(mtTrack("Blinding Lights", ["The Weekend"], ms: 200_040), [studio])
        XCTAssertNil(artistTypo.accepted)
        XCTAssertEqual(artistTypo.classification, .ambiguous)
    }

    func testWrongArtistIsNotAccepted() async throws {
        let cover = mtCatalog("c", "Blinding Lights", ["Kina Grannis"], 201_000)
        let result = try await mtMatch(blinding, [cover])
        XCTAssertEqual(result.classification, .ambiguous)
        XCTAssertNil(result.accepted)
        XCTAssertTrue(result.candidates[0].reasons.contains("Different artist"), "\(result.candidates[0].reasons)")
        XCTAssertLessThan(result.candidates[0].score, policy.highConfidenceThreshold)
        // The real one beats the cover.
        let both = try await mtMatch(blinding, [cover, studio])
        XCTAssertEqual(both.classification, .exact)
        XCTAssertEqual(both.accepted?.id, "a")
        XCTAssertEqual(both.candidates.map(\.id), ["a", "c"])
    }

    func testSourceWithoutArtistIsNotAccepted() async throws {
        let result = try await mtMatch(mtTrack("Blinding Lights", [], ms: 200_040), [studio])
        XCTAssertEqual(result.classification, .ambiguous)
        XCTAssertNil(result.accepted)
        XCTAssertTrue(result.candidates[0].reasons.contains("Source has no artist"))
    }

    // MARK: - Versions

    func testVersionDistinctionsAreNeverSwapped() async throws {
        let tags: [(String, String)] = [
            ("Remix", "Remix differs"), ("Live", "Live version differs"), ("Acoustic", "Acoustic version differs"),
            ("Instrumental", "Instrumental version differs"), ("Cover", "Cover version differs"),
            ("Radio Edit", "Radio edit differs"), ("Karaoke Version", "Karaoke version differs"),
            ("Sped Up", "Sped-up version differs"), ("Slowed + Reverb", "Slowed version differs"),
            ("Extended Mix", "Extended version differs"), ("Demo", "Demo version differs"),
            ("Live at Wembley", "Live version differs"), ("Kygo Remix", "Remix differs"),
        ]
        for (tag, reason) in tags {
            // A studio source never takes the tagged recording…
            let tagged = mtCatalog("v", "Blinding Lights (\(tag))", ["The Weeknd"], 200_000, album: "After Hours")
            let result = try await mtMatch(blinding, [tagged])
            XCTAssertEqual(result.classification, .ambiguous, tag)
            XCTAssertNil(result.accepted, tag)
            XCTAssertLessThan(result.candidates[0].score, policy.highConfidenceThreshold, tag)
            XCTAssertTrue(result.candidates[0].reasons.contains(reason), "\(tag): \(result.candidates[0].reasons)")
            // …and a tagged source never takes the studio recording.
            let source = mtTrack("Blinding Lights (\(tag))", ["The Weeknd"], ms: 200_040)
            let reverse = try await mtMatch(source, [studio])
            XCTAssertEqual(reverse.classification, .ambiguous, tag)
            XCTAssertNil(reverse.accepted, tag)
            XCTAssertTrue(reverse.candidates[0].reasons.contains(reason), "\(tag): \(reverse.candidates[0].reasons)")
            // The right version is found next to the wrong one.
            let pick = try await mtMatch(source, [studio, tagged])
            XCTAssertEqual(pick.classification, .exact, tag)
            XCTAssertEqual(pick.accepted?.id, "v", tag)
        }
    }

    func testSameVersionOnBothSidesIsExact() async throws {
        let track = mtTrack("Blinding Lights (Live)", ["The Weeknd"], ms: 240_000)
        let result = try await mtMatch(track, [mtCatalog("l", "Blinding Lights - Live", ["The Weeknd"], 240_000)])
        XCTAssertEqual(result.classification, .exact)
    }

    func testSourceStatedVersionIsUsed() async throws {
        // The source says "live" in its metadata, not in its title.
        let track = mtTrack("Blinding Lights", ["The Weeknd"], ms: 240_000, version: .live)
        let studioCut = mtCatalog("s", "Blinding Lights", ["The Weeknd"], 240_000)
        let liveCut = mtCatalog("l", "Blinding Lights (Live)", ["The Weeknd"], 240_000)
        let wrong = try await mtMatch(track, [studioCut])
        XCTAssertEqual(wrong.classification, .ambiguous)
        XCTAssertNil(wrong.accepted)
        XCTAssertTrue(wrong.candidates[0].reasons.contains("Live version differs"))
        let right = try await mtMatch(track, [studioCut, liveCut])
        XCTAssertEqual(right.classification, .exact)
        XCTAssertEqual(right.accepted?.id, "l")
        // Stated flags are unioned with the title's.
        let both = mtTrack("Blinding Lights (Acoustic)", ["The Weeknd"], ms: 240_000, version: .live)
        let acousticOnly = try await mtMatch(both, [mtCatalog("a", "Blinding Lights (Acoustic)", ["The Weeknd"], 240_000)])
        XCTAssertNil(acousticOnly.accepted)
    }

    func testExplicitVersusClean() async throws {
        let explicitTrack = mtTrack("HUMBLE.", ["Kendrick Lamar"], ms: 177_000, explicit: true)
        let taggedClean = try await mtMatch(explicitTrack, [mtCatalog("c", "HUMBLE. (Clean)", ["Kendrick Lamar"], 177_000)])
        XCTAssertEqual(taggedClean.classification, .ambiguous)
        XCTAssertNil(taggedClean.accepted)
        XCTAssertTrue(taggedClean.candidates[0].reasons.contains("Clean version differs"), "\(taggedClean.candidates[0].reasons)")
        let flaggedClean = try await classification(explicitTrack, [mtCatalog("c", "HUMBLE.", ["Kendrick Lamar"], 177_000, explicit: false)])
        XCTAssertEqual(flaggedClean, .ambiguous)
        let explicitCut = mtCatalog("e", "HUMBLE.", ["Kendrick Lamar"], 177_000, explicit: true)
        let unbadged = mtCatalog("n", "HUMBLE.", ["Kendrick Lamar"], 177_000)
        let same = try await classification(explicitTrack, [explicitCut])
        XCTAssertEqual(same, .exact)
        // No badge on the catalog side says nothing either way.
        let unknown = try await classification(explicitTrack, [unbadged])
        XCTAssertEqual(unknown, .exact)
        // The explicit catalog track ranks above an unbadged one.
        let ranked = try await mtMatch(explicitTrack, [unbadged, explicitCut])
        XCTAssertEqual(ranked.accepted?.id, "e")
        // A clean source given the explicit recording: accepted by default, but never exact.
        let cleanTrack = mtTrack("HUMBLE.", ["Kendrick Lamar"], ms: 177_000, explicit: false)
        let upgrade = try await mtMatch(cleanTrack, [explicitCut])
        XCTAssertEqual(upgrade.classification, .highConfidence)
        XCTAssertTrue(upgrade.candidates[0].reasons.contains("Explicit version differs"))
        let strict = try await mtMatch(cleanTrack, [explicitCut], policy: .strict)
        XCTAssertNil(strict.accepted)
    }

    func testRemasterRule() async throws {
        let remastered = mtTrack("Don't Stop Me Now - Remastered 2011", ["Queen"], ms: 209_000)
        let plain = mtCatalog("q", "Don't Stop Me Now", ["Queen"], 209_000)
        // Only a remaster difference, duration agrees: high confidence, never exact.
        let different = try await mtMatch(remastered, [plain])
        XCTAssertEqual(different.classification, .highConfidence)
        XCTAssertEqual(different.accepted?.id, "q")
        XCTAssertTrue(different.candidates[0].reasons.contains("Remaster differs"), "\(different.candidates[0].reasons)")
        let same = try await classification(remastered, [mtCatalog("q", "Don't Stop Me Now (Remastered 2011)", ["Queen"], 209_000)])
        XCTAssertEqual(same, .exact)
        // Without duration agreement a remaster difference needs review.
        let weak = try await classification(remastered, [mtCatalog("q", "Don't Stop Me Now", ["Queen"], 215_000)])
        XCTAssertEqual(weak, .ambiguous)
        let unknown = try await classification(mtTrack("Don't Stop Me Now - Remastered 2011", ["Queen"]), [plain])
        XCTAssertEqual(unknown, .ambiguous)
        // And the other way round.
        let reverse = try await classification(mtTrack("Don't Stop Me Now", ["Queen"], ms: 209_000), [mtCatalog("r", "Don't Stop Me Now - 2011 Remaster", ["Queen"], 209_500)])
        XCTAssertEqual(reverse, .highConfidence)
    }

    func testUnofficialCandidateIsNeverExact() async throws {
        let upload = mtCatalog("v", "Blinding Lights", ["The Weeknd"], 200_000, album: "After Hours", unofficial: true)
        let result = try await mtMatch(blinding, [upload])
        XCTAssertEqual(result.classification, .highConfidence)
        XCTAssertLessThan(result.candidates[0].score, policy.exactThreshold)
        XCTAssertTrue(result.candidates[0].reasons.contains("Unofficial upload"))
        // Even with the same ISRC.
        let isrcTrack = mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040, isrc: "USUG11904206")
        let isrcUpload = mtCatalog("v", "Blinding Lights", ["The Weeknd"], 200_000, isrc: "USUG11904206", unofficial: true)
        let withISRC = try await classification(isrcTrack, [isrcUpload])
        XCTAssertEqual(withISRC, .highConfidence)
        // The catalog track wins over the upload.
        let both = try await mtMatch(blinding, [upload, studio])
        XCTAssertEqual(both.classification, .exact)
        XCTAssertEqual(both.accepted?.id, "a")
        // An upload titled "Artist - Title (Official Video)" still reads as the song.
        let video = mtCatalog("v", "The Killers - Mr. Brightside (Official Music Video)", ["The Killers"], 223_000, unofficial: true)
        let killers = try await classification(mtTrack("Mr. Brightside", ["The Killers"], ms: 222_000), [video])
        XCTAssertEqual(killers, .highConfidence)
    }

    // MARK: - Ambiguity, unmatched, unsupported

    func testAmbiguityBetweenNearEqualDifferentRecordings() async throws {
        let track = mtTrack("Hello", ["Adele"])
        let result = try await mtMatch(track, [mtCatalog("h1", "Hello", ["Adele"], 295_000), mtCatalog("h2", "Hello", ["Adele"], 366_000)])
        XCTAssertEqual(result.classification, .ambiguous)
        XCTAssertNil(result.accepted)
        XCTAssertEqual(result.candidates.map(\.id), ["h1", "h2"])
        XCTAssertTrue(result.candidates.allSatisfy { !$0.reasons.isEmpty })
        // The same recording twice (album and single) is not ambiguous.
        let twice = try await mtMatch(track, [mtCatalog("h1", "Hello", ["Adele"], 295_000), mtCatalog("h2", "Hello", ["Adele"], 296_000)])
        XCTAssertEqual(twice.classification, .highConfidence)
        XCTAssertEqual(twice.accepted?.id, "h1")
        // A known duration settles it.
        let timed = try await mtMatch(mtTrack("Hello", ["Adele"], ms: 295_000), [mtCatalog("h2", "Hello", ["Adele"], 366_000), mtCatalog("h1", "Hello", ["Adele"], 295_000)])
        XCTAssertEqual(timed.classification, .exact)
        XCTAssertEqual(timed.accepted?.id, "h1")
        // A wider margin makes more pairs ambiguous; a zero margin only exact ties.
        let near = [mtCatalog("h1", "Hello", ["Adele"], 299_500), mtCatalog("h2", "Hello", ["Adele"], 280_000)]
        let weakTrack = mtTrack("Hello", ["Adele"], ms: 295_000)
        let narrow = try await classification(weakTrack, near, policy: OpenShareMatchingPolicy(ambiguityMargin: 0))
        XCTAssertEqual(narrow, .highConfidence)
        let wide = try await classification(weakTrack, near, policy: OpenShareMatchingPolicy(ambiguityMargin: 0.3))
        XCTAssertEqual(wide, .ambiguous)
    }

    func testUnmatched() async throws {
        let none = try await mtMatch(blinding, [])
        XCTAssertEqual(none.classification, .unmatched)
        XCTAssertNil(none.accepted)
        XCTAssertTrue(none.candidates.isEmpty)
        let unrelated = try await mtMatch(blinding, [mtCatalog("z", "Completely Different Song", ["Someone Else"], 300_000)])
        XCTAssertEqual(unrelated.classification, .unmatched)
        XCTAssertTrue(unrelated.candidates.isEmpty)
    }

    func testUnsupportedForEmptyTitle() async throws {
        let catalog = MTFakeCatalog(always: [studio])
        let engine = OpenShareMatchingEngine(catalog: catalog)
        for title in ["", "   ", "\n\t"] {
            let result = try await engine.match(mtTrack(title, ["Somebody"]))
            XCTAssertEqual(result.classification, .unsupported)
            XCTAssertNil(result.accepted)
            XCTAssertTrue(result.candidates.isEmpty)
        }
        let searches = await catalog.searchCount
        XCTAssertEqual(searches, 0)
    }

    func testEngineNeverProducesUnavailable() async throws {
        let inputs: [(OpenShareTrack, [OpenShareCatalogTrack])] = [
            (blinding, []), (blinding, [studio]), (mtTrack("", ["X"]), [studio]),
            (blinding, [mtCatalog("l", "Blinding Lights (Live)", ["The Weeknd"], 200_000)]),
        ]
        for (track, tracks) in inputs {
            let cls = try await classification(track, tracks)
            XCTAssertNotEqual(cls, .unavailable)
        }
    }

    // MARK: - Policy

    func testStrictPolicyLeavesHighConfidenceForReview() async throws {
        let track = mtTrack("Blinding Lights", ["The Weeknd"])
        let relaxed = try await mtMatch(track, [studio])
        XCTAssertEqual(relaxed.accepted?.id, "a")
        let strict = try await mtMatch(track, [studio], policy: .strict)
        XCTAssertEqual(strict.classification, .highConfidence)
        XCTAssertNil(strict.accepted)
        XCTAssertEqual(strict.candidates.map(\.id), ["a"])
        // Exact matches are accepted under every policy.
        let exact = try await mtMatch(blinding, [studio], policy: .strict)
        XCTAssertEqual(exact.classification, .exact)
        XCTAssertEqual(exact.accepted?.id, "a")
    }

    func testCustomThresholdsChangeOutcomes() async throws {
        // A tighter duration tolerance: 2 s off is no longer exact.
        let twoSecondsOff = mtTrack("Blinding Lights", ["The Weeknd"], ms: 202_000)
        let normal = try await classification(twoSecondsOff, [studio])
        XCTAssertEqual(normal, .exact)
        let tight = try await classification(twoSecondsOff, [studio], policy: OpenShareMatchingPolicy(durationToleranceMs: 1_000))
        XCTAssertEqual(tight, .highConfidence)
        // A looser weak tolerance: 10 s off becomes acceptable.
        let tenSecondsOff = mtTrack("Blinding Lights", ["The Weeknd"], ms: 210_000)
        let capped = try await classification(tenSecondsOff, [studio])
        XCTAssertEqual(capped, .ambiguous)
        let loose = try await classification(tenSecondsOff, [studio], policy: OpenShareMatchingPolicy(weakDurationToleranceMs: 12_000))
        XCTAssertEqual(loose, .highConfidence)
        // A higher high-confidence threshold: a match without a source duration now needs review.
        let untimed = mtTrack("Blinding Lights", ["The Weeknd"])
        let demanding = try await mtMatch(untimed, [studio], policy: OpenShareMatchingPolicy(highConfidenceThreshold: 0.95))
        XCTAssertEqual(demanding.classification, .ambiguous)
        XCTAssertNil(demanding.accepted)
        XCTAssertEqual(demanding.candidates.map(\.id), ["a"])
        // A higher candidate threshold: another artist's recording isn't even kept.
        let cover = mtCatalog("c", "Blinding Lights", ["Kina Grannis"], 201_000)
        let kept = try await classification(blinding, [cover])
        XCTAssertEqual(kept, .ambiguous)
        let dropped = try await mtMatch(blinding, [cover], policy: OpenShareMatchingPolicy(candidateThreshold: 0.8))
        XCTAssertEqual(dropped.classification, .unmatched)
        XCTAssertTrue(dropped.candidates.isEmpty)
        // Lower thresholds never promote what the rules cap: a live cut stays in review.
        let lax = OpenShareMatchingPolicy(exactThreshold: 0.5, highConfidenceThreshold: 0.3, candidateThreshold: 0.1)
        let live = try await mtMatch(blinding, [mtCatalog("l", "Blinding Lights (Live)", ["The Weeknd"], 200_000)], policy: lax)
        XCTAssertEqual(live.classification, .ambiguous)
        XCTAssertNil(live.accepted)
    }

    func testCandidateCapAndOrdering() async throws {
        let tags = ["Live", "Remix", "Acoustic", "Instrumental", "Karaoke Version", "Demo", "Sped Up", "Extended Mix"]
        let versions = tags.enumerated().map { index, tag in
            mtCatalog("v\(index)", "Blinding Lights (\(tag))", ["The Weeknd"], 200_000 + Int64(index) * 4_000)
        }
        let result = try await mtMatch(blinding, versions + [studio])
        XCTAssertEqual(result.classification, .exact)
        XCTAssertEqual(result.candidates.count, 5)
        XCTAssertEqual(result.candidates.first?.id, "a")
        XCTAssertEqual(result.accepted, result.candidates.first)
        XCTAssertEqual(result.candidates.map(\.score), result.candidates.map(\.score).sorted(by: >))
        XCTAssertTrue(result.candidates.allSatisfy { $0.score >= policy.candidateThreshold && !$0.reasons.isEmpty })

        let two = try await mtMatch(blinding, versions, policy: OpenShareMatchingPolicy(maxCandidates: 2))
        XCTAssertEqual(two.classification, .ambiguous)
        XCTAssertNil(two.accepted)
        XCTAssertEqual(two.candidates.map(\.id), ["v0", "v1"])
    }

    func testResultsAreDeterministic() async throws {
        let tracks = [
            mtCatalog("l", "Blinding Lights (Live)", ["The Weeknd"], 200_000), mtCatalog("c", "Blinding Lights", ["Kina Grannis"], 201_000),
            studio, mtCatalog("b", "Blinding Lights", ["The Weeknd"], 200_000, album: "After Hours"),
            mtCatalog("r", "Blinding Lights (Remix)", ["The Weeknd", "ROSALÍA"], 200_000),
        ]
        let first = try await mtMatch(blinding, tracks)
        for _ in 0..<5 {
            let again = try await mtMatch(blinding, tracks)
            XCTAssertEqual(again, first)
        }
        // Equal candidates keep the catalog's order.
        XCTAssertEqual(Array(first.candidates.map(\.id).prefix(2)), ["a", "b"])
    }

    // MARK: - rank

    func testRankScoresWithoutSearching() async throws {
        let catalog = MTFakeCatalog()
        let engine = OpenShareMatchingEngine(catalog: catalog)
        let live = mtCatalog("live", "Blinding Lights (Live)", ["The Weeknd"], 200_000)
        let unrelated = mtCatalog("z", "Completely Different Song", ["Someone Else"], 300_000)
        let ranked = engine.rank([unrelated, live, studio, studio], for: blinding)
        XCTAssertEqual(ranked.map(\.id), ["a", "live", "z"])
        XCTAssertGreaterThanOrEqual(ranked[0].score, policy.exactThreshold)
        XCTAssertLessThan(ranked[1].score, policy.highConfidenceThreshold)
        XCTAssertLessThan(ranked[2].score, policy.candidateThreshold)
        XCTAssertTrue(ranked[1].reasons.contains("Live version differs"))
        XCTAssertTrue(ranked.allSatisfy { !$0.reasons.isEmpty && (0...1).contains($0.score) })
        XCTAssertEqual(engine.rank([], for: blinding), [])
        XCTAssertEqual(engine.rank([unrelated, live, studio], for: blinding), engine.rank([unrelated, live, studio], for: blinding))
        let searches = await catalog.searchCount
        XCTAssertEqual(searches, 0)
    }

    // MARK: - Scenario table

    private struct Scenario {
        let name: String
        let track: OpenShareTrack
        let tracks: [OpenShareCatalogTrack]
        let expected: OpenShareMatchClassification
        var best: String? = nil
    }

    func testScenarioTable() async throws {
        let scenarios: [Scenario] = [
            Scenario(name: "diacritics in artist", track: mtTrack("Halo", ["Beyoncé"], ms: 261_000),
                     tracks: [mtCatalog("h", "Halo", ["Beyonce"], 261_000)], expected: .exact),
            Scenario(name: "Topic channel + official audio", track: mtTrack("Levitating", ["Dua Lipa"], ms: 203_000),
                     tracks: [mtCatalog("l", "Levitating (Official Audio)", ["Dua Lipa - Topic"], 203_000)], expected: .exact),
            Scenario(name: "featured artist in title vs credits",
                     track: mtTrack("Save Your Tears (with Ariana Grande) (Remix)", ["The Weeknd", "Ariana Grande"], ms: 191_000),
                     tracks: [mtCatalog("s", "Save Your Tears (Remix)", ["The Weeknd", "Ariana Grande"], 191_000)], expected: .exact),
            Scenario(name: "joined artist credit", track: mtTrack("Stay", ["The Kid LAROI", "Justin Bieber"], ms: 141_000),
                     tracks: [mtCatalog("s", "Stay", ["Justin Bieber & The Kid LAROI"], 141_000)], expected: .exact),
            Scenario(name: "primary artist only on the catalog side", track: mtTrack("Stay", ["The Kid LAROI", "Justin Bieber"], ms: 141_000),
                     tracks: [mtCatalog("s", "Stay", ["The Kid LAROI"], 141_000)], expected: .exact),
            Scenario(name: "upload with a long intro", track: mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040),
                     tracks: [mtCatalog("v", "The Weeknd - Blinding Lights (Official Video)", ["The Weeknd"], 262_000, unofficial: true)],
                     expected: .ambiguous),
            Scenario(name: "live and studio offered, studio chosen", track: mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040),
                     tracks: [mtCatalog("l", "Blinding Lights (Live)", ["The Weeknd"], 200_000), mtCatalog("a", "Blinding Lights", ["The Weeknd"], 200_000)],
                     expected: .exact, best: "a"),
            Scenario(name: "karaoke track", track: mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040),
                     tracks: [mtCatalog("k", "Blinding Lights (Karaoke Version)", ["Sing King"], 200_000)], expected: .ambiguous),
            Scenario(name: "text import without duration", track: mtTrack("Wonderwall", ["Oasis"]),
                     tracks: [mtCatalog("w", "Wonderwall", ["Oasis"], 259_000)], expected: .highConfidence),
            Scenario(name: "typo in title, album corroborates",
                     track: mtTrack("Wonderwal", ["Oasis"], album: "(What's the Story) Morning Glory?", ms: 259_000),
                     tracks: [mtCatalog("w", "Wonderwall", ["Oasis"], 259_000, album: "(What's The Story) Morning Glory?")],
                     expected: .highConfidence),
            Scenario(name: "unrelated results", track: mtTrack("Obscure Demo Tape Song", ["Nobody Knows"], ms: 180_000),
                     tracks: [mtCatalog("x", "Shape of You", ["Ed Sheeran"], 233_000), mtCatalog("y", "Hello", ["Adele"], 295_000)],
                     expected: .unmatched),
            Scenario(name: "duplicate catalog entries", track: mtTrack("Hello", ["Adele"], ms: 295_000),
                     tracks: [mtCatalog("h1", "Hello", ["Adele"], 295_000), mtCatalog("h2", "Hello", ["Adele"], 295_000)],
                     expected: .exact, best: "h1"),
            Scenario(name: "band name with ampersand", track: mtTrack("The Sound of Silence", ["Simon & Garfunkel"], ms: 185_000),
                     tracks: [mtCatalog("s", "The Sound of Silence", ["Simon and Garfunkel"], 185_000)], expected: .exact),
            Scenario(name: "band name with comma and ampersand", track: mtTrack("September", ["Earth, Wind & Fire"], ms: 215_000),
                     tracks: [mtCatalog("s", "September", ["Earth, Wind & Fire"], 215_000)], expected: .exact),
            Scenario(name: "other artist's recording, very different length", track: mtTrack("The Sound of Silence", ["Simon & Garfunkel"], ms: 185_000),
                     tracks: [mtCatalog("p", "The Sound of Silence", ["Disturbed"], 248_000)], expected: .unmatched),
            Scenario(name: "solo member is not the duo", track: mtTrack("The Sound of Silence", ["Simon & Garfunkel"], ms: 185_000),
                     tracks: [mtCatalog("p", "The Sound of Silence", ["Paul Simon"], 186_000)], expected: .ambiguous),
            Scenario(name: "radio edit vs album", track: mtTrack("Titanium (feat. Sia) - Radio Edit", ["David Guetta", "Sia"], ms: 245_000),
                     tracks: [mtCatalog("t", "Titanium (feat. Sia)", ["David Guetta"], 245_000)], expected: .ambiguous),
            Scenario(name: "full-width title", track: mtTrack("ＬＯＶＥ", ["Kendrick Lamar"], ms: 213_000),
                     tracks: [mtCatalog("l", "LOVE.", ["Kendrick Lamar"], 213_000)], expected: .exact),
            Scenario(name: "curly apostrophe", track: mtTrack("Don’t Start Now", ["Dua Lipa"], ms: 183_000),
                     tracks: [mtCatalog("d", "Don't Start Now", ["Dua Lipa"], 183_000)], expected: .exact),
            Scenario(name: "Japanese title", track: mtTrack("夜に駆ける", ["YOASOBI"], ms: 261_000),
                     tracks: [mtCatalog("o", "怪物", ["YOASOBI"], 206_000), mtCatalog("y", "夜に駆ける", ["YOASOBI"], 261_500)],
                     expected: .exact, best: "y"),
            Scenario(name: "Japanese title, other song by the artist only", track: mtTrack("夜に駆ける", ["YOASOBI"], ms: 261_000),
                     tracks: [mtCatalog("o", "怪物", ["YOASOBI"], 206_000)], expected: .unmatched),
            Scenario(name: "Korean title with translated parenthetical on one side", track: mtTrack("봄날", ["BTS"], ms: 274_000),
                     tracks: [mtCatalog("b", "봄날 (Spring Day)", ["BTS"], 274_000)], expected: .ambiguous),
            Scenario(name: "acoustic offered next to studio", track: mtTrack("Photograph", ["Ed Sheeran"], ms: 258_000),
                     tracks: [mtCatalog("a", "Photograph (Acoustic)", ["Ed Sheeran"], 258_000), mtCatalog("s", "Photograph", ["Ed Sheeran"], 259_000)],
                     expected: .exact, best: "s"),
        ]
        XCTAssertGreaterThanOrEqual(scenarios.count, 20)
        for scenario in scenarios {
            let result = try await mtMatch(scenario.track, scenario.tracks)
            let detail = result.candidates.map { "\($0.id)=\(String(format: "%.3f", $0.score)) \($0.reasons)" }
            XCTAssertEqual(result.classification, scenario.expected, "\(scenario.name): \(detail)")
            if let best = scenario.best {
                XCTAssertEqual(result.candidates.first?.id, best, scenario.name)
            }
        }
    }
}
