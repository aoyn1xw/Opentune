import Foundation
import XCTest
@testable import OpenTuneCore

// Shared builders for the Matching* tests.

func mtTrack(
    _ title: String, _ artists: [String], album: String? = nil, ms: Int64? = nil, explicit: Bool? = nil,
    isrc: String? = nil, providerIds: [String: String] = [:], id: String? = nil
) -> SourceTrack {
    SourceTrack(
        id: id ?? "\(title)|\(artists.joined(separator: ","))", position: 0, title: title, artists: artists, album: album,
        durationMs: ms, isExplicit: explicit, identifiers: TrackIdentifiers(isrc: isrc, providerIds: providerIds)
    )
}

func mtSong(
    _ id: String, _ title: String, _ artist: String, _ duration: String? = nil, album: String? = nil,
    video: Bool = false, explicit: Bool? = nil
) -> Song {
    Song(videoId: id, title: title, artist: artist, durationText: duration, albumName: album, isVideo: video, isExplicit: explicit)
}

final class MatchingScorerTests: XCTestCase {
    let t = MatchThresholds.default

    private func classify(_ track: SourceTrack, _ songs: [Song]) -> (MatchClassification, MatchCandidate?) {
        let candidates = songs.map { TrackMatchScorer.score(track, candidate: $0, thresholds: t) }
        let result = TrackMatchScorer.classify(track, candidates: candidates, thresholds: t)
        return (result.0, result.best)
    }

    private let blinding = mtTrack("Blinding Lights", ["The Weeknd"], album: "After Hours", ms: 200_040)

    func testExactTitleArtistDuration() {
        let candidate = TrackMatchScorer.score(blinding, candidate: mtSong("a", "Blinding Lights", "The Weeknd", "3:20", album: "After Hours"), thresholds: t)
        XCTAssertGreaterThanOrEqual(candidate.score, t.exact)
        XCTAssertTrue(candidate.reasons.contains("Title and artist match"))
        XCTAssertTrue(candidate.reasons.contains("Album matches"))
        XCTAssertTrue(candidate.reasons.contains("Same duration"))
        XCTAssertEqual(classify(blinding, [candidate.song]).0, .exact)
    }

    func testDurationToleranceEdges() {
        let song = mtSong("a", "Blinding Lights", "The Weeknd", "3:20")
        func cls(_ ms: Int64) -> MatchClassification { classify(mtTrack("Blinding Lights", ["The Weeknd"], ms: ms), [song]).0 }
        XCTAssertEqual(cls(200_000 + 3_000), .exact)
        XCTAssertEqual(cls(200_000 - 3_000), .exact)
        XCTAssertEqual(cls(200_000 + 3_001), .high)
        XCTAssertEqual(cls(200_000 + 8_000), .high)
        XCTAssertEqual(cls(200_000 + 8_001), .potential)
        XCTAssertEqual(cls(200_000 + 60_000), .potential)
        let reasons = TrackMatchScorer.score(mtTrack("Blinding Lights", ["The Weeknd"], ms: 201_500), candidate: song, thresholds: t).reasons
        XCTAssertTrue(reasons.contains("Duration within 2 s"), "\(reasons)")
    }

    func testNoSourceDurationIsHighNotExact() {
        XCTAssertEqual(classify(mtTrack("Blinding Lights", ["The Weeknd"]), [mtSong("a", "Blinding Lights", "The Weeknd", "3:20")]).0, .high)
    }

    func testVersionMismatchesAreNeverAutoAccepted() {
        let tags = ["Live", "Remix", "Acoustic", "Instrumental", "Cover", "Karaoke Version", "Sped Up", "Slowed + Reverb",
                    "Extended Mix", "Radio Edit", "Demo", "Live at Wembley", "Kygo Remix"]
        for tag in tags {
            let song = mtSong("v", "Blinding Lights (\(tag))", "The Weeknd", "3:20")
            let candidate = TrackMatchScorer.score(blinding, candidate: song, thresholds: t)
            XCTAssertLessThan(candidate.score, t.high, tag)
            XCTAssertFalse(classify(blinding, [song]).0.isAutoAccepted, tag)
            // …and the reverse: a tagged source never auto-accepts the studio recording.
            let tagged = mtTrack("Blinding Lights (\(tag))", ["The Weeknd"], ms: 200_040)
            XCTAssertFalse(classify(tagged, [mtSong("s", "Blinding Lights", "The Weeknd", "3:20")]).0.isAutoAccepted, tag)
        }
        let live = TrackMatchScorer.score(blinding, candidate: mtSong("l", "Blinding Lights (Live)", "The Weeknd", "3:20"), thresholds: t)
        XCTAssertTrue(live.reasons.contains("Live version — source is studio"), "\(live.reasons)")
        XCTAssertTrue(live.version.contains(.live))
    }

