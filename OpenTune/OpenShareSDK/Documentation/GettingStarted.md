# Getting started

This page explains what OpenShareSDK is, what it does for an application, and how a playlist
migration works from the pasted link to the finished playlist. For a working integration, continue
with [Installation](Installation.md) and [Quick start](QuickStart.md).

## What OpenShareSDK is

OpenShareSDK is a Swift package with two library products:

| Product | Purpose |
| --- | --- |
| `OpenShare` | What applications import. Re-exports `OpenShareCore` (models, providers, link resolution, file formats, matching, the transfer state machine, `OpenShareClient`) and, where SwiftUI is available, adds the official interface: `OpenShareTransferView` and `OpenShareHistoryView`. |
| `OpenShareApple` | Optional. `AppleMusicProvider` and `MusicKitAuthenticator`, which read Apple Music playlists and albums through MusicKit. Compiled only where MusicKit can be imported. |

The application that embeds the SDK is called the *host application* or the *destination*. It is
the place where the new playlist is created.

## Problems it solves

Moving a playlist from one music service into an application involves several independent
problems. The SDK handles each of them so the host application does not have to:

- **Understanding links.** Deciding whether a pasted string is a playlist link, which service it
  belongs to, and whether it is safe to open. Short links are expanded without following
  redirects to unknown hosts.
- **Reading the playlist.** Signing the user in to the source service, paging through the whole
  tracklist, mapping the service's errors and rate limits.
- **A portable representation.** Every retrieved playlist is written as an `.openshare` document:
  versioned JSON that carries the playlist metadata and nothing else (no credentials, no audio).
- **Matching.** Finding, for each source track, the right track in the host application's catalog,
  and refusing to accept a different recording (a live version, a remix, a cover) silently.
- **Building the playlist.** Creating the destination playlist once, inserting matched tracks at
  the correct positions even though searches finish in any order, and never modifying playlists
  that already exist.
- **Surviving interruption.** Persisting progress so that a transfer cut short by the process
  ending can be continued without creating a second playlist or inserting a song twice.
- **Reporting honestly.** A typed result that says which tracks were transferred, which failed and
  why, and which were never processed.
- **The user interface.** Link entry, progress and results screens, with retry and manual review.

## Supported providers

| Provider | How it is accessed | Authorization |
| --- | --- | --- |
| Spotify | Spotify Web API (`SpotifyProvider`, in `OpenShareCore`) | OAuth Authorization Code with PKCE. The application developer registers a Spotify app and supplies its client id and redirect URI. |
| Apple Music | MusicKit (`AppleMusicProvider`, in `OpenShareApple`) | The system's Apple Music permission prompt. The app needs `NSAppleMusicUsageDescription` and the MusicKit App Service. |

No other provider is implemented. `OpenShareProvider` is a public protocol; an application can
implement and register its own provider. See [Provider authorization](ProviderAuthorization.md).

A provider is available in an application only when the application passes it in
`OpenShareConfiguration.providers`. The SDK ships no client ids and registers nothing by default.

## Supported playlist formats

Besides links, a transfer can start from a playlist file (`OpenShareTransferSource.file`). The SDK
reads and writes these formats:

- Read and write: `.openshare`, JSON, CSV/TSV, OpenShare XML, property list (XML and binary), M3U,
  M3U8, PLS, XSPF, plain text.
- Read only: Apple Music / iTunes library XML, Spotify "Download your data" account export JSON.

See [File formats](FileFormats.md) for the schema and each format's field coverage.

## How automatic playlist migration works

1. **The application presents the official interface.** It builds an `OpenShareConfiguration` with
   its destination adapter and its providers, and presents `OpenShareTransferView` in a sheet.
2. **The user pastes a link** (and optionally types a playlist name and picks a cover). The SDK
   validates the link as the user types and shows which provider it belongs to.
3. **The SDK signs in to the provider when needed.** Spotify opens the system web authentication
   sheet; Apple Music shows the system permission prompt.
4. **The SDK retrieves the playlist** with its complete accessible tracklist from the provider's
   API.
5. **The SDK writes the `.openshare` document** to its own storage and reads it back. From this
   point the document, not the provider response, is the input of the transfer.
6. **The SDK searches the host catalog** for every track by calling the adapter's
   `searchCatalog(_:)`, a bounded number of searches at a time.
7. **The SDK matches** each track's search results against the source track with deterministic
   rules and accepts only exact and (by default) high-confidence matches.
8. **The SDK creates the playlist** by calling the adapter's `createPlaylist(_:)`, once, when the
   first matched track is ready.
9. **The SDK inserts the matched tracks** by calling `insert(_:at:intoPlaylist:)`, so that the
   destination playlist keeps the source order.
10. **The SDK shows the results** and calls the application's `onCompletion` callback with an
    `OpenShareTransferResult`.

Each step and its failure behaviour is described in [Transfer lifecycle](TransferLifecycle.md).

## Supported platforms

- iOS 16 and later, macOS 13 and later (the platforms declared in `Package.swift`).
- The SwiftUI interface is compiled wherever SwiftUI can be imported. Liquid Glass styling is used
  on iOS 26 and macOS 26 and later; earlier systems use system materials and bordered buttons.
- `OpenShareCore` is Foundation-only and written to compile on Linux. Linux builds were not
  verified for this documentation.

Details: [Platform compatibility](PlatformCompatibility.md).

## Required provider authorization

End users never supply API keys. What is required is:

- **Spotify:** the application developer's own Spotify client id and a redirect URI registered in
  the Spotify developer dashboard; the user signs in with their Spotify account. Spotify's
  current rules limit what a third-party app can read (development-mode allowlist, playlists the
  user owns or collaborates on). A public link does not guarantee API access.
- **Apple Music:** the user's permission, an `NSAppleMusicUsageDescription` string, and the
  MusicKit App Service enabled for the app's bundle identifier.
- **Files:** no authorization.

See [Provider authorization](ProviderAuthorization.md) for the exact rules as recorded in the
source.

## Next steps

- [Installation](Installation.md)
- [Quick start](QuickStart.md)
- [Destination adapters](DestinationAdapters.md)
- [Integration policy](IntegrationPolicy.md)
