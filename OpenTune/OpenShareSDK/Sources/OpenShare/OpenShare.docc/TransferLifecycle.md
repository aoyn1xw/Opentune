# The Transfer Lifecycle

Follow a transfer from the submitted link to the completion report, including failure, retry, cancellation and recovery.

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

The diagram is the logical order for one track. For a whole playlist the last five steps overlap:
searches run concurrently, the playlist is created when the first match is ready, and insertions
proceed while later tracks are still being searched.

### Stages

``OpenShareTransferSession/stage`` reports the operation that is actually running as an
``OpenShareTransferStage``:

| Step | Stage |
| --- | --- |
| URL Submission, Provider Detection | Before a session exists (``OpenShareClient/detect(_:)``, ``OpenShareClient/resolve(_:)``) |
| Authorization | ``OpenShareTransferStage/connectingToProvider`` |
| Playlist Resolution | ``OpenShareTransferStage/retrievingPlaylist`` |
| Metadata Retrieval | ``OpenShareTransferStage/retrievingTracks`` |
| OpenShare File Generation | ``OpenShareTransferStage/generatingDocument`` |
| Destination Catalog Search | ``OpenShareTransferStage/preparingTransfer``, ``OpenShareTransferStage/searchingCatalog`` |
| Track Matching | ``OpenShareTransferStage/matchingTracks`` |
| Playlist Creation | ``OpenShareTransferStage/creatingPlaylist`` |
| Track Insertion | ``OpenShareTransferStage/addingTracks`` |
| Completion Report | ``OpenShareTransferStage/finalizing``, ``OpenShareTransferStage/finished`` |

The generated `.openshare` document, not the provider response, is the input of the transfer once
it has been written. A transfer started from a file skips the retrieval steps.

### Session Status and Track States

``OpenShareTransferSession/status`` is an ``OpenShareTransferStatus``: pending, running,
interrupted, or one of the terminal states completed, completedWithErrors, failed and cancelled.

Every track is an ``OpenShareTransferItem`` in one of four states
(``OpenShareTrackTransferState``): queued, inProgress, done or error. While in progress, its
``OpenShareTransferItem/operation`` says whether it is being searched, matched or committed. A
track becomes done only after the destination accepted its insertion.

### Failures

A failure while reading the source, creating the playlist, or writing transfer state ends the run
with status failed and a ``OpenShareTransferSession/failureMessage``. A run in which no track could
be committed also ends as failed, and no playlist is left behind when the destination supports
rollback.

A track that cannot be matched or inserted ends in the error state with an
``OpenShareTrackFailure``; the other tracks continue. ``OpenShareTrackFailure/isRetryable`` says
whether running the same steps again could succeed.

### Retry and Manual Review

From the official interface, the user can retry all failed tracks, retry one track, or choose a
catalog track for a track that was not matched automatically. A retried or manually resolved track
is inserted at its original position in the playlist. During a run, failed tracks rejoin the live
queue; afterwards a new run starts.

### Cancellation

Cancelling stops the run. Tracks already committed stay in the playlist; tracks in progress return
to queued and are counted in ``OpenShareTransferResult/skippedTrackCount``. When nothing was
committed, the created playlist is rolled back if
``OpenShareTransferOptions/rollsBackEmptyPlaylistOnCancel`` is true and the destination supports
rollback.

### Interruption and Recovery

Nothing runs in the background. A transfer runs only while the application's process is running.
If the application is suspended, the transfer pauses; if it is terminated, the transfer stops.

Progress is persisted as a checkpoint (the full session) and a journal (item outcomes since the
last checkpoint, with each insertion recorded as an intent before the call and as committed after
it). On the next launch the transfer is listed as interrupted
(``OpenShareClient/resumableTransfers()``); it does not resume on its own. Resuming, from the
interface or with ``OpenShareTransferSource/transfer(id:)``, first reconciles the session with the
destination:

- a playlist whose creation was interrupted is adopted rather than created again;
- an insertion that was announced but never confirmed is recognised when the playlist shows it;
- tracks reported done that the playlist no longer contains are queued again;
- a playlist the user deleted is forgotten and created anew.

The remaining tracks are then transferred into the same playlist.

### Completion

When a run ends, the outcome is recorded inside the generated document (or the document is deleted
when it may not be kept), a history entry is written, and the result is delivered.

``OpenShareConfiguration/onCompletion`` is called once per transfer, when it first reaches a
terminal state, and never twice: the delivery is recorded in
``OpenShareTransferSession/completionDelivered``. Later runs deliver their results to
``OpenShareConfiguration/onResultUpdated``, with an increasing
``OpenShareTransferResult/revision``.

## Topics

### State

- ``OpenShareTransferSession``
- ``OpenShareTransferStatus``
- ``OpenShareTransferStage``
- ``OpenShareTransferItem``
- ``OpenShareTrackTransferState``
- ``OpenShareTrackOperation``
- ``OpenShareTransferCounts``
- ``OpenShareTransferEvent``

### Results

- ``OpenShareTransferResult``
- ``OpenShareTransferOutcome``
- ``OpenShareTrackFailure``
