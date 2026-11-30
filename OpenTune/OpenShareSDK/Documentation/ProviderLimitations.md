# Provider limitations

The limits of what the built-in providers can retrieve, and the investigation behind
them. This is the written record of the credential-free retrieval question: what is
publicly accessible without any authorization, per provider, and what is not. The
short version: **no credential-free complete tracklist route exists through the
official APIs of either provider.** A public playlist link does not guarantee API
access.

Related pages: [Provider capabilities](ProviderCapabilities.md),
[Provider authorization](ProviderAuthorization.md), [File formats](FileFormats.md),
[Troubleshooting](Troubleshooting.md).

## The target: no keys, no sign-in

The intended flow for OpenTune is: a user pastes a playlist URL; the SDK turns the URL
into a file; the app searches its own catalog for every song in the file and creates a
new playlist. **Neither the user nor the developer supplies an API key, an Apple Music
JWT, an entitlement or a client id for this flow.** That is the standing requirement, and
it is what this page measures the providers against.

The credential-free URL-to-file mechanism is under active implementation. It does not
exist yet, and this page does not claim it works. Until it lands, the providers behave
as documented in [Provider authorization](ProviderAuthorization.md): Spotify needs the
developer's own client id plus user sign-in, and Apple Music needs the MusicKit App
Service plus the user's permission. Those sections are the current behavior; this page is
the investigation record and the target state.

## Spotify: what is public without authorization

Almost nothing useful for a transfer:

- **oEmbed metadata only.** The only credential-free public surface is Spotify's oEmbed
  endpoint, which returns playlist metadata — title, author name, thumbnail — and no
  tracklist. It is not implemented in the SDK.
- **No tracklist without a token.** The Web API serves a playlist's tracks only to a
  signed-in user who owns or collaborates on it. Anyone else gets 403
  (`OpenShareError.privateOrInaccessible`). A public link is not access.
- **Embed pages are not a source.** The tracklist is not scraped from the Spotify web
  player or embed page, and no token is extracted from page data. That route is
  forbidden by the SDK's own rules and is not pursued.

## Spotify: what authorization actually gets you

Even with a signed-in user, the Web API has narrowed sharply since early 2026 (verified
against Spotify's developer documentation; the findings are recorded as comments in
`Sources/OpenShareCore/Providers/Spotify/SpotifyWebAPI.swift`):

- **Owner or collaborator only.** `GET /v1/playlists/{id}/items` returns tracks only for
  playlists the current user owns or collaborates on; otherwise 403.
- **Development mode, at most 5 users.** New apps start in development mode: the app
  owner needs Premium, and at most 5 users per app, allowlisted in the Spotify Developer
  Dashboard. Users not on the allowlist may be able to log in, but every API call returns
  403. Extended quota mode (unlimited users, higher rate limit) is accepted only from
  organizations — registered business, launched service, at least 250 000 monthly active
  users in key markets — with review taking up to 6 weeks.
- **Editorial and algorithmic playlists answer 404.** Playlists made by Spotify are no
  longer served to third-party apps, even when the link is public.
- **Removed endpoints.** `GET /v1/playlists/{id}/tracks` is deprecated and was removed
  for development-mode apps in February 2026; the SDK uses `/items`. Batch GETs
  (`/tracks`, `/albums`, `/artists`) and `/users/{id}/playlists` were removed at the same
  time. Track `linked_from`, `popularity` and `available_markets` are gone.
- **ISRCs remain.** The removal of `external_ids` (ISRC) from tracks and albums was
  reverted in March 2026, so ISRCs are still returned.
- **Quota is counted per developer account**, and exceeding it returns 429 with reason
  `QUOTA_EXCEEDED`.

The practical consequence: a developer client id plus user sign-in transfers only the
signing-in user's own and collaborated playlists, and only for at most 5 allowlisted
users per app in development mode. It does not transfer an arbitrary public Spotify link.

## Apple Music: what is public without authorization

Nothing:

- **No public playlist endpoint exists.** Apple exposes no unauthenticated endpoint that
  returns a playlist's tracklist, and no public metadata endpoint comparable to Spotify's
  oEmbed.
- **MusicKit is the only route, and it is not credential-free.** Catalog and library
  playlists are read through MusicKit, which needs the MusicKit App Service enabled for
  the app's bundle identifier (a developer-side setup), the `NSAppleMusicUsageDescription`
  usage description, and the user's permission — gated on `.authorized` even for public
  catalog playlists. Without permission the provider reports that authorization is
  required; without the App Service it reports that the service must be enabled.
- **Library playlists are owner-only.** A library link (`p.…`) works only for the account
  whose library it came from.

## Completeness limits

Even when a provider does return a tracklist, completeness is not always verifiable:

- **Spotify reports a total; the SDK does not check it.** The reported total is captured
  during retrieval (`reportedTotal`) but never persisted or compared against what was
  retrieved, and the transfer result has no reported-count field. A source that returned
  fewer tracks than it reported is currently reported as a complete success. The skipped
  counts (`skippedEpisodes`, `skippedUnavailable`) are written to the playlist metadata
  but never read back, so tracks lost to skipping are not surfaced either. Both are
  under remediation.
- **Apple Music reports no total for playlists.** `summary()` returns a nil track count
  for playlists (Apple Music reports counts for albums only), so there is nothing to
  compare the retrieved tracklist against. Completeness of an Apple Music playlist
  transfer is unverifiable by construction.
- **Both providers cap at 20 000 tracks.** `OpenShareLimits.maxTracksPerPlaylist` is
  20 000. The import path rejects a larger playlist; the transfer path currently
  truncates it silently and reports success. That inconsistency is under remediation.
- **Catalogs differ by region.** An Apple Music item may not exist in the user's
  storefront, and a Spotify track may be unavailable in the user's market. A track the
  source lists but the destination catalog does not carry is a failed track, not a
  missing one.

## The file-import fallback

Because no provider can be relied on for an arbitrary public link, the SDK's working
fallback is files. It exists and works today:

- `OpenShareClient.readAll` reads a playlist file (`.openshare`, `.plist`, `.xml`,
  `.csv`, `.json` and the other formats in [File formats](FileFormats.md)) into a
  document; `OSTransferCoordinator.loadFile` and `OpenShareCenter.open(file:)` start a
  transfer from it.
- A user can import a Spotify account data export (`PlaylistN.json`, `YourLibrary.json`)
  or a playlist file exported from any service that writes one of the supported formats.
  The file is the canonical input: the transfer engine validates it, writes it as a
  `.openshare` document, reads it back, and matches from the read-back document.
- Fields a file does not supply stay nil — nothing is invented. A file without durations
  still transfers; matching falls back to title, artist and version (see
  [Track verification](TrackVerification.md)).

What is missing is reachability: the fallback is not offered in the link screen's
interface at the point where a URL retrieval fails, so a user whose link cannot be
retrieved has to discover file import on their own. That is under remediation, and it is
the bridge to the credential-free URL-to-file flow: the same file the fallback reads is
what the URL-to-file mechanism will produce.

## What was deliberately not done

- No scraping of Spotify or Apple Music web pages, embed players or private APIs.
- No extraction of tokens from page data, embed payloads or private client calls.
- No impersonation of a first-party client and no bypass of authorization or rate
  limits. Rate limits are honored (`Retry-After`, bounded retries, at most 2 concurrent
  Spotify requests).
- No client secret anywhere in the SDK; Spotify uses Authorization Code + PKCE only,
  and Apple Music keeps no tokens at all — the system holds the MusicKit permission.
