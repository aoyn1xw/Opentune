import XCTest
@testable import OpenTuneCore

/**
 * The shared recording-metadata verifier: classification from real metadata,
 * same-recording identity, material version differences, and the Library
 * Intelligence gate that keeps version substitutions out of recommendations.
 */
final class RecordingMetadataVerifierTests: XCTestCase {

    private func meta(
        _ title: String, artist: String = "Neon Coast", album: String? = nil, durationMs: Int64? = 180_000,
        isrc: String? = nil, isExplicit: Bool? = nil, isVideo: Bool = false, isUnofficial: Bool = false,
        discNumber: Int? = nil, trackNumber: Int? = nil, releaseYear: Int? = nil
    ) -> RecordingMetadata {
        RecordingMetadata(
            title: title, artists: [artist], album: album, durationMs: durationMs, isrc: isrc, isExplicit: isExplicit,
            isVideo: isVideo, isUnofficial: isUnofficial, discNumber: discNumber, trackNumber: trackNumber,
            releaseYear: releaseYear
        )
    }

    private func song(_ videoId: String, _ title: String, _ artist: String, _ durationText: String? = "3:00") -> Song {
        Song(videoId: videoId, title: title, artist: artist, durationText: durationText)
    }

    // MARK: - Classification

    func testClassificationFromTitleTags() {
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive")), .original)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Live)")), .live)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Live at Wembley)")), .live)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Kygo Remix)")), .remix)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive Remix")), .remix)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Instrumental)")), .instrumental)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Cover)")), .cover)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Sped Up)")), .spedUp)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Slowed + Reverb)")), .slowed)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Extended Mix)")), .extendedVersion)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Acoustic)")), .acoustic)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Karaoke)")), .karaoke)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Demo)")), .demo)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive - Remastered 2011")), .remaster)
    }

    func testClassificationFromExplicitFlagAndVideo() {
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive", isExplicit: true)), .explicitVersion)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive", isExplicit: false)), .cleanVersion)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive", isVideo: true)), .musicVideo)
        // "(Official Video)" is upload noise, not a version — the video flag is what classifies it.
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Official Video)", isVideo: true)), .musicVideo)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Official Video)")), .original)
    }

    func testClassificationUnknownOnlyWithoutATitle() {
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("")), .unknown)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("   ")), .unknown)
    }

    func testClassificationPrecedenceIsMaterialFirst() {
        // A live cover is a cover before it is live; a live remaster is live before it is a remaster.
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Live Cover)")), .cover)
        XCTAssertEqual(RecordingMetadataVerifier.classify(meta("Midnight Drive (Live) - Remastered 2011")), .live)
    }

    func testUnknownParentheticalsStayInTheCore() {
        // "(Taylor's Version)" names a different recording, so it stays: the core is not the plain title.
        let analysis = RecordingMetadataVerifier.titleAnalysis(of: "Midnight Drive (Taylor's Version)")
        XCTAssertEqual(analysis.core, "midnight drive taylors version")
        XCTAssertFalse(RecordingMetadataVerifier.isSameSong(meta("Midnight Drive (Taylor's Version)"), meta("Midnight Drive")))
        // Featured artists leave the core; upload noise does too.
        XCTAssertEqual(RecordingMetadataVerifier.titleAnalysis(of: "Midnight Drive (feat. Zara)").core, "midnight drive")
        XCTAssertEqual(RecordingMetadataVerifier.titleAnalysis(of: "Midnight Drive (feat. Zara)").featuredArtists, ["Zara"])
        XCTAssertEqual(RecordingMetadataVerifier.titleAnalysis(of: "Midnight Drive (Official Music Video)").core, "midnight drive")
        XCTAssertEqual(RecordingMetadataVerifier.titleAnalysis(of: "Midnight Drive - Remastered 2011").core, "midnight drive")
        XCTAssertTrue(RecordingMetadataVerifier.titleAnalysis(of: "Midnight Drive - Remastered 2011").version.contains(.remaster))
    }

    // MARK: - ISRC

    func testNormalizedISRC() {
        XCTAssertEqual(RecordingMetadataVerifier.normalizedISRC("us-ab1-23-45678"), "USAB12345678")
        XCTAssertEqual(RecordingMetadataVerifier.normalizedISRC("USAB12345678"), "USAB12345678")
        XCTAssertEqual(RecordingMetadataVerifier.normalizedISRC("us ab1 23 45678"), "USAB12345678")
        XCTAssertNil(RecordingMetadataVerifier.normalizedISRC("ABC"))
        XCTAssertNil(RecordingMetadataVerifier.normalizedISRC("USAB123456789")) // 13 characters
        XCTAssertNil(RecordingMetadataVerifier.normalizedISRC(nil))
    }

    // MARK: - Same song vs same recording

    func testIsSameSongIgnoresVersionButNotArtistOrTitle() {
        XCTAssertTrue(RecordingMetadataVerifier.isSameSong(meta("Midnight Drive (Live)"), meta("Midnight Drive")))
        XCTAssertTrue(RecordingMetadataVerifier.isSameSong(meta("Midnight Drive"), meta("Midnight Drive (Kygo Remix)")))
        XCTAssertFalse(RecordingMetadataVerifier.isSameSong(meta("Midnight Drive"), meta("Solar Winds")))
        XCTAssertFalse(RecordingMetadataVerifier.isSameSong(meta("Midnight Drive", artist: "Neon Coast"), meta("Midnight Drive", artist: "Nova Reyes")))
        // "The" and diacritics don't make a different artist.
        XCTAssertTrue(RecordingMetadataVerifier.isSameSong(meta("Song", artist: "The Weeknd"), meta("Song", artist: "Weeknd")))
        XCTAssertTrue(RecordingMetadataVerifier.isSameSong(meta("Song", artist: "Beyoncé"), meta("Song", artist: "Beyonce")))
    }

    func testVersionMismatch() {
        XCTAssertNil(RecordingMetadataVerifier.versionMismatch(meta("Midnight Drive"), meta("Midnight Drive")))
        let live = RecordingMetadataVerifier.versionMismatch(meta("Midnight Drive"), meta("Midnight Drive (Live)"))
        XCTAssertNotNil(live)
        XCTAssertTrue(live?.differingFlags.contains(.live) ?? false)
        XCTAssertTrue(live?.description.contains("Live") ?? false)
        let remix = RecordingMetadataVerifier.versionMismatch(meta("Midnight Drive (Live)"), meta("Midnight Drive (Kygo Remix)"))
        XCTAssertNotNil(remix)
        XCTAssertTrue(remix?.differingFlags.contains(.live) ?? false)
        XCTAssertTrue(remix?.differingFlags.contains(.remix) ?? false)
        // Explicit in either direction is a material difference.
        let downgrade = RecordingMetadataVerifier.versionMismatch(meta("Midnight Drive", isExplicit: true), meta("Midnight Drive", isExplicit: false))
        XCTAssertEqual(downgrade?.explicitConflict, .downgrade)
        let upgrade = RecordingMetadataVerifier.versionMismatch(meta("Midnight Drive", isExplicit: false), meta("Midnight Drive", isExplicit: true))
        XCTAssertEqual(upgrade?.explicitConflict, .upgrade)
        // A remaster difference alone, and audio vs music video, are not material.
        XCTAssertNil(RecordingMetadataVerifier.versionMismatch(meta("Midnight Drive"), meta("Midnight Drive - Remastered 2011")))
        XCTAssertNil(RecordingMetadataVerifier.versionMismatch(meta("Midnight Drive"), meta("Midnight Drive", isVideo: true)))
    }

    // MARK: - verify

    func testVerifySameRecording() {
        let verification = RecordingMetadataVerifier.verify(meta("Midnight Drive"), candidate: meta("Midnight Drive"))
        XCTAssertEqual(verification.verdict, .sameRecording)
        XCTAssertEqual(verification.evidence.title, .match)
        XCTAssertEqual(verification.evidence.artist, .match)
        XCTAssertEqual(verification.evidence.duration, .match)
    }

    func testVerifyISRCConfirmsWithoutDuration() {
        // No duration on either side, but the same ISRC corroborates the match.
        let verification = RecordingMetadataVerifier.verify(
            meta("Midnight Drive", durationMs: nil, isrc: "USAB12345678"),
            candidate: meta("Midnight Drive", durationMs: nil, isrc: "us-ab1-23-45678")
        )
        XCTAssertEqual(verification.verdict, .sameRecording)
        XCTAssertEqual(verification.evidence.isrc, .match)
    }

    func testVerifyDurationRules() {
        // 3 s apart is within the weak tolerance: the same recording, loosely verified.
        let weak = RecordingMetadataVerifier.verify(meta("Midnight Drive", durationMs: 180_000), candidate: meta("Midnight Drive", durationMs: 183_000))
        XCTAssertEqual(weak.verdict, .sameRecording)
        XCTAssertEqual(weak.evidence.duration, .unknown)
        // 20 s apart proves a different recording.
        let rejected = RecordingMetadataVerifier.verify(meta("Midnight Drive", durationMs: 180_000), candidate: meta("Midnight Drive", durationMs: 200_000))
        XCTAssertEqual(rejected.verdict, .differentRecording)
        XCTAssertTrue(rejected.reasons.contains { $0.contains("too far") })
        // 7 s apart is plausible but not confirmed.
        let unverified = RecordingMetadataVerifier.verify(meta("Midnight Drive", durationMs: 180_000), candidate: meta("Midnight Drive", durationMs: 187_000))
        XCTAssertEqual(unverified.verdict, .unverifiable)
        // No duration anywhere, nothing to corroborate with: unverifiable, never an agreement.
        let noDuration = RecordingMetadataVerifier.verify(meta("Midnight Drive", durationMs: nil), candidate: meta("Midnight Drive", durationMs: nil))
        XCTAssertEqual(noDuration.verdict, .unverifiable)
        XCTAssertEqual(noDuration.evidence.duration, .unknown)
        XCTAssertFalse(noDuration.evidence.durationVerified)
        // The same, with the album agreeing: confirmed.
        let album = RecordingMetadataVerifier.verify(
            meta("Midnight Drive", album: "Coastlines", durationMs: nil),
            candidate: meta("Midnight Drive", album: "Coastlines", durationMs: nil)
        )
        XCTAssertEqual(album.verdict, .sameRecording)
        XCTAssertEqual(album.evidence.album, .match)
    }

    func testVerifyVersionDifferencesAreDifferentRecordings() {
        let live = RecordingMetadataVerifier.verify(meta("Midnight Drive"), candidate: meta("Midnight Drive (Live)"))
        XCTAssertEqual(live.verdict, .differentRecording)
        XCTAssertNotNil(live.versionDifference)
        XCTAssertEqual(live.candidateClassification, .live)
        // A remaster alone is still the same recording.
        let remaster = RecordingMetadataVerifier.verify(meta("Midnight Drive"), candidate: meta("Midnight Drive - Remastered 2011"))
        XCTAssertEqual(remaster.verdict, .sameRecording)
        XCTAssertEqual(remaster.candidateClassification, .remaster)
        // A disc-number mismatch is a different pressing, not a different recording.
        let disc = RecordingMetadataVerifier.verify(meta("Midnight Drive", discNumber: 1), candidate: meta("Midnight Drive", discNumber: 2))
        XCTAssertEqual(disc.verdict, .sameRecording)
        XCTAssertEqual(disc.evidence.discNumber, .mismatch)
    }

    func testVerifyExplicitRules() {
        // Clean source, explicit candidate: not confirmed, not rejected — needs a human.
        let upgrade = RecordingMetadataVerifier.verify(
            meta("Midnight Drive", isExplicit: false), candidate: meta("Midnight Drive", isExplicit: true)
        )
        XCTAssertEqual(upgrade.verdict, .unverifiable)
        XCTAssertEqual(upgrade.versionDifference?.explicitConflict, .upgrade)
        // Explicit source, clean candidate: the clean version is a different recording.
        let downgrade = RecordingMetadataVerifier.verify(
            meta("Midnight Drive", isExplicit: true), candidate: meta("Midnight Drive", isExplicit: false)
        )
        XCTAssertEqual(downgrade.verdict, .differentRecording)
        XCTAssertEqual(downgrade.versionDifference?.explicitConflict, .downgrade)
    }

    func testVerifyISRCContradictions() {
        // Different ISRCs with agreeing metadata: not confirmed.
        let different = RecordingMetadataVerifier.verify(
            meta("Midnight Drive", isrc: "USAB12345678"), candidate: meta("Midnight Drive", isrc: "USAB12345679")
        )
        XCTAssertEqual(different.verdict, .unverifiable)
        XCTAssertEqual(different.evidence.isrc, .mismatch)
        // The same ISRC with a disagreeing title rejects outright: an ISRC alone never confirms.
        let conflicting = RecordingMetadataVerifier.verify(
            meta("Midnight Drive", isrc: "USAB12345678"), candidate: meta("Solar Winds", isrc: "USAB12345678")
        )
        XCTAssertEqual(conflicting.verdict, .differentRecording)
        // An unofficial upload is never confirmed on title/artist alone.
        let unofficial = RecordingMetadataVerifier.verify(meta("Midnight Drive"), candidate: meta("Midnight Drive", isUnofficial: true))
        XCTAssertEqual(unofficial.verdict, .unverifiable)
        // …unless the ISRC corroborates it.
        let unofficialISRC = RecordingMetadataVerifier.verify(
            meta("Midnight Drive", isrc: "USAB12345678"),
            candidate: meta("Midnight Drive", isrc: "USAB12345678", isUnofficial: true)
        )
        XCTAssertEqual(unofficialISRC.verdict, .sameRecording)
    }

    func testVerifyUnsupportedAndDifferentSongs() {
        XCTAssertEqual(RecordingMetadataVerifier.verify(meta(""), candidate: meta("Midnight Drive")).verdict, .unsupported)
        XCTAssertEqual(RecordingMetadataVerifier.verify(meta("Midnight Drive"), candidate: meta("Solar Winds")).verdict, .differentRecording)
        // Same title, disjoint artist: a different song, not the same recording.
        let cover = RecordingMetadataVerifier.verify(
            meta("Midnight Drive", artist: "Neon Coast"), candidate: meta("Midnight Drive", artist: "Nova Reyes")
        )
        XCTAssertEqual(cover.verdict, .differentRecording)
        // A fuzzy title with agreeing artist and duration, but no album or ISRC: unverifiable.
        let fuzzy = RecordingMetadataVerifier.verify(meta("Midnight Driv"), candidate: meta("Midnight Drive"))
        XCTAssertEqual(fuzzy.verdict, .unverifiable)
        // …with the album agreeing: confirmed.
        let fuzzyAlbum = RecordingMetadataVerifier.verify(
            meta("Midnight Driv", album: "Coastlines"), candidate: meta("Midnight Drive", album: "Coastlines")
        )
        XCTAssertEqual(fuzzyAlbum.verdict, .sameRecording)
    }

    func testIsSameRecording() {
        XCTAssertTrue(RecordingMetadataVerifier.isSameRecording(meta("Midnight Drive"), meta("Midnight Drive")))
        XCTAssertFalse(RecordingMetadataVerifier.isSameRecording(meta("Midnight Drive"), meta("Midnight Drive (Live)")))
        XCTAssertFalse(RecordingMetadataVerifier.isSameRecording(meta("Midnight Drive", durationMs: nil), meta("Midnight Drive", durationMs: nil)))
    }

    // MARK: - Recommendations

    func testVerifyRecommendationsDropsVersionSubstitutionsAndDuplicates() {
        let seed = song("seed-1", "Midnight Drive", "Neon Coast")
        let liveVersion = song("cat-live", "Midnight Drive (Live)", "Neon Coast", "3:05")
        let sameRecording = song("cat-same", "Midnight Drive", "Neon Coast")
        let otherSong = song("cat-other", "Solar Winds", "Nova Reyes", "4:00")
        let sameTitleOtherArtist = song("cat-cover", "Midnight Drive", "Nova Reyes")
        let noTitle = song("cat-blank", "", "Neon Coast")

        let (kept, excluded) = RecordingMetadataVerifier.verifyRecommendations(
            [liveVersion, sameRecording, otherSong, sameTitleOtherArtist, noTitle], againstSeeds: [seed]
        )
        XCTAssertEqual(kept.map(\.videoId), ["cat-other", "cat-cover"])
        XCTAssertEqual(Set(excluded.map(\.song.videoId)), ["cat-live", "cat-same", "cat-blank"])
        XCTAssertTrue(excluded.first { $0.song.videoId == "cat-live" }?.reason.contains("different version") ?? false)
        XCTAssertTrue(excluded.first { $0.song.videoId == "cat-same" }?.reason.contains("same recording") ?? false)
        XCTAssertTrue(excluded.first { $0.song.videoId == "cat-blank" }?.reason.contains("couldn't be verified") ?? false)
    }

    func testVerifyRecommendationsKeepsEverythingWithoutSeeds() {
        let (kept, excluded) = RecordingMetadataVerifier.verifyRecommendations(
            [song("a", "Midnight Drive", "Neon Coast")], againstSeeds: []
        )
        XCTAssertEqual(kept.count, 1)
        XCTAssertTrue(excluded.isEmpty)
    }

    // MARK: - Library Intelligence integration

    private struct StubSource: RecommendationCatalogSource {
        var songs: [Song]
        func radio(after song: Song) async throws -> [Song] { [] }
        func searchSongs(_ query: String) async throws -> [Song] { songs }
    }

    private func makeStore() -> (LibraryStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (LibraryStore(directory: dir), dir)
    }

    func testSearchWithIntelligenceExcludesVersionSubstitutionOfSeed() async {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let seed = song("seed-1", "Midnight Drive", "Neon Coast")
        // Three spaced-out plays plus a like: the seed is the top taste-profile seed.
        for hoursAgo in [72, 48, 24] {
            store.recordPlay(seed, at: Date().addingTimeInterval(TimeInterval(-hoursAgo * 3600)))
        }
        store.toggleLike(seed)

        let liveVersion = song("cat-live", "Midnight Drive (Live)", "Neon Coast", "3:05")
        let otherSong = song("cat-other", "Solar Winds", "Nova Reyes", "4:00")
        let result = await LibraryIntelligence.searchWithIntelligence(
            "recommend songs like Midnight Drive", in: store, source: StubSource(songs: [liveVersion, otherSong])
        )
        XCTAssertEqual(result.recommendedSongs.map(\.videoId), ["cat-other"])
        XCTAssertEqual(result.excludedRecommendations.map(\.song.videoId), ["cat-live"])
        XCTAssertTrue(result.excludedRecommendations.first?.reason.contains("different version") ?? false)
        XCTAssertFalse(result.generatedPlaylists.flatMap(\.songs).contains { $0.videoId == "cat-live" })
    }

    func testGenerateActivityPlaylistsWithVerificationDropsSubstitutions() async {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let seed = song("seed-1", "Midnight Drive", "Neon Coast")
        for hoursAgo in [72, 48, 24] {
            store.recordPlay(seed, at: Date().addingTimeInterval(TimeInterval(-hoursAgo * 3600)))
        }
        store.toggleLike(seed)

        let liveVersion = song("cat-live", "Midnight Drive (Live)", "Neon Coast", "3:05")
        let otherSong = song("cat-other", "Solar Winds", "Nova Reyes", "4:00")
        let (mixes, excluded) = await LibraryIntelligence.generateActivityPlaylistsWithVerification(
            for: store, source: StubSource(songs: [liveVersion, otherSong])
        )
        let freshTypes: Set<IntelligentMixType> = [.recommendedForYou, .discoveryMix, .activityMix, .artistRadioMix, .genreExplorerMix]
        for mix in mixes where freshTypes.contains(mix.type) {
            XCTAssertFalse(mix.songs.contains { $0.videoId == "cat-live" }, "\(mix.title) still holds the live version")
        }
        XCTAssertTrue(excluded.contains { $0.song.videoId == "cat-live" })
        XCTAssertTrue(excluded.contains { $0.reason.contains("different version") })
    }
}
