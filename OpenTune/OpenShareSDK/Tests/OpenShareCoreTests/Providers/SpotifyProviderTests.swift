import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OpenShareCore

final class SpotifyProviderTests: XCTestCase {
    private let id = SpotifyFixtures.playlistID

    override func setUp() {
        super.setUp()
        ProvidersStubURLProtocol.reset()
    }

    override func tearDown() {
        ProvidersStubURLProtocol.reset()
        super.tearDown()
    }

    private func signedInProvider(
        retry: OpenShareRetryPolicy = OpenShareRetryPolicy(maxRetries: 3, baseDelay: 1, maxDelay: 8, jitter: 0, maxRetryAfter: 30),
        sleeps: ProvidersTestBox<[TimeInterval]> = ProvidersTestBox([])
    ) throws -> SpotifyProvider {
        SpotifyFixtures.provider(store: try SpotifyFixtures.signedInStore(), retry: retry, sleeps: sleeps)
    }

    // MARK: Declaration

    func testProviderDeclaration() throws {
        let provider = try signedInProvider()
        XCTAssertEqual(provider.id, .spotify)
        XCTAssertEqual(provider.displayName, "Spotify")
        XCTAssertEqual(provider.authorizationRequirement, .required)
        XCTAssertEqual(provider.capabilities, [.publicPlaylists, .privatePlaylists, .isrc, .artwork, .descriptions, .explicitFlags, .releaseDates, .summaries, .shortLinks])
        XCTAssertFalse(provider.capabilities.contains(.albums))
        XCTAssertEqual(provider.authenticator?.provider, .spotify)
        let hosts = Set(provider.urlPatterns.flatMap(\.hosts))
        XCTAssertEqual(hosts, ["open.spotify.com", "play.spotify.com", "spotify.link", "spotify.app.link"])
        XCTAssertTrue(provider.urlPatterns.contains { $0.hosts.isEmpty && $0.example.hasPrefix("spotify:playlist:") })
    }

    func testRecognize() throws {
        let provider = try signedInProvider()
        XCTAssertEqual(provider.recognize("https://open.spotify.com/playlist/\(id)?si=abc"), .playlist(SpotifyFixtures.reference))
        XCTAssertEqual(provider.recognize("spotify:playlist:\(id)"), .playlist(SpotifyFixtures.reference))
        XCTAssertEqual(provider.recognize("https://spotify.link/abc"), .shortLink(URL(string: "https://spotify.link/abc")!))
        XCTAssertEqual(provider.recognize("https://music.apple.com/us/playlist/x/pl.abc"), .notRecognized)
        XCTAssertEqual(provider.recognize("http://open.spotify.com/playlist/\(id)"), .notRecognized)
        XCTAssertEqual(provider.recognize(""), .notRecognized)
        guard case .rejected(.notAPlaylist) = provider.recognize("https://open.spotify.com/track/\(id)") else {
            return XCTFail("A track link is Spotify's, but not a playlist")
        }
    }

    // MARK: Summary