    func testSameVersionOnBothSidesIsExact() {
        let track = mtTrack("Blinding Lights (Live)", ["The Weeknd"], ms: 240_000)
        XCTAssertEqual(classify(track, [mtSong("l", "Blinding Lights - Live", "The Weeknd", "4:00")]).0, .exact)
    }

    func testExplicitVersusClean() {
        let explicitTrack = mtTrack("HUMBLE.", ["Kendrick Lamar"], ms: 177_000, explicit: true)
        XCTAssertEqual(classify(explicitTrack, [mtSong("c", "HUMBLE. (Clean)", "Kendrick Lamar", "2:57")]).0, .potential)
        XCTAssertEqual(classify(explicitTrack, [mtSong("c", "HUMBLE.", "Kendrick Lamar", "2:57", explicit: false)]).0, .potential)
        XCTAssertEqual(classify(explicitTrack, [mtSong("e", "HUMBLE.", "Kendrick Lamar", "2:57", explicit: true)]).0, .exact)
        // No badge on the catalog side says nothing either way.
        XCTAssertEqual(classify(explicitTrack, [mtSong("n", "HUMBLE.", "Kendrick Lamar", "2:57")]).0, .exact)
        // The explicit catalog track ranks above an unbadged one.
        let best = classify(explicitTrack, [mtSong("n", "HUMBLE.", "Kendrick Lamar", "2:57"), mtSong("e", "HUMBLE.", "Kendrick Lamar", "2:57", explicit: true)]).1
        XCTAssertEqual(best?.song.videoId, "e")
        // A clean source given the explicit recording: still accepted, but not exact.
        let cleanTrack = mtTrack("HUMBLE.", ["Kendrick Lamar"], ms: 177_000, explicit: false)
        XCTAssertEqual(classify(cleanTrack, [mtSong("e", "HUMBLE.", "Kendrick Lamar", "2:57", explicit: true)]).0, .high)
    }

    func testRemasterHandling() {
        let remastered = mtTrack("Don't Stop Me Now - Remastered 2011", ["Queen"], ms: 209_000)
        XCTAssertEqual(classify(remastered, [mtSong("q", "Don't Stop Me Now", "Queen", "3:29")]).0, .high)
        XCTAssertEqual(classify(remastered, [mtSong("q", "Don't Stop Me Now (Remastered 2011)", "Queen", "3:29")]).0, .exact)
        XCTAssertEqual(classify(remastered, [mtSong("q", "Don't Stop Me Now", "Queen", "3:35")]).0, .potential)
        XCTAssertEqual(classify(mtTrack("Don't Stop Me Now - Remastered 2011", ["Queen"]), [mtSong("q", "Don't Stop Me Now", "Queen", "3:29")]).0, .potential)
    }

    func testDifferentArtistSameTitleCover() {
        for song in [mtSong("c", "Blinding Lights", "Kina Grannis", "3:21"), mtSong("c", "Blinding Lights (Cover)", "Some Channel", "3:20", video: true)] {
            let candidate = TrackMatchScorer.score(blinding, candidate: song, thresholds: t)
            XCTAssertLessThan(candidate.score, t.high)
            XCTAssertFalse(classify(blinding, [song]).0.isAutoAccepted)
        }
        let reasons = TrackMatchScorer.score(blinding, candidate: mtSong("c", "Blinding Lights", "Kina Grannis", "3:21"), thresholds: t).reasons
        XCTAssertTrue(reasons.contains("Different artist"), "\(reasons)")
        // The real one beats the cover.
        let (cls, best) = classify(blinding, [mtSong("c", "Blinding Lights", "Kina Grannis", "3:21"), mtSong("a", "Blinding Lights", "The Weeknd", "3:20")])
        XCTAssertEqual(cls, .exact)
        XCTAssertEqual(best?.song.videoId, "a")
    }

    func testAmbiguity() {
        let track = mtTrack("Hello", ["Adele"])
        let (cls, _) = classify(track, [mtSong("h1", "Hello", "Adele", "4:55"), mtSong("h2", "Hello", "Adele", "6:06")])
        XCTAssertEqual(cls, .ambiguous)
        // The same recording twice (album and single) is not ambiguous.
        XCTAssertEqual(classify(track, [mtSong("h1", "Hello", "Adele", "4:55"), mtSong("h2", "Hello", "Adele", "4:56")]).0, .high)
    }

    func testFuzzyTypoStaysPotential() {
        let typo = mtTrack("Blindng Lights", ["The Weeknd"], ms: 200_040)
        XCTAssertEqual(classify(typo, [mtSong("a", "Blinding Lights", "The Weeknd", "3:20")]).0, .potential)
        let artistTypo = mtTrack("Blinding Lights", ["The Weekend"], ms: 200_040)
        XCTAssertFalse(classify(artistTypo, [mtSong("a", "Blinding Lights", "The Weeknd", "3:20")]).0.isAutoAccepted)
    }

