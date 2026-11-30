# Configuration

Everything an application configures is in `OpenShareConfiguration` and the values it holds. The
transfer screens themselves are not configurable; see [Integration policy](IntegrationPolicy.md).

Related pages: [Quick start](QuickStart.md), [Destination adapters](DestinationAdapters.md),
[Official UI](OfficialUI.md), [Transfer results](TransferResults.md).

## OpenShareConfiguration

```swift
public struct OpenShareConfiguration: Sendable {
    public init(
        destination: any OpenShareDestination,
        providers: [any OpenShareProvider],
        options: OpenShareTransferOptions = .automatic,
        capabilities: OpenShareTransferCapabilities = .all,
        storage: OpenShareStorage = .applicationSupport,
        onCompletion: (@MainActor @Sendable (OpenShareTransferResult) -> Void)? = nil,
        onResultUpdated: (@MainActor @Sendable (OpenShareTransferResult) -> Void)? = nil,
        onOpenPlaylist: (@MainActor @Sendable (_ playlistID: String) -> Void)? = nil
    )
}
```

| Property | Type | Meaning |
| --- | --- | --- |
| `destination` | `any OpenShareDestination` | The application's catalog search, playlist creation and persistence. Its `identity.displayName` names the application in the interface, in documents and in reports. |
| `providers` | `[any OpenShareProvider]` | The source providers this application is authorized to use, for example `SpotifyProvider(configuration:)` and `AppleMusicProvider()`. Only these are offered; the link screen lists their names. |
| `options` | `OpenShareTransferOptions` | Matching, naming, artwork, retention and concurrency settings for every transfer started from this configuration. |
| `capabilities` | `OpenShareTransferCapabilities` | Optional parts of the official interface that can be switched off. |
| `storage` | `OpenShareStorage` | Where the SDK keeps documents, checkpoints and history. |
| `onCompletion` | closure, optional | Called exactly once per transfer, on the main actor, when it first reaches a terminal state (completed, completed with errors, failed or cancelled). |
| `onResultUpdated` | closure, optional | Called on the main actor each time a retry or a manual match changes an already-delivered result. `result.revision` increases with each update. Never called for the first completion. |
| `onOpenPlaylist` | closure, optional | Called on the main actor when the user chooses **Open Playlist**, with the identifier returned by `OpenShareDestination.createPlaylist`. The SDK dismisses its interface first. When nil, the action is not shown. |
| `client` | `OpenShareClient` (read-only) | The client behind the official interface for this configuration's storage. |

### `configuration.client`

`client` returns one `OpenShareClient` per storage root directory, shared by every
`OpenShareTransferView` and `OpenShareHistoryView` created with a configuration that uses that
storage. A transfer therefore has a single owner even when the interface is presented more than
once. Each time `client` is read, the configuration's providers are registered on the shared client
(a provider with the same `id` replaces the earlier one).

Use it for history and file work:

```swift
let client = configuration.client
let interrupted = await client.resumableTransfers()
let finished = await client.history()
await client.deleteTransfer(id: finished[0].id)
```

See [Transfer results](TransferResults.md) for the history APIs.

## OpenShareTransferOptions

```swift
public init(
    matchingPolicy: OpenShareMatchingPolicy = .default,
    conflictPolicy: OpenShareConflictPolicy = .uniqueName,
    preservesDescription: Bool = true,
    usesSourceArtwork: Bool = true,
    documentRetention: OpenShareDocumentRetention = .keep,
    maxConcurrentSearches: Int = 4,
    rollsBackEmptyPlaylistOnCancel: Bool = true
)
```

`OpenShareTransferOptions.automatic` is the default value: `OpenShareTransferOptions()`.

| Property | Default | Meaning |
| --- | --- | --- |
| `matchingPolicy` | `.default` | How the matcher decides. `.default` accepts exact and high-confidence matches; `.strict` accepts only exact matches and leaves the rest for review. Thresholds are described in [Catalog search](CatalogSearch.md). |
| `conflictPolicy` | `.uniqueName` | What happens when the destination already has a playlist with the chosen name. See below. |
| `preservesDescription` | `true` | Pass the source playlist's description to `createPlaylist` when the destination declares `.playlistDescriptions`. |
| `usesSourceArtwork` | `true` | Use the source playlist's cover when the user did not pick one and the destination declares `.playlistArtwork`. |
| `documentRetention` | `.keep` | What happens to the generated `.openshare` document when the transfer ends. See below. |
| `maxConcurrentSearches` | `4` | Most catalog searches in flight at once. The initializer clamps the value to 1...8. |
| `rollsBackEmptyPlaylistOnCancel` | `true` | When a transfer is cancelled before any track was committed, delete the playlist it created (only possible when the destination declares `.rollback`). |

### Matching policy

`OpenShareMatchingPolicy` has two presets and ten tunable values:

| Property | Default | Meaning |
| --- | --- | --- |
| `acceptsHighConfidence` | `true` | Accept `.highConfidence` matches automatically. Exact matches are always accepted. |
| `exactThreshold` | `0.97` | Score at or above which a candidate can be exact, provided the exactness rules also hold. |
| `highConfidenceThreshold` | `0.85` | Score at or above which a candidate can be high confidence. |
| `candidateThreshold` | `0.60` | Score below which a candidate is not kept. |
| `ambiguityMargin` | `0.05` | Two top candidates closer than this, for different recordings, make the match ambiguous. |
| `durationToleranceMs` | `2_000` | Duration difference still counted as the same recording. |
| `weakDurationToleranceMs` | `5_000` | Duration difference beyond which a candidate cannot be accepted automatically. The initializer raises it to at least `durationToleranceMs`. |
| `rejectDurationToleranceMs` | `10_000` | Duration difference beyond which a candidate is rejected outright. The initializer raises it to at least `weakDurationToleranceMs`. |
| `explicitCompatibility` | `.review` | How a clean source matched to an explicit candidate is treated: `.review` (default) leaves it for review, `.accept` accepts at high confidence at most, `.reject` rejects it. |
| `maxCandidates` | `5` | Most candidates kept per track. |

