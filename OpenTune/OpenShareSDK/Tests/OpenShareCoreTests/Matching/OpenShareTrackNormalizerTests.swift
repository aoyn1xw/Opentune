import Foundation
import XCTest
@testable import OpenShareCore

final class OpenShareTrackNormalizerTests: XCTestCase {
    typealias N = OpenShareTrackNormalizer

    func testDiacriticsAndCaseFolding() {
        XCTAssertEqual(N.normalizedArtist("Beyoncé"), "beyonce")
        XCTAssertEqual(N.normalizedArtist("Sigur Rós"), "sigur ros")
        XCTAssertEqual(N.normalizedArtist("Mötley Crüe"), "motley crue")
        XCTAssertEqual(N.normalizedArtist("Røyksopp"), "royksopp")
        XCTAssertEqual(N.normalizedTitle("Straße"), "strasse")
        XCTAssertEqual(N.normalizedTitle("  Hello\t\n  World  "), "hello world")
        XCTAssertEqual(N.normalizedTitle("Ｂｌｉｎｄｉｎｇ　Ｌｉｇｈｔｓ"), "blinding lights")
        XCTAssertEqual(N.normalizedTitle("İstanbul"), "istanbul")
    }

    func testPunctuationFolding() {
        XCTAssertEqual(N.normalizedTitle("Don’t Stop Me Now"), "dont stop me now")
        XCTAssertEqual(N.normalizedTitle("Don’t Stop Me Now"), N.normalizedTitle("Don't Stop Me Now"))
        XCTAssertEqual(N.normalizedTitle("“Heroes”"), "heroes")
        XCTAssertEqual(N.normalizedArtist("Simon & Garfunkel"), N.normalizedArtist("Simon and Garfunkel"))
        XCTAssertEqual(N.normalizedArtist("Mumford + Sons"), "mumford and sons")
        XCTAssertEqual(N.normalizedArtist("R.E.M."), "rem")
        XCTAssertEqual(N.normalizedArtist("Ke$ha"), "kesha")
        XCTAssertEqual(N.normalizedArtist("P!nk"), "pink")
        XCTAssertEqual(N.normalizedArtist("AC/DC"), "ac dc")
        XCTAssertEqual(N.normalizedTitle("Mr. Brightside"), N.normalizedTitle("Mr Brightside"))
        XCTAssertEqual(N.normalizedTitle("Love—Story"), N.normalizedTitle("Love-Story"))
        XCTAssertEqual(N.normalizedTitle("Help!"), "help")
    }

    func testFeaturedArtists() {
        XCTAssertEqual(N.normalizedTitle("Save Your Tears (feat. Ariana Grande)"), "save your tears")
        XCTAssertEqual(N.featuredArtists(in: "Save Your Tears (feat. Ariana Grande)"), ["Ariana Grande"])
        XCTAssertEqual(N.version(of: "Save Your Tears (feat. Ariana Grande)"), [])

        XCTAssertEqual(N.normalizedTitle("Señorita [ft. Camila Cabello & Someone]"), "senorita")
        XCTAssertEqual(N.featuredArtists(in: "Señorita [ft. Camila Cabello & Someone]"), ["Camila Cabello", "Someone"])

        XCTAssertEqual(N.normalizedTitle("Stay featuring Justin Bieber"), "stay")
        XCTAssertEqual(N.featuredArtists(in: "Stay featuring Justin Bieber"), ["Justin Bieber"])

        XCTAssertEqual(N.normalizedTitle("Peaches (with Daniel Caesar, Giveon)"), "peaches")
        XCTAssertEqual(N.featuredArtists(in: "Peaches (with Daniel Caesar, Giveon)"), ["Daniel Caesar", "Giveon"])

        let remix = "Old Town Road - feat. Billy Ray Cyrus - Remix"
        XCTAssertEqual(N.normalizedTitle(remix), "old town road")
        XCTAssertEqual(N.featuredArtists(in: remix), ["Billy Ray Cyrus"])
        XCTAssertEqual(N.version(of: remix), .remix)

        XCTAssertEqual(N.featuredArtists(in: "Left Behind"), [])
        XCTAssertEqual(N.normalizedTitle("Left Behind"), "left behind")
    }

