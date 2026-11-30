# Transfer lifecycle

This page follows a transfer from the pasted link to the completion report, and describes what
happens when something fails, is retried, is cancelled or is interrupted. It describes the
behaviour of the SDK's internal transfer engine; the engine itself is not public API (see
[Integration policy](IntegrationPolicy.md)).

Related pages: [Playlist creation](PlaylistCreation.md), [Catalog search](CatalogSearch.md),
[Transfer results](TransferResults.md), [Error handling](ErrorHandling.md).

## Overview

```text
URL Submission
    ↓
Provider Detection
    ↓
Authorization
    ↓
Playlist Resolution
    ↓
Metadata Retrieval
    ↓
OpenShare File Generation
    ↓
Destination Catalog Search
    ↓
Track Matching
    ↓
Playlist Creation
    ↓
Track Insertion
    ↓
Completion Report
```

The diagram is the logical order for one track. For the playlist as a whole, the last five steps
overlap: searches run concurrently, the playlist is created when the first match is ready, and
insertions proceed while later tracks are still being searched.

## Steps and stages

`OpenShareTransferSession.stage` is an `OpenShareTransferStage`. It is reported from the operation
that is actually running; its `label` is what the progress screen shows.

| Step | Stage (`label`) | What happens |
| --- | --- | --- |
| URL Submission | none (before a session exists) | The link is checked syntactically as the user types (`OpenShareClient.detect`): one https link or a provider URI, at most 2 048 characters, no credentials, no non-default port, no IP-literal host. |
| Provider Detection | none | Each registered provider is asked whether it recognizes the link. The answer is a playlist reference, a short link, a rejection with a reason (for example "That's a link to an album on Spotify, not a playlist."), or `unsupportedProvider`. When the transfer starts, a short link is expanded safely (`OpenShareClient.resolve`). |
| Authorization | `connectingToProvider` ("Connecting to provider") | The official interface signs the user in before it starts the engine. The engine then checks the provider's authorization status again; a headless transfer signs in at this point through the `authorization` context it was given. Not authorized: `authorizationRequired`. Unavailable: `providerUnavailable`. |
| Playlist Resolution | `retrievingPlaylist` ("Retrieving playlist") | The provider's `playlist(for:progress:)` is called with the resolved reference. |
| Metadata Retrieval | `retrievingTracks` ("Retrieving tracks") | Entered when the provider reports the first page of tracks. Each page produces an `OpenShareTransferEvent.retrieval` with the number loaded and the provider's total when it reports one. A playlist with no transferable track fails the transfer. |
| Open Share File Generation | `generatingDocument` ("Generating Open Share file") | The playlist is cut to `OpenShareLimits.maxTracksPerPlaylist`, positions are renumbered, empty or repeated track ids are replaced, the document is validated, written atomically to `Documents/<transfer id>.openshare` and read back. The file on disk is the canonical input from here on. The queue (`session.items`) is built from it and a checkpoint is saved. |
| Destination Catalog Search | `preparingTransfer` ("Preparing transfer"), then `searchingCatalog` ("Searching music catalog") | A matching engine is created for the destination. Up to `maxConcurrentSearches` tracks are searched at once; each becomes In Progress with operation `searching`. |
| Track Matching | `matchingTracks` ("Matching tracks") | Results are scored; the track's operation becomes `matching`. An accepted match makes the track ready to commit (operation `committing`); otherwise the track ends in the Error state. |
| Playlist Creation | `creatingPlaylist` ("Creating playlist") | Once, when the first track is ready: `playlists()`, name resolution, a write-ahead checkpoint, `createPlaylist(_:)`, another checkpoint. |
| Track Insertion | `addingTracks` ("Adding tracks") | Ready tracks are inserted in source order, one batch at a time, each at an explicit index. Each insertion is journaled as an intent before the call and as committed after it. |
| Completion Report | `finalizing` ("Finalizing transfer"), then `finished` ("Finished") | The reported states are reconciled against `trackIDs(inPlaylist:)`, `commit(playlistID:)` is called, the status is decided, the outcome is recorded inside the document (or the document is deleted when it may not be kept), a final checkpoint and a history entry are written, and `OpenShareTransferEvent.finished` carries the `OpenShareTransferResult`. |

