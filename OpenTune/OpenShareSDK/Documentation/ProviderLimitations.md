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

The credential-free URL-to-file mechanism is implemented: `SpotifyEmbedProvider` reads
the public Spotify embed page (at most 100 tracks) and `AppleMusicPageProvider` reads the
public Apple Music playlist page (tracklist + "N Songs" total, enriched by the keyless
iTunes Search API). No API key, JWT, entitlement or client id is needed. The OAuth and
MusicKit providers that used to serve these sources were removed in the same change; the
[Provider authorization](ProviderAuthorization.md) page describes the old flow and is
kept as a record of what was removed.

## Spotify: what is public without authorization

Almost nothing useful for a transfer:

- **oEmbed metadata only.** The only credential-free public surface is Spotify's oEmbed
  endpoint, which returns playlist metadata — title, author name, thumbnail — and no
  tracklist. It is not implemented in the SDK.
- **No tracklist without a token.** The Web API serves a playlist's tracks only to a
  signed-in user who owns or collaborates on it. Anyone else gets 403
  (`OpenShareError.privateOrInaccessible`). A public link is not access.
- **Embed pages are the source.** `SpotifyEmbedProvider` reads the server-rendered embed
  page (`open.spotify.com/embed/playlist/{id}`) plus oEmbed for title and cover. The main
  `open.spotify.com` page is not used. The embed page lists at most 100 tracks and states
  no total, so a first retrieval that reads exactly 100 is reported as possibly truncated
  and offers **Next Batch** (see [Batches past the first 100](#batches-past-the-first-100)).

## Spotify: what authorization used to get you

This section is a record of the removed Web API route, kept because it explains why the
SDK does not use it. The OAuth provider (`SpotifyProvider`, `SpotifyWebAPI.swift` and
the rest of the old Spotify stack) was removed 2026-11-30 in favor of the credential-free
embed-page provider. With a signed-in user, the Web API had narrowed sharply since early
2026 (verified against Spotify's developer documentation at the time):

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

The practical consequence, which is why the route was abandoned: a developer client id
plus user sign-in transferred only the signing-in user's own and collaborated playlists,
and only for at most 5 allowlisted users per app in development mode. It did not transfer
an arbitrary public Spotify link. The embed-page provider does, for public playlists, at
the cost of the 100-track cap and no stated total.

## Apple Music: what is public without authorization

The public playlist page, not an endpoint:

- **No public playlist endpoint exists.** Apple exposes no unauthenticated endpoint that
  returns a playlist's tracklist, and no public metadata endpoint comparable to Spotify's
  oEmbed. `AppleMusicPageProvider` reads the playlist page itself: the tracklist from the
  page payload (JSON-LD, falling back to the server-data blob) and the total from the
  page's "N Songs" text, enriched per track by the keyless iTunes Search API (album,
  exact duration, explicitness). Page parsing, not a supported API.
- **Library playlists are owner-only.** A library link (`p.…`) works only for the account
  whose library it came from, so the provider rejects it as private or inaccessible.
  There is no way to read another user's library playlist without their sign-in, and the
  SDK does not attempt one.

## Batches past the first 100

A transfer moves a Spotify playlist 100 songs at a time. The first batch comes from the embed
page. When that page is full, the finished screen shows **Next Batch**: it retrieves the next
100 songs, appends them to the same session, document and destination playlist, and repeats
until the playlist's stated total has been read.

- **How the later batches are read.** `SpotifyEmbedProvider.playlistBatch(for:offset:limit:)`
  takes the anonymous session token that Spotify's own embed page hands to every visitor and
  asks the web player's playlist query (`api-partner.spotify.com/pathfinder`) for one page of
  tracks. No developer credentials and no user sign-in are involved, and the token is used for
  that one request and never stored.
- **This route is undocumented.** It is the embed player's private interface, identified by a
  persisted-query hash (`SpotifyEmbedProvider.batchQueryHash`). Spotify can change or close it
  at any time. When it does, Next Batch fails with "Spotify didn't allow the rest of this
  playlist to be read", the songs already transferred stay in the playlist, and importing a
  playlist file remains the way to bring over the rest.
- **What a batch carries.** Title, artists, album name, duration and the explicit flag. Entries
  that are not songs (episodes, removed tracks) are skipped and counted.
- **Other providers.** A provider opts in with the `.batches` capability and
  `playlistBatch(for:offset:limit:)`. Apple Music does not: its page states the total and the
  SDK reports a shortfall instead.

## Completeness limits

Even when a provider does return a tracklist, completeness is not always verifiable:

- **Spotify's embed page states no total, and caps at 100 tracks.** A first retrieval that
  reads exactly 100 is flagged `possiblyTruncated`, records `nextBatchOffset`, and the
  transfer ends as completed-with-errors with a message pointing at Next Batch. Each further
  batch reports the playlist's real total, so the flag is cleared once it is known. The skipped counts
  (`skippedEpisodes`, `skippedUnavailable`) are written to the playlist metadata and read
  back into the session, so tracks lost to skipping count against the reported total.
- **Apple Music states a total, and the SDK checks it.** The page's "N Songs" total is
  parsed into `expectedTotal` and compared against what was retrieved; a shortfall ends
  the transfer as completed-with-errors, never as a complete success.
- **Both providers cap at 20 000 tracks.** `OpenShareLimits.maxTracksPerPlaylist` is
  20 000. A larger playlist is truncated to 20 000 and the dropped count is recorded and
  reported, so the transfer ends as completed-with-errors, not success.
- **Catalogs differ by region.** An Apple Music item may not exist in the user's
  storefront, and a Spotify track may be unavailable in the user's market. A track the
  source lists but the destination catalog does not carry is a failed track, not a
  missing one.

## The file-import fallback

When a provider cannot retrieve a link — private, deleted, region-locked, or the page
layout changed — the fallback is files. It exists and works today:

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

File import is offered in the link screen itself: an "Import a Playlist File" button sits
under the URL field, appears in the unavailable-preview when a link cannot transfer, and
appears under a retrieval error. It accepts playlist files (`.openshare`, `.json`,
`.plist`, `.xml`, `.csv`, `.txt`, `.m3u`, `.xspf` and the other formats in
[File formats](FileFormats.md)), including a Spotify account-data export
(`PlaylistN.json`) or an Apple Music XML export.

## What was deliberately not done

- No scraping of private APIs. The providers read the public pages the services serve
  to any browser (Spotify embed page, Apple Music playlist page) and the keyless iTunes
  Search API — page parsing, not a supported API, and either provider can change its
  markup without notice. When a page stops parsing, the transfer fails loudly with a
  file-import fallback instead of silently returning a partial list.
- No extraction of tokens from page data, embed payloads or private client calls.
- No impersonation of a first-party client and no bypass of authorization or rate
  limits. Rate limits are honored (`Retry-After`, bounded retries, at most 2 concurrent
  Spotify requests).
- No client secret anywhere in the SDK, and no API key, JWT, entitlement or client id
  is needed for the transfer flow at all.

## Open verification items (Mac gate)

The credential-free URL-to-file providers (`SpotifyEmbedProvider`,
`AppleMusicPageProvider`) were built and tested against the pages' rendered text as
observed from this VM; raw HTML could not be inspected here, so the following need
checking on a Mac against the live pages before the URL-to-file flow is called done:

1. **Spotify embed page:** does the raw HTML carry a total track count, album names,
   or more than 100 tracks in an embedded payload? The provider treats exactly 100
   read tracks as "may contain more".
2. **Apple Music page:** which payload carries the full tracklist — the JSON-LD
   MusicPlaylist block or the serialized server-data blob? Is the "N Songs" total
   reliably parseable from the meta description?
3. **Apple Music embed (`embed.music.apple.com`):** truly unusable, or merely
   uncrawlable? The provider reads the canonical `music.apple.com` page either way.

The removal greps were done during the provider replacement: the SDK's
`OpenShareCredentialStore` and `OpenSharePKCE` had no remaining production consumer (only their own security
tests), so both were deleted in the security slice; nothing in the app uses MusicKit for playback (playback is
YouTube/Innertube-based), so the MusicKit App Service, developer token and
`NSAppleMusicUsageDescription` for this flow can be dropped from the Xcode project —
that removal itself is a Mac-gate step, listed in the §32 report.