    func testUploadNoiseRemoved() {
        for title in [
            "Blinding Lights (Official Music Video)", "Blinding Lights (Official Video)", "Blinding Lights [Official Audio]",
            "Blinding Lights - Lyric Video", "Blinding Lights (Lyrics)", "Blinding Lights | Topic",
            "Blinding Lights (Visualizer)", "Blinding Lights (HD)", "Blinding Lights [4K]", "Blinding Lights - Official Audio",
            "Blinding Lights (Album Version)", "Blinding Lights (From \"Some Movie\")", "Blinding Lights (Original Mix)",
        ] {
            XCTAssertEqual(N.normalizedTitle(title), "blinding lights", title)
            XCTAssertEqual(N.version(of: title), [], title)
        }
    }

    func testUnknownParentheticalsStayInCore() {
        XCTAssertEqual(N.normalizedTitle("(I Can't Get No) Satisfaction"), "i cant get no satisfaction")
        XCTAssertEqual(N.normalizedTitle("All Too Well (Taylor's Version)"), "all too well taylors version")
    }

    func testEveryVersionTag() {
        let cases: [(String, OpenShareRecordingVersion)] = [
            ("Song (Live)", .live),
            ("Song - Live at Wembley Stadium", .live),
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
            ("Song (Cover)", .cover),
            ("Song (Karaoke Version)", .karaoke),
            ("Song (Sped Up)", .spedUp),
            ("Song - Nightcore", .spedUp),
            ("Song (Slowed + Reverb)", .slowed),
            ("Song (Demo)", .demo),
            ("Song (Live / Remastered 2011)", [.live, .remaster]),
            ("Song Remix", .remix),
            ("Song Sped Up", .spedUp),
        ]
        for (title, expected) in cases {
            XCTAssertEqual(N.version(of: title), expected, title)
            XCTAssertEqual(N.normalizedTitle(title), "song", title)
        }
    }

    func testVersionTakesExplicitFlag() {
        XCTAssertEqual(N.version(of: "Song", isExplicit: true), .explicit)
        XCTAssertEqual(N.version(of: "Song", isExplicit: false), .clean)
        XCTAssertEqual(N.version(of: "Song (Live)", isExplicit: true), [.live, .explicit])
        XCTAssertEqual(N.version(of: "Song"), [])
    }

    func testTitleThatIsOnlyATagOrSymbolsIsKept() {
        XCTAssertEqual(N.normalizedTitle("Instrumental"), "instrumental")
        XCTAssertEqual(N.normalizedTitle("Live"), "live")
        XCTAssertEqual(N.normalizedTitle("?"), "?")
        XCTAssertNotEqual(N.normalizedTitle("?"), N.normalizedTitle("!!!"))
    }

    func testArtistSplitting() {
        XCTAssertEqual(N.splitArtists("A, B & C feat. D"), ["A", "B", "C", "D"])
        XCTAssertEqual(N.splitArtists("The Kid LAROI, Justin Bieber"), ["The Kid LAROI", "Justin Bieber"])
        XCTAssertEqual(N.splitArtists("Calvin Harris & Dua Lipa"), ["Calvin Harris", "Dua Lipa"])
        XCTAssertEqual(N.splitArtists("Lil Nas X feat. Billy Ray Cyrus"), ["Lil Nas X", "Billy Ray Cyrus"])
        XCTAssertEqual(N.splitArtists("Marshmello x Bastille"), ["Marshmello", "Bastille"])
        XCTAssertEqual(N.splitArtists("A; B / C ft. D featuring E with F"), ["A", "B", "C", "D", "E", "F"])
        XCTAssertEqual(N.splitArtists("AC/DC"), ["AC/DC"])
        XCTAssertEqual(N.splitArtists("Lil Nas X"), ["Lil Nas X"])
        XCTAssertEqual(N.splitArtists("Daft Punk"), ["Daft Punk"])
        XCTAssertEqual(N.splitArtists("  "), [])
    }

