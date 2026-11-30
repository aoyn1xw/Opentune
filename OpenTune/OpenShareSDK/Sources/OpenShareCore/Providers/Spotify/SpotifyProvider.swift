import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * Spotify playlists through the official Web API with Authorization Code + PKCE.
 *
 * What Spotify allows matters more than what a link looks like: a public playlist URL does
 * not guarantee API access. The Web API serves a playlist's tracks only to a signed-in user who
 * owns or collaborates on it (others get 403 → `OpenShareError.privateOrInaccessible`), answers
 * 404 for some playlists made by Spotify, and refuses every call from accounts that a
 * development-mode app hasn't allowlisted (→ `OpenShareError.providerUnavailable`). Nothing is
 * scraped and no access control is worked around; users can import a Spotify account data
 * export or a playlist file instead.
 */
public final class SpotifyProvider: OpenShareProvider {
    public let id: OpenShareProviderID = .spotify
    public let capabilities: OpenShareProviderCapabilities = [
        .publicPlaylists, .privatePlaylists, .isrc, .artwork, .descriptions, .explicitFlags, .releaseDates, .summaries, .shortLinks,
    ]
    public let authorizationRequirement: OpenShareAuthorizationRequirement = .required
    public var urlPatterns: [OpenShareURLPattern] { SpotifyLinkParser.urlPatterns }

    /** The settings this provider was created with. */
    public let configuration: OpenShareSpotifyConfiguration
    /** The sign-in and token keeper, also available as `authenticator`. */
    public let spotifyAuthenticator: SpotifyAuthenticator
    private let api: SpotifyWebAPI

    public var authenticator: (any OpenShareAuthenticationProvider)? { spotifyAuthenticator }

    /**
     * [configuration] carries the app developer's own client id and redirect URI; tokens are kept
     * in [credentialStore] (the Keychain by default). [session] is used for every request.
     */
    public convenience init(
        configuration: OpenShareSpotifyConfiguration,
        credentialStore: any OpenShareCredentialStore = OpenShareCredentialStores.platformDefault(),
        session: URLSession = .shared
    ) {
        self.init(
            configuration: configuration, credentialStore: credentialStore, session: session,
            retry: SpotifyWebAPI.defaultRetryPolicy, sleep: nil, now: { Date() }
        )
    }

    /** As the public initializer, with the retry policy, the backoff sleep and the clock injectable for tests. */
    init(
        configuration: OpenShareSpotifyConfiguration, credentialStore: any OpenShareCredentialStore, session: URLSession,
        retry: OpenShareRetryPolicy, sleep: OpenShareHTTPClient.Sleeper?, now: @escaping @Sendable () -> Date
    ) {
        self.configuration = configuration
        let client: OpenShareHTTPClient
        if let sleep {
            client = OpenShareHTTPClient(session: session, retry: retry, maxConcurrentRequests: SpotifyWebAPI.maxConcurrentRequests, sleep: sleep)
        } else {
            client = OpenShareHTTPClient(session: session, retry: retry, maxConcurrentRequests: SpotifyWebAPI.maxConcurrentRequests)
        }
        let authenticator = SpotifyAuthenticator(configuration: configuration, store: credentialStore, session: session, api: client, now: now)
        self.spotifyAuthenticator = authenticator
        self.api = SpotifyWebAPI(authenticator: authenticator)
    }

    public func recognize(_ input: String) -> OpenShareLinkRecognition {
        SpotifyLinkParser.recognize(input)
    }

    /** GET /v1/playlists/{id}: title, description, largest image, owner and the track count Spotify reports. */
    public func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary {
        try check(reference)
        return SpotifyNormalizer.summary(try await api.playlist(id: reference.id), reference: reference)
    }

    /**
     * The playlist's metadata and every track, following pagination (50 per page) to the end, up
     * to `OpenShareLimits.maxTracksPerPlaylist`. Podcast episodes and unavailable (null) entries
     * are skipped and counted in `metadata` (`skippedEpisodes`, `skippedUnavailable`); local files
     * are kept as tracks without Spotify ids and counted in `localFiles`.
     */
    public func playlist(
        for reference: OpenSharePlaylistReference,
        progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?
    ) async throws -> OpenSharePlaylist {
        try check(reference)
        let summary = SpotifyNormalizer.summary(try await api.playlist(id: reference.id), reference: reference)
        let list = try await api.playlistItems(id: reference.id) { partial in
            progress?(OpenShareRetrievalProgress(loadedTracks: partial.tracks.count, totalTracks: partial.reportedTotal ?? summary.trackCount))
        }
        var metadata: OpenShareMetadata = [:]
        if list.skippedEpisodes > 0 { metadata["skippedEpisodes"] = .number(Double(list.skippedEpisodes)) }
        if list.skippedUnavailable > 0 { metadata["skippedUnavailable"] = .number(Double(list.skippedUnavailable)) }
        if list.localFiles > 0 { metadata["localFiles"] = .number(Double(list.localFiles)) }
        return OpenSharePlaylist(
            id: "spotify:playlist:\(reference.id)",
            title: summary.title,
            description: summary.description,
            source: summary.source,
            artwork: summary.artwork,
            tracks: list.tracks,
            metadata: metadata.isEmpty ? nil : metadata
        )
    }

    private func check(_ reference: OpenSharePlaylistReference) throws {
        guard reference.provider == .spotify, reference.kind == .playlist else {
            throw OpenShareError.notAPlaylist(reason: "That isn't a Spotify playlist.")
        }
        guard SpotifyLinkParser.isPlaylistID(reference.id) else {
            throw OpenShareError.invalidURL(reason: "That Spotify playlist link isn't complete.")
        }
        guard configuration.isValid else {
            throw OpenShareError.providerUnavailable(provider: .spotify, reason: SpotifyMessages.notConfigured)
        }
    }
}
