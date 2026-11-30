import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import OpenTuneCore

/** Test-only URLProtocol that answers Spotify requests from a handler. */
final class SpotifyStubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var body: Data
        init(_ status: Int = 200, _ body: String, headers: [String: String] = [:]) {
            self.status = status
            self.body = Data(body.utf8)
            self.headers = headers
        }
    }

    typealias Handler = @Sendable (URLRequest) -> Reply

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?
    nonisolated(unsafe) private static var recorded: [URLRequest] = []

    static func install(_ newHandler: @escaping Handler) {
        lock.lock(); defer { lock.unlock() }
        handler = newHandler
        recorded = []
    }

    static var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SpotifyStubURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recorded.append(request)
        let handler = Self.handler
        Self.lock.unlock()
        let reply = handler?(request) ?? Reply(500, "{}")
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/** Fixtures modeled on the documented example responses (only the fields OpenTune reads, plus noise). */
enum SpotifyFixtures {
    static func track(_ id: String, _ name: String, artists: [String] = ["Artist"], isrc: String? = "USRC17607839",
                      album: String = "Album", release: String = "1981-12", duration: Int = 200_000, explicit: Bool = false,
                      linkedFrom: String? = nil) -> String {
        let artistJSON = artists.map { #"{"external_urls":{"spotify":"x"},"href":"x","id":"a","name":"\#($0)","type":"artist","uri":"spotify:artist:a"}"# }.joined(separator: ",")
        let isrcJSON = isrc.map { #","external_ids":{"isrc":"\#($0)","ean":"e","upc":"u"}"# } ?? ""
        let linked = linkedFrom.map { #","linked_from":{"id":"\#($0)","uri":"spotify:track:\#($0)"}"# } ?? ""
        return #"{"album":{"album_type":"album","total_tracks":9,"id":"2up3OPMp9Tb4dAKM2erWXQ","images":[{"url":"https://i.scdn.co/image/x","height":300,"width":300}],"name":"\#(album)","release_date":"\#(release)","release_date_precision":"month","type":"album","uri":"spotify:album:2up3OPMp9Tb4dAKM2erWXQ","artists":[\#(artistJSON)]},"artists":[\#(artistJSON)],"disc_number":1,"duration_ms":\#(duration),"explicit":\#(explicit)\#(isrcJSON),"href":"x","id":"\#(id)","is_playable":true\#(linked),"name":"\#(name)","track_number":1,"type":"track","uri":"spotify:track:\#(id)","is_local":false}"#
    }

    static func playlistItem(_ content: String, isLocal: Bool = false) -> String {
        #"{"added_at":"2024-01-01T00:00:00Z","added_by":{"id":"u","type":"user","uri":"spotify:user:u"},"is_local":\#(isLocal),"item":\#(content)}"#
    }

    static func page(_ items: [String], next: String?, total: Int) -> String {
        let nextJSON = next.map { "\"\($0)\"" } ?? "null"
        return #"{"href":"https://api.spotify.com/v1/x","limit":50,"next":\#(nextJSON),"offset":0,"previous":null,"total":\#(total),"items":[\#(items.joined(separator: ","))]}"#
    }

    static let episode = #"{"audio_preview_url":null,"description":"d","duration_ms":1000,"explicit":false,"id":"ep1","name":"An Episode","type":"episode","uri":"spotify:episode:ep1","show":{"name":"Show"}}"#

    static let localFile = #"{"album":{"name":"My Tapes","release_date":null},"artists":[{"name":"Me"}],"duration_ms":123000,"explicit":false,"external_ids":{},"id":null,"is_local":true,"name":"Garage Demo","type":"track","uri":"spotify:local:Me:My+Tapes:Garage+Demo:123"}"#
}

final class SpotifyWebAPITests: XCTestCase {
    private func api(retry: RetryPolicy = SpotifyWebAPI.defaultRetryPolicy, token: @escaping @Sendable () async throws -> String = { "TOKEN" },
                     invalidate: @escaping @Sendable () async -> Void = {}, sleeps: SpotifyTestBox<[TimeInterval]>? = nil) -> SpotifyWebAPI {
        SpotifyWebAPI(session: SpotifyStubURLProtocol.session(), tokenProvider: token, retry: retry, invalidateToken: invalidate,
                      sleep: { seconds in await sleeps?.append(seconds) })
    }

    func testPlaylistsFollowNextThroughThreePages() async throws {
        let base = "https://api.spotify.com/v1/me/playlists"
        SpotifyStubURLProtocol.install { request in
            let url = request.url!.absoluteString
            func playlist(_ id: String) -> String {
                #"{"collaborative":false,"description":"Best &amp; brightest <a href=\"spotify:playlist:1\">here</a>","id":"\#(id)","images":[{"url":"https://img/\#(id)","height":null,"width":null}],"name":"List \#(id)","owner":{"id":"owner1","display_name":"Owner One","type":"user"},"public":true,"snapshot_id":"s","items":{"href":"h","total":12},"tracks":{"href":"h","total":12},"type":"playlist","uri":"spotify:playlist:\#(id)"}"#
            }
            if url.hasPrefix(base + "?") && url.contains("limit=50") && !url.contains("offset") {
                return .init(200, SpotifyFixtures.page([playlist("p1"), playlist("p2")], next: base + "?offset=2&limit=50", total: 5))
            } else if url.contains("offset=2") {
                return .init(200, SpotifyFixtures.page([playlist("p3"), playlist("p4")], next: base + "?offset=4&limit=50", total: 5))
            } else if url.contains("offset=4") {
                return .init(200, SpotifyFixtures.page([playlist("p5")], next: nil, total: 5))
            }
            return .init(404, "{}")
        }
        let playlists = try await api().playlists()
        XCTAssertEqual(playlists.map(\.id), ["p1", "p2", "p3", "p4", "p5"])
        XCTAssertEqual(playlists[0].name, "List p1")
        XCTAssertEqual(playlists[0].description, "Best & brightest here")
        XCTAssertEqual(playlists[0].ownerName, "Owner One")
        XCTAssertEqual(playlists[0].artworkURL, "https://img/p1")
        XCTAssertEqual(playlists[0].reportedTrackCount, 12)
        XCTAssertEqual(playlists[0].kind, .playlist)
        XCTAssertEqual(SpotifyStubURLProtocol.requests.count, 3)
        XCTAssertEqual(SpotifyStubURLProtocol.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer TOKEN")
    }

    func testNextOnAnotherHostIsNotFollowed() async throws {
        SpotifyStubURLProtocol.install { _ in
            .init(200, SpotifyFixtures.page([#"{"id":"p1","name":"A"}"#], next: "https://evil.example/steal", total: 2))
        }
        let playlists = try await api().playlists()
        XCTAssertEqual(playlists.count, 1)
        XCTAssertEqual(SpotifyStubURLProtocol.requests.count, 1)
    }

    func testPlaylistItemsCurrentSchema() async throws {
        let id = "3cEYpjA9oz9GiPac4AsH4n"
        SpotifyStubURLProtocol.install { request in
            let items = [
                SpotifyFixtures.playlistItem(SpotifyFixtures.track("4uLU6hMCjMI75M1A2tKUQC", "Never Gonna", artists: ["Rick Astley", "Guest"], isrc: "gb-ayr-87-00001", explicit: true)),
                SpotifyFixtures.playlistItem(SpotifyFixtures.episode),
                #"{"added_at":null,"added_by":null,"is_local":false,"item":null}"#,
                SpotifyFixtures.playlistItem(SpotifyFixtures.localFile, isLocal: true),
                SpotifyFixtures.playlistItem(SpotifyFixtures.track("6rqhFgbbKwnb9MLmUQDhG6", "Relinked", linkedFrom: "1aaaaaaaaaaaaaaaaaaaaa")),
                // Deprecated `track` only (older shape) is still read.
                #"{"is_local":false,"track":\#(SpotifyFixtures.track("4uLU6hMCjMI75M1A2tKUQC", "Never Gonna"))}"#,
            ]
            return .init(200, SpotifyFixtures.page(items, next: nil, total: 6))
        }
        let list = try await api().playlistItems(id: id)
        let request = try XCTUnwrap(SpotifyStubURLProtocol.requests.first?.url)
        XCTAssertEqual(request.path, "/v1/playlists/\(id)/items")
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["limit"], "50")
        XCTAssertEqual(query["additional_types"], "track")
        XCTAssertEqual(query["fields"], SpotifyWebAPI.playlistItemFields)

        XCTAssertEqual(list.tracks.count, 4)
        XCTAssertEqual(list.skippedEpisodes, 1)
        XCTAssertEqual(list.skippedUnavailable, 1)
        XCTAssertEqual(list.localFiles, 1)
        XCTAssertEqual(list.reportedTotal, 6)
        XCTAssertEqual(list.tracks.map(\.position), [0, 1, 2, 3])

        let first = list.tracks[0]
        XCTAssertEqual(first.title, "Never Gonna")
        XCTAssertEqual(first.artists, ["Rick Astley", "Guest"])
        XCTAssertEqual(first.album, "Album")
        XCTAssertEqual(first.releaseDate, "1981-12")
        XCTAssertEqual(first.durationMs, 200_000)
        XCTAssertEqual(first.isExplicit, true)
        XCTAssertEqual(first.identifiers.isrc, "GBAYR8700001")
        XCTAssertEqual(first.identifiers.providerIds, ["spotify": "4uLU6hMCjMI75M1A2tKUQC"])
        XCTAssertEqual(first.identifiers.sourceURL, "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC")

        let local = list.tracks[1]
        XCTAssertEqual(local.title, "Garage Demo")
        XCTAssertEqual(local.artists, ["Me"])
        XCTAssertEqual(local.album, "My Tapes")
        XCTAssertTrue(local.identifiers.providerIds.isEmpty)
        XCTAssertNil(local.identifiers.isrc)

        XCTAssertEqual(list.tracks[2].identifiers.providerIds, ["spotify": "6rqhFgbbKwnb9MLmUQDhG6", "spotify.linkedFrom": "1aaaaaaaaaaaaaaaaaaaaa"])
        // The same song twice keeps distinct ids.
        XCTAssertNotEqual(list.tracks[0].id, list.tracks[3].id)
        XCTAssertEqual(Set(list.tracks.map(\.id)).count, 4)
    }

    func testSavedTracksAndAlbumsWithNestedPaging() async throws {
        SpotifyStubURLProtocol.install { request in
            let url = request.url!
            switch url.path {
            case "/v1/me/tracks":
                let saved = #"{"added_at":"2024-01-01T00:00:00Z","track":\#(SpotifyFixtures.track("4uLU6hMCjMI75M1A2tKUQC", "Liked"))}"#
                return .init(200, SpotifyFixtures.page([saved, #"{"added_at":"x","track":null}"#], next: nil, total: 2))
            case "/v1/me/albums":
                let simplified = #"{"artists":[{"name":"Band"}],"disc_number":1,"duration_ms":1000,"explicit":false,"id":"t1aaaaaaaaaaaaaaaaaaaa","name":"Track One","track_number":1,"type":"track","uri":"spotify:track:t1","is_local":false}"#
                let album = #"{"added_at":"x","album":{"album_type":"album","total_tracks":2,"id":"alb1","images":[{"url":"https://img/alb1"}],"name":"Big Album","release_date":"2001-05-01","artists":[{"name":"Band"}],"tracks":\#(SpotifyFixtures.page([simplified], next: "https://api.spotify.com/v1/albums/alb1/tracks?offset=1&limit=50", total: 2))}}"#
                return .init(200, SpotifyFixtures.page([album], next: nil, total: 1))
            case "/v1/albums/alb1/tracks":
                let simplified = #"{"artists":[{"name":"Band"}],"duration_ms":2000,"explicit":true,"id":"t2aaaaaaaaaaaaaaaaaaaa","name":"Track Two","type":"track","is_local":false}"#
                return .init(200, SpotifyFixtures.page([simplified], next: nil, total: 2))
            default:
                return .init(404, "{}")
            }
        }
        let api = api()
        let liked = try await api.savedTracks()
        XCTAssertEqual(liked.tracks.map(\.title), ["Liked"])
        XCTAssertEqual(liked.skippedUnavailable, 1)

        let albums = try await api.savedAlbums()
        XCTAssertEqual(albums.count, 1)
        let album = albums[0]
        XCTAssertEqual(album.id, "spotify:album:alb1")
        XCTAssertEqual(album.kind, .album)
        XCTAssertEqual(album.ownerName, "Band")
        XCTAssertEqual(album.reportedTrackCount, 2)
        XCTAssertEqual(album.tracks?.map(\.title), ["Track One", "Track Two"])
        XCTAssertEqual(album.tracks?.map(\.position), [0, 1])
        XCTAssertEqual(album.tracks?.first?.album, "Big Album")
        XCTAssertEqual(album.tracks?.last?.releaseDate, "2001-05-01")
        XCTAssertEqual(SpotifyNormalizer.albumID(fromPlaylistID: album.id), "alb1")
    }

    func testUnauthorizedRefreshesOnceThenRetries() async throws {
        let invalidations = SpotifyTestCounter()
        let tokens = SpotifyTestCounter()
        SpotifyStubURLProtocol.install { request in
            request.value(forHTTPHeaderField: "Authorization") == "Bearer T2"
                ? .init(200, #"{"id":"user1","display_name":"Dylan","account_id":"acc"}"#)
                : .init(401, #"{"error":{"status":401,"message":"The access token expired"}}"#)
        }
        let api = api(token: {
            await tokens.increment()
            return await tokens.value == 1 ? "T1" : "T2"
        }, invalidate: { await invalidations.increment() })
        let user = try await api.currentUser()
        XCTAssertEqual(user, SpotifyUser(id: "user1", accountID: "acc", displayName: "Dylan"))
        let count = await invalidations.value
        XCTAssertEqual(count, 1)
        XCTAssertEqual(SpotifyStubURLProtocol.requests.count, 2)
    }

    func testRepeatedUnauthorizedFails() async {
        SpotifyStubURLProtocol.install { _ in .init(401, #"{"error":{"status":401,"message":"Invalid access token"}}"#) }
        await assertThrows(.notAuthorized(provider: .spotify)) { _ = try await self.api().currentUser() }
        XCTAssertEqual(SpotifyStubURLProtocol.requests.count, 2)
    }

    func testRateLimitHonoursRetryAfterThenSucceeds() async throws {
        let calls = SpotifyTestCounter()
        let sleeps = SpotifyTestBox<[TimeInterval]>([])
        SpotifyStubURLProtocol.install { _ in
            let n = calls.syncIncrement()
            return n == 1
                ? .init(429, #"{"error":{"status":429,"message":"API rate limit exceeded"}}"#, headers: ["Retry-After": "3"])
                : .init(200, #"{"id":"user1","display_name":null}"#)
        }
        let user = try await api(sleeps: sleeps).currentUser()
        XCTAssertEqual(user.id, "user1")
        XCTAssertNil(user.displayName)
        let waited = await sleeps.value
        XCTAssertEqual(waited, [3])
    }

    func testRateLimitGivesUpWhenRetryAfterIsTooLong() async {
        SpotifyStubURLProtocol.install { _ in
            .init(429, #"{"error":{"status":429,"message":"Too many requests","reason":"QUOTA_EXCEEDED"}}"#, headers: ["Retry-After": "3600"])
        }
        await assertThrows(.rateLimited(retryAfterSeconds: 3600)) { _ = try await self.api().currentUser() }
        XCTAssertEqual(SpotifyStubURLProtocol.requests.count, 1)
    }

    func testForbiddenMapping() async {
        SpotifyStubURLProtocol.install { _ in
            .init(403, #"{"error":{"status":403,"message":"Check settings on developer.spotify.com/dashboard, the user may not be registered."}}"#)
        }
        await assertThrows(.providerUnavailable(provider: .spotify, reason: SpotifyConfiguration.notAllowlistedMessage)) {
            _ = try await self.api().currentUser()
        }
        SpotifyStubURLProtocol.install { _ in .init(403, #"{"error":{"status":403,"message":"Forbidden"}}"#) }
        await assertThrows(.privateOrInaccessible("This playlist")) { _ = try await self.api().playlistItems(id: "abc123") }
        SpotifyStubURLProtocol.install { _ in .init(404, #"{"error":{"status":404,"message":"Resource not found"}}"#) }
        await assertThrows(.notFound("This playlist")) { _ = try await self.api().playlist(id: "abc123") }
        await assertThrows(.notFound("This Spotify item")) { _ = try await self.api().playlist(id: "../me") }
    }

    func testServerErrorsRetryThenFail() async {
        let sleeps = SpotifyTestBox<[TimeInterval]>([])
        SpotifyStubURLProtocol.install { _ in .init(503, "{}") }
        let policy = RetryPolicy(maxRetries: 2, baseDelay: 1, maxDelay: 4, jitter: 0)
        do {
            _ = try await api(retry: policy, sleeps: sleeps).currentUser()
            XCTFail("expected failure")
        } catch {
            guard case TransferError.network = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(SpotifyStubURLProtocol.requests.count, 3)
        let waited = await sleeps.value
        XCTAssertEqual(waited, [1, 2])
    }

    func testCancellation() async {
        SpotifyStubURLProtocol.install { _ in .init(200, SpotifyFixtures.page([], next: nil, total: 0)) }
        let api = api()
        let task = Task { () -> TransferError? in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await api.playlists()
                return nil
            } catch {
                return error as? TransferError
            }
        }
        let error = await task.value
        XCTAssertEqual(error, .cancelled)
        XCTAssertEqual(SpotifyStubURLProtocol.requests.count, 0)
    }

    func testTokenProviderFailureIsNotAuthorized() async {
        SpotifyStubURLProtocol.install { _ in .init(200, "{}") }
        await assertThrows(.notAuthorized(provider: .spotify)) {
            _ = try await self.api(token: { throw TransferError.notAuthorized(provider: .spotify) }).currentUser()
        }
        XCTAssertEqual(SpotifyStubURLProtocol.requests.count, 0)
    }

    func testAuthClientExchange() async throws {
        SpotifyStubURLProtocol.install { request in
            guard request.url?.absoluteString == "https://accounts.spotify.com/api/token" else { return .init(404, "{}") }
            return .init(200, #"{"access_token":"A","token_type":"Bearer","scope":"user-library-read","expires_in":3600,"refresh_token":"R"}"#)
        }
        let now = Date(timeIntervalSince1970: 5000)
        let client = SpotifyAuthClient(clientID: "cid", redirectURI: URL(string: "com.x://cb")!, session: SpotifyStubURLProtocol.session(), now: { now })
        let token = try await client.exchange(code: "C", codeVerifier: "V")
        XCTAssertEqual(token, SpotifyToken(accessToken: "A", refreshToken: "R", expiresAt: now.addingTimeInterval(3600), scopes: ["user-library-read"]))

        SpotifyStubURLProtocol.install { _ in .init(400, #"{"error":"invalid_grant","error_description":"Invalid refresh token"}"#) }
        await assertThrows(.notAuthorized(provider: .spotify)) { _ = try await client.refresh(token) }
    }

    // MARK: Helpers

    private func assertThrows(_ expected: TransferError, file: StaticString = #filePath, line: UInt = #line, _ body: @escaping () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? TransferError, expected, file: file, line: line)
        }
    }
}

extension SpotifyTestCounter {
    /** For use inside synchronous stub handlers. */
    nonisolated func syncIncrement() -> Int {
        SpotifyTestCounter.syncLock.lock(); defer { SpotifyTestCounter.syncLock.unlock() }
        SpotifyTestCounter.syncValues[ObjectIdentifier(self), default: 0] += 1
        return SpotifyTestCounter.syncValues[ObjectIdentifier(self)]!
    }

    static let syncLock = NSLock()
    nonisolated(unsafe) static var syncValues: [ObjectIdentifier: Int] = [:]
}

extension SpotifyTestBox where T == [TimeInterval] {
    func append(_ value: TimeInterval) { set(self.value + [value]) }
}

final class SpotifyNormalizationTests: XCTestCase {
    func testHTMLDescriptionCleaning() {
        XCTAssertEqual(SpotifyNormalizer.cleanHTML(#"Chill &amp; relax &#x2F; focus <a href="spotify:playlist:37i9">More</a>"#),
                       "Chill & relax / focus More")
        XCTAssertEqual(SpotifyNormalizer.cleanHTML("It&#39;s &quot;fine&quot;&nbsp;&lt;3"), #"It's "fine" <3"#)
        XCTAssertEqual(SpotifyNormalizer.cleanHTML("Songs < 3 minutes and > 2"), "Songs < 3 minutes and > 2")
        XCTAssertEqual(SpotifyNormalizer.cleanHTML("Line<br/>break"), "Line break")
        XCTAssertEqual(SpotifyNormalizer.cleanHTML("&lt;b&gt;literal&lt;/b&gt;"), "<b>literal</b>")
        XCTAssertEqual(SpotifyNormalizer.cleanHTML("AT&T &unknown; &#0;"), "AT&T &unknown; &#0;")
        XCTAssertNil(SpotifyNormalizer.cleanHTML("  <p> </p> "))
        XCTAssertNil(SpotifyNormalizer.cleanHTML(nil))
    }

    func testPlaylistLinkParsing() {
        XCTAssertEqual(SpotifyLink.playlistID(from: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc"), "37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertEqual(SpotifyLink.playlistID(from: "https://open.spotify.com/intl-de/playlist/37i9dQZF1DXcBWIGoYBM5M"), "37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertEqual(SpotifyLink.playlistID(from: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"), "37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertEqual(SpotifyLink.playlistID(from: " 37i9dQZF1DXcBWIGoYBM5M "), "37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertNil(SpotifyLink.playlistID(from: "https://open.spotify.com/album/37i9dQZF1DXcBWIGoYBM5M"))
        XCTAssertNil(SpotifyLink.playlistID(from: "https://evil.example/playlist/37i9dQZF1DXcBWIGoYBM5M"))
    }

    func testTrackWithoutTitleIsSkipped() {
        var list = SpotifyTrackList()
        let nameless = SpotifyDTO.Track(type: "track", id: "abc", uri: nil, name: "  ", duration_ms: 0, explicit: nil, is_local: false,
                                        external_ids: nil, artists: nil, album: nil, linked_from: nil)
        SpotifyNormalizer.append([nameless, nil], to: &list)
        XCTAssertTrue(list.tracks.isEmpty)
        XCTAssertEqual(list.skippedUnavailable, 2)
    }
}