    func testAmpersandBandNamesCompareWhole() {
        let duo = N.artistKeySet(["Simon & Garfunkel"])
        XCTAssertTrue(duo.contains("simon and garfunkel"))
        XCTAssertTrue(duo.isDisjoint(with: N.artistKeySet(["Paul Simon"])))
        XCTAssertFalse(duo.isDisjoint(with: N.artistKeySet(["Simon and Garfunkel"])))
        XCTAssertFalse(N.artistKeySet(["The Weeknd"]).isDisjoint(with: N.artistKeySet(["Weeknd"])))
        XCTAssertFalse(N.artistKeySet(["Earth, Wind & Fire"]).isDisjoint(with: N.artistKeySet(["Earth, Wind and Fire"])))
    }

    func testCJKAndOtherScripts() {
        XCTAssertEqual(N.normalizedTitle("夜に駆ける"), "夜に駆ける")
        XCTAssertEqual(N.normalizedTitle("夜に駆ける（Live）"), "夜に駆ける")
        XCTAssertEqual(N.version(of: "夜に駆ける（Live）"), .live)
        // Voicing marks spell different words; they are not accents.
        XCTAssertNotEqual(N.normalizedTitle("ガラス"), N.normalizedTitle("カラス"))
        // Half-width and full-width forms are the same text.
        XCTAssertEqual(N.normalizedTitle("ｶﾞﾗｽ"), N.normalizedTitle("ガラス"))
        XCTAssertEqual(N.normalizedTitle("봄날"), "봄날")
        XCTAssertEqual(N.normalizedTitle("봄날").count, 2)
        XCTAssertEqual(N.normalizedArtist("Кино"), "кино")
        XCTAssertEqual(N.normalizedArtist("周杰倫"), "周杰倫")
        // Indic vowel signs are part of the word.
        XCTAssertNotEqual(N.normalizedTitle("दिल"), N.normalizedTitle("दल"))
        XCTAssertEqual(N.normalizedTitle("Αγάπη"), "αγαπη")
        XCTAssertEqual(N.featuredArtists(in: "打上花火 (feat. 米津玄師)"), ["米津玄師"])
    }

    func testISRCNormalization() {
        XCTAssertEqual(N.normalizedISRC("USUG11904206"), "USUG11904206")
        XCTAssertEqual(N.normalizedISRC("us-ug1-19-04206"), "USUG11904206")
        XCTAssertEqual(N.normalizedISRC(" US UG1 19 04206 "), "USUG11904206")
        XCTAssertNil(N.normalizedISRC(nil))
        XCTAssertNil(N.normalizedISRC(""))
        XCTAssertNil(N.normalizedISRC("USUG1190420"))
        XCTAssertNil(N.normalizedISRC("USUG119042066"))
        XCTAssertNil(N.normalizedISRC("USUG1190420é"))
        XCTAssertNil(N.normalizedISRC("USUG1_904206"))
    }

    func testSimilarity() {
        XCTAssertEqual(N.similarity("blinding lights", "blinding lights"), 1)
        XCTAssertEqual(N.similarity("", ""), 0)
        XCTAssertGreaterThan(N.similarity("blindng lights", "blinding lights"), 0.9)
        XCTAssertLessThan(N.similarity("blindng lights", "blinding lights"), 1)
        XCTAssertLessThan(N.similarity("hello", "goodbye"), 0.4)
        XCTAssertGreaterThan(N.similarity("satisfaction", "i cant get no satisfaction"), 0.75)
        XCTAssertEqual(N.similarity("lights blinding", "blinding lights"), 0.98)
        XCTAssertEqual(N.similarity("a b", "c d"), N.similarity("c d", "a b"))
    }
}
