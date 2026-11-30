import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Verified Spotify Web API facts
//
// Checked against developer.spotify.com documentation (the docs nav lists
// changelogs up to July 2026):
//
// Endpoints / schema
// - https://developer.spotify.com/documentation/web-api/reference/get-playlists-items
//   GET /playlists/{id}/items is current; GET /playlists/{id}/tracks is DEPRECATED
//   (removed for development-mode apps since Feb 2026). limit 1...50 (default 20),
//   offset, `fields` filter, `additional_types` (track, episode). Each
//   PlaylistTrackObject has `added_at`, `added_by`, `is_local`, `item` (TrackObject or
//   EpisodeObject) and the deprecated `track` (same content). Only accessible for
//   playlists the current user owns or collaborates on; otherwise 403 Forbidden.
// - https://developer.spotify.com/documentation/web-api/reference/get-playlist
//   GET /playlists/{id}: `items` (formerly `tracks`) is only included for playlists
//   the user owns or collaborates on; others return metadata only. `description`
//   may contain HTML. Image URLs are temporary (expire in < 1 day).
//   Spotify answers 404 for some editorial and algorithmic ("made by Spotify")
//   playlists, which the Web API no longer serves to third-party apps: a public
//   playlist URL never guarantees API access.
// - https://developer.spotify.com/documentation/web-api/reference/get-current-users-profile
//   GET /me: `id`, `display_name`, and (May 2026) `account_id`, the stable id to use
//   for account linking. country/email/product are removed in development mode.
// - Pages: `href, limit, next (nullable), offset, previous, total, items`.
// - https://developer.spotify.com/documentation/web-api/tutorials/february-2026-migration-guide
//   and .../references/changes/february-2026, march-2026, may-2026, july-2026:
//   development mode (from Feb 11 2026 for new apps, Mar 9 2026 for existing):
//   app owner needs Premium; max 5 users per app (allowlisted in the dashboard);
//   batch GETs (/tracks, /albums, /artists…) removed; /users/{id}/playlists removed;
//   playlist `tracks`→`items`, `tracks.items[].track`→`items.items[].item`;
//   Track `linked_from`, `popularity`, `available_markets` removed; Track/Album
//   `external_ids` (ISRC) removal was REVERTED in March 2026, so ISRCs remain.
//   July 2026: 25 client ids per developer; dev-mode quota is counted per developer
//   account; quota exceeded → 429 with body {"error":{"status":429,"message":
//   "Too many requests","reason":"QUOTA_EXCEEDED"}}. Extended quota apps are
//   unaffected by these changes.
// - https://developer.spotify.com/documentation/web-api/concepts/quota-modes
//   New apps start in development mode (≤ 5 allowlisted users). Users not on the
//   allowlist may be able to log in but every API call returns 403. Extended quota
//   mode: unlimited users, higher rate limit; since May 15 2025 applications are
//   accepted only from organizations (registered business, launched service,
//   ≥ 250k MAU, key markets), through the Developer Dashboard; review ≤ 6 weeks.
// - https://developer.spotify.com/documentation/web-api/concepts/rate-limits
//   Rolling 30-second window; 429 normally carries Retry-After (seconds).
// - https://developer.spotify.com/documentation/web-api/concepts/api-calls
//   Regular error object `{"error":{"status","message","reason"?}}`; auth errors
//   follow RFC 6749 (`error`, `error_description`).
//
// Auth
// - https://developer.spotify.com/documentation/web-api/tutorials/code-pkce-flow
//   GET https://accounts.spotify.com/authorize with client_id, response_type=code,
//   redirect_uri (exact match with the dashboard), state (strongly recommended),
//   scope (space separated), code_challenge_method=S256, code_challenge. Verifier
//   43–128 chars of letters, digits, `_ . - ~`. Callback: `code` + `state`, or
//   `error` (e.g. access_denied) + `state`.
//   POST https://accounts.spotify.com/api/token, application/x-www-form-urlencoded:
//   grant_type=authorization_code, code, redirect_uri, client_id, code_verifier
//   (no client secret). Response: access_token, token_type "Bearer", scope,
//   expires_in (s), refresh_token.
// - https://developer.spotify.com/documentation/web-api/tutorials/refreshing-tokens
//   grant_type=refresh_token, refresh_token, client_id (PKCE). Access tokens last
//   1 hour; refresh tokens 6 months from authorization (refreshing doesn't extend
//   it); a response may omit refresh_token → keep using the existing one;
//   `invalid_grant` → discard and re-authorize, don't retry.
// - https://developer.spotify.com/documentation/web-api/concepts/redirect_uri and
//   https://developer.spotify.com/blog/2025-02-12-increasing-the-security-requirements-for-integrating-with-spotify
//   Since Apr 9 2025 (all apps by Nov 2025): HTTPS required except loopback IP
//   literals (http://127.0.0.1:PORT, http://[::1]:PORT); `localhost` rejected;
//   implicit grant removed. The blog states custom schemes
//   (`com.example://callback`) "can still be used as before" while recommending
//   HTTPS / Universal Links for mobile apps.
// - https://developer.spotify.com/documentation/web-api/concepts/scopes
//   playlist-read-private, playlist-read-collaborative.
// - No token revocation endpoint is documented; users remove access at
//   https://www.spotify.com/account/apps/.

