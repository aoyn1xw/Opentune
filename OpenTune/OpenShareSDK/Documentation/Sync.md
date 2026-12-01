# Open Share Sync

Open Share Sync keeps a playlist that was imported from a link up to date with its source. It
detects songs added to or removed from the source, order changes, and changes to the playlist's
name, description and cover, and it notices what the user changed locally so the two are never
silently overwritten.

Related pages: [Provider limitations](ProviderLimitations.md), [Destination adapters](DestinationAdapters.md#playlist-library-capability),
[Official UI](OfficialUI.md#opensharesyncview), [Track verification](TrackVerification.md).

## Links

A sync link (`OpenShareSyncLink`) connects one source playlist reference to one destination
playlist. It stores the reference and URL, the destination playlist id, the last synced snapshot,
the policy, whether the playlist takes part in background sync, and the last outcome.

- **Automatic**: when a URL-based transfer finishes with at least one song in the destination,
  `TransferEngine` records a link (album links and file imports are not linked). "Next Batch" and
  "Retry Failed" update the same link.
- **Manual**: `OpenShareClient.createSyncLink(from:toPlaylist:in:policy:)` links a playlist the
  user already has. Linking changes nothing in the playlist: songs already in it are mapped to
  source songs with the track verification engine, and songs only the user has are remembered as
  intentional.
- `removeSyncLink(id:)` removes the link and its history; the playlist is untouched.

Links live in `OpenShareStorage.syncDirectory` (`Sync/links.json`, schema version
`OpenShareSDKInfo.syncStoreSchemaVersion`); history lives in `Sync/history.json` and is capped at
`OpenShareLimits.maxSyncHistoryEntries` (200). All models decode additively.

## Stable track identity

A snapshot entry (`OpenShareSyncTrack`) is identified by `OpenShareTrackIdentity.syncKey` plus an
occurrence number, so intentional duplicates are separate entries:

1. the provider's own track id when the source exposes one (`id:<provider>:<sourceID>`),
2. otherwise the ISRC,
3. otherwise normalized title, primary artist, version tags and duration in whole seconds.

Spotify's public pages expose neither track ids nor ISRCs, so Spotify links use the third form.
If a source renames a song or changes its duration, it is seen as one removal and one addition.

## The diff

`OpenSharePlaylistDiff.plan` is a pure three-way comparison of the last snapshot (base), the
current source and the current destination playlist:

| Result | Meaning |
| --- | --- |
| `additions` | Source songs not in the base, plus base songs that could not be matched before (`isRetry`). |
| `removals` | Base songs that left the source and are still in the playlist. |
| `moves` | The smallest set of songs whose relative order differs (longest increasing subsequence). |
| `metadata` | Name, description or cover changed in the source and not locally. |
| `conflicts` | Local edits that disagree with the source: a song removed locally but still in the source, a song added locally, a local reorder, a local rename or description edit. |

Each conflict offers two resolutions, `keepLocal` and `takeSource`. The link's policy only
pre-selects them:

| Policy | Pre-selected resolution |
| --- | --- |
| `mirrorSource` | Take the source for every conflict. |
| `keepLocalAdditions` | Keep local changes for every conflict. |
| `ask` (default) | None; every conflict must be chosen before applying. |

`OpenSharePlaylistDiff.compose` turns a plan and the chosen `OpenShareSyncDecisions` into the
target order. Decisions the user makes are remembered: a song kept removed is marked
`excludedLocally`, and locally added songs that were kept are stored in
`acknowledgedLocalTrackIDs`, so the same question is not asked again.

## Applying

`OpenShareClient.previewSync` reads the source and the playlist and returns an
`OpenShareSyncPreview`. Nothing is written. `applySync` then:

1. rejects the preview if the playlist changed since it was made;
2. matches every new song with the existing matching engine and verification rules — a song
   counts as synced only once the destination accepted it, and unmatched songs are recorded with
   their failure and can be retried (`retryFailedSyncTracks`);
3. writes the new track list with one `replaceTracks(inPlaylist:with:)` call;
4. reads the playlist back; if it does not match, the previous contents are restored when the
   destination has the `.rollback` capability, and the error says the playlist was not changed;
5. applies the confirmed name, description and cover changes;
6. saves the new snapshot and a history entry.

Changes that remove, reorder or rename are never applied without a preview the user confirmed.
The official interface applies a plan directly only when it contains additions and nothing else.

## Incomplete and inaccessible sources

Open Share reads only what a service shows publicly and never bypasses sign-in or access
restrictions.

- Sources are read in batches of 100 (`OpenShareTransferSession.batchSize`) for providers with
  the `.batches` capability, up to `OpenShareLimits.maxTracksPerPlaylist`.
- When the whole playlist cannot be read (a later batch fails, the provider reports more songs
  than it returned, or time runs out), the plan is marked incomplete with a reason. **Removals and
  order changes are not inferred from an incomplete read**; only additions are offered.
- A private or deleted playlist is reported as *Source Unavailable*; HTTP 429 as *Rate Limited*;
  no connection as *Offline*; a destination playlist that no longer exists as *Playlist Missing*.
  The playlist is not modified in any of these cases.
- Private playlists cannot be synced. Sync and merge read only Spotify’s public embed rows; a full embed page is treated as potentially incomplete. See [Provider limitations](ProviderLimitations.md).

## Background sync

```swift
let entries = await client.runBackgroundSync(in: destination, deadline: Date().addingTimeInterval(120)) {
    Task.isCancelled
}
```

`runBackgroundSync(in:deadline:options:isCancelled:)` is platform neutral: the SDK does not import
`BackgroundTasks`. The host registers and schedules its own task and calls this entry point.

- It does nothing unless `OpenShareSyncSettings.backgroundSyncEnabled` is on (default **off**).
  `hasBackgroundSyncWork(for:)` tells the host whether scheduling is worthwhile.
- Links are processed one at a time, least recently checked first, at most 12 per run, stopping at
  the deadline, on cancellation, and on the first rate-limit or network error. Source requests are
  not retried in the background.
- Only additions are applied, and only for links whose policy is not `ask`. Everything else is
  stored on the link as `pendingReview` and shown in the interface as "Changes to review".
- The operating system decides if and when a background task runs. Background sync is best effort.

## History

`syncHistory(linkID:)` returns `OpenShareSyncHistoryEntry` values, newest first: date, trigger
(`manual`, `background`, `retry`), outcome, change counts and a message. Background checks that
find nothing do not add entries.

Apply checks the destination track order, name and description again after matching. If they changed since preview, request a fresh preview before applying.

OpenTune requests the next background check when the app enters the background and when iOS delivers a scheduled check. iOS determines when each request runs.
