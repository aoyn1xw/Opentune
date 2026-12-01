# OpenShareSDK

OpenShareSDK is a Swift package for moving music playlists between services. A user pastes a
playlist link; the SDK resolves the link, retrieves the playlist through the provider's official
authorized API, writes a portable `.openshare` document, searches the host application's own music
catalog for every song, creates a playlist in the host application, inserts the matched songs in
their original order, and shows the result. All of this happens inside a SwiftUI interface that the
SDK owns, `OpenShareTransferView`.

The host application supplies three things through one adapter protocol, `OpenShareDestination`:
catalog search, playlist creation, and persistence. Everything else is the SDK's.

The first consumer is the OpenTune iOS app in this repository
(`OpenTune/OpenTune/OpenShare/`).

## Features

Only what is implemented in this package is listed.

- Link handling: syntactic validation, provider detection, tracking-parameter removal, and safe
  expansion of provider short links (`OpenSharePlaylistResolver`).
- Source providers: Spotify (Web API, Authorization Code with PKCE) and Apple Music (MusicKit).
  Additional providers can be registered at run time.
- The `.openshare` document: versioned JSON with an integrity digest, validation and migration.
- Reading and writing other playlist formats (table below), format detection, conversion and
  metadata-loss reports.
- Deterministic track matching against the host catalog with bounded concurrency, request
  de-duplication, a result cache and retry with backoff (`OpenShareMatchingEngine`).
- A persisted transfer state machine: checkpoint and journal on disk, recovery after the process
  ends, reconciliation against the destination playlist, per-track retry and manual match review.
- The official interface: `OpenShareTransferView` (link, progress and results screens),
  `OpenShareHistoryView`, `OpenShareExportView`, `OpenShareSyncView` and `OpenShareMergeView`.
- Open Share Export: playlists from the host library as `.openshare`, property list, XML, JSON or
  CSV files, with a truthful metadata-loss preview. Metadata only, never audio.
- Open Share Sync: imported playlists follow their source. Three-way diff, conflict resolution,
  preview before destructive changes, history, retry of unmatched songs, optional background sync.
- Open Share Merge: several library playlists and public links combined into a new playlist with
  verified duplicate detection that never merges different versions silently.
- Headless use through `OpenShareClient` for tools, automation and tests.

## Supported providers

| Provider | Module | Access | Notes |
| --- | --- | --- | --- |
| Spotify | `OpenShareCore` (`SpotifyProvider`) | Spotify Web API, Authorization Code with PKCE, no client secret | The application developer supplies their own Spotify client id. Spotify restricts which playlists third-party apps can read; see [Provider authorization](Documentation/ProviderAuthorization.md). |
| Apple Music | `OpenShareApple` (`AppleMusicProvider`) | MusicKit | Needs `NSAppleMusicUsageDescription` and the MusicKit App Service for the app's bundle identifier. |

