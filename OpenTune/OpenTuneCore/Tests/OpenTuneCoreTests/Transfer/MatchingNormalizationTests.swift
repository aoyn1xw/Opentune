import Foundation
import XCTest
@testable import OpenTuneCore

final class MatchingNormalizationTests: XCTestCase {
    typealias N = TrackNormalizationService

    func testUnicodeFolding() {
        XCTAssertEqual(N.normalize("Beyoncé"), "beyonce")
        XCTAssertEqual(N.normalize("Sigur Rós"), "sigur ros")
        XCTAssertEqual(N.normalize("Mötley Crüe"), "motley crue")
        XCTAssertEqual(N.normalize("Ｂｌｉｎｄｉｎｇ　Ｌｉｇｈｔｓ"), "blinding lights")
        XCTAssertEqual(N.normalize("Don’t Stop Me Now"), N.normalize("Don't Stop Me Now"))
        XCTAssertEqual(N.normalize("Don’t Stop Me Now"), "dont stop me now")
        XCTAssertEqual(N.normalize("“Heroes”"), "heroes")
        XCTAssertEqual(N.normalize("Røyksopp"), "royksopp")
        XCTAssertEqual(N.normalize("Straße"), "strasse")
        XCTAssertEqual(N.normalize("  Hello\t\n  World  "), "hello world")
    }

    func testPunctuationAndAmpersands() {
        XCTAssertEqual(N.normalize("Simon & Garfunkel"), N.normalize("Simon and Garfunkel"))
        XCTAssertEqual(N.normalize("Mumford + Sons"), "mumford and sons")
        XCTAssertEqual(N.normalize("R.E.M."), "rem")
        XCTAssertEqual(N.normalize("Ke$ha"), "kesha")
        XCTAssertEqual(N.normalize("P!nk"), "pink")
        XCTAssertEqual(N.normalize("AC/DC"), "ac dc")
        XCTAssertEqual(N.normalize("Mr. Brightside"), N.normalize("Mr Brightside"))
        XCTAssertEqual(N.normalize("Love—Story"), N.normalize("Love - Story"))
        XCTAssertEqual(N.normalize("Help!"), "help")
    }

    func testFeaturedExtraction() {
        var parsed = N.normalizedTitle("Save Your Tears (feat. Ariana Grande)")
        XCTAssertEqual(parsed.core, "save your tears")
        XCTAssertEqual(parsed.featured, ["Ariana Grande"])
        XCTAssertEqual(parsed.version, [])

        parsed = N.normalizedTitle("Señorita [ft. Camila Cabello & Someone]")
        XCTAssertEqual(parsed.core, "senorita")
        XCTAssertEqual(parsed.featured, ["Camila Cabello", "Someone"])

        parsed = N.normalizedTitle("Stay featuring Justin Bieber")
        XCTAssertEqual(parsed.core, "stay")
        XCTAssertEqual(parsed.featured, ["Justin Bieber"])

        parsed = N.normalizedTitle("Peaches (with Daniel Caesar, Giveon)")
        XCTAssertEqual(parsed.core, "peaches")
        XCTAssertEqual(parsed.featured, ["Daniel Caesar", "Giveon"])

        parsed = N.normalizedTitle("Old Town Road - feat. Billy Ray Cyrus - Remix")
        XCTAssertEqual(parsed.core, "old town road")
        XCTAssertEqual(parsed.featured, ["Billy Ray Cyrus"])
        XCTAssertEqual(parsed.version, .remix)
    }

    func testUploadNoiseRemoved() {
        for title in [
            "Blinding Lights (Official Music Video)", "Blinding Lights (Official Video)", "Blinding Lights [Official Audio]",
            "Blinding Lights - Lyric Video", "Blinding Lights (Lyrics)", "Blinding Lights | Topic",
            "Blinding Lights (Visualizer)", "Blinding Lights (HD)", "Blinding Lights [4K]", "Blinding Lights - Official Audio",
            "Blinding Lights (Album Version)", "Blinding Lights (From \"Some Movie\")", "Blinding Lights (Original Mix)",
        ] {
            let parsed = N.normalizedTitle(title)
            XCTAssertEqual(parsed.core, "blinding lights", title)
            XCTAssertEqual(parsed.version, [], title)
        }
    }

    func testUnknownParentheticalsStayInCore() {
        XCTAssertEqual(N.normalizedTitle("(I Can't Get No) Satisfaction").core, "i cant get no satisfaction")
        XCTAssertEqual(N.normalizedTitle("All Too Well (Taylor's Version)").core, "all too well taylors version")
        XCTAssertEqual(N.normalizedTitle("Love Story").core, "love story")
    }

