import Foundation
import Testing
@testable import OpenTuneCore

private func track(_ id: String, artist: String = "Daft Punk", albumId: String? = nil, album: String? = nil) -> Song {
    Song(videoId: id, title: "Title \(id)", artist: artist, albumId: albumId, albumName: album)
}

@Test func motionPreferenceDefaultsToWiFiAndDecodesStoredValues() {
    #expect(MotionArtworkPreference(stored: nil) == .wifiOnly)
    #expect(MotionArtworkPreference(stored: "garbage") == .wifiOnly)
    #expect(MotionArtworkPreference(stored: "off") == .off)
    #expect(MotionArtworkPreference(stored: "always") == .always)
    #expect(!MotionArtworkPreference.off.isEnabled)
    #expect(MotionArtworkPreference.wifiOnly.isEnabled)
}

@Test func motionPlaysOnlyWhenEveryConditionAllowsIt() {
    #expect(MotionArtworkPolicy.canPlay(MotionArtworkEnvironment()))
    #expect(MotionArtworkPolicy.pauseReason(MotionArtworkEnvironment(preference: .off)) == .preferenceOff)
    #expect(MotionArtworkPolicy.pauseReason(MotionArtworkEnvironment(reduceMotion: true)) == .reduceMotion)
    #expect(MotionArtworkPolicy.pauseReason(MotionArtworkEnvironment(videoAutoplayEnabled: false)) == .videoAutoplayOff)
    #expect(MotionArtworkPolicy.pauseReason(MotionArtworkEnvironment(lowPowerMode: true)) == .lowPowerMode)
    #expect(MotionArtworkPolicy.pauseReason(MotionArtworkEnvironment(thermalStateRaw: 1)) == nil)
    #expect(MotionArtworkPolicy.pauseReason(MotionArtworkEnvironment(thermalStateRaw: 2)) == .thermalPressure)
    #expect(MotionArtworkPolicy.pauseReason(MotionArtworkEnvironment(thermalStateRaw: 3)) == .thermalPressure)
    #expect(MotionArtworkPolicy.pauseReason(MotionArtworkEnvironment(memoryPressured: true)) == .memoryPressure)
    #expect(MotionArtworkPolicy.pauseReason(MotionArtworkEnvironment(isVisible: false)) == .notVisible)
    #expect(MotionArtworkPolicy.pauseReason(MotionArtworkEnvironment(isCovered: true)) == .covered)
    #expect(MotionArtworkPolicy.pauseReason(MotionArtworkEnvironment(isSceneActive: false)) == .sceneInactive)
}

@Test func motionPauseReasonsFollowPriorityAndOnlySceneInactivityKeepsThePlayer() {
    let everything = MotionArtworkEnvironment(
        preference: .off, reduceMotion: true, videoAutoplayEnabled: false, lowPowerMode: true,
        thermalStateRaw: 3, memoryPressured: true, isVisible: false, isCovered: true, isSceneActive: false
    )
    #expect(MotionArtworkPolicy.pauseReason(everything) == .preferenceOff)
    #expect(MotionArtworkPolicy.pauseReason(MotionArtworkEnvironment(reduceMotion: true, isSceneActive: false)) == .reduceMotion)
    #expect(MotionArtworkPolicy.keepsPlayerWhilePaused(.sceneInactive))
    for reason in MotionArtworkPauseReason.allCases where reason != .sceneInactive {
        #expect(!MotionArtworkPolicy.keepsPlayerWhilePaused(reason))
    }
    #expect(!MotionArtworkPolicy.keepsPlayerWhilePaused(nil))
}

