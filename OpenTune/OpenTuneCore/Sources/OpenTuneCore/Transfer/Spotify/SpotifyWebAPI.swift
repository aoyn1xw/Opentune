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
// - https://developer.spotify.com/documentation/web-api/reference/get-a-list-of-current-users-playlists
//   GET /me/playlists limit max 50, offset max 100,000; items are
//   SimplifiedPlaylistObject with `items: {href,total}` (deprecated `tracks` too).
//   Scope playlist-read-private (+ playlist-read-collaborative for collaborative).
// - https://developer.spotify.com/documentation/web-api/reference/get-users-saved-tracks
//   GET /me/tracks limit max 50; items `{added_at, track}`. Scope user-library-read.
// - https://developer.spotify.com/documentation/web-api/reference/get-users-saved-albums
//   GET /me/albums limit max 50; items `{added_at, album}` with the album's first
//   page of SimplifiedTrackObjects in `album.tracks` (paged; follow `next`, or
//   GET /albums/{id}/tracks, limit max 50). Simplified tracks carry no ISRC/album.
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
//   playlist-read-private, playlist-read-collaborative, user-library-read.
// - No token revocation endpoint is documented; users remove access at
//   https://www.spotify.com/account/apps/.

/**
 * Read-only Spotify Web API client. Requests are sequential per call and at
 * most two run at once across callers; every page follows `next` to the end.
 */
