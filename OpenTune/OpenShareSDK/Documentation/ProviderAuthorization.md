# Provider authorization

Source providers read playlists through each service's official, authorized API. This page
describes what the application developer must set up for each built-in provider, what the user
sees, what each service currently allows, and how to add a provider of your own.

End users never supply API keys, client ids or tokens. The application developer configures the
providers once; users sign in with their own accounts through the service's own sign-in.

Related pages: [Installation](Installation.md), [Privacy and security](PrivacyAndSecurity.md),
[Troubleshooting](Troubleshooting.md), [Error handling](ErrorHandling.md).

## How authorization fits in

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

## Spotify

`SpotifyProvider` reads playlists through the Spotify Web API.

### Developer setup

1. Register an app in the Spotify developer dashboard. Its client id belongs to you, the
   application developer. The SDK ships no client id.
2. Register a redirect URI in the dashboard: a custom scheme (`myapp://spotify-auth`) or an https
   universal link. It must match the configured value exactly.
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

`OpenShareSpotifyConfiguration.isValid` is true when the client id is at most 64 ASCII letters and
digits and the redirect is one an app can receive: a custom scheme or `https`. Plain `http`
redirects are rejected, including the loopback addresses Spotify itself accepts, because an app
cannot receive them; so is `localhost`. With an invalid configuration the provider reports
`.unavailable` with "Spotify sign-in isn't set up in this app. You can import a Spotify account
data export or a playlist file instead." Register the provider only when the configuration is
valid, as OpenTune does, so Spotify is not advertised when it cannot work.

Never commit a client id tied to someone's account, and never add a client secret.

### Sign-in flow

Authorization Code with PKCE, with no client secret:

1. A code verifier (64 unreserved characters) and an unguessable `state` (32 random bytes) are
   generated (`OpenSharePKCE`).
2. The system web authentication sheet opens
   `https://accounts.spotify.com/authorize` with `response_type=code`,
   `code_challenge_method=S256`, the challenge, the `state`, the redirect URI and the scopes.
3. The callback is accepted only if it reached the configured redirect URI (scheme, host, port and
   path match; no credentials) and carries the same `state`, compared in constant time. Otherwise
   sign-in stops with "Spotify sign-in couldn't be verified, so it was stopped for your safety.
   Please try again."
4. The code is exchanged at `https://accounts.spotify.com/api/token` with the code verifier and
   the client id. Token requests are never retried, because an authorization code works once.
5. The provider reads the user's profile (`GET /me`) for a display name. If Spotify answers that
   the account is not on a development-mode app's allowlist, the user is signed out again and the
   error is reported.

### Scopes

`OpenShareSpotifyConfiguration.defaultScopes` is `["playlist-read-private",
"playlist-read-collaborative"]`: read-only playlist access, covering the user's private and
collaborative playlists. No write scopes and no profile scopes are requested (`display_name` and
`id` from `GET /me` need none). Pass a different `scopes` array to the initializer to change them.

### Token storage and refresh

- Tokens are kept in an `OpenShareCredentialStore`. The default is
  `OpenShareCredentialStores.platformDefault()`: the Keychain on Apple platforms
  (`OpenShareKeychainCredentialStore`, generic-password items readable after first unlock, this
  device only, not synchronized), and an in-memory store elsewhere.
- Keys are namespaced by client id (`spotify.token.<client id>`, `spotify.account.<client id>`),
  so two Spotify apps never share tokens.
- The access token is refreshed when it expires within 60 seconds, one refresh at a time shared by
  concurrent callers. A 401 from the API triggers exactly one refresh and retry. A refresh token
  that Spotify rejects (`invalid_grant`) signs the user out; they sign in again.
- The token is only ever sent to `api.spotify.com`, over https. Tokens and authorization codes
  never appear in thrown errors or descriptions.

Pass your own store to keep tokens elsewhere:

```swift
let provider = SpotifyProvider(
    configuration: spotify,
    credentialStore: OpenShareKeychainCredentialStore(service: "com.example.myapp.openshare")
)
```

### Sign-out

```swift
await configuration.client.signOut(of: .spotify)
```

`signOut()` forgets the tokens on this device. Spotify documents no token revocation endpoint;
users remove the app's access at `SpotifyAuthenticator.manageAccessURLString`
(`https://www.spotify.com/account/apps/`).

### What Spotify currently allows