@Test func motionDiscoveryHonoursPreferenceAndNetworkOnlyForRemoteSources() {
    let wifi = NetworkStatus(isConnected: true, connectionType: .wifi)
    let cellular = NetworkStatus(isConnected: true, connectionType: .cellular, isExpensive: true)
    let hotspot = NetworkStatus(isConnected: true, connectionType: .wifi, isExpensive: true)
    let lowData = NetworkStatus(isConnected: true, connectionType: .wifi, isConstrained: true)

    for network in [wifi, cellular, hotspot, lowData, .offline] {
        #expect(MotionArtworkPolicy.canDiscover(preference: .wifiOnly, requiresNetwork: false, network: network))
        #expect(MotionArtworkPolicy.canDiscover(preference: .always, requiresNetwork: false, network: network))
        #expect(!MotionArtworkPolicy.canDiscover(preference: .off, requiresNetwork: false, network: network))
        #expect(!MotionArtworkPolicy.canDiscover(preference: .off, requiresNetwork: true, network: network))
    }
    #expect(MotionArtworkPolicy.canDiscover(preference: .wifiOnly, requiresNetwork: true, network: wifi))
    #expect(!MotionArtworkPolicy.canDiscover(preference: .wifiOnly, requiresNetwork: true, network: cellular))
    #expect(!MotionArtworkPolicy.canDiscover(preference: .wifiOnly, requiresNetwork: true, network: hotspot))
    #expect(MotionArtworkPolicy.canDiscover(preference: .always, requiresNetwork: true, network: cellular))
    #expect(!MotionArtworkPolicy.canDiscover(preference: .always, requiresNetwork: true, network: lowData))
    #expect(!MotionArtworkPolicy.canDiscover(preference: .always, requiresNetwork: true, network: .offline))
}

@Test func embeddedExtractionYieldsToPowerThermalAndMemory() {
    #expect(MotionArtworkPolicy.canExtractEmbedded(lowPowerMode: false, thermalStateRaw: 1, memoryPressured: false))
    #expect(!MotionArtworkPolicy.canExtractEmbedded(lowPowerMode: true, thermalStateRaw: 0, memoryPressured: false))
    #expect(!MotionArtworkPolicy.canExtractEmbedded(lowPowerMode: false, thermalStateRaw: 2, memoryPressured: false))
    #expect(!MotionArtworkPolicy.canExtractEmbedded(lowPowerMode: false, thermalStateRaw: 0, memoryPressured: true))
}

@Test func motionKeysNormalizeNamesAndPreferTheSongOverride() {
    #expect(MotionArtworkPolicy.normalize("  Beyoncé — RENAISSANCE (Deluxe)! ") == "beyonce renaissance deluxe")
    #expect(MotionArtworkPolicy.normalize("!!!").isEmpty)
    #expect(MotionArtworkPolicy.primaryArtist("Daft Punk, Pharrell Williams & Nile Rodgers") == "daft punk")
    #expect(MotionArtworkPolicy.primaryArtist("Calvin Harris feat. Rihanna") == "calvin harris")
    #expect(MotionArtworkPolicy.primaryArtist("AC/DC") == "ac dc")
    #expect(MotionArtworkPolicy.primaryArtist("& Friends") == "friends")

    let full = track("v1", artist: "Daft Punk & Pharrell Williams", albumId: "MPREb_1", album: "Random Access Memories")
    #expect(MotionArtworkPolicy.lookupKeys(for: full) == ["song:v1", "album:MPREb_1", "albumname:daft punk|random access memories"])
    #expect(MotionArtworkPolicy.lookupKeys(for: track("v2")) == ["song:v2"])
    #expect(MotionArtworkPolicy.albumNameKey(artist: "Daft Punk", album: "  ") == nil)
    #expect(MotionArtworkPolicy.albumNameKey(artist: "", album: "Discovery") == nil)
    #expect(MotionArtworkPolicy.albumKey(albumId: " ") == nil)
    #expect(MotionArtworkPolicy.songKey("") == nil)
    #expect(
        MotionArtworkPolicy.albumNameKey(artist: "DAFT PUNK", album: "Random Access Memories")
            == MotionArtworkPolicy.albumNameKey(artist: "Daft Punk, Julian Casablancas", album: "random  access memories")
    )
}

