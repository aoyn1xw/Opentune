# Provider authorization

> **Historical record.** This page describes the authorization flow the built-in
> providers used before 2026-11-30. That flow was removed: the built-in providers no
> longer need any setup, sign-in, token, entitlement or client id. What replaced it is
> described first; the old flow is recorded below so the reasons for removing it are
> not lost. Nothing in the Spotify or Apple Music sections of this page is a current
> setup instruction.

Related pages: [Installation](Installation.md), [Privacy and security](PrivacyAndSecurity.md),
[Troubleshooting](Troubleshooting.md), [Error handling](ErrorHandling.md).

## Current behavior: no authorization

Both built-in providers have `authorizationRequirement == .none`:

- `SpotifyEmbedProvider` reads the public embed page
  (`open.spotify.com/embed/playlist/{id}`) plus oEmbed for the title and cover. No
  client id, no sign-in, no token. The embed page lists at most the first 100 tracks
  and states no total, so a retrieval that reads exactly 100 is reported as possibly
  truncated.
- `AppleMusicPageProvider` reads the public playlist page (`music.apple.com/…`) — the
  tracklist from the page payload and the total from its "N Songs" text — and enriches
  tracks from the keyless iTunes Search API (album, exact duration, explicitness). No
  developer token, no MusicKit App Service, no `NSAppleMusicUsageDescription`, no
  permission prompt. Library playlists have no public page and are rejected; only a
  file export can carry them out.

OpenTune registers both by default (`OpenShareCenter`); an application passes the
providers it wants in `OpenShareConfiguration.providers`. End users never supply API
keys, client ids or tokens, and neither does the developer.

The authorization machinery (`OpenShareProvider.authorizationRequirement`,
`OpenShareAuthenticationProvider`, `OpenShareAuthorizationContext`) still exists in the SDK for custom
providers that need sign-in. The built-in providers do not use it. The SDK ships no credential
store or PKCE helpers: a custom provider brings its own storage and does its own PKCE handling.

## How authorization fits in

This section describes the protocol, which a custom provider that needs sign-in uses.
The built-in providers are `.none` and never show a sign-in card.

Each `OpenShareProvider` states its `authorizationRequirement` (`.none` or `.required`) and, when
sign-in is required, exposes an `authenticator` (`OpenShareAuthenticationProvider`).
`authorizationStatus()` returns an `OpenShareAuthorizationStatus`:

| Status | Meaning |
| --- | --- |
| `.notRequired` | No sign-in is ever needed. |
| `.authorized(account:)` | Signed in; `account` is a display name when the provider knows one. |
| `.notAuthorized` | The user has not signed in yet. |
| `.unavailable(reason:)` | The provider cannot be authorized in this build or on this device; the reason is shown to the user. |

The official interface checks the status when a link is entered. When the user is not signed in,
the preview area shows a **Connect <provider>** card; pressing **Transfer Playlist** also signs in
first. A cancelled sign-in leaves the user on the link screen without an error.

Headless callers use `OpenShareClient.authorizationStatus(for:)`, `authorize(_:using:)` and
`signOut(of:)`, and pass an `OpenShareAuthorizationContext` of their own.

## Spotify — the old OAuth flow (removed 2026-11-30)

`SpotifyProvider` read playlists through the Spotify Web API. It was deleted with
`SpotifyWebAPI.swift`, `SpotifyAuthenticator.swift`, `SpotifyAuth.swift`,
`SpotifyConfiguration.swift`, `SpotifyModels.swift` and their tests. This section
records what it did and why it went away.

### Developer setup (no longer needed)

1. Register an app in the Spotify developer dashboard. Its client id belonged to you, the
   application developer. The SDK shipped no client id.
2. Register a redirect URI in the dashboard: a custom scheme (`myapp://spotify-auth`) or an https
   universal link. It had to match the configured value exactly.
3. Create the provider:

```swift
let spotify = OpenShareSpotifyConfiguration(
    clientID: "<your client id>",
    redirectURI: URL(string: "myapp://spotify-auth")!
)
if spotify.isValid {
    providers.append(SpotifyProvider(configuration: spotify))
}
```

`OpenShareSpotifyConfiguration.isValid` was true when the client id was at most 64 ASCII letters and
digits and the redirect was one an app can receive: a custom scheme or `https`. Plain `http`
redirects were rejected, including the loopback addresses Spotify itself accepts, because an app
cannot receive them; so was `localhost`. With an invalid configuration the provider reported
`.unavailable` with "Spotify sign-in isn't set up in this app. You can import a Spotify account
data export or a playlist file instead." The provider was registered only when the configuration was
valid, as OpenTune did, so Spotify was not advertised when it could not work.