Other services (YouTube Music, Deezer, TIDAL, SoundCloud, Amazon Music, Qobuz, Audiomack, …) are
not implemented. Add your own by implementing `OpenShareProvider`; see
[Provider authorization](Documentation/ProviderAuthorization.md#writing-a-custom-provider).

## Supported file formats

| Format | `OpenShareFileFormat` | Extensions | Read | Write |
| --- | --- | --- | --- | --- |
| Open Share document | `.openShare` | `openshare` | Yes | Yes |
| JSON (simple playlist shape) | `.json` | `json` | Yes | Yes |
| CSV / TSV | `.csv` | `csv`, `tsv` | Yes | Yes |
| Open Share XML | `.xml` | `xml` | Yes | Yes |
| Property list (XML) | `.propertyListXML` | `plist` | Yes | Yes |
| Property list (binary) | `.propertyListBinary` | `bplist` | Yes | Yes |
| M3U | `.m3u` | `m3u` | Yes | Yes |
| M3U8 | `.m3u8` | `m3u8` | Yes | Yes |
| PLS | `.pls` | `pls` | Yes | Yes |
| XSPF | `.xspf` | `xspf` | Yes | Yes |
| Plain text | `.plainText` | `txt`, `text` | Yes | Yes |
| Apple Music / iTunes library XML | `.appleMusicXML` | `xml` | Yes | No |
| Spotify account data export | `.spotifyExport` | `json` | Yes | No |

Details, field coverage and quirks: [File formats](Documentation/FileFormats.md).

## Requirements

- Swift tools 6.0 (the package uses `swift-tools-version:6.0`).
- iOS 16 or later, macOS 13 or later.
- `OpenShareCore` uses only Foundation and is written to build on Linux as well. It was not built
  or tested on Linux in the environment this documentation was written in.
- No third-party dependencies.

## Quick start

```swift
import OpenShare
import OpenShareApple
import SwiftUI

struct TransferButton: View {
    let destination: any OpenShareDestination   // your adapter; see Documentation/QuickStart.md
    @State private var showsOpenShare = false

    var body: some View {
        Button("Transfer Playlists with Open Share") { showsOpenShare = true }
            .sheet(isPresented: $showsOpenShare) {
                OpenShareTransferView(configuration: OpenShareConfiguration(
                    destination: destination,
                    providers: [AppleMusicProvider()],
                    onCompletion: { result in print(result.outcome, result.transferredTracks.count) },
                    onOpenPlaylist: { playlistID in print("open", playlistID) }
                ))
            }
    }
}
```

A complete example, including a full destination adapter, is in
[Quick start](Documentation/QuickStart.md).

## Documentation

| Page | Contents |
| --- | --- |
| [Getting started](Documentation/GettingStarted.md) | What the SDK is and how a migration works end to end |
| [Installation](Documentation/Installation.md) | Adding the package, permissions, type declarations |
| [Quick start](Documentation/QuickStart.md) | A complete minimal integration |
| [Configuration](Documentation/Configuration.md) | `OpenShareConfiguration`, options, storage |
| [Destination adapters](Documentation/DestinationAdapters.md) | Implementing `OpenShareDestination`, with OpenTune's adapter |
| [Catalog search](Documentation/CatalogSearch.md) | Search requirements and the matching rules |
| [Playlist creation](Documentation/PlaylistCreation.md) | When and how the playlist is created and filled |
| [Official UI](Documentation/OfficialUI.md) | The screens, states, design system and accessibility |
| [Transfer lifecycle](Documentation/TransferLifecycle.md) | Stages, failure, retry, cancellation, recovery |
| [Transfer results](Documentation/TransferResults.md) | `OpenShareTransferResult` and the history APIs |
| [Provider authorization](Documentation/ProviderAuthorization.md) | Spotify, Apple Music, custom providers |
| [File formats](Documentation/FileFormats.md) | The `.openshare` schema and every other format |
| [Export](Documentation/Export.md) | Open Share Export: formats, loss preview, API |
| [Sync](Documentation/Sync.md) | Open Share Sync: links, diff, policies, background sync, limits |
| [Merge](Documentation/Merge.md) | Open Share Merge: identity rules, duplicate handling, saving |
| [Error handling](Documentation/ErrorHandling.md) | Every `OpenShareError` case |
| [Privacy and security](Documentation/PrivacyAndSecurity.md) | What leaves the device and how inputs are checked |
| [Platform compatibility](Documentation/PlatformCompatibility.md) | Feature availability by platform and OS version |
| [Troubleshooting](Documentation/Troubleshooting.md) | Symptoms, causes and fixes |
| [Integration policy](Documentation/IntegrationPolicy.md) | The mandatory official-interface policy |
| [API reference](Documentation/APIReference.md) | Every public symbol |

The Swift doc comments and the DocC catalog at `Sources/OpenShare/OpenShare.docc` are the canonical
API reference.

## Repository layout

```text
OpenShareSDK/
├── Package.swift
├── README.md
├── Documentation/                 Markdown guides (this documentation)
├── Sources/
│   ├── OpenShareCore/             Foundation-only core
│   │   ├── Models/                Playlist, track and document models
│   │   ├── Diagnostics/           OpenShareError, OpenShareLimits
│   │   ├── Providers/             Provider protocols, registry, Spotify, Apple Music link parsing
│   │   ├── Resolution/            Link validation and short-link expansion
│   │   ├── Networking/            HTTPS client, redirect handling
│   │   ├── Security/              Credential stores, PKCE, SHA-256, log redaction
│   │   ├── Serialization/         Format routing, detection, file I/O, migration, integrity
│   │   ├── Formats/               One codec per file format
│   │   ├── Validation/            Document validator
│   │   ├── Matching/              Normalizer, scorer, matching engine, retry policy
│   │   ├── Transfer/              Destination protocol, transfer contracts, transfer engine
│   │   ├── Persistence/           Storage layout, session store
│   │   └── Client/                OpenShareClient
│   ├── OpenShare/                 Product module: configuration and the official SwiftUI interface
│   │   ├── Public/                OpenShareConfiguration, capabilities, transfer source
│   │   ├── UI/                    OpenShareTransferView, OpenShareHistoryView, internal screens
│   │   ├── ViewModels/            Internal coordinator and queue rows
│   │   └── OpenShare.docc/        DocC catalog
│   └── OpenShareApple/            MusicKit provider for Apple Music
└── Documentation/
```

Products: `OpenShare` (re-exports `OpenShareCore`; adds the SwiftUI interface where SwiftUI is
available) and `OpenShareApple`.

## Building the package

```sh
cd OpenShareSDK
swift build
swift test
```

`OpenShareCoreTests` (Swift Testing) covers the export round trips of all five export formats,
the `.openshare` schema, migration and integrity, the sync diff and engine (including failed
writes that must leave a playlist intact), link persistence and the merge identity rules.

Version: `OpenShareSDKInfo.version` is `1.1.0`. The `.openshare` document schema version is 1
(`OpenShareSDKInfo.documentSchemaVersion`); the sync link store schema version is 1
(`OpenShareSDKInfo.syncStoreSchemaVersion`).
