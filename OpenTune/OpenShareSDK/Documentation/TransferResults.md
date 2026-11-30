# Transfer results

Every transfer ends with an `OpenShareTransferResult`: a factual account computed from the
persisted session. This page documents the result, the per-track types inside it, and the history
APIs on `OpenShareClient`.

Related pages: [Transfer lifecycle](TransferLifecycle.md), [Configuration](Configuration.md),
[File formats](FileFormats.md).

## Receiving a result

- **Official interface:** `OpenShareConfiguration.onCompletion` (first completion, once per
  transfer) and `onResultUpdated` (after a retry or manual match).
- **Headless:** `OpenShareClient.transfer(...)` returns the result; `OpenShareTransferHandle.result()`
  awaits it; `OpenShareTransferEvent.finished` carries it.

```swift
let configuration = OpenShareConfiguration(
    destination: destination,
    providers: providers,
    onCompletion: { result in
        guard result.destinationPlaylistID != nil else { return }
        // Refresh views, indexes, caches.
    },
    onResultUpdated: { result in
        // result.revision > 0
    }
)
```

## OpenShareTransferResult

`Codable`, `Hashable`, `Sendable`, `Identifiable` (`id` is `transferID`).

| Field | Type | Meaning |
| --- | --- | --- |
| `transferID` | `String` | The transfer's identifier; also the key for the history APIs. |
| `outcome` | `OpenShareTransferOutcome` | How the transfer ended. |
| `destinationPlaylistID` | `String?` | The created playlist's identifier in the destination; nil when none exists. |
| `destinationPlaylistName` | `String?` | The created playlist's name; when none was created, the name it would have had. |
| `sourceProvider` | `OpenShareProviderID` | Where the playlist came from (`.spotify`, `.appleMusic`, `.file`, or a custom id). |
| `sourceURL` | `URL?` | The submitted link with tracking parameters removed; for file transfers, the document's source URL if it has one. |
| `totalTracks` | `Int` | Number of entries in the queue. 0 when the transfer failed before the tracklist was read. |
| `transferredTracks` | `[OpenShareTransferredTrack]` | Tracks committed to the playlist, in source order. |
| `failedTracks` | `[OpenShareFailedTrack]` | Tracks that ended in the Error state, in source order. |
| `skippedTrackCount` | `Int` | Entries never processed because the transfer was cancelled or failed first. |
| `documentURL` | `URL?` | The generated `.openshare` document in SDK storage, when it was kept and still exists. |
| `duration` | `TimeInterval` | Seconds actively spent transferring, across resumes and retries. |
| `completedAt` | `Date` | When this result was reached. |
| `failureMessage` | `String?` | Why the transfer failed as a whole, when it did. |
| `revision` | `Int` | 0 for the first completion; increases with each retry or manual-match run after it. |

`totalTracks == transferredTracks.count + failedTracks.count + skippedTrackCount`.

## Outcomes

`OpenShareTransferOutcome`:

| Case | Meaning |
| --- | --- |
| `.completed` | A playlist was created and every source track was committed. |
| `.completedWithErrors` | A playlist was created with some tracks; others failed. |
| `.failed` | No playlist was created, none of the tracks could be committed, or the run failed as a whole. `failureMessage` says why. |
| `.cancelled` | The user cancelled. Tracks committed before that remain in the playlist. |

Check `destinationPlaylistID` and `transferredTracks`, not only `outcome`, to decide whether the
library changed: a cancelled transfer can have created a playlist with songs, and a `.failed` one
can (rarely) leave a playlist when a late step such as `commit(playlistID:)` failed or the
destination cannot roll back.

## OpenShareTransferredTrack

| Field | Meaning |
| --- | --- |
| `source` | The source `OpenShareTrack`. |
| `destination` | The `OpenShareCatalogTrack` that was inserted, including the adapter's `payload`. |
| `classification` | The `OpenShareMatchClassification` it was accepted with (`.exact`, `.highConfidence`), or the classification the matcher had given when the user chose the track manually. May be nil. |
| `id` | `source.id`. |