A client secret was never used.

### Sign-in flow (no longer exists)

Authorization Code with PKCE, with no client secret:

1. A code verifier (64 unreserved characters) and an unguessable `state` (32 random bytes) were
   generated (`OpenSharePKCE`).
2. The system web authentication sheet opened
   `https://accounts.spotify.com/authorize` with `response_type=code`,
   `code_challenge_method=S256`, the challenge, the `state`, the redirect URI and the scopes.
3. The callback was accepted only if it reached the configured redirect URI (scheme, host, port and
   path match; no credentials) and carried the same `state`, compared in constant time. Otherwise
   sign-in stopped with "Spotify sign-in couldn't be verified, so it was stopped for your safety.
   Please try again."
4. The code was exchanged at `https://accounts.spotify.com/api/token` with the code verifier and
   the client id. Token requests were never retried, because an authorization code works once.
5. The provider read the user's profile (`GET /me`) for a display name. If Spotify answered that
   the account was not on a development-mode app's allowlist, the user was signed out again and the
   error was reported.

### Scopes (no longer requested)

`OpenShareSpotifyConfiguration.defaultScopes` was `["playlist-read-private",
"playlist-read-collaborative"]`: read-only playlist access, covering the user's private and
collaborative playlists. No write scopes and no profile scopes were requested (`display_name` and
`id` from `GET /me` needed none).

### Token storage and refresh (no longer stored)

- Tokens were kept in an `OpenShareCredentialStore`. The default was
  `OpenShareCredentialStores.platformDefault()`: the Keychain on Apple platforms
  (`OpenShareKeychainCredentialStore`, generic-password items readable after first unlock, this
  device only, not synchronized), and an in-memory store elsewhere.
- Keys were namespaced by client id (`spotify.token.<client id>`, `spotify.account.<client id>`),
  so two Spotify apps never shared tokens.
- The access token was refreshed when it expired within 60 seconds, one refresh at a time shared by
  concurrent callers. A 401 from the API triggered exactly one refresh and retry. A refresh token
  that Spotify rejected (`invalid_grant`) signed the user out; they signed in again.
- The token was only ever sent to `api.spotify.com`, over https. Tokens and authorization codes
  never appeared in thrown errors or descriptions.

### Sign-out (no longer exists)

```swift
await configuration.client.signOut(of: .spotify)
```

`signOut()` forgot the tokens on this device. Spotify documents no token revocation endpoint;
users removed the app's access at `SpotifyAuthenticator.manageAccessURLString`
(`https://www.spotify.com/account/apps/`).

### What Spotify allowed — and why the route was abandoned

What Spotify allowed mattered more than what a link looked like. The following was recorded in the
source (`SpotifyWebAPI.swift`, `SpotifyProvider.swift`, `SpotifyConfiguration.swift`) as checked
against Spotify's developer documentation. It was not re-verified against a live Spotify account
for this documentation, and Spotify changes these rules; treat the dashboard and Spotify's
documentation as authoritative.

- **Development mode.** New Spotify apps started in development mode. The app owner needed Spotify
  Premium, and at most five users, allowlisted in the dashboard, could use the app. Users who were
  not on the allowlist might be able to log in, but every API call returned 403. The SDK recognised
  that 403 and reported: "This app's Spotify access is in development mode, and this Spotify
  account isn't on the app's allowlist, so Spotify refused the request. Ask the app's developer to
  add the account. You can import a Spotify account data export or a playlist file instead."
- **Extended quota.** Unlimited users and a higher rate limit. According to the notes in the
  source, since 15 May 2025 Spotify accepted applications only from organizations (registered
  business, launched service, at least 250 000 monthly active users, key markets), through the
  developer dashboard.