/**
 * Read-only Spotify Web API calls for playlists. Requests go through `SpotifyAuthenticator`
 * (token, one refresh on 401) and `OpenShareHTTPClient` (host allow-list, concurrency cap,
 * retries, `Retry-After`); pages follow `next` to the end, only on the API host.
 */
struct SpotifyWebAPI: Sendable {
    /** Spotify-friendly default: `Retry-After` up to 30 s is waited out. */
    static let defaultRetryPolicy = OpenShareRetryPolicy(maxRetries: 4, baseDelay: 1, maxDelay: 16, jitter: 0.2, maxRetryAfter: 30)
    static let pageLimit = 50
    static let maxConcurrentRequests = 2

    /** `fields` for GET /playlists/{id}/items: only what normalization reads. */
    static let playlistItemFields: String = {
        let track = "type,id,name,duration_ms,explicit,is_local,disc_number,track_number,external_ids(isrc),artists(id,name),album(id,name,release_date)"
        return "next,total,items(is_local,item(\(track)),track(\(track)))"
    }()

    static let playlistMetadataFields = "id,name,description,images(url,width,height),owner(id,display_name),items(total),tracks(total)"

    let authenticator: SpotifyAuthenticator

    /** Playlist metadata (name, description, owner, artwork, count). */
    func playlist(id: String) async throws -> SpotifyDTO.Playlist {
        let id = try validated(id)
        return try await get(url("playlists/\(id)", ["fields": Self.playlistMetadataFields]))
    }

    /**
     * Every item of a playlist, in order, calling [onPage] after each page with the list so far.
     * Spotify only serves the items of playlists the user owns or collaborates on (403 otherwise).
     */
    func playlistItems(id: String, cap: Int = OpenShareLimits.maxTracksPerPlaylist, onPage: (SpotifyTrackList) -> Void) async throws -> SpotifyTrackList {
        let id = try validated(id)
        var list = SpotifyTrackList()
        var next: URL? = try url("playlists/\(id)/items", [
            "limit": "\(Self.pageLimit)", "additional_types": "track", "fields": Self.playlistItemFields,
        ])
        var seen = Set<String>()
        let maxPages = cap / Self.pageLimit + 2
        while let pageURL = next, seen.count < maxPages {
            try Task.checkCancellation()
            guard seen.insert(pageURL.absoluteString).inserted else { break }
            let page: SpotifyDTO.Page<SpotifyDTO.PlaylistItem> = try await get(pageURL)
            if list.reportedTotal == nil { list.reportedTotal = page.total.flatMap { $0 >= 0 ? $0 : nil } }
            let items = page.items ?? []
            SpotifyNormalizer.append(items, to: &list, cap: cap)
            onPage(list)
            guard !items.isEmpty, list.tracks.count < cap, let raw = page.next, let candidate = URL(string: raw) else { break }
            // Never send the token anywhere but the API host, and only over https.
            guard Self.isAPIURL(candidate) else { break }
            next = candidate
        }
        return list
    }

