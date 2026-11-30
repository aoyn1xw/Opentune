# Playlist creation

This page describes when and how the SDK creates the destination playlist and fills it. The
application's part is the adapter methods described in [Destination adapters](DestinationAdapters.md).

Related pages: [Configuration](Configuration.md), [Transfer lifecycle](TransferLifecycle.md),
[Transfer results](TransferResults.md).

## When the playlist is created

The playlist is created lazily: when the first matched track is ready to be inserted, not when the
transfer starts. Consequences:

- A transfer in which nothing matches never creates a playlist. It ends with outcome `.failed` and
  the message "None of the songs could be matched in <destination>."
- A transfer that fails while reading the source never touches the destination's playlists.
- `createPlaylist(_:)` is called at most once per transfer. A resumed or retried transfer reuses
  the playlist it already created.

While creation runs, the stage is `creatingPlaylist`.

## Name resolution

1. The base name is the name the user typed on the link screen (or the `playlistName` argument of
   the headless methods). When that is empty, it is the source playlist's title. When that is
   empty too, it is "Transferred Playlist". Names are trimmed and cut to 200 characters.
2. The SDK calls `playlists()` and compares the base name with the existing names, trimmed and
   without case.
3. When the name is taken, `OpenShareTransferOptions.conflictPolicy` decides:

| Policy | Result |
| --- | --- |
| `.uniqueName` (default) | "Name (2)", "Name (3)", … with the first free number. |
| `.allowSameName` | The same name, alongside the existing playlist. |
| `.fail` | The transfer fails with "A playlist named “Name” already exists." |

The resolved name is `OpenSharePlaylistCreationRequest.name`. The adapter uses it as given.

## Write-ahead for interrupted creation

Before calling `createPlaylist(_:)`, the SDK saves a checkpoint that records:

- `playlistIDsBeforeCreation`: the identifiers `playlists()` returned, and
- `attemptedPlaylistName`: the resolved name.

If the process ends while `createPlaylist(_:)` is running, the session has no record of the new
playlist. On the next run the SDK calls `playlists()` again and adopts the playlist whose
identifier was not in the recorded list and whose name equals the recorded name. A playlist is
therefore not created twice. If no such playlist exists, creation simply happens then.

After `createPlaylist(_:)` returns, the playlist is stored in the session
(`OpenShareTransferSession.destinationPlaylist`) and another checkpoint is saved.

## Description

`request.description` is the source playlist's description when both of these hold:

- `OpenShareTransferOptions.preservesDescription` is true, and
- the destination's capabilities contain `.playlistDescriptions`.

Otherwise it is nil. The Spotify provider removes HTML markup and decodes entities in descriptions
before they reach the document.

## Artwork selection

Artwork is considered only when the destination's capabilities contain `.playlistArtwork`. The
session's `OpenShareArtworkSelection` then decides:

| Selection | Source of the cover | `OpenSharePlaylistArtwork.origin` |
| --- | --- | --- |
| `.custom(fileName:)` | The image the user picked on the link screen, stored in the session's storage, already cropped to a square of at most 1024 pixels. | `.custom` |
| `.source` | The source playlist's cover, when `usesSourceArtwork` is true and the source has one. The SDK downloads it over https (no cookies or credentials, at most 8 MB). | `.source` |
| `.none` | No cover. | — |

The official interface selects `.custom` when the user picked an image (and
`OpenShareTransferCapabilities.customArtwork` is enabled and the destination stores artwork),
otherwise `.source` when `usesSourceArtwork` is true, otherwise `.none`. The headless methods
select `.source` or `.none` from `usesSourceArtwork`.

When the cover cannot be loaded (the download fails, the file is missing), the playlist is created
without one. A missing cover never fails a transfer on the SDK's side.

## Insertion order

Searches run concurrently and finish in any order; insertions do not. The SDK inserts one batch at
a time and gives every batch an explicit index:

- The index of a batch is the number of tracks already committed that precede the batch's first
  track in the source order.
- A batch is a run of ready tracks in source order with no committed track between them, at most
  100 tracks.
- A track becomes Done only after `insert(_:at:intoPlaylist:)` returned without throwing.

The destination playlist is therefore always a subsequence of the source playlist in the source
order. A track that is retried later, or resolved by the user choosing a match, is inserted at its
original relative position.

When a batch is refused, each of its tracks is inserted on its own; the one the destination
refuses ends in the Error state with reason `insertionFailed`, the others are committed.

## Duplicates

Repeated entries of the same recording in the source playlist are separate tracks with different
`OpenShareTrack.id`s, and separate queue items.

- With `.duplicateTracks`: every occurrence is inserted.
- Without `.duplicateTracks`: the earliest occurrence in source order is inserted. Each later
  occurrence that matches the same catalog track ends in the Error state with reason
  `insertionFailed` and the message "<destination> doesn't allow the same song twice in a
  playlist." Which occurrence is kept does not depend on search timing.

## Rollback of empty playlists

The SDK deletes a playlist it created, through `deletePlaylist(id:)`, only when the destination
declares `.rollback` and no track was committed to it:

- the transfer finished and nothing was committed (outcome `.failed`);
- the transfer failed as a whole before anything was committed;
- the transfer was cancelled before anything was committed and
  `rollsBackEmptyPlaylistOnCancel` is true.

A playlist that holds at least one committed track is never deleted by the SDK. Without
`.rollback`, an empty playlist stays and the result's `destinationPlaylistID` names it.

## Reconciliation at the end

Before a run ends, the SDK calls `trackIDs(inPlaylist:)` and checks every track it reports as Done
against the playlist's real contents, as a multiset of identifiers. A Done track the playlist does
not contain becomes an Error with reason `insertionFailed` and the message "<destination> didn't
keep this song in the playlist." The destination is trusted over the SDK's own bookkeeping. If
`trackIDs(inPlaylist:)` throws at this point, the check is skipped.

Then, when at least one track is committed, `commit(playlistID:)` is called once.

The outcome follows from the counts: `.completed` when every track is Done, `.completedWithErrors`
when some are, `.failed` when none is.

## Existing playlists are never modified

The SDK only ever calls `insert`, `trackIDs`, `commit` and `deletePlaylist` with the identifier of
a playlist that `createPlaylist(_:)` returned for the same transfer (or that recovery adopted as
the playlist that transfer was creating). It reads other playlists' identifiers and names through
`playlists()` and nothing else. There is no "merge into existing playlist" mode.