public actor SpotifyWebAPI {
    public typealias TokenProvider = @Sendable () async throws -> String
    public typealias Sleeper = @Sendable (TimeInterval) async throws -> Void

    /** Spotify-friendly default: Retry-After up to 30 s is waited out. */
    public static let defaultRetryPolicy = RetryPolicy(maxRetries: 4, baseDelay: 1, maxDelay: 16, jitter: 0.2, maxRetryAfter: 30)
    public static let pageLimit = 50
    public static let maxConcurrentRequests = 2

    /** `fields` for GET /playlists/{id}/items: only what normalization reads. */
    public static let playlistItemFields: String = {
        let track = "type,id,name,duration_ms,explicit,is_local,external_ids(isrc),artists(name),album(name,release_date),linked_from(id)"
        return "next,total,items(is_local,item(\(track)),track(\(track)))"
    }()

    public static let playlistMetadataFields = "id,name,description,images(url),owner(id,display_name),collaborative,public,snapshot_id,items(total),tracks(total)"

    private let session: URLSession
    private let tokenProvider: TokenProvider
    private let invalidateToken: @Sendable () async -> Void
    private let retry: RetryPolicy
    private let sleep: Sleeper
    private var inFlight = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(
        session: URLSession = .shared,
        tokenProvider: @escaping TokenProvider,
        retry: RetryPolicy = SpotifyWebAPI.defaultRetryPolicy,
        invalidateToken: @escaping @Sendable () async -> Void = {},
        sleep: @escaping Sleeper = { seconds in try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) }
    ) {
        self.session = session
        self.tokenProvider = tokenProvider
        self.retry = retry
        self.invalidateToken = invalidateToken
        self.sleep = sleep
    }

    // MARK: Endpoints

    public func currentUser() async throws -> SpotifyUser {
        let dto: SpotifyDTO.User = try await get(url("me"), what: "Your Spotify profile")
        guard let id = dto.id ?? dto.account_id else { throw TransferError.network("Spotify sent a profile OpenTune couldn't read.") }
        return SpotifyUser(id: id, accountID: dto.account_id, displayName: SpotifyNormalizer.cleanText(dto.display_name))
    }

    /** All of the user's playlists (owned, followed, collaborative), metadata only. */
    public func playlists() async throws -> [SourcePlaylist] {
        var result: [SourcePlaylist] = []
        try await paginate(url("me/playlists", ["limit": "\(Self.pageLimit)"]), what: "Your playlists",
                           maxItems: TransferLimits.maxPlaylists) { (page: SpotifyDTO.Page<SpotifyDTO.Playlist>) in
            result.append(contentsOf: (page.items ?? []).compactMap { $0.flatMap { SpotifyNormalizer.playlist($0) } })
        }
        return result
    }

    /** Playlist metadata (name, description, owner, artwork, count) for link imports. */
    public func playlist(id: String) async throws -> SourcePlaylist {
        let id = try validated(id)
        let dto: SpotifyDTO.Playlist = try await get(url("playlists/\(id)", ["fields": Self.playlistMetadataFields]), what: "This playlist")
        guard let playlist = SpotifyNormalizer.playlist(dto) else { throw TransferError.notFound("This playlist") }
        return playlist
    }

    /** Every item of a playlist the user owns or collaborates on, in order. */
    public func playlistItems(id: String) async throws -> SpotifyTrackList {
        let id = try validated(id)
        var list = SpotifyTrackList()
        let first = url("playlists/\(id)/items", [
            "limit": "\(Self.pageLimit)", "additional_types": "track", "fields": Self.playlistItemFields,
        ])
        try await paginate(first, what: "This playlist", maxItems: TransferLimits.maxTracksPerPlaylist) { (page: SpotifyDTO.Page<SpotifyDTO.PlaylistItem>) in
            if list.reportedTotal == nil { list.reportedTotal = page.total }
            SpotifyNormalizer.append(playlistItems: page.items ?? [], to: &list)
        }
        return list
    }

    /** Liked Songs, newest first as Spotify returns them. */
    public func savedTracks() async throws -> SpotifyTrackList {
        var list = SpotifyTrackList()
        try await paginate(url("me/tracks", ["limit": "\(Self.pageLimit)"]), what: "Your Liked Songs",
                           maxItems: TransferLimits.maxTracksPerPlaylist) { (page: SpotifyDTO.Page<SpotifyDTO.SavedTrack>) in
            if list.reportedTotal == nil { list.reportedTotal = page.total }
            SpotifyNormalizer.append((page.items ?? []).map { $0?.track }, to: &list)
        }
        return list
    }

    /** The number of Liked Songs (one small request). */
    public func savedTracksCount() async throws -> Int {
        let page: SpotifyDTO.Page<SpotifyDTO.SavedTrack> = try await get(url("me/tracks", ["limit": "1"]), what: "Your Liked Songs")
        return page.total ?? 0
    }

    /** Saved albums with all their tracks (albums over 50 tracks page through `album.tracks.next`). */
    public func savedAlbums() async throws -> [SourcePlaylist] {
        var albums: [SpotifyDTO.Album] = []
        try await paginate(url("me/albums", ["limit": "\(Self.pageLimit)"]), what: "Your saved albums",
                           maxItems: TransferLimits.maxPlaylists) { (page: SpotifyDTO.Page<SpotifyDTO.SavedAlbum>) in
            albums.append(contentsOf: (page.items ?? []).compactMap { $0?.album })
        }
        var result: [SourcePlaylist] = []
        for album in albums {
            try Task.checkCancellation()
            var list = SpotifyTrackList()
            let ref = SpotifyDTO.AlbumRef(name: album.name, release_date: album.release_date)
            SpotifyNormalizer.append(album.tracks?.items ?? [], to: &list, albumOverride: ref)
            if let next = album.tracks?.next, let nextURL = URL(string: next) {
                try await paginate(nextURL, what: "This album", maxItems: TransferLimits.maxTracksPerPlaylist) { (page: SpotifyDTO.Page<SpotifyDTO.Track>) in
                    SpotifyNormalizer.append(page.items ?? [], to: &list, albumOverride: ref)
                }
            }
            if let playlist = SpotifyNormalizer.album(album, tracks: list.tracks) { result.append(playlist) }
        }
        return result
    }

    /** All tracks of one album via GET /albums/{id}/tracks. */
    public func albumTracks(albumID: String, albumName: String?, releaseDate: String? = nil) async throws -> SpotifyTrackList {
        let id = try validated(albumID)
        var list = SpotifyTrackList()
        let ref = SpotifyDTO.AlbumRef(name: albumName, release_date: releaseDate)
        try await paginate(url("albums/\(id)/tracks", ["limit": "\(Self.pageLimit)"]), what: "This album",
                           maxItems: TransferLimits.maxTracksPerPlaylist) { (page: SpotifyDTO.Page<SpotifyDTO.Track>) in
            if list.reportedTotal == nil { list.reportedTotal = page.total }
            SpotifyNormalizer.append(page.items ?? [], to: &list, albumOverride: ref)
        }
        return list
    }

    // MARK: Paging

    private func paginate<Item: Decodable & Sendable>(
        _ first: URL, what: String, maxItems: Int, _ consume: (SpotifyDTO.Page<Item>) throws -> Void
    ) async throws {
        var next: URL? = first
        var seen = Set<String>()
        var count = 0
        let maxPages = maxItems / Self.pageLimit + 2
        while let pageURL = next, seen.count < maxPages {
            guard seen.insert(pageURL.absoluteString).inserted else { break }
            let page: SpotifyDTO.Page<Item> = try await get(pageURL, what: what)
            try consume(page)
            count += page.items?.count ?? 0
            let items = page.items ?? []
            guard !items.isEmpty, count < maxItems, let raw = page.next, let candidate = URL(string: raw) else { break }
            // Never send the token anywhere but the API host.
            guard candidate.scheme == "https", candidate.host?.lowercased() == SpotifyEndpoints.apiHost else { break }
            next = candidate
        }
    }

    // MARK: Requests

    private func url(_ path: String, _ query: [String: String] = [:]) -> URL {
        var components = URLComponents(url: SpotifyEndpoints.apiBase.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            components.percentEncodedQuery = query.sorted { $0.key < $1.key }
                .map { "\(SpotifyForm.encode($0.key))=\(SpotifyForm.encode($0.value))" }
                .joined(separator: "&")
        }
        return components.url!
    }

    private func validated(_ id: String) throws -> String {
        guard let valid = SpotifyNormalizer.validID(id) else { throw TransferError.notFound("This Spotify item") }
        return valid
    }

    private func get<T: Decodable>(_ url: URL, what: String) async throws -> T {
        let data = try await send(url, what: what)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw TransferError.network("Spotify sent a response OpenTune couldn't read.")
        }
    }

    private func acquire() async {
        if inFlight < Self.maxConcurrentRequests {
            inFlight += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            inFlight -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }

    private func send(_ url: URL, what: String) async throws -> Data {
        var refreshedAfter401 = false
        var attempt = 0
        while true {
            do { try Task.checkCancellation() } catch { throw TransferError.cancelled }
            let token: String
            do {
                token = try await tokenProvider()
            } catch let error as TransferError {
                throw error
            } catch is CancellationError {
                throw TransferError.cancelled
            } catch {
                throw TransferError.notAuthorized(provider: .spotify)
            }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 30

            let data: Data
            let response: URLResponse
            await acquire()
            do {
                (data, response) = try await session.data(for: request)
                release()
            } catch {
                release()
                let mapped = Self.mapTransportError(error)
                if mapped != .cancelled, retry.isRetryable(error: error) {
                    attempt += 1
                    if let delay = retry.delay(forAttempt: attempt) {
                        try await pause(delay)
                        continue
                    }
                }
                throw mapped
            }
            guard let http = response as? HTTPURLResponse else { throw TransferError.network("Spotify didn't answer.") }
            let status = http.statusCode
            switch status {
            case 200..<300:
                return data
            case 401:
                guard !refreshedAfter401 else { throw TransferError.notAuthorized(provider: .spotify) }
                refreshedAfter401 = true
                await invalidateToken()
                continue
            case 403:
                throw Self.forbiddenError(data: data, what: what)
            case 404:
                throw TransferError.notFound(what)
            case 429:
                let retryAfter = RetryPolicy.parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After"))
                attempt += 1
                if let delay = retry.delay(forAttempt: attempt, retryAfter: retryAfter) {
                    try await pause(delay)
                    continue
                }
                throw TransferError.rateLimited(retryAfterSeconds: retryAfter.map { Int($0.rounded(.up)) })
            default:
                if retry.isRetryable(status: status) {
                    attempt += 1
                    if let delay = retry.delay(forAttempt: attempt) {
                        try await pause(delay)
                        continue
                    }
                    throw TransferError.network("Spotify is having trouble right now (HTTP \(status)). Try again later.")
                }
                throw TransferError.network("Spotify couldn't complete the request (HTTP \(status)).")
            }
        }
    }

    private func pause(_ seconds: TimeInterval) async throws {
        do {
            try await sleep(seconds)
        } catch {
            throw TransferError.cancelled
        }
    }

    // MARK: Error mapping

    /** Phrases in a 403 body that mean the account isn't on a development-mode app's allowlist. */
    static let allowlistMarkers = ["not registered", "may not be registered", "developer.spotify.com/dashboard", "allowlist", "whitelist", "development mode"]

    /** 403: dev-mode allowlist → provider unavailable; anything else → private or inaccessible. */
    public static func forbiddenError(data: Data, what: String) -> TransferError {
        let message = (try? JSONDecoder().decode(SpotifyDTO.ErrorEnvelope.self, from: data))?.error?.message?.lowercased() ?? ""
        if allowlistMarkers.contains(where: { message.contains($0) }) {
            return .providerUnavailable(provider: .spotify, reason: SpotifyConfiguration.notAllowlistedMessage)
        }
        return .privateOrInaccessible(what)
    }

    static func mapTransportError(_ error: Error) -> TransferError {
        if let transfer = error as? TransferError { return transfer }
        if error is CancellationError { return .cancelled }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled: return .cancelled
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return .network("You're offline. Connect to the internet and try again.")
            case .timedOut: return .network("Spotify took too long to answer. Try again.")
            default: return .network("Couldn't reach Spotify. Try again.")
            }
        }
        return .network("Couldn't reach Spotify. Try again.")
    }
}