    func testVideoUploadsPenalized() {
        let catalog = TrackMatchScorer.score(blinding, candidate: mtSong("a", "Blinding Lights", "The Weeknd", "3:20"), thresholds: t)
        let video = TrackMatchScorer.score(blinding, candidate: mtSong("v", "Blinding Lights", "The Weeknd", "3:20", video: true), thresholds: t)
        XCTAssertGreaterThan(catalog.score, video.score)
        XCTAssertLessThan(video.score, t.exact)
        XCTAssertTrue(video.reasons.contains("Music video upload"))
        let (_, best) = classify(blinding, [video.song, catalog.song])
        XCTAssertEqual(best?.song.videoId, "a")
    }

    func testUnsupportedAndUnavailable() {
        XCTAssertEqual(classify(mtTrack("  ", ["X"]), [mtSong("a", "Blinding Lights", "The Weeknd", "3:20")]).0, .unsupported)
        XCTAssertEqual(classify(blinding, []).0, .unavailable)
        let (cls, best) = classify(blinding, [mtSong("z", "Completely Different Song", "Someone Else", "5:00")])
        XCTAssertEqual(cls, .unavailable)
        XCTAssertNil(best)
    }

    // MARK: - Scenario table

    struct Scenario {
        let name: String
        let track: SourceTrack
        let songs: [Song]
        let expected: MatchClassification
        var expectedBest: String? = nil
    }