@Test func albumPageKeysCoverBrowseIdTrackAlbumIdsAndNames() {
    let songs = [
        track("a", albumId: "MPREb_1", album: "Discovery"),
        track("b", artist: "Daft Punk, Romanthony", albumId: "MPREb_1", album: "Discovery"),
        track("c")
    ]
    let keys = MotionArtworkPolicy.albumKeys(browseId: "MPREb_page", title: "Discovery", songs: songs)
    #expect(keys == ["album:MPREb_page", "album:MPREb_1", "albumname:daft punk|discovery"])
    #expect(!Set(keys).isDisjoint(with: MotionArtworkPolicy.lookupKeys(for: songs[1])))
    #expect(MotionArtworkPolicy.albumKeys(browseId: nil, title: nil, songs: []).isEmpty)
    let untagged = MotionArtworkPolicy.albumKeys(browseId: "MPREb_x", title: "Homework", songs: [track("d")])
    #expect(untagged == ["album:MPREb_x", "albumname:daft punk|homework"])
}

@Test func cacheKeysAreStableFileSafeAndSensitiveToEveryInput() {
    let key = MotionArtworkPolicy.cacheKey(source: .embedded, identifier: "local-1234.m4a", fingerprint: "10-20")
    #expect(key == MotionArtworkPolicy.cacheKey(source: .embedded, identifier: "local-1234.m4a", fingerprint: "10-20"))
    #expect(key != MotionArtworkPolicy.cacheKey(source: .embedded, identifier: "local-1234.m4a", fingerprint: "11-20"))
    #expect(key != MotionArtworkPolicy.cacheKey(source: .embedded, identifier: "local-9999.m4a", fingerprint: "10-20"))
    #expect(key != MotionArtworkPolicy.cacheKey(source: .userSupplied, identifier: "local-1234.m4a", fingerprint: "10-20"))
    #expect(key.hasPrefix("embedded-"))
    #expect(key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
    #expect(MotionArtworkPolicy.stableHash("") == "cbf29ce484222325")
    #expect(MotionArtworkPolicy.stableHash("a") == "af63dc4c8601ec8c")
    #expect(MotionArtworkPolicy.stableHash("a").count == 16)
    #expect(MotionArtworkPolicy.fingerprint(byteCount: 42, modifiedAt: Date(timeIntervalSince1970: 99.4)) == "42-99")
    #expect(MotionArtworkPolicy.fingerprint(byteCount: 42, modifiedAt: nil) == "42-0")
    #expect(MotionArtworkPolicy.artworkID(assetID: "abc") == "opentune.motion.abc")
}

@Test func loopsAreTrimmedAndTooShortOrStillSourcesAreRejected() {
    #expect(MotionArtworkPolicy.loopDuration(assetSeconds: 0.2) == nil)
    #expect(MotionArtworkPolicy.loopDuration(assetSeconds: .nan) == nil)
    #expect(MotionArtworkPolicy.loopDuration(assetSeconds: .infinity) == nil)
    #expect(MotionArtworkPolicy.loopDuration(assetSeconds: 8) == 8)
    #expect(MotionArtworkPolicy.loopDuration(assetSeconds: 240) == 30)
    #expect(!MotionArtworkPolicy.isMoving(frameCount: 1, seconds: 12))
    #expect(!MotionArtworkPolicy.isMoving(frameCount: 40, seconds: 0.1))
    #expect(MotionArtworkPolicy.isMoving(frameCount: 40, seconds: 2))
    #expect(MotionArtworkPolicy.frameRate(nominal: 60) == 30)
    #expect(MotionArtworkPolicy.frameRate(nominal: 24) == 24)
    #expect(MotionArtworkPolicy.frameRate(nominal: 0) == 30)
    #expect(MotionArtworkPolicy.frameRate(nominal: .nan) == 30)
}

@Test func renderSizeIsSquareEvenCappedAndFlagsTranscodes() {
    let landscape = MotionArtworkPolicy.renderSize(width: 3840, height: 2160)
    #expect(landscape == MotionArtworkRenderSize(side: 1024, scale: 1024.0 / 2160.0, needsTranscode: true))
    let smallSquare = MotionArtworkPolicy.renderSize(width: 600, height: 600)
    #expect(smallSquare == MotionArtworkRenderSize(side: 600, scale: 1, needsTranscode: false))
    let odd = MotionArtworkPolicy.renderSize(width: 501, height: 777)
    #expect(odd?.side == 500)
    #expect(odd?.needsTranscode == true)
    #expect(MotionArtworkPolicy.renderSize(width: 2000, height: 2000, maximumSide: 720)?.side == 720)
    #expect(MotionArtworkPolicy.renderSize(width: 64, height: 900) == nil)
    #expect(MotionArtworkPolicy.renderSize(width: .nan, height: 900) == nil)
}

