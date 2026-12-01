# Open Share Merge

Open Share Merge combines several playlists into one new playlist. Sources can be playlists from
the host library and public playlist links. The source playlists are never modified.

Related pages: [Track verification](TrackVerification.md), [Matching policy](MatchingPolicy.md),
[Official UI](OfficialUI.md#opensharemergeview), [Destination adapters](DestinationAdapters.md#playlist-library-capability).

## Sources

| Source | How it is read |
| --- | --- |
| Library playlist | `OpenShareClient.mergeSource(libraryPlaylistID:in:)` through `OpenSharePlaylistLibrary`. Every song already has its catalog track. |
| Playlist link | `OpenShareClient.mergeSource(from:matchingIn:options:progress:)`. The link is resolved by the registered providers, the playlist is read in batches, and every song is matched with `OpenShareMatchingEngine` under the configured `OpenShareMatchingPolicy`. |

Songs from a link that have no accepted match are kept in the plan as `unmatched` with their
failure reason and are left out of the saved playlist. Nothing is substituted for them. A link
that could not be read completely carries a `note` that the preview shows.

At most `OpenShareLimits.maxMergeSources` (20) sources can be merged at once.

## The plan

`PlaylistMergeEngine.plan(sources:options:policy:)` is pure. It returns an `OpenShareMergePlan`
with the ordered `entries` that will be saved, the `removed` duplicates, the `unmatched` songs and
the `duplicateGroups` with their evidence.

### Identity rules

Two songs are compared with `OpenShareTrackIdentity.compare`, which runs the same scorer the
transfer engine uses (`OpenShareMatchScorer`) and reads its verification evidence:

| Relation | Rule |
| --- | --- |
| `sameRecording` | Titles are equal after normalization, the primary artist matches, the version tags agree, and either the ISRCs are equal or the durations agree within the policy's tolerance with no conflicting ISRC. Two entries that resolve to the same destination catalog track are also the same recording. |
| `versionVariant` | Title and artist match but the version differs: live, remix, acoustic, instrumental, cover, karaoke, sped up, slowed, extended, radio edit, demo, or clean versus explicit. An equal ISRC does not override a version difference. |
| `unverified` | Title and artist match, the versions do not conflict, but the recording cannot be confirmed: no duration and no ISRC, a duration outside the strict tolerance, different ISRCs, or a remaster on one side only. |
| `different` | Anything else, including durations too far apart to be the same recording. |

A song joins a duplicate group only when it is the same recording as **every** member, so a clean
and an explicit copy are never merged through a third copy that carries no flag.

### What is removed

| Group | Default | User control |
| --- | --- | --- |
| Same recording, in different playlists | Later copies removed | `removesDuplicatesAcrossPlaylists`, or keep a single group (`expandedGroupIDs`) |
| Same recording, repeated inside one playlist | **Kept** (intentional duplicates) | `removesDuplicatesWithinPlaylist` |
| Version variants | **All kept**, shown as "Different Versions" | Collapse a group explicitly (`collapsedGroupIDs`) |
| Unverified | **All kept**, shown as "Possibly the Same Song" | Collapse a group explicitly |

### Ordering

`OpenShareMergeOrdering.selection` (default) concatenates the playlists in the order they were
chosen (local playlists and links can be interleaved) and keeps each playlist's own order. `.title` and `.artist` sort with a stable, localized
comparison.

## Saving

`OpenShareClient.saveMerge(_:name:description:artworkData:to:progress:)`:

1. picks a free name (`Mix`, `Mix (2)`, …) and creates a new playlist with the optional custom
   cover (destinations with `.playlistArtwork`);
2. inserts the songs in batches of 100 with `insert(_:at:intoPlaylist:)`;
3. reads the playlist back and compares it with the plan;
4. calls `commit(playlistID:)`.

If any step fails, the new playlist is deleted when the destination has `.rollback`, and
`OpenShareError.mergeFailed` is thrown. The result (`OpenShareMergeResult`) reports how many songs
were added, how many duplicates were removed and how many songs were not matched.

For Spotify links the preview contains only tracks available on the public embed page. A potentially incomplete list is marked in the preview.