## OpenShareFailedTrack

| Field | Meaning |
| --- | --- |
| `source` | The source `OpenShareTrack`. |
| `failure` | An `OpenShareTrackFailure`: `reason` and a concise `message` for the user. |
| `candidates` | `[OpenShareMatchCandidate]`: catalog tracks the matcher found but did not accept, best first, each with `score` and `reasons`. Empty when the search found nothing. |
| `id` | `source.id`. |

## OpenShareTrackFailure.Reason

| Reason | Default message | `isRetryable` |
| --- | --- | --- |
| `notFound` | "Song not found in the catalog." | false |
| `ambiguousMatch` | "Several versions were found and none was a reliable match." | false |
| `unavailable` | "This song isn't available in the catalog." | false |
| `networkFailure` | "A network problem interrupted this song." | true |
| `providerRestriction` | "The service limited requests for this song." | true |
| `unsupportedTrack` | "This entry can't be transferred." | false |
| `insertionFailed` | "The song couldn't be added to the playlist." | true |
| `cancelled` | "The transfer was cancelled before this song was processed." | true |

`isRetryable` says whether running the same automatic steps again could succeed. Failures that are
not retryable need a different input: the user choosing one of the `candidates`, or the catalog
changing. `OpenShareTrackFailure.defaultMessage(for:)` returns the messages above; a failure can
carry a more specific message (for example the destination's own error text for
`insertionFailed`).

The engine does not currently assign the `cancelled` reason: tracks that were not processed
because of a cancellation stay Queued and are counted in `skippedTrackCount`.

## Reading a result

```swift
func summarize(_ result: OpenShareTransferResult) -> String {
    var lines = ["\(result.outcome.rawValue): \(result.transferredTracks.count)/\(result.totalTracks)"]
    for failed in result.failedTracks {
        let retry = failed.failure.isRetryable ? " (retryable)" : ""
        lines.append("\(failed.source.position + 1). \(failed.source.title): \(failed.failure.message)\(retry)")
    }
    if result.skippedTrackCount > 0 {
        lines.append("\(result.skippedTrackCount) not processed")
    }
    return lines.joined(separator: "\n")
}
```

## History APIs

All on `OpenShareClient`. Use `configuration.client` to reach the client the official interface
uses.

| Method | Returns | Notes |
| --- | --- | --- |
| `transfers() async -> [OpenShareTransferSession]` | Every transfer with a checkpoint on disk, newest first. | A session stored as running with no live engine is reported as `interrupted`. |
| `resumableTransfers() async -> [OpenShareTransferSession]` | Transfers whose status is `interrupted` or `pending`. | Filter by `session.destination` when several destinations share one storage. |
| `history() async -> [OpenShareHistoryEntry]` | Finished transfers, newest first. | Small records; cheap to load. |
| `session(id:) async -> OpenShareTransferSession?` | One transfer's full session. | Live state when it is running, otherwise loaded from disk. |
| `documentURL(forTransfer:) async -> URL?` | The generated document, while it is still stored. | |
| `deleteDocument(forTransfer:) async` | — | Deletes the generated document, keeps the history entry and sets its `hasDocument` to false. |
| `deleteTransfer(id:) async` | — | Cancels the transfer if it is running, then removes its checkpoint, journal, history entry, picked artwork and generated document. Playlists in the destination are not touched. |
| `resumeTransfer(id:to:authorization:) async throws -> OpenShareTransferHandle` | A handle | Headless continuation: starts an interrupted transfer, or retries the failed and unprocessed tracks of a finished one. Throws `OpenShareError.transferNotFound(id:)` for an unknown id. |
| `cancelTransfer(id:) async` | — | Stops a running transfer. |