    func testEveryVersionTag() {
        let cases: [(String, RecordingVersion)] = [
            ("Song (Live)", .live),
            ("Song - Live at Wembley Stadium", .live),
            ("Song (Live from Spotify Sessions)", .live),
            ("Song (MTV Unplugged)", [.live, .acoustic]),
            ("Song (Kygo Remix)", .remix),
            ("Song - Club Mix", .remix),
            ("Song (Original Mix)", []),
            ("Song (Acoustic)", .acoustic),
            ("Song - Acoustic Version", .acoustic),
            ("Song (Instrumental)", .instrumental),
            ("Song - Remastered 2011", .remaster),
            ("Song (2009 Remaster)", .remaster),
            ("Song (Explicit)", .explicit),
            ("Song (Clean)", .clean),
            ("Song - Radio Edit", .radioEdit),
            ("Song (Extended Mix)", .extended),
            ("Song (Extended Version)", .extended),
            ("Song (Cover)", .cover),
            ("Song (Karaoke Version)", .karaoke),
            ("Song (Sped Up)", .spedUp),
            ("Song - Nightcore", .spedUp),
            ("Song (Slowed + Reverb)", .slowed),
            ("Song (Slowed)", .slowed),
            ("Song (Demo)", .demo),
            ("Song (Live / Remastered 2011)", [.live, .remaster]),
            ("Song Remix", .remix),
            ("Song Sped Up", .spedUp),
        ]
        for (title, expected) in cases {
            let parsed = N.normalizedTitle(title)
            XCTAssertEqual(parsed.version, expected, title)
            XCTAssertEqual(parsed.core, "song", title)
        }
    }

    func testTitleThatIsOnlyATagIsKept() {
        XCTAssertEqual(N.normalizedTitle("Instrumental").core, "instrumental")
        XCTAssertEqual(N.normalizedTitle("Live").core, "live")
    }

    func testArtistSplitting() {
        XCTAssertEqual(N.splitArtists("The Kid LAROI, Justin Bieber"), ["The Kid LAROI", "Justin Bieber"])
        XCTAssertEqual(N.splitArtists("Calvin Harris & Dua Lipa"), ["Calvin Harris", "Dua Lipa"])
        XCTAssertEqual(N.splitArtists("Lil Nas X feat. Billy Ray Cyrus"), ["Lil Nas X", "Billy Ray Cyrus"])
        XCTAssertEqual(N.splitArtists("Marshmello x Bastille"), ["Marshmello", "Bastille"])
        XCTAssertEqual(N.splitArtists("A; B / C ft. D featuring E with F"), ["A", "B", "C", "D", "E", "F"])
        XCTAssertEqual(N.splitArtists("AC/DC"), ["AC/DC"])
        XCTAssertEqual(N.splitArtists("Lil Nas X"), ["Lil Nas X"])
    }

    func testArtistSetKeepsBandNamesWhole() {
        let duo = N.normalizedArtistSet(["Simon & Garfunkel"])
        XCTAssertTrue(duo.contains("simon and garfunkel"))
        XCTAssertTrue(duo.contains("simon"))
        XCTAssertTrue(duo.isDisjoint(with: N.normalizedArtistSet(["Paul Simon"])))
        XCTAssertFalse(N.normalizedArtistSet(["The Weeknd"]).isDisjoint(with: N.normalizedArtistSet(["Weeknd"])))
        XCTAssertFalse(N.normalizedArtistSet(["Earth, Wind & Fire"]).isDisjoint(with: N.normalizedArtistSet(["Earth, Wind & Fire"])))
    }

    func testDurationParsing() {
        XCTAssertEqual(N.parseDuration("3:20"), 200_000)
        XCTAssertEqual(N.parseDuration("1:02:03"), 3_723_000)
        XCTAssertEqual(N.parseDuration("PT3M20S"), 200_000)
        XCTAssertEqual(N.parseDuration("200"), 200_000)
        XCTAssertEqual(N.parseDuration("200040"), 200_040)
        XCTAssertEqual(N.parseDuration("200.5"), 200_500)
        XCTAssertNil(N.parseDuration(""))
        XCTAssertNil(N.parseDuration("abc"))
        XCTAssertNil(N.parseDuration("0"))
    }

    func testSimilarity() {
        XCTAssertEqual(N.similarity("blinding lights", "blinding lights"), 1)
        XCTAssertGreaterThan(N.similarity("blindng lights", "blinding lights"), 0.9)
        XCTAssertLessThan(N.similarity("blindng lights", "blinding lights"), 1)
        XCTAssertLessThan(N.similarity("hello", "goodbye"), 0.4)
        XCTAssertGreaterThan(N.similarity("satisfaction", "i cant get no satisfaction"), 0.75)
    }
}