A transfer started from a file or a document skips the first five steps: the document is validated
and stored as the canonical input, and the queue is built from it.

## Session status

`OpenShareTransferSession.status` is an `OpenShareTransferStatus`:

| Status | Meaning | Terminal |
| --- | --- | --- |
| `pending` | Created, not started. | No |
| `running` | A run is active. | No |
| `interrupted` | The process ended while the transfer was running. It can be resumed. | No |
| `completed` | A playlist was created and every source track was committed. | Yes |
| `completedWithErrors` | A playlist was created with some tracks; others failed. | Yes |
| `failed` | No playlist was created, none of the tracks could be committed, or the run failed as a whole. | Yes |
| `cancelled` | The user cancelled. | Yes |

`session.outcome` (`OpenShareTransferOutcome`) is defined once the status is terminal.

## Per-track state

Each queue entry is an `OpenShareTransferItem` with a `state` (`OpenShareTrackTransferState`) and,
while in progress, an `operation` (`OpenShareTrackOperation`).

| State | Meaning |
| --- | --- |
| `queued` | Waiting to be processed. |
| `inProgress` | Being searched (`searching`), matched (`matching`) or inserted (`committing`). |
| `done` | Matched, and the destination accepted its insertion. `destinationTrack` is set. |
| `error` | Could not be matched or committed. `failure` is set; `candidates` may hold alternatives. |

`OpenShareTransferCounts` (total, queued, inProgress, done, failed) is always derived from the
items.

## Events

Observers receive `OpenShareTransferEvent` values in the order they happened:

| Event | When |
| --- | --- |
| `.session(OpenShareTransferSession)` | The session changed as a whole: stage, status, metadata, tracklist loaded, playlist created. A new observer first receives the current session. |
| `.item(OpenShareTransferItem, counts:)` | One queue item changed. |
| `.retrieval(OpenShareRetrievalProgress)` | Tracklist download progress, before the queue exists. |
| `.finished(OpenShareTransferResult)` | The transfer reached a terminal state, the first time or after a retry. |

The official interface consumes these internally. Headless callers read them from
`OpenShareTransferHandle.events`.

## Failures

### Failures of the whole transfer

These end the run with status `failed` and `failureMessage` set to the error's `userMessage`:

- Any error while connecting to the provider or retrieving the playlist: authorization required
  or denied, provider unavailable, not found, private or inaccessible, rate limited beyond what is
  waited out, network failure.
