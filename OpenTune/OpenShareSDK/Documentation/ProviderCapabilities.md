# Provider capabilities

What each built-in provider can return, per the implementations in
`Sources/OpenShareCore/Providers/`. Capabilities are declared on the provider as
`OpenShareProviderCapabilities` and are only advertised when the implementation really
returns the data. Both built-in providers have `authorizationRequirement == .none`: no
sign-in, no credentials. What each provider cannot return — and why — is in
[Provider limitations](ProviderLimitations.md) and
[Provider authorization](ProviderAuthorization.md).

Related pages: [Provider limitations](ProviderLimitations.md),
[Provider authorization](ProviderAuthorization.md),
[Catalog search and matching](CatalogSearch.md), [File formats](FileFormats.md).

## Capability matrix

| Capability | Spotify | Apple Music |
| --- | --- | --- |
| Public playlists | Yes | Yes |
| Private playlists (owner's own) | No | No (library playlists have no public page; import a file export) |
| Albums | No | Yes |
| ISRC | No | No |
| Artwork | Yes (playlist image) | Yes (playlist, album and track artwork, up to 1024 px) |
| Descriptions | Yes | Yes |
| Explicit flags | Yes | Yes |
| Release dates | Yes | Yes |
| Summaries (metadata without the tracklist) | Yes | Yes |
| Short links | Yes | No |
| Batches past the first 100 | Yes (undocumented web-player route) | No |

Limits shared by both providers: at most `OpenShareLimits.maxTracksPerPlaylist` (20 000)
tracks per playlist; fields a source does not supply stay nil — nothing is invented.

## Spotify

`SpotifyEmbedProvider` (`Sources/OpenShareCore/Providers/Spotify/SpotifyEmbedProvider.swift`)
reads the public embed page (`open.spotify.com/embed/playlist/{id}`) plus oEmbed for the title
and cover. No client id and no sign-in. Batches after the first 100 songs use the anonymous
session token the embed page itself carries.

### Summary

Title, cover and track count from the embed page (oEmbed in parallel for the cover). The count
is the number of tracks read, at most 100; the page states no total.

### Tracklist

The embed page lists at most the first 100 tracks, in order. Each row carries:

| Field | Notes |
| --- | --- |
| Title | Required; a row without a usable title is skipped. |
| Artists | One or more artist names, in order. |
| Duration | `mm:ss` (or `h:mm:ss`), in milliseconds; a row without a duration is a layout error, not a skipped track. |
| Explicit flag | From the row's explicit badge. |

What is **not** returned per track: album, ISRC, disc/track number, release date, source id and
source URL — the embed page does not carry them, and nothing is invented. Artwork is the
playlist cover only.

### What is skipped, and counted

- A page that reads exactly 100 tracks is flagged `possiblyTruncated` in the playlist metadata
  and records `nextBatchOffset`: the finished screen then offers Next Batch, which reads the
  following 100 songs through `playlistBatch(for:offset:limit:)` until the playlist is complete
  (see [Provider limitations](ProviderLimitations.md#batches-past-the-first-100)).
- A page that states a total (usually none) writes it to the playlist metadata as
  `expectedTotal`, and the transfer engine compares it against what was retrieved.

### Errors that shape what is available

- A private or deleted playlist answers 401/403 on the embed page
  (`OpenShareError.privateOrInaccessible`).
- A playlist that does not exist answers 404 (`OpenShareError.notFound`). Playlists made by
  Spotify do render on the embed page.
- A page that does not parse as a playlist page, or whose rows have no durations at all, is a
  layout change (`OpenShareError.unsupportedFormat`): "Spotify changed the way its playlist pages
  are written, so this link can't be read. Import a playlist file instead."
- Rate limiting is honored: at most 2 concurrent requests, 429 responses carry `Retry-After`
  and are retried once per the provider's retry policy, then reported as
  `OpenShareError.rateLimited`.

## Apple Music

`AppleMusicPageProvider`
(`Sources/OpenShareCore/Providers/AppleMusic/AppleMusicPageProvider.swift`) reads the public
playlist page: the tracklist from the page payload (JSON-LD, falling back to the server-data
blob) and the total from the page's "N Songs" text. Tracks are then enriched from the public
iTunes Search API (no key), which fills only fields the page did not state — album, exact
duration, explicitness, disc/track numbers, release date, artwork. Enrichment is best-effort
and never fails the transfer. No developer token, no MusicKit App Service, no permission prompt.

### Summary

Title, description, artwork and track count from the page, without the tracklist (no
enrichment for a preview). The count is the page's stated total when it states one, else the
number of tracks read.

### Tracklist

Catalog playlists (`pl.…`) and catalog albums are read in order, up to the 20 000 track cap.
Each track carries:

| Field | Notes |
| --- | --- |
| Title | Required. |
| Artist | Artist name(s). |
| Album | Album title, from the page or from iTunes enrichment. |
| Duration | Exact milliseconds from iTunes enrichment, else the page's duration; a track with no duration at all is a layout error. |
| Explicit flag | From the page or from iTunes enrichment. |
| Release date | From the page or from iTunes enrichment. |
| Disc / track number | From the page or from iTunes enrichment. |
| Artwork | Up to 600 px on the longest edge (iTunes `600x600bb.jpg`). |
| Source URL | The track's web URL when the page supplies one. |

What is **not** returned per track: ISRC — neither the page payload nor iTunes Search returns
one, and nothing is invented.

### Library playlists

Library playlists (`p.…`) have no public page and are rejected as private or inaccessible.
Only a file export can carry them out.

### Errors that shape what is available

- A page that does not parse (Apple changed its markup), or tracks with no durations at all,
  is a layout change (`OpenShareError.unsupportedFormat`): "Apple Music changed the way its
  playlist pages are written, so this link can't be read. Import a playlist file instead."
- A 404 means the item is not in the user's storefront or was removed from the catalog
  (`OpenShareError.notFound`). Catalogs differ by region, and the storefront is named in the
  error when the link came from a different one.
- A 401/403 means the content is not readable (`OpenShareError.privateOrInaccessible`).
- A 429 is reported as rate-limited; other failures are reported as network errors.

## What neither provider returns

- Neither provider needs authorization. Both read public pages with no credentials; see
  [Provider limitations](ProviderLimitations.md).
- Neither provider returns lyrics, audio features, popularity or market availability.
- Neither provider can read the other service's links. A Spotify link goes to the Spotify
  provider and an Apple Music link to the Apple Music provider; anything else is not
  recognized.