    func testScenarioTable() {
        let scenarios: [Scenario] = [
            Scenario(name: "exact catalog track", track: blinding,
                     songs: [mtSong("a", "Blinding Lights", "The Weeknd", "3:20", album: "After Hours")], expected: .exact, expectedBest: "a"),
            Scenario(name: "diacritics in artist", track: mtTrack("Halo", ["Beyoncé"], ms: 261_000),
                     songs: [mtSong("h", "Halo", "Beyonce", "4:21")], expected: .exact),
            Scenario(name: "Topic channel + official audio", track: mtTrack("Levitating", ["Dua Lipa"], ms: 203_000),
                     songs: [mtSong("l", "Levitating (Official Audio)", "Dua Lipa - Topic", "3:23")], expected: .exact),
            Scenario(name: "featured artist in title vs credits",
                     track: mtTrack("Save Your Tears (with Ariana Grande) (Remix)", ["The Weeknd", "Ariana Grande"], ms: 191_000),
                     songs: [mtSong("s", "Save Your Tears (Remix)", "The Weeknd & Ariana Grande", "3:11")], expected: .exact),
            Scenario(name: "multi-artist order differs", track: mtTrack("Stay", ["The Kid LAROI", "Justin Bieber"], ms: 141_000),
                     songs: [mtSong("s", "Stay", "Justin Bieber & The Kid LAROI", "2:21")], expected: .exact),
            Scenario(name: "artist prefix in video title", track: mtTrack("Mr. Brightside", ["The Killers"], ms: 222_000),
                     songs: [mtSong("v", "The Killers - Mr. Brightside (Official Music Video)", "The Killers", "3:43", video: true)],
                     expected: .high),
            Scenario(name: "video with long intro", track: blinding,
                     songs: [mtSong("v", "The Weeknd - Blinding Lights (Official Video)", "The Weeknd", "4:22", video: true)],
                     expected: .potential),
            Scenario(name: "live candidate only", track: blinding,
                     songs: [mtSong("l", "Blinding Lights (Live)", "The Weeknd", "3:25")], expected: .potential),
            Scenario(name: "live and studio offered, studio chosen", track: blinding,
                     songs: [mtSong("l", "Blinding Lights (Live)", "The Weeknd", "3:20"), mtSong("a", "Blinding Lights", "The Weeknd", "3:20")],
                     expected: .exact, expectedBest: "a"),
            Scenario(name: "cover by another artist", track: blinding,
                     songs: [mtSong("c", "Blinding Lights", "Kina Grannis", "3:21")], expected: .potential),
            Scenario(name: "karaoke track", track: blinding,
                     songs: [mtSong("k", "Blinding Lights (Karaoke Version)", "Sing King", "3:20")], expected: .potential),
            Scenario(name: "sped up upload", track: blinding,
                     songs: [mtSong("s", "Blinding Lights (Sped Up)", "The Weeknd", "2:50")], expected: .potential),
            Scenario(name: "remaster with agreeing duration", track: mtTrack("Bohemian Rhapsody - Remastered 2011", ["Queen"], ms: 354_000),
                     songs: [mtSong("b", "Bohemian Rhapsody", "Queen", "5:55")], expected: .high),
            Scenario(name: "explicit source, clean candidate", track: mtTrack("HUMBLE.", ["Kendrick Lamar"], ms: 177_000, explicit: true),
                     songs: [mtSong("c", "HUMBLE. (Clean)", "Kendrick Lamar", "2:57")], expected: .potential),
            Scenario(name: "text import without duration", track: mtTrack("Wonderwall", ["Oasis"]),
                     songs: [mtSong("w", "Wonderwall", "Oasis", "4:19")], expected: .high),
            Scenario(name: "typo in title", track: mtTrack("Wonderwal", ["Oasis"], ms: 259_000),
                     songs: [mtSong("w", "Wonderwall", "Oasis", "4:19")], expected: .potential),
            Scenario(name: "typo in title, album corroborates", track: mtTrack("Wonderwal", ["Oasis"], album: "(What's the Story) Morning Glory?", ms: 259_000),
                     songs: [mtSong("w", "Wonderwall", "Oasis", "4:19", album: "(What's The Story) Morning Glory?")], expected: .high),
            Scenario(name: "unrelated results", track: mtTrack("Obscure Demo Tape Song", ["Nobody Knows"], ms: 180_000),
                     songs: [mtSong("x", "Shape of You", "Ed Sheeran", "3:53"), mtSong("y", "Hello", "Adele", "4:55")], expected: .unavailable),
            Scenario(name: "two different recordings, no duration", track: mtTrack("Hello", ["Adele"]),
                     songs: [mtSong("h1", "Hello", "Adele", "4:55"), mtSong("h2", "Hello", "Adele", "6:06")], expected: .ambiguous),
            Scenario(name: "duplicate catalog entries", track: mtTrack("Hello", ["Adele"], ms: 295_000),
                     songs: [mtSong("h1", "Hello", "Adele", "4:55"), mtSong("h2", "Hello", "Adele", "4:55")], expected: .exact, expectedBest: "h1"),
            Scenario(name: "band name with ampersand", track: mtTrack("The Sound of Silence", ["Simon & Garfunkel"], ms: 185_000),
                     songs: [mtSong("s", "The Sound of Silence", "Simon and Garfunkel", "3:05")], expected: .exact),
            Scenario(name: "other artist's recording, very different length", track: mtTrack("The Sound of Silence", ["Simon & Garfunkel"], ms: 185_000),
                     songs: [mtSong("p", "The Sound of Silence", "Disturbed", "4:08")], expected: .unavailable),
            Scenario(name: "solo member is not the duo", track: mtTrack("The Sound of Silence", ["Simon & Garfunkel"], ms: 185_000),
                     songs: [mtSong("p", "The Sound of Silence", "Paul Simon", "3:06")], expected: .potential),
            Scenario(name: "radio edit vs album", track: mtTrack("Titanium (feat. Sia) - Radio Edit", ["David Guetta", "Sia"], ms: 245_000),
                     songs: [mtSong("t", "Titanium (feat. Sia)", "David Guetta", "4:05")], expected: .potential),
            Scenario(name: "full-width title", track: mtTrack("ＬＯＶＥ", ["Kendrick Lamar"], ms: 213_000),
                     songs: [mtSong("l", "LOVE.", "Kendrick Lamar", "3:33")], expected: .exact),
            Scenario(name: "curly apostrophe", track: mtTrack("Don’t Start Now", ["Dua Lipa"], ms: 183_000),
                     songs: [mtSong("d", "Don't Start Now", "Dua Lipa", "3:03")], expected: .exact),
            Scenario(name: "instrumental mismatch", track: mtTrack("Lose Yourself", ["Eminem"], ms: 326_000),
                     songs: [mtSong("i", "Lose Yourself (Instrumental)", "Eminem", "5:26")], expected: .potential),
            Scenario(name: "acoustic offered next to studio", track: mtTrack("Photograph", ["Ed Sheeran"], ms: 258_000),
                     songs: [mtSong("a", "Photograph (Acoustic)", "Ed Sheeran", "4:18"), mtSong("s", "Photograph", "Ed Sheeran", "4:19")],
                     expected: .exact, expectedBest: "s"),
            Scenario(name: "unsupported (no title)", track: mtTrack("", ["Somebody"]),
                     songs: [mtSong("a", "Blinding Lights", "The Weeknd", "3:20")], expected: .unsupported),
        ]
        XCTAssertGreaterThanOrEqual(scenarios.count, 20)
        for scenario in scenarios {
            let (cls, best) = classify(scenario.track, scenario.songs)
            let detail = scenario.songs.map { TrackMatchScorer.score(scenario.track, candidate: $0, thresholds: t) }
                .map { "\($0.song.videoId)=\(String(format: "%.3f", $0.score)) \($0.reasons)" }
            XCTAssertEqual(cls, scenario.expected, "\(scenario.name): \(detail)")
            if let expectedBest = scenario.expectedBest {
                XCTAssertEqual(best?.song.videoId, expectedBest, scenario.name)
            }
        }
    }
}
