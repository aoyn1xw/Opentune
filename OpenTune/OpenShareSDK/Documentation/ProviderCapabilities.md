# Provider capabilities

What each built-in provider can return, per the implementations in
`Sources/OpenShareCore/Providers/` and `Sources/OpenShareApple/`. Capabilities are
declared on the provider as `OpenShareProviderCapabilities` and are only advertised when
the implementation really returns the data. Both built-in providers have
`authorizationRequirement == .required`: every request needs the user's authorization
(Spotify OAuth sign-in, or the MusicKit permission prompt). What that authorization
requires — and what is not available without it — is in
[Provider limitations](ProviderLimitations.md) and
[Provider authorization](ProviderAuthorization.md).

Related pages: [Provider limitations](ProviderLimitations.md),
[Provider authorization](ProviderAuthorization.md),
[Catalog search and matching](CatalogSearch.md), [File formats](FileFormats.md).

## Capability matrix

| Capability | Spotify | Apple Music |
| --- | --- | --- |
| Public playlists | Yes | Yes |
| Private playlists (owner's own) | Yes | Yes (library playlists, owner's own only) |
| Albums | No | Yes |
| ISRC | Yes | Yes |
| Artwork | Yes (playlist image) | Yes (playlist, album and track artwork, up to 1024 px) |
| Descriptions | Yes | Yes |
| Explicit flags | Yes | Yes |
| Release dates | Yes | Yes |
| Summaries (metadata without the tracklist) | Yes | Yes |
| Short links | Yes | No |

Limits shared by both providers: at most `OpenShareLimits.maxTracksPerPlaylist` (20 000)
tracks per playlist; fields a source does not supply stay nil — nothing is invented.

## Spotify

`SpotifyProvider` (`Sources/OpenShareCore/Providers/Spotify/SpotifyProvider.swift`) reads
playlists through the official Spotify Web API with Authorization Code + PKCE. No client
secret is used anywhere.

### Summary

`GET /v1/playlists/{id}` returns the title, description, largest playlist image, owner and
the track count Spotify reports. The summary is available without the tracklist when the
provider advertises `.summaries`.

### Tracklist

`GET /v1/playlists/{id}/items`, 50 items per page, paginated to the end up to the 20 000
track cap. Each item carries:

| Field | Notes |
| --- | --- |
| Title | Required; an item without a usable title is skipped. |
| Artists | Name and Spotify id per artist, in order. |
| Album | Name, release date and Spotify album id. |
| Duration | `duration_ms`, in milliseconds; zero or negative values become nil. |
| ISRC | From `external_ids.isrc`, normalized to 12 uppercase alphanumerics. |
| Explicit flag | As the API reports it. |
| Release date | The album's release date, as the API reports it ("YYYY", "YYYY-MM" or "YYYY-MM-DD"). |
| Disc / track number | As the API reports them; zero or negative values become nil. |
| Source id / URL | The Spotify track id and its `https://open.spotify.com/track/{id}` URL. |

What is **not** returned per track: artwork (only the playlist image is kept), popularity,
available markets and `linked_from` — the Web API no longer serves those to third-party
apps.

### What is skipped, and counted

- Podcast episodes are skipped and counted in the playlist metadata as `skippedEpisodes`.
- Unavailable (null) entries are skipped and counted as `skippedUnavailable`.
- Local files are kept as tracks without a Spotify id, URL or ISRC, and counted as
  `localFiles`.

The counts are written to the playlist's `metadata` dictionary. Note that nothing in the
transfer flow reads them back today, so a summary that lost tracks to skipping is not
surfaced to the user — see [Provider limitations](ProviderLimitations.md).

### Errors that shape what is available

- A playlist the signed-in user does not own or collaborate on answers 403
  (`OpenShareError.privateOrInaccessible`).
- Some playlists made by Spotify (editorial and algorithmic) answer 404; the Web API no
  longer serves them to third-party apps.
- Accounts a development-mode app has not allowlisted get 403 on every call
  (`OpenShareError.providerUnavailable`).
- Rate limiting is honored: at most 2 concurrent requests, 429 responses carry
  `Retry-After` and are retried per the provider's retry policy.

## Apple Music

`AppleMusicProvider` (`Sources/OpenShareApple/AppleMusicProvider.swift`) reads playlists
and albums through MusicKit. There are no tokens to keep: the system holds the permission
and the user changes it in Settings. It needs the MusicKit App Service enabled for the
app's bundle identifier and the `NSAppleMusicUsageDescription` usage description.

### Summary

Title, description, artwork and curator without the tracklist. Apple Music reports a track
count for albums only, so `trackCount` is nil for playlists — a playlist summary cannot
say how many tracks the playlist has.

### Tracklist

Catalog playlists (`pl.…`), catalog albums and playlists in the signed-in user's own
library (`p.…`, iOS 16 / macOS 14 and later) are read in order, batch after batch, up to
the 20 000 track cap. Each track carries:

| Field | Notes |
| --- | --- |
| Title | Required. |
| Artist | Artist name. |
| Album | Album title; an album's own title is used when MusicKit leaves it out of a track. |
| Duration | In seconds, from MusicKit. |
| ISRC | As MusicKit reports it. |
| Explicit flag | From the content rating (`explicit` / `clean`); other ratings become nil. |
| Release date | As MusicKit reports it. |
| Disc / track number | As MusicKit reports them. |
| Catalog id | Read from the track's encoded play parameters (`catalogId`); MusicKit documents no `catalogID` property, so anything else yields nil. |
| Artwork | Up to 1024 px on the longest edge. |
| Source URL | The track's web URL when MusicKit supplies an http(s) one. |

Entries the catalog no longer offers are kept with whatever metadata MusicKit still has
for them, rather than dropped. Library artwork that uses a private scheme only MusicKit's
views can load is left out.

### Library playlists

Only the signed-in user's own library is ever read, and only on macOS 14 or later (iOS 16
or later). A library link works only for the account whose library it came from; anyone
else gets `privateOrInaccessible`.

### Errors that shape what is available

- A developer token refused by Apple (401, or a 403 naming token/authentication) reports
  that Apple Music lookups need the MusicKit App Service enabled for the app's bundle
  identifier.
- A 403 for other reasons means the content is not readable by this account
  (`privateOrInaccessible`); a 404 means the item is not in the user's storefront or was
  removed from the catalog. Catalogs differ by region, and the storefront is named in the
  error when the link came from a different one.
- A 429 is reported as rate-limited; other failures are reported as network errors.

## What neither provider returns

- No provider returns a tracklist without authorization. Both require it; see
  [Provider limitations](ProviderLimitations.md).
- Neither provider returns lyrics, audio features, popularity or market availability.
- Neither provider can read the other service's links. A Spotify link goes to the Spotify
  provider and an Apple Music link to the Apple Music provider; anything else is not
  recognized.