- **Playlist items only for owners and collaborators.** The Web API served a playlist's tracks
  only to a signed-in user who owned or collaborated on it. For other playlists it returned
  metadata only, or 403. The SDK reported a 403 that was not about the allowlist as
  `OpenShareError.privateOrInaccessible` ("This Spotify playlist is private or not available to
  this account.").
- **Playlists made by Spotify.** Spotify answered 404 for some editorial and algorithmic playlists,
  which the Web API no longer served to third-party apps. The SDK reported: "This Spotify playlist
  (playlists made by Spotify may not be available to third-party apps; you can import a Spotify
  account data export or a playlist file instead) couldn't be found."
- **A public URL did not guarantee API access.** A link that opened in Spotify could still be
  refused or "not found" through the API.
- **Rate limits and quotas.** Spotify used a rolling 30-second window; a 429 normally carried
  `Retry-After`. The SDK waited out a `Retry-After` of up to 30 seconds (up to four retries, at
  most two concurrent requests) and otherwise threw
  `OpenShareError.rateLimited(retryAfterSeconds:)`. The source notes that development-mode quota
  was counted per developer account and that exceeding it also yielded 429.
- **Endpoints.** The provider used `GET /playlists/{id}` for metadata and
  `GET /playlists/{id}/items` (50 per page) for tracks, requesting only the fields it read.
- **Not transferable.** Liked Songs had no link the API could open ("Add the songs to a playlist in
  Spotify and share that instead."). Album, track, artist, show, episode, audiobook and chapter
  links were rejected as not being playlists. `AppleMusicProvider` supported albums;
  `SpotifyProvider` did not.

Nothing was scraped and no access control was worked around. The practical consequence was the
reason for removal: a developer client id plus user sign-in transferred only the signing-in user's
own and collaborated playlists, and only for at most 5 allowlisted users per app in development
mode. It did not transfer an arbitrary public Spotify link. The embed-page provider does, for
public playlists, at the cost of the 100-track cap and no stated total.

### What was read (old provider)

Up to `OpenShareLimits.maxTracksPerPlaylist` (20 000) tracks, following pagination to the end.
Podcast episodes and unavailable (null) entries were skipped and counted in the playlist's
`metadata` (`skippedEpisodes`, `skippedUnavailable`). Local files were kept as tracks without
Spotify ids, URLs or ISRCs and counted in `localFiles`.

### The fallback: files (still current)

When Spotify refuses access, a user can still transfer the playlist from a file:

- **Spotify account data export** ("Download your data"): extract the zip and open
  `Playlist1.json` (or `YourLibrary.json` for Liked Songs). The SDK reads these with
  `OpenShareSpotifyExportCodec` (`OpenShareFileFormat.spotifyExport`).
- **A playlist file** exported by another tool: CSV (including Exportify's and TuneMyMusic's
  column names), JSON, M3U, XSPF and the other formats in [File formats](FileFormats.md).

Present the interface with `OpenShareTransferSource.file(url)`. The link screen also offers file
import directly ("Import a Playlist File" under the URL field).

### Supported Spotify links (unchanged)

`https://open.spotify.com/playlist/{id}` (also with an `intl-xx/` or `embed/` prefix, and on
`play.spotify.com`), the legacy `/user/{user}/playlist/{id}`, `spotify:playlist:{id}`,
`spotify:user:{user}:playlist:{id}`, and short links on `spotify.link` and `spotify.app.link`,
which are expanded first.

## Apple Music — the old MusicKit flow (removed 2026-11-30)

`AppleMusicProvider` (in `OpenShareApple`) read playlists and albums through MusicKit. It was
read-only. It was replaced by `AppleMusicPageProvider` in `OpenShareCore`, which reads the public
playlist page; `OpenShareApple` is now an empty stub. This section records what the old flow
required.

### Developer setup (no longer needed)

1. Add `NSAppleMusicUsageDescription` to Info.plist.
2. Enable the MusicKit App Service for the app's bundle identifier in the Apple Developer account.
3. Register the provider: `AppleMusicProvider()`.

There were no tokens for the SDK to keep: MusicKit obtained its tokens itself, the system held the
permission, and the user changed it in Settings.

### Permission prompt (no longer shown)

`MusicKitAuthenticator.authorize(using:)` showed the system's Apple Music permission prompt
(`MusicAuthorization.request()`); the authorization context was not used. Before asking, it checked
that `NSAppleMusicUsageDescription` existed, because the system terminates an app that asks without
it; if the key was missing the error was "This app hasn't declared why it needs Apple Music access
(NSAppleMusicUsageDescription), so it can't ask for it."

| MusicKit status | Provider status |
| --- | --- |
| Authorized | `.authorized(account: nil)` |
| Not determined | `.notAuthorized` |
| Denied | `.unavailable`: "Apple Music access is turned off for this app. Turn it on in Settings." |
| Restricted | `.unavailable`: "Apple Music access is restricted on this device, for example by Screen Time or a device management profile." |

`signOut()` did nothing: the permission was managed by the user in Settings.

### MusicKit App Service (no longer needed)

When MusicKit could not get a developer token for the app (the App Service was not enabled for the
bundle identifier), requests failed and the SDK reported `AppleMusicProvider.musicKitServiceReason`:
"Apple Music lookups need the MusicKit App Service enabled for this app's bundle identifier."

### Catalog and library playlists

| Link | Kind | Notes |
| --- | --- | --- |
| `https://music.apple.com/{storefront}/playlist/{slug}/pl.{id}` | Catalog playlist | Includes public user playlists (`pl.u-…`). |
| `https://music.apple.com/{storefront}/album/{slug}/{id}` | Catalog album | A link to a single song on an album (`?i=`) is rejected. |
| `https://music.apple.com/library/playlist/p.{id}` | Library playlist | A playlist in the signed-in user's own library. Only that user's library was ever read; a library link from another account reported "This playlist from a personal Apple Music library is private or not available to this account." Reading library playlists on macOS needed macOS 14 or later. |

Links on `embed.music.apple.com`, `geo.music.apple.com` and legacy `itunes.apple.com` are also
recognised. Song, station, artist, music-video, curator, radio and similar links are rejected with
a reason. Apple Music short links are not handled (`AppleMusicProvider` did not declare the
`.shortLinks` capability).

Apple Music reported a track count for albums only, so a playlist's preview showed no count. The
page provider instead parses the page's "N Songs" total, so playlist previews now state a count
when the page states one.

### Storefront differences

Catalogs differ by region. When a catalog playlist or album was not found and the link's storefront
differed from the user's, the error named it: "This Apple Music playlist (shared from the GB store,
whose catalog may differ from yours) couldn't be found."

Other MusicKit conditions were mapped to messages: not signed in to Apple Music ("Sign in to Apple
Music in Settings, then try again."), the privacy notice not yet accepted ("Open the Music app
once and accept Apple Music's privacy notice, then try again."), and HTTP 429 as
`OpenShareError.rateLimited`.

Behaviour against the live Apple Music service was not verified for this documentation; the unit
tests covered link parsing and metadata mapping without MusicKit.

## Why the old flows were removed

- **Spotify could not transfer an arbitrary public link.** Development mode allowed at most 5
  allowlisted users, the app owner needed Premium, and the API served tracks only to owners and
  collaborators. Extended quota was effectively unavailable to an individual developer. A user
  pasting a friend's public playlist link got a 403.
- **Apple Music needed developer-side setup and a user permission for public content.** The
  MusicKit App Service, a usage description and a permission prompt gated even public catalog
  playlists, and library playlists were owner-only in any case.
- **The public pages serve the same public playlists to any browser** with no setup, no sign-in
  and no credentials. The embed page caps Spotify at 100 tracks and states no total; the Apple
  Music page states its total. Those limits are surfaced honestly (possibly-truncated flag,
  completed-with-errors) instead of hidden. Private and library playlists are covered by file
  import, which is offered in the link screen at the point of failure.

## Writing a custom provider

A provider turns a link into an `OpenSharePlaylist`. Implementations must not bypass access
controls, extract tokens from page data, or impersonate a first-party client. The built-in
providers read the services' public pages; a custom provider may do the same for a service that
serves its playlists publicly, or use the service's official API where one exists. They own their
pagination (returning the complete accessible tracklist), their error mapping (throwing
`OpenShareError`) and their rate-limit handling.

```swift
import OpenShare

struct ExampleProvider: OpenShareProvider {
    let id = OpenShareProviderID("example")
    var displayName: String { "Example Music" }
    let capabilities: OpenShareProviderCapabilities = [.publicPlaylists]
    let urlPatterns = [OpenShareURLPattern(hosts: ["music.example.com"], example: "https://music.example.com/playlist/…")]
    let authorizationRequirement: OpenShareAuthorizationRequirement = .none

    // Syntactic only: no I/O here.
    func recognize(_ input: String) -> OpenShareLinkRecognition {
        guard let url = URL(string: input), url.host == "music.example.com" else { return .notRecognized }
        let parts = url.pathComponents
        guard parts.count == 3, parts[1] == "playlist" else {
            return .rejected(.notAPlaylist(reason: "That Example Music link doesn't point to a playlist."))
        }
        return .playlist(OpenSharePlaylistReference(provider: id, id: parts[2]))
    }

    func playlist(
        for reference: OpenSharePlaylistReference,
        progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?
    ) async throws -> OpenSharePlaylist {
        // Call the service's official API here, page by page.
        let tracks = [
            OpenShareTrack(title: "First Song", artists: [OpenShareArtist(name: "An Artist")], position: 0),
        ]
        progress?(OpenShareRetrievalProgress(loadedTracks: tracks.count, totalTracks: tracks.count))
        return OpenSharePlaylist(
            title: "Example Playlist",
            source: OpenShareSource(provider: id, playlistID: reference.id, url: reference.canonicalURL),
            tracks: tracks
        )
    }
}
```

Notes on the protocol:

- `recognize(_:)` is called with the pasted text after the SDK's generic checks (https, no
  credentials, default port, DNS host name). Return `.notRecognized` for anything that is not
  yours, `.playlist` for a playlist link, `.shortLink` for a short link that must be expanded, and
  `.rejected` with a reason for your links that cannot be transferred.
- `urlPatterns` lists the hosts you handle. Bare "host/path" input is accepted for these hosts,
  and short-link redirects are only followed to hosts listed here.
- `summary(for:)` is optional (the default throws `unsupportedFormat`). Implement it and declare
  `.summaries` to get a preview on the link screen.
- `metadataRetention` defaults to `.allowed`. Return `.transferOnly` when the service's terms do
  not allow keeping its metadata: the generated document is then deleted when the transfer ends
  and export is not offered.
- Only advertise capabilities the implementation really returns.
- `displayName` is the name the interface shows for the provider (on chips, in the sign-in card
  and in history). The default is `id.displayName`, which for a custom id is its raw value.

### A custom authenticator

For a provider that needs sign-in, set `authorizationRequirement` to `.required` and return an
`OpenShareAuthenticationProvider` from `authenticator`. Bring your own token storage — the SDK
ships no credential store:

```swift
/// Token storage the application provides; the SDK ships none.
protocol TokenStorage: Sendable {
    func data(forKey key: String) throws -> Data?
    func setData(_ data: Data?, forKey key: String) throws
}

actor ExampleAuthenticator: OpenShareAuthenticationProvider {
    nonisolated let provider = OpenShareProviderID("example")
    private let store: any TokenStorage
    private let authorizeURL = URL(string: "https://accounts.example.com/authorize")!
    private let redirectURI = URL(string: "myapp://example-auth")!

    init(store: any TokenStorage) {
        self.store = store
    }

    func status() async -> OpenShareAuthorizationStatus {
        let token = try? store.data(forKey: "example.token")
        return token == nil ? .notAuthorized : .authorized(account: nil)
    }

    func authorize(using context: any OpenShareAuthorizationContext) async throws {
        // Build the authorization URL with PKCE and state (RFC 7636, S256) yourself, then:
        let callback = try await context.authenticate(at: authorizeURL, callbackURL: redirectURI)
        // Validate `state`, exchange the code for a token, then store it:
        _ = callback
        try store.setData(Data("token".utf8), forKey: "example.token")
    }

    func signOut() async {
        try? store.setData(nil, forKey: "example.token")
    }
}
```

`OpenShareAuthorizationContext` has one method, `authenticate(at:callbackURL:)`, which opens the
URL for the user and returns the callback URL the provider redirected to. The official interface
supplies an implementation backed by `ASWebAuthenticationSession`; headless callers supply their
own. Providers with a native permission prompt ignore the context.

`OpenShareHTTPClient` is available for provider requests: it enforces https and a host allow-list,
never follows redirects automatically, bounds concurrency and retries per `OpenShareRetryPolicy`.

### Registering at run time

Pass the provider in the configuration:

```swift
let configuration = OpenShareConfiguration(
    destination: destination,
    providers: [ExampleProvider(), SpotifyEmbedProvider(), AppleMusicPageProvider()]
)
```

or register it on a client at any time:

```swift
configuration.client.register(ExampleProvider())
// or
let client = OpenShareClient(providers: [ExampleProvider()])
client.registry.unregister(OpenShareProviderID("example"))
```

A later registration with the same `id` replaces the earlier one. Nothing in the SDK needs to
change. The official interface lists the registered providers' display names on the link screen.

## Additional provider readiness

YouTube Music, Deezer, TIDAL, SoundCloud, Amazon Music, Qobuz and Audiomack are **not
implemented**. The SDK does not recognise their links (they are reported as
`OpenShareError.unsupportedProvider(host:)`), ships no code for their APIs, and does not advertise
them.

What exists is the extension point described above. To add one of them, an application would:

1. Obtain authorized API access from that service under its developer terms.
2. Implement `OpenShareProvider` (link recognition, playlist retrieval with pagination, error and
   rate-limit mapping) and, where the service requires user sign-in, an
   `OpenShareAuthenticationProvider`.
3. Set `metadataRetention` according to the service's terms.
4. Register the provider through `OpenShareConfiguration.providers`.

Until then, playlists from those services can only be transferred from a playlist file in one of
the supported formats.