    static func isAPIURL(_ url: URL) -> Bool {
        OpenShareLinkSyntax.hopProblem(url) == nil && OpenShareLinkSyntax.normalizedHost(url) == SpotifyEndpoints.apiHost
    }

    // MARK: Requests

    private func url(_ path: String, _ query: [String: String] = [:]) throws -> URL {
        var string = SpotifyEndpoints.apiBaseURLString + "/" + path
        if !query.isEmpty {
            string += "?" + query.sorted { $0.key < $1.key }
                .map { "\(SpotifyForm.encode($0.key))=\(SpotifyForm.encode($0.value))" }
                .joined(separator: "&")
        }
        guard let url = URL(string: string) else { throw OpenShareError.network("Spotify's address couldn't be formed.") }
        return url
    }

    private func validated(_ id: String) throws -> String {
        guard SpotifyLinkParser.isPlaylistID(id) else { throw OpenShareError.notFound(SpotifyMessages.playlistSubject) }
        return id
    }

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        let result = try await authenticator.authorizedGET(url)
        let data = try Self.checked(result, notFoundSubject: SpotifyMessages.playlistNotFoundSubject, forbiddenSubject: SpotifyMessages.playlistSubject)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw OpenShareError.network("Spotify sent a response that couldn't be read.")
        }
    }

    // MARK: Error mapping

    /** The body of a 2xx response; anything else becomes an `OpenShareError`. Response bodies are never quoted. */
    static func checked(_ result: (data: Data, response: HTTPURLResponse), notFoundSubject: String, forbiddenSubject: String) throws -> Data {
        let status = result.response.statusCode
        switch status {
        case 200..<300: return result.data
        case 401: throw OpenShareError.authorizationRequired(provider: .spotify)
        case 403: throw forbiddenError(data: result.data, subject: forbiddenSubject)
        case 404: throw OpenShareError.notFound(notFoundSubject)
        case 429:
            let retryAfter = OpenShareRetryPolicy.parseRetryAfter(result.response.value(forHTTPHeaderField: "Retry-After"))
            throw OpenShareError.rateLimited(retryAfterSeconds: retryAfter.map { Int(min($0, 86_400).rounded(.up)) })
        case 500...599: throw OpenShareError.network("Spotify is having trouble right now (HTTP \(status)). Try again later.")
        default: throw OpenShareError.network("Spotify couldn't complete the request (HTTP \(status)).")
        }
    }

    /** Phrases in a 403 body that mean the account isn't on a development-mode app's allowlist. */
    static let allowlistMarkers = ["not registered", "may not be registered", "developer.spotify.com/dashboard", "allowlist", "whitelist", "development mode"]

    /**
     * 403: the development-mode allowlist → `providerUnavailable` with the explanation; anything
     * else (a private playlist, or one the user neither owns nor collaborates on) → `privateOrInaccessible`.
     */
    static func forbiddenError(data: Data, subject: String) -> OpenShareError {
        let body = (try? JSONDecoder().decode(SpotifyDTO.ErrorEnvelope.self, from: data))?.error
        let text = ((body?.message ?? "") + " " + (body?.reason ?? "")).lowercased()
        let plain = text.trimmingCharacters(in: .whitespaces).isEmpty ? (String(data: data.prefix(2_048), encoding: .utf8) ?? "").lowercased() : text
        if allowlistMarkers.contains(where: { plain.contains($0) }) {
            return .providerUnavailable(provider: .spotify, reason: SpotifyMessages.notAllowlisted)
        }
        return .privateOrInaccessible(subject)
    }
}