```swift
let client = configuration.client

for entry in await client.history() {
    print(entry.playlistName ?? "Playlist", entry.outcome, "\(entry.transferredTracks)/\(entry.totalTracks)")
}

if let url = await client.documentURL(forTransfer: transferID) {
    let document = try await client.read(url)
    let csv = try await client.export(document, format: .csv)
}

await client.deleteDocument(forTransfer: transferID)   // keep the history line, drop the file
await client.deleteTransfer(id: transferID)             // remove everything the SDK stored
```

To show history to users, present `OpenShareHistoryView`; see [Official UI](OfficialUI.md).

## OpenShareHistoryEntry

| Field | Meaning |
| --- | --- |
| `id` | The transfer id. |
| `completedAt` | When the transfer last reached a terminal state. |
| `outcome` | `OpenShareTransferOutcome`. |
| `sourceProvider`, `sourceURL` | Where the playlist came from. |
| `playlistName` | The destination playlist's name. |
| `destinationPlaylistID` | The created playlist's identifier, if any. |
| `totalTracks`, `transferredTracks`, `failedTracks`, `skippedTracks` | Counts. |
| `hasDocument` | True while the generated document is still in SDK storage. |
| `failureMessage` | Why the transfer failed as a whole, when it did. |

The entry is rewritten each time the transfer reaches a terminal state, so it reflects the latest
result.

## OpenShareTransferSession

The session is the persisted state behind the result. All of its stored properties are
`public package(set)`: readable by applications, writable only inside the SDK.

| Property | Meaning |
| --- | --- |
| `id`, `createdAt`, `updatedAt` | Identity and timestamps. |
| `status`, `stage` | See [Transfer lifecycle](TransferLifecycle.md). |
| `sourceURL`, `reference`, `provider` | The submitted link (tracking parameters removed), the resolved `OpenSharePlaylistReference`, and the provider. `sourceURL` and `reference` are nil for file transfers. |
| `destination` | The `OpenShareDestinationIdentity` the transfer goes to. |
| `options` | The `OpenShareTransferOptions` it was started with. |
| `customName`, `artworkSelection` | The user's name and cover choice. |
| `playlistTitle`, `playlistDescription`, `playlistArtwork`, `source` | Source playlist metadata, once retrieved. |
| `documentFileName` | File name of the generated document in SDK storage; nil before generation and after deletion. |
| `items` | The queue (`[OpenShareTransferItem]`), in source order. |
| `destinationPlaylist` | The created `OpenShareDestinationPlaylist`, once it exists. |
| `playlistIDsBeforeCreation`, `attemptedPlaylistName` | Write-ahead record for an interrupted creation. |
| `failureMessage`, `activeDuration`, `completedAt`, `completionDelivered`, `retryCount` | Outcome bookkeeping. |
| `counts` (computed) | `OpenShareTransferCounts` derived from `items`. |
| `resolvedPlaylistName` (computed) | The destination playlist's name, else the user's, else the source's. |
| `outcome` (computed) | Defined once `status` is terminal. |

## The transfer record in the document

When the generated document is kept, the SDK writes an `OpenShareTransferRecord` into its
`transfer` key each time the transfer reaches a terminal state:

| Field | Meaning |
| --- | --- |
| `transferID` | The transfer's identifier. |
| `destination` | The destination application's display name. |
| `destinationPlaylistID`, `destinationPlaylistName` | The created playlist, if any. |
| `completedAt` | When the transfer reached the terminal state. |
| `outcome` | `OpenShareTransferOutcome.rawValue`. |
| `transferredTrackIDs` | The `OpenShareTrack.id`s that were committed. |
| `unmatched` | One `OpenShareUnmatchedRecord` per failed track: `trackID`, `reason` (`OpenShareTrackFailure.Reason.rawValue`) and `message`. |

An exported `.openshare` file therefore says which of its tracks reached the destination and why
the others did not. When a document is transferred again (for example after importing the file
elsewhere), any existing record is removed from the new transfer's working copy first.

The record is only carried by formats whose codec supports `.transferRecord`: the `.openshare`
document and the property list formats.