Scores are heuristics for ordering and thresholds. They are not probabilities.

### Conflict policy

`OpenShareConflictPolicy` applies when the resolved name (compared after trimming, without case)
matches an existing destination playlist. Existing playlists are never modified.

| Case | Behaviour |
| --- | --- |
| `.uniqueName` | Create the new playlist as "Name (2)", "Name (3)", … using the first number not taken. |
| `.allowSameName` | Create it with the same name alongside the existing one. |
| `.fail` | Stop the transfer with `OpenShareError.destination("A playlist named “Name” already exists.")`. |

### Description and artwork

- The description is passed only when `preservesDescription` is true **and** the destination's
  capabilities contain `.playlistDescriptions`.
- Artwork is loaded only when the destination's capabilities contain `.playlistArtwork`. The cover
  is the image the user picked (when `OpenShareTransferCapabilities.customArtwork` is enabled),
  otherwise the source playlist's cover when `usesSourceArtwork` is true, otherwise none.

Details: [Playlist creation](PlaylistCreation.md).

### Document retention

`OpenShareDocumentRetention`:

| Case | Behaviour |
| --- | --- |
| `.keep` | The generated document stays in SDK storage for history, export and resume. |
| `.deleteWhenFinished` | The document is deleted as soon as the transfer reaches a terminal state. |

A provider can override `.keep`: when its `metadataRetention` is `.transferOnly`, the document is
deleted at the end of the transfer regardless of this option, and export is not offered. The
built-in providers use the default `.allowed`.

When the document is deleted, retries still work because the queue is in the transfer's
checkpoint.

## OpenShareTransferCapabilities

An option set of parts of the official interface that an application may switch off. The default
is `.all`.

| Option | Effect when present |
| --- | --- |
| `.customArtwork` | The link screen offers **Choose Cover** (Photos or Files). Also requires the destination to declare `.playlistArtwork`. |
| `.documentExport` | The results screen and the history context menu offer **Export OpenShare File** in the formats OpenShare, XML, CSV, JSON and Property List. Shown only while the generated document is still stored. |
| `.manualReview` | Failed songs that have candidates offer **Choose Match**. |
| `.transferReport` | The results screen offers **Share Transfer Report** (plain text). |
| `.resumeInterrupted` | The link screen lists interrupted transfers for this destination so they can be resumed. |

Example: no export, no report.

```swift
var configuration = OpenShareConfiguration(destination: destination, providers: providers)
configuration.capabilities = [.customArtwork, .manualReview, .resumeInterrupted]
```

## OpenShareStorage

`OpenShareStorage` names one root directory. `OpenShareStorage.applicationSupport` is
`Application Support/OpenShare` in the user domain (inside the app's sandbox container on iOS);
`OpenShareStorage(rootDirectory:)` uses any directory you choose.

```text
<root>/
├── Documents/   generated .openshare documents, one per transfer
├── Sessions/    transfer checkpoints, journals and user-picked artwork
├── History/     one small record per finished transfer
└── Temporary/   working files; emptied when a client starts
```

| Directory | Property | Contents |
| --- | --- | --- |
| `Documents/` | `documentsDirectory` | `<transfer id>.openshare`: the generated document for each transfer, until deleted. |
| `Sessions/` | `sessionsDirectory` | `<transfer id>.json` (the full checkpoint), `<transfer id>.journal` (item outcomes since the last checkpoint) and `<transfer id>-artwork` (a cover the user picked). |
| `History/` | `historyDirectory` | `<transfer id>.json`: an `OpenShareHistoryEntry` for each transfer that reached a terminal state. |
| `Temporary/` | `temporaryDirectory` | Working files. Emptied by `removeTemporaryFiles()`, which `OpenShareClient.init` calls. |

`prepare()` creates the directories that do not exist; `OpenShareClient.init` calls it. File names
inside these directories are SDK-generated identifiers; names that could escape a directory are
refused.

Credentials are not stored here. Spotify tokens are in the Keychain; see
[Privacy and security](PrivacyAndSecurity.md).

## OpenShareTransferSource

The second parameter of `OpenShareTransferView.init(configuration:source:)` says what the interface
starts with.

| Case | Behaviour |
| --- | --- |
| `.none` | The empty link screen. The default. |
| `.link(String)` | The link screen with this text already in the URL field (trimmed), for example from a share extension. Validation and the preview start immediately. |
| `.file(URL)` | Reads a playlist file of any readable format and shows the link screen with the file's playlist in place of the URL field. A file holding several playlists transfers the first and says so. An unreadable file shows the reason on the link screen. |
| `.transfer(id: String)` | Opens an existing transfer: continues it when it was interrupted (the progress screen), shows its results when it has finished (the results screen). |

```swift
OpenShareTransferView(configuration: configuration, source: .link("https://open.spotify.com/playlist/…"))
OpenShareTransferView(configuration: configuration, source: .file(fileURL))
OpenShareTransferView(configuration: configuration, source: .transfer(id: transferID))
```