    func testSummaryMapping() async throws {
        let provider = try signedInProvider()
        ProvidersStubURLProtocol.install { request in
            SpotifyFixtures.isMetadata(request) ? .json(SpotifyFixtures.metadataJSON) : .json("{}", status: 500)
        }
        let summary = try await provider.summary(for: SpotifyFixtures.reference)
        XCTAssertEqual(summary.title, "Road Trip")
        XCTAssertEqual(summary.description, "Songs for the road & beyond '24")
        XCTAssertEqual(summary.trackCount, 120)
        XCTAssertEqual(summary.artwork, OpenShareArtwork(url: URL(string: "https://images.example.org/large.jpg")!, width: 640, height: 640))
        XCTAssertEqual(summary.source, OpenShareSource(
            provider: .spotify, playlistID: id, url: URL(string: "https://open.spotify.com/playlist/\(id)"), ownerName: "Sam Example"
        ))

        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 1)
        let request = try XCTUnwrap(ProvidersStubURLProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.scheme, "https")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(SpotifyFixtures.oldAccessToken)")
        XCTAssertLessThanOrEqual(request.timeoutInterval, 30)
        XCTAssertEqual(SpotifyFixtures.query(request)["fields"], SpotifyWebAPI.playlistMetadataFields)
    }

    func testSummaryWithSparseMetadata() async throws {
        let provider = try signedInProvider()
        ProvidersStubURLProtocol.install { _ in
            .json(#"{"id":"x","name":null,"description":"","images":[{"url":"http://insecure.example.org/a.jpg"},{"url":"https://images.example.org/only.jpg"}],"owner":{"id":"owner123"},"tracks":{"total":3}}"#)
        }
        let summary = try await provider.summary(for: SpotifyFixtures.reference)
        XCTAssertEqual(summary.title, "Untitled playlist")
        XCTAssertNil(summary.description)
        XCTAssertEqual(summary.trackCount, 3, "The deprecated `tracks` count is read as a fallback")
        XCTAssertEqual(summary.artwork, OpenShareArtwork(url: URL(string: "https://images.example.org/only.jpg")!))
        XCTAssertEqual(summary.source.ownerName, "owner123")
    }

    func testReferencesForOtherProvidersOrKindsAreRefused() async throws {
        let provider = try signedInProvider()
        ProvidersStubURLProtocol.install { _ in .json(SpotifyFixtures.metadataJSON) }
        let apple = await providersAssertThrows(try await provider.summary(for: OpenSharePlaylistReference(provider: .appleMusic, id: id)))
        guard case .notAPlaylist? = apple else { return XCTFail("Expected .notAPlaylist") }
        let album = await providersAssertThrows(try await provider.playlist(for: OpenSharePlaylistReference(provider: .spotify, kind: .album, id: id), progress: nil))
        guard case .notAPlaylist? = album else { return XCTFail("Expected .notAPlaylist") }
        let badID = await providersAssertThrows(try await provider.summary(for: OpenSharePlaylistReference(provider: .spotify, id: "../me")))
        guard case .invalidURL? = badID else { return XCTFail("Expected .invalidURL") }
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 0)
    }

    // MARK: Playlist

    func testFullPlaylistAcrossThreePages() async throws {
        let provider = try signedInProvider()
        let base = "https://api.spotify.com/v1/playlists/\(id)/items"
        ProvidersStubURLProtocol.install { request in
            if SpotifyFixtures.isMetadata(request) { return .json(SpotifyFixtures.metadataJSON) }
            guard SpotifyFixtures.isItems(request) else { return .json("{}", status: 500) }
            switch SpotifyFixtures.query(request)["offset"] {
            case nil:
                return .json(SpotifyFixtures.pageJSON(items: (0..<50).map(SpotifyFixtures.trackJSON), total: 120, next: "\(base)?offset=50&limit=50"))
            case "50":
                return .json(SpotifyFixtures.pageJSON(items: (50..<100).map(SpotifyFixtures.trackJSON), total: 120, next: "\(base)?offset=100&limit=50"))
            case "100":
                return .json(SpotifyFixtures.pageJSON(items: (100..<120).map(SpotifyFixtures.trackJSON), total: 120, next: nil))
            default:
                return .json("{}", status: 500)
            }
        }
        let progress = ProvidersTestBox<[OpenShareRetrievalProgress]>([])
        let playlist = try await provider.playlist(for: SpotifyFixtures.reference) { update in progress.update { $0.append(update) } }

        XCTAssertEqual(playlist.title, "Road Trip")
        XCTAssertEqual(playlist.description, "Songs for the road & beyond '24")
        XCTAssertEqual(playlist.id, "spotify:playlist:\(id)")
        XCTAssertEqual(playlist.source.provider, .spotify)
        XCTAssertEqual(playlist.source.playlistID, id)
        XCTAssertEqual(playlist.source.ownerName, "Sam Example")
        XCTAssertEqual(playlist.artwork?.url.absoluteString, "https://images.example.org/large.jpg")
        XCTAssertNil(playlist.metadata)

        // Complete, in order, positions matching the array.
        XCTAssertEqual(playlist.tracks.count, 120)
        XCTAssertEqual(playlist.tracks.map(\.title), (0..<120).map { "Song \($0)" })
        XCTAssertEqual(playlist.tracks.map(\.position), Array(0..<120))
        XCTAssertEqual(Set(playlist.tracks.map(\.id)).count, 120)

        XCTAssertEqual(progress.value, [
            OpenShareRetrievalProgress(loadedTracks: 50, totalTracks: 120),
            OpenShareRetrievalProgress(loadedTracks: 100, totalTracks: 120),
            OpenShareRetrievalProgress(loadedTracks: 120, totalTracks: 120),
        ])

        let track = playlist.tracks[57]
        let trackID = String(format: "track%017d", 57)
        XCTAssertEqual(track.sourceID, trackID)
        XCTAssertEqual(track.sourceURL?.absoluteString, "https://open.spotify.com/track/\(trackID)")
        XCTAssertEqual(track.artists, [
            OpenShareArtist(name: "Artist 57", identifiers: [OpenShareIdentifier(provider: .spotify, value: "artist0000000000000001")]),
            OpenShareArtist(name: "Guest"),
        ])
        XCTAssertEqual(track.album?.title, "Album 5")
        XCTAssertEqual(track.album?.releaseDate, "2024-03-04")
        XCTAssertEqual(track.album?.identifiers, [OpenShareIdentifier(provider: .spotify, value: "album00000000000000001")])
        XCTAssertEqual(track.releaseDate, "2024-03-04")
        XCTAssertEqual(track.durationMs, 180_057)
        XCTAssertEqual(track.isrc, "USABC2400057")
        XCTAssertEqual(track.isExplicit, false)
        XCTAssertEqual(playlist.tracks[56].isExplicit, true)
        XCTAssertEqual(track.discNumber, 1)
        XCTAssertEqual(track.trackNumber, 10)

        // One metadata request and three item pages, 50 per page, all on the API host with the token.
        let requests = ProvidersStubURLProtocol.requests
        XCTAssertEqual(requests.count, 4)
        XCTAssertTrue(requests.allSatisfy { $0.url?.host == "api.spotify.com" && $0.url?.scheme == "https" })
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer \(SpotifyFixtures.oldAccessToken)" })
        let first = try XCTUnwrap(requests.first(where: SpotifyFixtures.isItems))
        XCTAssertEqual(SpotifyFixtures.query(first)["limit"], "50")
        XCTAssertEqual(SpotifyFixtures.query(first)["fields"], SpotifyWebAPI.playlistItemFields)
    }

    func testNextLinkOnAForeignHostIsNotFollowed() async throws {
        for foreign in [
            "https://evil.example/v1/playlists/\(id)/items?offset=50",
            "http://api.spotify.com/v1/playlists/\(id)/items?offset=50",
            "https://api.spotify.com.evil.example/v1/playlists/\(id)/items?offset=50",
            "https://api.spotify.com@evil.example/v1/items?offset=50",
            "https://api.spotify.com:8443/v1/playlists/\(id)/items?offset=50",
        ] {
            let provider = try signedInProvider()
            ProvidersStubURLProtocol.install { request in
                if SpotifyFixtures.isMetadata(request) { return .json(SpotifyFixtures.metadataJSON) }
                guard SpotifyFixtures.query(request)["offset"] == nil else { return .json("{}", status: 500) }
                return .json(SpotifyFixtures.pageJSON(items: (0..<50).map(SpotifyFixtures.trackJSON), total: 120, next: foreign))
            }
            let playlist = try await provider.playlist(for: SpotifyFixtures.reference, progress: nil)
            XCTAssertEqual(playlist.tracks.count, 50, foreign)
            let requests = ProvidersStubURLProtocol.requests
            XCTAssertEqual(requests.count, 2, foreign)
            XCTAssertTrue(requests.allSatisfy { $0.url?.host == "api.spotify.com" && $0.url?.scheme == "https" && $0.url?.port == nil }, "The token went somewhere else: \(foreign)")
        }
    }

    func testRepeatedNextLinkStopsPaging() async throws {
        let provider = try signedInProvider()
        let base = "https://api.spotify.com/v1/playlists/\(id)/items?offset=50&limit=50"
        ProvidersStubURLProtocol.install { request in
            if SpotifyFixtures.isMetadata(request) { return .json(SpotifyFixtures.metadataJSON) }
            return .json(SpotifyFixtures.pageJSON(items: (0..<2).map(SpotifyFixtures.trackJSON), total: 4, next: base))
        }
        let playlist = try await provider.playlist(for: SpotifyFixtures.reference, progress: nil)
        XCTAssertEqual(playlist.tracks.count, 4)
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 3)
    }

    func testEpisodesNullItemsAndLocalFiles() async throws {
        let provider = try signedInProvider()
        let items = [
            SpotifyFixtures.trackJSON(0),
            "null",
            #"{"is_local":false,"item":null}"#,
            #"{"is_local":false,"item":{"type":"episode","id":"episode000000000000001","name":"A podcast episode","duration_ms":1800000}}"#,
            #"{"is_local":true,"item":{"type":"track","id":null,"name":"My Bootleg","duration_ms":200000,"is_local":true,"artists":[{"name":"Local Artist"}],"album":{"name":"Home Tapes"},"external_ids":{}}}"#,
            #"{"is_local":false,"item":{"type":"track","id":"track00000000000000099","name":"   ","artists":[]}}"#,
            #"{"is_local":false,"track":{"type":"track","id":"track00000000000000002","name":"Deprecated Shape","artists":[{"name":"Old API"}],"external_ids":{"isrc":"gb-ayk-23-00012"}}}"#,
        ]
        ProvidersStubURLProtocol.install { request in
            SpotifyFixtures.isMetadata(request)
                ? .json(SpotifyFixtures.metadataJSON)
                : .json(SpotifyFixtures.pageJSON(items: items, total: 7, next: nil))
        }
        let progress = ProvidersTestBox<[OpenShareRetrievalProgress]>([])
        let playlist = try await provider.playlist(for: SpotifyFixtures.reference) { update in progress.update { $0.append(update) } }

        XCTAssertEqual(playlist.tracks.map(\.title), ["Song 0", "My Bootleg", "Deprecated Shape"])
        XCTAssertEqual(playlist.tracks.map(\.position), [0, 1, 2])
        XCTAssertEqual(playlist.metadata, ["skippedEpisodes": .number(1), "skippedUnavailable": .number(3), "localFiles": .number(1)])
        XCTAssertEqual(progress.value, [OpenShareRetrievalProgress(loadedTracks: 3, totalTracks: 7)])

        let local = playlist.tracks[1]
        XCTAssertNil(local.sourceID)
        XCTAssertNil(local.sourceURL)
        XCTAssertNil(local.isrc)
        XCTAssertEqual(local.artists, [OpenShareArtist(name: "Local Artist")])
        XCTAssertEqual(local.album?.title, "Home Tapes")
        XCTAssertEqual(local.durationMs, 200_000)

        let old = playlist.tracks[2]
        XCTAssertEqual(old.isrc, "GBAYK2300012")
        XCTAssertEqual(old.sourceID, "track00000000000000002")
        XCTAssertNil(old.album)
        XCTAssertNil(old.isExplicit)
        XCTAssertNil(old.durationMs)
    }

    func testEmptyPlaylist() async throws {
        let provider = try signedInProvider()
        ProvidersStubURLProtocol.install { request in
            SpotifyFixtures.isMetadata(request) ? .json(SpotifyFixtures.metadataJSON) : .json(#"{"total":0,"next":null,"items":[]}"#)
        }
        let progress = ProvidersTestBox<[OpenShareRetrievalProgress]>([])
        let playlist = try await provider.playlist(for: SpotifyFixtures.reference) { update in progress.update { $0.append(update) } }
        XCTAssertEqual(playlist.tracks, [])
        XCTAssertEqual(progress.value, [OpenShareRetrievalProgress(loadedTracks: 0, totalTracks: 0)])
    }

    // MARK: Token handling

    func testUnauthorizedTriggersExactlyOneRefreshAndRetry() async throws {
        let store = try SpotifyFixtures.signedInStore()
        let provider = SpotifyFixtures.provider(store: store)
        ProvidersStubURLProtocol.install { request in
            if SpotifyFixtures.isToken(request) { return .json(SpotifyFixtures.tokenJSON()) }
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer \(SpotifyFixtures.oldAccessToken)" {
                return .json(#"{"error":{"status":401,"message":"The access token expired"}}"#, status: 401)
            }
            return .json(SpotifyFixtures.metadataJSON)
        }
        let summary = try await provider.summary(for: SpotifyFixtures.reference)
        XCTAssertEqual(summary.title, "Road Trip")
        let requests = ProvidersStubURLProtocol.requests
        XCTAssertEqual(requests.filter(SpotifyFixtures.isToken).count, 1)
        XCTAssertEqual(requests.filter(SpotifyFixtures.isMetadata).map { $0.value(forHTTPHeaderField: "Authorization") }, [
            "Bearer \(SpotifyFixtures.oldAccessToken)", "Bearer \(SpotifyFixtures.newAccessToken)",
        ])
        XCTAssertTrue(requests.filter(SpotifyFixtures.isToken).allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        let stored = try JSONDecoder().decode(SpotifyToken.self, from: try XCTUnwrap(try store.data(forKey: SpotifyFixtures.tokenKey)))
        XCTAssertEqual(stored.accessToken, SpotifyFixtures.newAccessToken)
    }

    func testUnauthorizedAfterRefreshRequiresSignIn() async throws {
        let provider = try signedInProvider()
        ProvidersStubURLProtocol.install { request in
            SpotifyFixtures.isToken(request) ? .json(SpotifyFixtures.tokenJSON()) : .json(#"{"error":{"status":401,"message":"Invalid access token"}}"#, status: 401)
        }
        let error = await providersAssertThrows(try await provider.summary(for: SpotifyFixtures.reference))
        XCTAssertEqual(error, .authorizationRequired(provider: .spotify))
        XCTAssertEqual(ProvidersStubURLProtocol.requests.filter(SpotifyFixtures.isToken).count, 1)
        XCTAssertEqual(ProvidersStubURLProtocol.requests.filter(SpotifyFixtures.isMetadata).count, 2)
    }

    // MARK: Error mapping

    func testForbiddenForDevelopmentModeAllowlist() async throws {
        for message in ["User not registered in the Developer Dashboard", "Check settings on developer.spotify.com/dashboard, the user may not be registered."] {
            let provider = try signedInProvider()
            ProvidersStubURLProtocol.install { _ in .json(#"{"error":{"status":403,"message":"\#(message)"}}"#, status: 403) }
            let error = await providersAssertThrows(try await provider.summary(for: SpotifyFixtures.reference))
            guard case let .providerUnavailable(.spotify, reason)? = error else { return XCTFail("Expected .providerUnavailable, got \(String(describing: error))") }
            XCTAssertTrue(reason.contains("development mode"), reason)
            XCTAssertTrue(reason.contains("allowlist"), reason)
            XCTAssertTrue(reason.contains("data export"), reason)
            XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 1, "A 403 isn't retried")
        }
    }

    func testOtherForbiddenMeansPrivateOrInaccessible() async throws {
        let provider = try signedInProvider()
        ProvidersStubURLProtocol.install { request in
            SpotifyFixtures.isMetadata(request) ? .json(SpotifyFixtures.metadataJSON) : .json(#"{"error":{"status":403,"message":"Forbidden"}}"#, status: 403)
        }
        // Metadata is served, but the tracks only to owners and collaborators.
        let summary = try await provider.summary(for: SpotifyFixtures.reference)
        XCTAssertEqual(summary.title, "Road Trip")
        let error = await providersAssertThrows(try await provider.playlist(for: SpotifyFixtures.reference, progress: nil))
        XCTAssertEqual(error, .privateOrInaccessible("This Spotify playlist"))
    }

    func testNotFoundMentionsSpotifyMadePlaylistsAndAlternatives() async throws {
        let provider = try signedInProvider()
        ProvidersStubURLProtocol.install { _ in .json(#"{"error":{"status":404,"message":"Resource not found"}}"#, status: 404) }
        let error = await providersAssertThrows(try await provider.summary(for: SpotifyFixtures.reference))
        guard case let .notFound(subject)? = error else { return XCTFail("Expected .notFound, got \(String(describing: error))") }
        XCTAssertTrue(subject.hasPrefix("This Spotify playlist"))
        let message = error?.userMessage ?? ""
        XCTAssertTrue(message.contains("made by Spotify"), message)
        XCTAssertTrue(message.contains("third-party apps"), message)
        XCTAssertTrue(message.contains("data export"), message)
        XCTAssertTrue(message.contains("playlist file"), message)
        XCTAssertTrue(message.hasSuffix("couldn't be found."), message)
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 1)
    }

    func testRateLimitWithShortRetryAfterIsWaitedOut() async throws {
        let sleeps = ProvidersTestBox<[TimeInterval]>([])
        let provider = try signedInProvider(sleeps: sleeps)
        let calls = ProvidersTestBox(0)
        ProvidersStubURLProtocol.install { _ in
            let n = calls.update { value -> Int in value += 1; return value }
            return n == 1
                ? .json(#"{"error":{"status":429,"message":"Too many requests"}}"#, status: 429, headers: ["Retry-After": "3"])
                : .json(SpotifyFixtures.metadataJSON)
        }
        let summary = try await provider.summary(for: SpotifyFixtures.reference)
        XCTAssertEqual(summary.title, "Road Trip")
        XCTAssertEqual(sleeps.value, [3])
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 2)
    }

    func testRateLimitWithLongRetryAfterIsReported() async throws {
        let sleeps = ProvidersTestBox<[TimeInterval]>([])
        let provider = try signedInProvider(sleeps: sleeps)
        ProvidersStubURLProtocol.install { _ in
            .json(#"{"error":{"status":429,"message":"Too many requests","reason":"QUOTA_EXCEEDED"}}"#, status: 429, headers: ["Retry-After": "3600"])
        }
        let error = await providersAssertThrows(try await provider.playlist(for: SpotifyFixtures.reference, progress: nil))
        XCTAssertEqual(error, .rateLimited(retryAfterSeconds: 3_600))
        XCTAssertEqual(sleeps.value, [])
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 1)
    }

    func testServerErrorsAreRetriedThenReported() async throws {
        let sleeps = ProvidersTestBox<[TimeInterval]>([])
        let provider = try signedInProvider(retry: OpenShareRetryPolicy(maxRetries: 2, baseDelay: 1, maxDelay: 8, jitter: 0), sleeps: sleeps)
        ProvidersStubURLProtocol.install { _ in .json("upstream failure", status: 502) }
        let error = await providersAssertThrows(try await provider.summary(for: SpotifyFixtures.reference))
        guard case .network? = error else { return XCTFail("Expected .network, got \(String(describing: error))") }
        XCTAssertEqual(sleeps.value, [1, 2])
        XCTAssertEqual(ProvidersStubURLProtocol.requests.count, 3)
    }

    func testUnreadableResponse() async throws {
        let provider = try signedInProvider()
        ProvidersStubURLProtocol.install { _ in .json("<html>maintenance</html>") }
        let error = await providersAssertThrows(try await provider.summary(for: SpotifyFixtures.reference))
        guard case .network? = error else { return XCTFail("Expected .network, got \(String(describing: error))") }
    }

    func testTokensNeverAppearInThrownErrors() async throws {
        let echo = "token \(SpotifyFixtures.oldAccessToken) refresh \(SpotifyFixtures.refreshToken)"
        let stubs: [ProvidersStubURLProtocol.Stub] = [
            .json(#"{"error":{"status":401,"message":"\#(echo)"}}"#, status: 401),
            .json(#"{"error":{"status":403,"message":"\#(echo)"}}"#, status: 403),
            .json(#"{"error":{"status":403,"message":"not registered \#(echo)"}}"#, status: 403),
            .json(#"{"error":{"status":404,"message":"\#(echo)"}}"#, status: 404),
            .json(#"{"error":{"status":429,"message":"\#(echo)"}}"#, status: 429, headers: ["Retry-After": "999"]),
            .json(#"{"error":{"status":500,"message":"\#(echo)"}}"#, status: 500),
            .json(#"{"error":{"status":400,"message":"\#(echo)"}}"#, status: 400),
            .json(echo, status: 200),
        ]
        for stub in stubs {
            let provider = try signedInProvider(retry: .none)
            ProvidersStubURLProtocol.install { request in
                SpotifyFixtures.isToken(request)
                    ? .json(#"{"error":"invalid_request","error_description":"\#(echo)"}"#, status: 400)
                    : stub
            }
            for operation in 0..<2 {
                do {
                    if operation == 0 {
                        _ = try await provider.summary(for: SpotifyFixtures.reference)
                    } else {
                        _ = try await provider.playlist(for: SpotifyFixtures.reference, progress: nil)
                    }
                    XCTFail("Expected an error for HTTP \(stub.status)")
                } catch {
                    XCTAssertTrue(error is OpenShareError, "HTTP \(stub.status) threw \(type(of: error))")
                    SpotifyFixtures.assertNoSecrets(in: error)
                }
            }
        }

        // Transport failures: URLSession errors carry the failing URL; none of it is passed on.
        let provider = try signedInProvider(retry: .none)
        ProvidersStubURLProtocol.install { request in
            throw URLError(.cannotFindHost, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://api.spotify.com/?access_token=\(SpotifyFixtures.oldAccessToken)"])
        }
        do {
            _ = try await provider.summary(for: SpotifyFixtures.reference)
            XCTFail("Expected an error")
        } catch {
            SpotifyFixtures.assertNoSecrets(in: error)
        }
    }
}