@Test func negativeAnswersExpireAndStayBounded() throws {
    let start = Date(timeIntervalSince1970: 1_000_000)
    var cache = MotionArtworkNegativeCache()
    cache.record("a", now: start)
    #expect(cache.isKnownMissing("a", now: start.addingTimeInterval(60)))
    #expect(!cache.isKnownMissing("b", now: start))
    #expect(cache.isKnownMissing("a", now: start.addingTimeInterval(MotionArtworkPolicy.negativeTTL - 1)))
    #expect(!cache.isKnownMissing("a", now: start.addingTimeInterval(MotionArtworkPolicy.negativeTTL)))
    #expect(!cache.isKnownMissing("a", now: start.addingTimeInterval(-5)))

    cache.record("b", now: start.addingTimeInterval(MotionArtworkPolicy.negativeTTL + 10))
    #expect(cache.entries.keys.sorted() == ["b"])
    cache.forget("b")
    #expect(cache.entries.isEmpty)

    for index in 0..<10 { cache.entries["k\(index)"] = start.addingTimeInterval(Double(index)) }
    cache.prune(now: start.addingTimeInterval(20), limit: 3)
    #expect(cache.entries.keys.sorted() == ["k7", "k8", "k9"])

    let encoder = JSONEncoder()
    let decoded = try JSONDecoder().decode(MotionArtworkNegativeCache.self, from: encoder.encode(cache))
    #expect(decoded == cache)
    #expect(try JSONDecoder().decode(MotionArtworkNegativeCache.self, from: Data("{}".utf8)).entries.isEmpty)
}

@Test func userIndexMatchesByKeyOrderReplacesAndDecodesAdditively() throws {
    func record(_ id: String, _ keys: [String]) -> MotionArtworkRecord {
        MotionArtworkRecord(
            id: id, keys: keys, title: id, videoFileName: "\(id).mp4", previewFileName: "\(id).jpg",
            durationSeconds: 8, pixelSide: 720, byteCount: 1_000, addedAt: Date(timeIntervalSince1970: 5)
        )
    }
    var index = MotionArtworkIndex()
    #expect(index.insert(record("album", ["album:1", "albumname:daft punk|discovery"])).isEmpty)
    #expect(index.insert(record("song", ["song:v1"])).isEmpty)

    let song = Song(videoId: "v1", title: "One More Time", artist: "Daft Punk", albumId: "1", albumName: "Discovery")
    #expect(index.record(matching: MotionArtworkPolicy.lookupKeys(for: song))?.id == "song")
    let sibling = Song(videoId: "v2", title: "Aerodynamic", artist: "Daft Punk", albumName: "Discovery")
    #expect(index.record(matching: MotionArtworkPolicy.lookupKeys(for: sibling))?.id == "album")
    #expect(index.record(matching: ["album:404"]) == nil)

    let replaced = index.insert(record("album2", ["album:1"]))
    #expect(replaced.map(\.id) == ["album"])
    #expect(index.records.map(\.id) == ["song", "album2"])
    #expect(index.remove(keys: ["song:v1", "album:404"]).map(\.id) == ["song"])
    #expect(index.remove(keys: ["song:v1"]).isEmpty)

    let roundTrip = try JSONDecoder().decode(MotionArtworkIndex.self, from: JSONEncoder().encode(index))
    #expect(roundTrip == index)
    let legacy = try JSONDecoder().decode(MotionArtworkIndex.self, from: Data(#"{"records":[{"id":"x","videoFileName":"x.mp4"}]}"#.utf8))
    #expect(legacy.records.first?.keys == [])
    #expect(legacy.records.first?.previewFileName == nil)
    #expect(try JSONDecoder().decode(MotionArtworkIndex.self, from: Data("{}".utf8)).records.isEmpty)
}
