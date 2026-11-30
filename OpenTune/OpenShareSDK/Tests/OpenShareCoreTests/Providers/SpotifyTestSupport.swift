import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OpenShareCore

/** Shared fixtures for the Spotify tests. Every identifier and token here is made up. */
enum SpotifyFixtures {
    static let clientID = "testclientid123"
    static let redirect = URL(string: "myapp://spotify-auth")!
    static let playlistID = "0123456789abcdefABCDEF"
    static let oldAccessToken = "access-OLD-token-value"
    static let newAccessToken = "access-NEW-token-value"
    static let refreshToken = "refresh-token-value-1"
    static let authorizationCode = "AUTHCODE-single-use-xyz"
    static let secrets = [oldAccessToken, newAccessToken, refreshToken, authorizationCode, "refresh-token-value-2"]

    static var configuration: OpenShareSpotifyConfiguration {
        OpenShareSpotifyConfiguration(clientID: clientID, redirectURI: redirect)
    }

    static let tokenKey = "spotify.token.\(clientID)"

    /** A store that already holds a token, as after an earlier sign-in. */
    static func signedInStore(expiresIn: TimeInterval = 3_600, refreshToken: String? = SpotifyFixtures.refreshToken) throws -> OpenShareInMemoryCredentialStore {
        let store = OpenShareInMemoryCredentialStore()
        let token = SpotifyToken(
            accessToken: oldAccessToken, refreshToken: refreshToken, expiresAt: Date().addingTimeInterval(expiresIn),
            scopes: OpenShareSpotifyConfiguration.defaultScopes
        )
        try store.setData(try JSONEncoder().encode(token), forKey: tokenKey)
        return store
    }

    static func provider(
        store: any OpenShareCredentialStore, configuration: OpenShareSpotifyConfiguration = SpotifyFixtures.configuration,
        retry: OpenShareRetryPolicy = OpenShareRetryPolicy(maxRetries: 3, baseDelay: 1, maxDelay: 8, jitter: 0, maxRetryAfter: 30),
        sleeps: ProvidersTestBox<[TimeInterval]> = ProvidersTestBox([])
    ) -> SpotifyProvider {
        SpotifyProvider(
            configuration: configuration, credentialStore: store, session: ProvidersStubURLProtocol.session(),
            retry: retry, sleep: { seconds in sleeps.update { $0.append(seconds) } }, now: { Date() }
        )
    }

    static var reference: OpenSharePlaylistReference {
        OpenSharePlaylistReference(
            provider: .spotify, id: playlistID, canonicalURL: URL(string: "https://open.spotify.com/playlist/\(playlistID)")
        )
    }

    static func tokenJSON(access: String = newAccessToken, refresh: String? = "refresh-token-value-2") -> String {
        let refreshField = refresh.map { #","refresh_token":"\#($0)""# } ?? ""
        return #"{"access_token":"\#(access)","token_type":"Bearer","scope":"playlist-read-private playlist-read-collaborative","expires_in":3600\#(refreshField)}"#
    }

    static let metadataJSON = """
    {"id":"\(playlistID)","name":"  Road   Trip ","description":"Songs for <a href=\\"https://example.org\\">the road</a> &amp; beyond &#x27;24",
     "images":[{"url":"https://images.example.org/small.jpg","width":60,"height":60},{"url":"https://images.example.org/large.jpg","width":640,"height":640},{"url":"https://images.example.org/medium.jpg","width":300,"height":300}],
     "owner":{"id":"owner123","display_name":"Sam Example"},"items":{"total":120}}
    """

    static func trackJSON(_ index: Int) -> String {
        let id = String(format: "track%017d", index)
        let isrc = String(format: "USABC24%05d", index)
        return """
        {"is_local":false,"item":{"type":"track","id":"\(id)","name":"Song \(index)","duration_ms":\(180_000 + index),"explicit":\(index % 2 == 0),
         "is_local":false,"disc_number":1,"track_number":\(index % 12 + 1),"external_ids":{"isrc":"\(isrc)"},
         "artists":[{"id":"artist0000000000000001","name":"Artist \(index)"},{"name":"Guest"}],
         "album":{"id":"album00000000000000001","name":"Album \(index / 10)","release_date":"2024-03-0\(index % 9 + 1)"}}}
        """
    }

    static func pageJSON(items: [String], total: Int, next: String?) -> String {
        let nextField = next.map { "\"\($0)\"" } ?? "null"
        return "{\"total\":\(total),\"next\":\(nextField),\"items\":[\(items.joined(separator: ","))]}"
    }

    static func isItems(_ request: URLRequest) -> Bool {
        request.url?.host == "api.spotify.com" && request.url?.path == "/v1/playlists/\(playlistID)/items"
    }

    static func isMetadata(_ request: URLRequest) -> Bool {
        request.url?.host == "api.spotify.com" && request.url?.path == "/v1/playlists/\(playlistID)"
    }

    static func isToken(_ request: URLRequest) -> Bool {
        request.url?.absoluteString == "https://accounts.spotify.com/api/token"
    }

    static func query(_ request: URLRequest) -> [String: String] {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    /** Every way an error is likely to be turned into text. */
    static func texts(of error: any Error) -> [String] {
        var all = [String(describing: error), String(reflecting: error), error.localizedDescription]
        if let error = error as? OpenShareError { all.append(error.userMessage) }
        return all
    }

    static func assertNoSecrets(in error: any Error, file: StaticString = #filePath, line: UInt = #line) {
        for text in texts(of: error) {
            for secret in secrets {
                XCTAssertFalse(text.contains(secret), "An error mentions a credential: \(text)", file: file, line: line)
            }
        }
    }
}

/** A sign-in page stand-in: records the authorization URL and answers with a callback built from it. */
final class StubAuthorizationContext: OpenShareAuthorizationContext, @unchecked Sendable {
    typealias Responder = @Sendable (_ authorizationURL: URL, _ state: String) throws -> URL

    let opened = ProvidersTestBox<[(url: URL, callback: URL)]>([])
    private let responder: Responder

    init(_ responder: @escaping Responder) {
        self.responder = responder
    }

    func authenticate(at url: URL, callbackURL: URL) async throws -> URL {
        opened.update { $0.append((url, callbackURL)) }
        let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
        return try responder(url, state)
    }

    var authorizationQuery: [String: String] {
        guard let url = opened.value.first?.url else { return [:] }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }
}