What Spotify allows matters more than what a link looks like. The following is recorded in the
source (`SpotifyWebAPI.swift`, `SpotifyProvider.swift`, `SpotifyConfiguration.swift`) as checked
against Spotify's developer documentation. It was not re-verified against a live Spotify account
for this documentation, and Spotify changes these rules; treat the dashboard and Spotify's
documentation as authoritative.

- **Development mode.** New Spotify apps start in development mode. The app owner needs Spotify
  Premium, and at most five users, allowlisted in the dashboard, can use the app. Users who are
  not on the allowlist may be able to log in, but every API call returns 403. The SDK recognises
  that 403 and reports: "This app's Spotify access is in development mode, and this Spotify
  account isn't on the app's allowlist, so Spotify refused the request. Ask the app's developer to
  add the account. You can import a Spotify account data export or a playlist file instead."
- **Extended quota.** Unlimited users and a higher rate limit. According to the notes in the
  source, since 15 May 2025 Spotify accepts applications only from organizations (registered
  business, launched service, at least 250 000 monthly active users, key markets), through the
  developer dashboard.
- **Playlist items only for owners and collaborators.** The Web API serves a playlist's tracks
  only to a signed-in user who owns or collaborates on it. For other playlists it returns
  metadata only, or 403. The SDK reports a 403 that is not about the allowlist as
  `OpenShareError.privateOrInaccessible` ("This Spotify playlist is private or not available to
  this account.").
- **Playlists made by Spotify.** Spotify answers 404 for some editorial and algorithmic playlists,
  which the Web API no longer serves to third-party apps. The SDK reports: "This Spotify playlist
  (playlists made by Spotify may not be available to third-party apps; you can import a Spotify
  account data export or a playlist file instead) couldn't be found."
- **A public URL does not guarantee API access.** A link that opens in Spotify can still be
  refused or "not found" through the API.
- **Rate limits and quotas.** Spotify uses a rolling 30-second window; a 429 normally carries
  `Retry-After`. The SDK waits out a `Retry-After` of up to 30 seconds (up to four retries, at
  most two concurrent requests) and otherwise throws
  `OpenShareError.rateLimited(retryAfterSeconds:)`. The source notes that development-mode quota
  is counted per developer account and that exceeding it also yields 429.
- **Endpoints.** The provider uses `GET /playlists/{id}` for metadata and
  `GET /playlists/{id}/items` (50 per page) for tracks, requesting only the fields it reads.
- **Not transferable.** Liked Songs has no link the API can open ("Add the songs to a playlist in
  Spotify and share that instead."). Album, track, artist, show, episode, audiobook and chapter
  links are rejected as not being playlists. `AppleMusicProvider` supports albums;
  `SpotifyProvider` does not.

Nothing is scraped and no access control is worked around.

### What is read

Up to `OpenShareLimits.maxTracksPerPlaylist` (20 000) tracks, following pagination to the end.
Podcast episodes and unavailable (null) entries are skipped and counted in the playlist's
`metadata` (`skippedEpisodes`, `skippedUnavailable`). Local files are kept as tracks without
Spotify ids, URLs or ISRCs and counted in `localFiles`.

### The fallback: files

When Spotify refuses API access, a user can still transfer the playlist from a file:

- **Spotify account data export** ("Download your data"): extract the zip and open
  `Playlist1.json` (or `YourLibrary.json` for Liked Songs). The SDK reads these with
  `OpenShareSpotifyExportCodec` (`OpenShareFileFormat.spotifyExport`).
- **A playlist file** exported by another tool: CSV (including Exportify's and TuneMyMusic's
  column names), JSON, M3U, XSPF and the other formats in [File formats](FileFormats.md).

Present the interface with `OpenShareTransferSource.file(url)`.

### Supported Spotify links

`https://open.spotify.com/playlist/{id}` (also with an `intl-xx/` or `embed/` prefix, and on
`play.spotify.com`), the legacy `/user/{user}/playlist/{id}`, `spotify:playlist:{id}`,
`spotify:user:{user}:playlist:{id}`, and short links on `spotify.link` and `spotify.app.link`,
which are expanded first.

## Apple Music

`AppleMusicProvider` (in `OpenShareApple`) reads playlists and albums through MusicKit. It is
read-only.

### Developer setup

1. Add `NSAppleMusicUsageDescription` to Info.plist.
2. Enable the MusicKit App Service for the app's bundle identifier in the Apple Developer account.
3. Register the provider: `AppleMusicProvider()`.

There are no tokens for the SDK to keep: MusicKit obtains its tokens itself, the system holds the
permission, and the user changes it in Settings.

### Permission prompt

`MusicKitAuthenticator.authorize(using:)` shows the system's Apple Music permission prompt
(`MusicAuthorization.request()`); the authorization context is not used. Before asking, it checks
that `NSAppleMusicUsageDescription` exists, because the system terminates an app that asks without
it; if the key is missing the error is "This app hasn't declared why it needs Apple Music access
(NSAppleMusicUsageDescription), so it can't ask for it."

| MusicKit status | Provider status |
| --- | --- |
| Authorized | `.authorized(account: nil)` |
| Not determined | `.notAuthorized` |
| Denied | `.unavailable`: "Apple Music access is turned off for this app. Turn it on in Settings." |
| Restricted | `.unavailable`: "Apple Music access is restricted on this device, for example by Screen Time or a device management profile." |

`signOut()` does nothing: the permission is managed by the user in Settings.

### MusicKit App Service

When MusicKit cannot get a developer token for the app (the App Service is not enabled for the
bundle identifier), requests fail and the SDK reports `AppleMusicProvider.musicKitServiceReason`:
"Apple Music lookups need the MusicKit App Service enabled for this app's bundle identifier."

### Catalog and library playlists

| Link | Kind | Notes |
| --- | --- | --- |
| `https://music.apple.com/{storefront}/playlist/{slug}/pl.{id}` | Catalog playlist | Includes public user playlists (`pl.u-…`). |
| `https://music.apple.com/{storefront}/album/{slug}/{id}` | Catalog album | A link to a single song on an album (`?i=`) is rejected. |
| `https://music.apple.com/library/playlist/p.{id}` | Library playlist | A playlist in the signed-in user's own library. Only that user's library is ever read; a library link from another account reports "This playlist from a personal Apple Music library is private or not available to this account." Reading library playlists on macOS needs macOS 14 or later. |

Links on `embed.music.apple.com`, `geo.music.apple.com` and legacy `itunes.apple.com` are also
recognised. Song, station, artist, music-video, curator, radio and similar links are rejected with
a reason. Apple Music short links are not handled (`AppleMusicProvider` does not declare the
`.shortLinks` capability).

Apple Music reports a track count for albums only, so a playlist's preview shows no count.

### Storefront differences

Catalogs differ by region. When a catalog playlist or album is not found and the link's storefront
differs from the user's, the error names it: "This Apple Music playlist (shared from the GB store,
whose catalog may differ from yours) couldn't be found."

Other MusicKit conditions are mapped to messages: not signed in to Apple Music ("Sign in to Apple
Music in Settings, then try again."), the privacy notice not yet accepted ("Open the Music app
once and accept Apple Music's privacy notice, then try again."), and HTTP 429 as
`OpenShareError.rateLimited`.

Behaviour against the live Apple Music service was not verified for this documentation; the unit
tests cover link parsing and metadata mapping without MusicKit.

## Writing a custom provider

A provider turns a link into an `OpenSharePlaylist`. Implementations must use the service's
official, authorized API and must not scrape or bypass access controls. They own their pagination
(returning the complete accessible tracklist), their error mapping (throwing `OpenShareError`) and
their rate-limit handling.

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
`OpenShareAuthenticationProvider` from `authenticator`:

```swift
actor ExampleAuthenticator: OpenShareAuthenticationProvider {
    nonisolated let provider = OpenShareProviderID("example")
    private let store: any OpenShareCredentialStore
    private let authorizeURL = URL(string: "https://accounts.example.com/authorize")!
    private let redirectURI = URL(string: "myapp://example-auth")!

    init(store: any OpenShareCredentialStore = OpenShareCredentialStores.platformDefault()) {
        self.store = store
    }

    func status() async -> OpenShareAuthorizationStatus {
        let token = try? store.data(forKey: "example.token")
        return token == nil ? .notAuthorized : .authorized(account: nil)
    }

    func authorize(using context: any OpenShareAuthorizationContext) async throws {
        // Build the authorization URL with PKCE and state (see OpenSharePKCE), then:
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
    providers: [ExampleProvider(), AppleMusicProvider()]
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