- A playlist with no transferable track ("Any song in this playlist that can be transferred
  couldn't be found.").
- The document cannot be validated, written or read back.
- `playlists()` or `createPlaylist(_:)` throws, or the conflict policy is `.fail` and the name is
  taken.
- A checkpoint or journal write fails (`OpenShareError.storage`).
- `commit(playlistID:)` throws.
- After the run, no track is Done: "None of the songs could be matched in <destination>."

When a run fails as a whole and nothing was committed, a playlist created by the transfer is
rolled back if the destination declares `.rollback`. Tracks already committed are never removed.

### Failures of a single track

A track that cannot be transferred ends in the Error state with an `OpenShareTrackFailure`; the
transfer continues with the other tracks.

| Cause | `failure.reason` | Retryable |
| --- | --- | --- |
| No suitable search result | `notFound` | No |
| Ambiguous, or a likely match that the policy does not accept automatically | `ambiguousMatch` | No (use manual review) |
| The catalog reports the recording cannot be used | `unavailable` | No |
| The source entry has no title | `unsupportedTrack` | No |
| Catalog search kept being rate limited | `providerRestriction` | Yes |
| Catalog search failed for another reason after retries | `networkFailure` | Yes |
| `insert` threw, the destination does not allow a repeat, or the playlist did not keep the track | `insertionFailed` | Yes |

"Retryable" is `OpenShareTrackFailure.isRetryable`: whether running the same automatic steps again
could succeed. The interface offers **Retry** on a single track only for retryable failures;
**Retry Failed Songs** runs every track that is not Done.

## Retry

| Action | While a run is active | After the transfer finished |
| --- | --- | --- |
| Retry all failed | Tracks in the Error state rejoin the live queue of the current run. Refused once matching has ended ("The transfer is finishing. Retry the failed songs when it is done."). | A new run processes every track that is not Done (failed and never-processed). If the transfer failed before its tracklist was retrieved, it starts over from the provider. |
| Retry one track | The track rejoins the live queue if it is in the Error state. | A new run processes that one track. |
| Choose a match (manual review) | Not available. | A new run commits the chosen catalog track at the item's original playlist position. |

Before a retry run, the session is reconciled with the destination (see Recovery below). A retried
track is inserted at its original relative position. Each run started after the transfer first
finished increments `session.retryCount`, which the result reports as `revision`.

Automatic retries inside a run are limited to catalog searches (rate limits and transient network
failures, with backoff) and provider HTTP requests. Insertions are not retried automatically.

Commands that do not apply throw `OpenShareError.invalidState`: retrying a track that is already
Done ("That song can't be retried."), retrying when nothing failed ("There are no songs to
retry."), choosing a match while a run is active ("The transfer is still running."), starting a
transfer that has finished ("This transfer has already finished.").

A second transfer of the same playlist reference into the same destination is refused while one is
running: "This playlist is already being transferred."

## Cancellation

Cancelling (the **Cancel** toolbar button or **Cancel Transfer**, after confirmation;
`OpenShareTransferHandle.cancel()` or `OpenShareClient.cancelTransfer(id:)` headlessly) cancels the
run's tasks. Then:

- Tracks already committed stay in the playlist and stay Done.
- Tracks that were in progress return to Queued. Nothing stays In Progress.
- When nothing was committed, `rollsBackEmptyPlaylistOnCancel` is true and the destination
  declares `.rollback`, the created playlist is deleted.
- The status becomes `cancelled`. Queued tracks are counted in the result's `skippedTrackCount`.
- The transfer can be continued later with **Retry Transfer** / **Retry Failed Songs**, which
  processes every track that is not Done into the same playlist.

## Partial completion

A transfer in which some tracks were committed and others failed ends as `completedWithErrors`.
The playlist exists and holds the committed tracks in source order. The result lists every failed
track with its reason and, where the matcher found alternatives, its candidates.

## Persistence: checkpoint and journal

The session is the single source of truth for a transfer and is persisted in
`OpenShareStorage.sessionsDirectory`:

- **Checkpoint** (`<id>.json`): the full session. Written when a run starts, after the document is generated,
  immediately before and immediately after `createPlaylist(_:)`, after a recovery, when the
  transfer reaches a terminal state, when the completion is acknowledged, and after every 400
  journal entries. Writing a checkpoint clears the journal.
- **Journal** (`<id>.journal`): one line per item outcome since the last checkpoint, so that a
  large queue is not rewritten for every song. Entries are:
  - *intent*: about to insert these catalog tracks, for these items, at this index;
  - *committed*: the insertion announced by the preceding intent succeeded;
  - *failed*: this item ended in the Error state, with its failure.

  Writing an intent never triggers a checkpoint, so the journal keeps an intent together with
  its confirmation.

Loading a session replays the journal over the checkpoint. An intent that has no following
*committed* entry is kept as the *unconfirmed intent*.

The first checkpoint is written as soon as a run starts, for link and file transfers alike, so a
transfer that stops at any later point is on disk and is listed as interrupted.

## Interruption and recovery

**Nothing runs in the background.** The SDK registers no background tasks and performs no
background transfers. A transfer runs only while the application's process is running and
executing. When iOS suspends the application, the transfer pauses with it. When the system (or the
user) terminates the application, the transfer stops where it was.

A transfer is not tied to the visibility of `OpenShareTransferView`: if the view is dismissed
while the process keeps running, the transfer continues and its completion is still delivered to
`onCompletion`. (The view disables interactive dismissal while a transfer runs.)

On the next launch:

1. `OpenShareClient.transfers()` and `resumableTransfers()` report a session whose stored status
   is `running` as `interrupted`, with in-progress items shown as Queued. Nothing resumes on its
   own.
2. The link screen lists interrupted transfers for the destination (capability
   `.resumeInterrupted`), and `OpenShareHistoryView` lists them under **Interrupted**.
3. Resuming (the **Resume** action, `OpenShareTransferSource.transfer(id:)`, or
   `OpenShareClient.resumeTransfer(id:to:authorization:)`) rebuilds the engine from the checkpoint
   and journal and starts a run.

What the resumed run does before processing the remaining tracks:

- **Source.** If the queue already exists, the provider is not contacted again. If it does not
  but the generated document is on disk, the queue is rebuilt from the document. Otherwise the
  playlist is retrieved from the provider again.
- **Playlist adoption.** If creation had been attempted but no playlist was recorded, the SDK
  calls `playlists()` and adopts the playlist that was not in the recorded list of earlier
  identifiers and has the attempted name.
- **Deleted playlist.** If the recorded playlist is no longer in `playlists()`, the SDK forgets
  it, returns every Done track to Queued, and will create a new playlist.
- **Unconfirmed insertion.** The SDK calls `trackIDs(inPlaylist:)`. If the playlist's contents
  equal the tracks known to be Done plus the unconfirmed intent's tracks at the intent's index,
  the insertion did land, and those items are marked Done. Otherwise it did not, and they stay
  Queued.
- **Reconciliation.** Every Done item is checked against the playlist's real contents (as a
  multiset of identifiers). Items the playlist does not contain return to Queued.

Then the Queued tracks are processed as in a normal run, into the same playlist. The recovery
tests in `Tests/OpenShareCoreTests/Transfer/TransferRecoveryTests.swift` exercise these cases
against an in-memory destination.

Recovery depends on the adapter reporting the truth from `playlists()` and
`trackIDs(inPlaylist:)`; see [Destination adapters](DestinationAdapters.md#idempotency-and-recovery).

## Completion

When a run ends, in this order:

1. The stage becomes `finished` and `completedAt` is set. `activeDuration` accumulates the seconds
   actively spent across runs.
2. The generated document is updated with an `OpenShareTransferRecord`, or deleted when the
   provider's `metadataRetention` is `.transferOnly` or the options say `.deleteWhenFinished`.
3. A final checkpoint and an `OpenShareHistoryEntry` are written.
4. `.session` and `.finished` events are emitted.

### `onCompletion`: once per transfer

`OpenShareConfiguration.onCompletion` is called on the main actor when a transfer first reaches a
terminal state: completed, completed with errors, failed or cancelled. It is not called again for
that transfer:

- After the callback, the session's `completionDelivered` flag is set and persisted, so reopening
  a finished transfer (from history, or with `.transfer(id:)`) shows its results without
  completing again.
- If the interface was dismissed while the transfer kept running, the completion is still
  delivered once when the transfer ends.
- If the process ends before the transfer reaches a terminal state, no completion has been
  delivered. It is delivered when the transfer is resumed and finishes.

The guarantee is "never twice". If the process ends in the short window after the terminal
checkpoint is written and before the callback has run, nothing is delivered on relaunch by itself;
the completion is delivered the first time that transfer is opened again in the official interface
(from history, or with `.transfer(id:)`), or when a later retry of it finishes.

### `onResultUpdated` and `revision`

After the first completion, each run that finishes (a retry, or a manual match) calls
`onResultUpdated` with the new `OpenShareTransferResult`. `result.revision` is 0 for the first
completion and increases with each such run. `onResultUpdated` is never called for the first
completion.

### Providers that forbid retention

When the source provider's `metadataRetention` is `.transferOnly`, the generated document is
deleted when the transfer ends, export is not offered, and, once a fully successful transfer's
interface is dismissed, its checkpoint and history are removed as well.

## Headless transfers

`OpenShareClient.transfer(from:to:options:playlistName:authorization:)` and `startTransfer(...)`
run the same engine without the interface, for tools, automation and tests:

```swift
let client = OpenShareClient(providers: providers)
let handle = try await client.startTransfer(from: link, to: destination)
for await event in handle.events {
    if case let .item(item, counts) = event {
        print(item.track.title, item.state.label, "\(counts.processed)/\(counts.total)")
    }
    if case .finished = event { break }
}
let result = await handle.result()
```

`result()` waits for the transfer to become idle, marks the completion as delivered and returns the
result. Only problems that prevent a transfer from starting (an unsupported link, for example) are
thrown; a transfer that ends without creating a playlist returns a result whose `outcome` is
`.failed`. Applications with a user interface present `OpenShareTransferView` instead; see
[Integration policy](IntegrationPolicy.md).
