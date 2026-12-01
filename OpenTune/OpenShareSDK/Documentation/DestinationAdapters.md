# Destination adapters

A destination adapter connects Open Share to the host application. It is the only code an
application writes to take part in a transfer: an implementation of `OpenShareDestination` over the
application's own catalog search, library and persistence. The SDK decides when each operation
happens; the adapter only performs it.

Related pages: [Quick start](QuickStart.md), [Catalog search](CatalogSearch.md),
[Playlist creation](PlaylistCreation.md), [Transfer lifecycle](TransferLifecycle.md).

## The protocol

```swift
public protocol OpenShareCatalogSearchProvider: Sendable {
    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack]
}

public protocol OpenShareDestination: OpenShareCatalogSearchProvider {
    var identity: OpenShareDestinationIdentity { get }
    var capabilities: OpenShareDestinationCapabilities { get }

    func playlists() async throws -> [OpenShareDestinationPlaylist]
    func createPlaylist(_ request: OpenSharePlaylistCreationRequest) async throws -> OpenShareDestinationPlaylist
    func insert(_ tracks: [OpenShareCatalogTrack], at index: Int, intoPlaylist playlistID: String) async throws
    func trackIDs(inPlaylist playlistID: String) async throws -> [String]
    func deletePlaylist(id: String) async throws
    func commit(playlistID: String) async throws
}
```

A protocol extension supplies defaults for three members:

| Member | Default |
| --- | --- |
| `capabilities` | `[.duplicateTracks]` |
| `deletePlaylist(id:)` | Throws `OpenShareError.destination("<name> can't remove playlists created by a transfer.")` |
| `commit(playlistID:)` | Does nothing |

## Identity

`OpenShareDestinationIdentity(id:displayName:)`. `id` is a stable identifier such as the bundle
identifier. `displayName` is the name users know the application by; it appears in the interface
("finds each song in OpenTune"), in the transfer record written into the document, and in reports.
The identity is also how the interface selects which interrupted transfers belong to this
application.

## Call order during a transfer

1. `searchCatalog(_:)` — concurrently, at most `OpenShareTransferOptions.maxConcurrentSearches` at
   a time, up to four query plans per source track (text, ISRC, title + artist + album, raw
   fallback), each paged up to three pages when the adapter implements
   `OpenSharePagedCatalogSearchProvider`.
2. `playlists()` and then `createPlaylist(_:)` — once, when the first matched track is ready to be
   inserted.
3. `insert(_:at:intoPlaylist:)` — one call at a time, for runs of matched tracks in source order.
4. `trackIDs(inPlaylist:)` — at the end, to reconcile the reported states against the playlist.
5. `commit(playlistID:)` — once, after the last insertion, when at least one track was committed.

`deletePlaylist(id:)` is called only to roll back a playlist this transfer created and into which
nothing was committed, and only when `capabilities` contains `.rollback`.

When a transfer is resumed or retried, `playlists()` and `trackIDs(inPlaylist:)` are called first,
to make the session agree with what the destination really holds (see
[Idempotency and recovery](#idempotency-and-recovery)).

## Catalog search requirements

- Implement `searchCatalog(_:)` by calling the same search service the application's own search
  screen uses, so users get the results they would get by searching themselves.
- Return tracks best first. Return an empty array for "no results".
- Honour `query.limit` (the most results per page the SDK will look at; currently at least 20).
- When the catalog pages, also implement `searchCatalogPage(_:continuation:)` (see
  [Catalog search](CatalogSearch.md#opensharepagedcatalogsearchprovider)) so the engine can look
  past the first page instead of stopping at it.
- `query.text` is free text such as "Song Title Primary Artist". `query.track` is the full source
  track, for adapters that can search by ISRC or other fields.
- Throw `OpenShareError.rateLimited(retryAfterSeconds:)` or `OpenShareError.network(_:)` for
  transient failures. The SDK retries those with backoff. Other errors are not retried.
- The method is called from several tasks at once. It must be safe to call concurrently.

More detail, including the queries issued and the matching rules: [Catalog search](CatalogSearch.md).

## Track identifier requirements

Each result is an `OpenShareCatalogTrack`:

| Field | Requirement |
| --- | --- |
| `id` | The destination's identifier for the track. It must be stable, and it must be the same value that `trackIDs(inPlaylist:)` later returns for that track, because the SDK compares the two to verify what the playlist contains. Two results that are the same catalog track must have the same `id`. |
| `title`, `artists` | Used for matching. `artists` is a list of names; split a combined credit when you can (`OpenShareTrackNormalizer.splitArtists(_:)` helps). |
| `album`, `durationMs`, `isrc`, `isExplicit` | Optional, but each one the adapter supplies improves matching. Leave a field nil when the catalog does not provide it; do not invent values. |
| `artworkURL` | Optional; shown in the queue and results. |
| `isUnofficial` | Set to true when the catalog marks the result as something other than the official audio recording (for example a user-uploaded video). Such results are never accepted as exact. |
| `payload` | Optional opaque `Data`: the adapter's own encoding of its native track model. The SDK stores it and hands the same `OpenShareCatalogTrack` back to `insert`, so the adapter does not need a second lookup. The payload is persisted in the transfer's checkpoint and journal; keep it small and never put credentials in it. |

## Playlist creation requirements

`createPlaylist(_:)` receives an `OpenSharePlaylistCreationRequest`:

| Field | Meaning |
| --- | --- |
| `transferID` | The transfer this playlist belongs to; the same value on every retry of the same transfer. |
| `name` | The final name: the user's choice, or the source playlist's title, already made unique according to the conflict policy. Use it as given. |
| `description` | Set only when the destination declares `.playlistDescriptions` and the options preserve descriptions. |
| `artwork` | Set only when the destination declares `.playlistArtwork` and a cover is available. |
| `source` | The source playlist's `OpenShareSource` (provider, identifier, URL, storefront, owner). |

The method must create an **empty** playlist, persist it, and return its identifier and name as an
`OpenShareDestinationPlaylist`. It is called at most once per transfer. The returned `id` is what
`insert`, `trackIDs`, `commit`, `deletePlaylist` and the application's `onOpenPlaylist` callback
receive. The playlist must then appear in `playlists()`.

The adapter never needs to look for name conflicts; the SDK calls `playlists()` first and resolves
the name. See [Playlist creation](PlaylistCreation.md).

## Artwork handling

`OpenSharePlaylistArtwork` carries `imageData` (encoded JPEG or PNG) and `origin`:

- `.custom`: an image the user picked. The official interface crops it to a square and scales it
  to at most `OpenShareLimits.maxArtworkDimension` (1024) pixels on a side, as JPEG.
- `.source`: the source playlist's own cover, downloaded by the SDK over https (at most 8 MB) and
  passed on as the provider served it.

A destination that cannot store a cover should not declare `.playlistArtwork`; the SDK then loads
no artwork at all. If storing the cover fails, it is the adapter's decision whether that fails the
creation; OpenTune's adapter ignores the failure and keeps the playlist.

## Track insertion

```swift
func insert(_ tracks: [OpenShareCatalogTrack], at index: Int, intoPlaylist playlistID: String) async throws
```

- Insert `tracks`, in the given order, so that the first lands at `index` in the playlist, and
  persist the change before returning.
- The call is all-or-nothing: either every track is inserted, or the method throws and none is.
- When a batch of more than one track throws, the SDK calls `insert` again for each track of the
  batch on its own, to find the track the destination refused. The others still go in.
- A batch holds at most 100 tracks. A destination without `.duplicateTracks` receives one track per
  call.
- Insertions are serialized: the SDK never calls `insert` for the same transfer concurrently.

`index` is positional because searches finish in any order. The SDK computes it as the number of
already-committed tracks that precede the batch's first track in the source order. A track retried
or chosen manually later is inserted at its original relative position, not appended.

A track is reported as Done only after `insert` returned without throwing.

## Ordering guarantees

- The destination playlist ends in the source playlist's order, with failed tracks simply absent.
- These guarantees hold only while nothing else changes the playlist during the transfer. If the
  user edits the playlist meanwhile, validate `index` and throw, as the reference adapter does.

## Transactions and `commit`

`commit(playlistID:)` is called once at the end of a run when at least one track is in the
playlist. Adapters that persist every `insert` immediately leave it empty. Adapters that batch
persistence, or that refresh derived state (indexes, caches), do that work here. A thrown error
from `commit` fails the run.

Because a process can end between `insert` and `commit`, an adapter that defers persistence to
`commit` must make sure `trackIDs(inPlaylist:)` reports what is durably stored, not what is
pending; recovery trusts that method.

## Error propagation

Throw `OpenShareError`, or any `Error`. Other errors are wrapped: cancellation stays cancellation,
`URLError` becomes `.network`, and anything else becomes `.destination` with the error's
description as its message. `userMessage` of the resulting error is shown to the user, so write
messages a user can act on, and never include credentials.

| Thrown from | Effect |
| --- | --- |
| `searchCatalog` | `.rateLimited` and `.network` are retried by the matcher; when retries are exhausted, or for any other error, that track ends in the Error state (reason `providerRestriction` for rate limits, `networkFailure` otherwise). The transfer continues. |
| `playlists`, `createPlaylist` | The whole transfer fails with that error's message. |
| `insert` | That track ends in the Error state with reason `insertionFailed` and the error's message. The transfer continues. |
| `trackIDs` | During recovery (resume or retry): the run fails. During the final reconciliation: ignored, and the SDK's own bookkeeping stands. |
| `commit` | The run fails with that error's message. |
| `deletePlaylist` | Ignored; the playlist is then reported as still existing. |

## Cancellation

The SDK cancels the tasks it runs the adapter in. Adapter methods that await should let
`CancellationError` propagate. When a transfer is cancelled, tracks already committed stay in the
playlist; when none were committed and `rollsBackEmptyPlaylistOnCancel` is true, the SDK calls
`deletePlaylist(id:)` (given `.rollback`).

## Retry behaviour

- Catalog searches: retried by the SDK with exponential backoff and jitter
  (`OpenShareRetryPolicy.default`: three retries, 0.5 s doubling to at most 8 s, a `Retry-After`
  of up to 30 s honoured). Adapters should not add their own retry loop on top.
- Insertions: not retried automatically, apart from the one-by-one isolation described above. The
  user can retry failed tracks from the interface; each retry runs search, match and insert again
  for that track.
- Playlist creation: never repeated for a transfer that already has a playlist.

## Persistence

The adapter persists the application's library. The SDK persists the transfer: the generated
document, checkpoints, journals and history live in `OpenShareStorage`, not in the application's
store. The adapter must not keep a second copy of transfer state.

## Capabilities

`OpenShareDestinationCapabilities` tells the SDK what the destination supports. The SDK adapts
instead of calling unsupported operations.

| Capability | Declare it when | When absent |
| --- | --- | --- |
| `.playlistArtwork` | `createPlaylist` stores `request.artwork`. | No artwork is downloaded or passed; `request.artwork` is nil. The link screen says the application does not store playlist covers and does not offer **Choose Cover**. |
| `.playlistDescriptions` | `createPlaylist` stores `request.description`. | `request.description` is nil. |
| `.rollback` | `deletePlaylist(id:)` is implemented. | `deletePlaylist` is never called. An empty playlist created by a failed or cancelled transfer stays in the library, and the result reports it as created. |
| `.duplicateTracks` | A playlist may contain the same track more than once. | Tracks are inserted one per call. A source track whose matched catalog track is already in the playlist from this transfer ends in the Error state (`insertionFailed`, "<name> doesn't allow the same song twice in a playlist.") instead of being dropped silently. The earliest occurrence in the source order is the one kept. |

`OpenShareDestinationCapabilities.all` is all four.

## Idempotency and recovery

A transfer can be interrupted at any point. The SDK recovers without help from the adapter beyond
two methods that must report the truth:

- `playlists()` — before creating the playlist, the SDK records the identifiers that already
  exist and the name it is about to use. If the process ends inside `createPlaylist`, the next run
  calls `playlists()` again and adopts a playlist that was not in the recorded list and has the
  recorded name, instead of creating a second one.
- `trackIDs(inPlaylist:)` — returns the catalog track identifiers currently in the playlist, in
  order, repeats included. After an interruption the SDK compares this with what it believes it
  inserted: an insertion that was announced but never confirmed is recognised when the playlist
  shows it; tracks reported Done that the playlist does not contain are queued again. At the end of
  every run, tracks the playlist does not contain are reported as failed.

If the user deleted the playlist between runs (`playlists()` no longer lists it), the SDK forgets
it, queues every track again and creates a new playlist.

Requirements that follow:

- `createPlaylist` must persist the playlist before returning its identifier.
- `insert` must persist before returning.
- `trackIDs(inPlaylist:)` must reflect durable state and use the same identifiers as
  `OpenShareCatalogTrack.id`.

## Threading

Adapter methods may be called from any task, and `searchCatalog` from several at once. The adapter
type must be `Sendable`. Hop to your own actor inside the adapter: an application whose library
lives on the main actor wraps each body in `await MainActor.run { … }`, as the reference adapter
does.

## Reference adapter: OpenTune

This is OpenTune's adapter, reproduced in full from
`OpenTune/OpenTune/OpenShare/OpenTuneDestinationAdapter.swift`. `Library`, `Song`, `Innertube` and
`MusicCatalogSearch` are OpenTune's own types.

```swift
import Foundation
import OpenShare
import OpenTuneCore

/**
 * OpenTune as an OpenShare destination. The SDK decides what happens and when; this adapter only
 * performs it with OpenTune's own services:
 *
 * - catalog search → `MusicCatalogSearch`, the service behind the Search tab;
 * - playlists → `Library` (and through it `LibraryStore`, which persists every change).
 *
 * Nothing here keeps a second copy of the library.
 */
final class OpenTuneDestinationAdapter: OpenShareDestination, OpenSharePagedCatalogSearchProvider {
    let identity = OpenShareDestinationIdentity(id: "com.opentune.ios", displayName: "OpenTune")
    /** Covers, descriptions and repeated songs are all stored; a playlist a transfer created can be removed again. */
    let capabilities: OpenShareDestinationCapabilities = .all

    private let library: Library
    private let search: MusicCatalogSearch

    init(library: Library, search: MusicCatalogSearch = .shared) {
        self.library = library
        self.search = search
    }

    // MARK: Catalog

    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack] {
        try await searchCatalogPage(query, continuation: nil).tracks
    }

    /**
     * One page of a query, songs only. The engine pages until a match is accepted, so a
     * search never stops at the mixed first page: the songs filter keeps top results,
     * albums and artists from eating the limit, and continuations bring the songs after
     * them. Every call passes `.none` for retries — the matching engine is the only
     * retry layer (`OpenShareRetryPolicy`), so a transient failure is retried three
     * times there instead of three times per layer.
     */
    func searchCatalogPage(_ query: OpenShareCatalogQuery, continuation: String?) async throws -> OpenShareCatalogPage {
        do {
            switch query.kind {
            case .isrc:
                // YouTube Music has no ISRC index and its results carry no ISRCs, so a
                // bare-ISRC search returns nothing useful; the track's candidates were
                // already searched by the text plan, and the scorer corroborates an ISRC
                // from candidate metadata whenever a catalog carries one. Answer empty
                // rather than spending a request on a query that cannot match.
                return OpenShareCatalogPage(tracks: [], continuation: nil)
            case .text, .titleArtistAlbum:
                // Both kinds are text searches; the album plan's text already includes the
                // album, so the same songs-only page answers it.
                if let continuation {
                    let (results, next) = try await search.more(continuation, retry: .none)
                    return OpenShareCatalogPage(
                        tracks: Array(MusicCatalogSearch.songs(from: results).prefix(query.limit)).map(Self.catalogTrack),
                        continuation: next
                    )
                }
                let (results, next) = try await search.page(query.text, params: MusicCatalogSearch.songsParams, retry: .none)
                var songs = MusicCatalogSearch.songs(from: results)
                var token = next
                if songs.isEmpty, token == nil {
                    // The songs filter can come back empty for a query the mixed page
                    // still answers (the Search tab falls back the same way); one mixed
                    // page, songs only.
                    songs = try await search.songs(query.text, retry: .none)
                    token = nil
                }
                return OpenShareCatalogPage(
                    tracks: Array(songs.prefix(query.limit)).map(Self.catalogTrack), continuation: token
                )
            }
        } catch let failure as Innertube.Failure {
            throw Self.error(for: failure)
        }
    }

    /** A catalog song as OpenShare sees it. The song itself rides along as the payload, so inserting needs no second lookup. */
    static func catalogTrack(_ song: Song) -> OpenShareCatalogTrack {
        let duration = song.durationMs
        return OpenShareCatalogTrack(
            id: song.videoId,
            title: song.title,
            artists: OpenShareTrackNormalizer.splitArtists(song.artist),
            album: song.albumName,
            durationMs: duration > 0 ? duration : nil,
            isExplicit: song.isExplicit,
            artworkURL: song.thumbnailUrl.flatMap(URL.init(string:)),
            // A music-video upload rather than the catalogue recording: never accepted as an exact match.
            isUnofficial: song.isVideo,
            payload: try? JSONEncoder().encode(song)
        )
    }

    static func song(from track: OpenShareCatalogTrack) throws -> Song {
        guard let payload = track.payload, let song = try? JSONDecoder().decode(Song.self, from: payload), song.videoId == track.id else {
            throw OpenShareError.destination("OpenTune couldn't read the matched song “\(track.title)”.")
        }
        return song
    }

    static func error(for failure: Innertube.Failure) -> OpenShareError {
        switch failure {
        case let .rateLimited(seconds): return .rateLimited(retryAfterSeconds: seconds)
        case let .badResponse(code): return .network("The music catalog answered with an error (\(code)).")
        case .unplayable, .noStream: return .network("The music catalog couldn't be searched.")
        }
    }

    // MARK: Playlists

    /** Where `Library` keeps library.json; the disk checks read the same file the store writes. */
    private static var libraryDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("OpenTune", isDirectory: true)
    }

    func playlists() async throws -> [OpenShareDestinationPlaylist] {
        await MainActor.run {
            library.playlists.map { playlist in
                OpenShareDestinationPlaylist(id: playlist.id, name: playlist.name, transferID: playlist.transferID)
            }
        }
    }

    func createPlaylist(_ request: OpenSharePlaylistCreationRequest) async throws -> OpenShareDestinationPlaylist {
        try await MainActor.run {
            let id = library.createImportedPlaylist(
                name: request.name, description: request.description, songs: [], folderName: nil,
                transferID: request.transferID
            )
            guard let created = library.playlist(id) else {
                throw OpenShareError.destination("OpenTune couldn't create the playlist.")
            }
            // The playlist must be on disk, not just in memory, before the engine may call it created.
            guard let directory = Self.libraryDirectory,
                  LibraryStore.persistedSongIDs(forPlaylist: created.id, in: directory) != nil else {
                throw OpenShareError.destination("OpenTune couldn't save the playlist.")
            }
            if let artwork = request.artwork {
                // A cover that can't be stored isn't worth failing the transfer for: the playlist shows its songs' covers.
                try? library.setPlaylistArtwork(id, imageData: artwork.imageData)
            }
            return OpenShareDestinationPlaylist(id: created.id, name: created.name, transferID: request.transferID)
        }
    }

    func insert(_ tracks: [OpenShareCatalogTrack], at index: Int, intoPlaylist playlistID: String) async throws {
        let songs = try tracks.map(Self.song)
        try await MainActor.run {
            guard let playlist = library.playlist(playlistID) else {
                throw OpenShareError.destination("The playlist was removed from OpenTune during the transfer.")
            }
            guard index >= 0, index <= playlist.songs.count else {
                throw OpenShareError.destination("The playlist changed in OpenTune during the transfer.")
            }
            var updated = playlist.songs
            updated.insert(contentsOf: songs, at: index)
            // One store write and one library refresh per batch, repeats kept as given.
            library.setSongs(updated, forPlaylist: playlistID)
            // Done means on disk: re-read the file and compare the whole list, instead of
            // trusting the in-memory library (a failed store write looks identical there).
            guard let directory = Self.libraryDirectory,
                  LibraryStore.persistedSongIDs(forPlaylist: playlistID, in: directory) == updated.map(\.videoId) else {
                throw OpenShareError.destination("OpenTune couldn't save the songs to the playlist.")
            }
        }
    }

    func trackIDs(inPlaylist playlistID: String) async throws -> [String] {
        try await MainActor.run {
            guard let playlist = library.playlist(playlistID) else {
                throw OpenShareError.destination("The playlist is no longer in OpenTune.")
            }
            return playlist.songs.map(\.videoId)
        }
    }

    func deletePlaylist(id: String) async throws {
        await MainActor.run {
            library.deletePlaylist(id)
        }
    }
}


```

### What each part does

**Identity and capabilities.** The identity uses the bundle identifier and the name "OpenTune".
The adapter declares `.all`: OpenTune stores covers and descriptions, allows repeated songs, and
can delete a playlist.

**Catalog search.** `searchCatalog(_:)` delegates to `MusicCatalogSearch`, the same service
OpenTune's Search tab uses (`OpenTuneCore/Sources/OpenTuneCore/MusicCatalogSearch.swift`), so a
transfer sees the same results, caches and request policy as a user searching by hand. The
adapter also implements `OpenSharePagedCatalogSearchProvider`: `searchCatalogPage(_:continuation:)`
reads the songs-only page (`MusicCatalogSearch.songsParams`) and follows its continuations, so the
engine can page past the mixed first page until a match is accepted. The ISRC plan is answered
empty — YouTube Music has no ISRC index and its results carry no ISRCs, and the track's candidates
were already searched by the text plan. The title + artist + album plan is a text search whose
text already includes the album. Every catalog call passes `retry: .none`: the matching engine is
the only retry layer, so a transient failure is retried three times there instead of three times
per layer. `MusicCatalogSearch.songs(from:)` returns only the song results of a page, in order,
with the first occurrence of each video id; the adapter cuts each page to `query.limit` and maps
each song. When the songs filter comes back empty with no continuation, the adapter falls back to
one mixed page, the way the Search tab does.

**Mapping a catalog track.** `catalogTrack(_:)` uses the catalog's video id as
`OpenShareCatalogTrack.id`, splits the combined artist credit with
`OpenShareTrackNormalizer.splitArtists(_:)`, passes the duration only when the catalog has one
(`duration > 0`), and sets `isUnofficial` for music-video uploads so that they are never accepted
as exact matches. The whole `Song` is JSON-encoded into `payload`.

**Reading the payload back.** `song(from:)` decodes the payload and checks that its video id
equals the track's `id`. A payload that cannot be read throws `OpenShareError.destination`, which
fails that track's insertion rather than inserting something unverified.

**Error mapping.** `error(for:)` converts OpenTune's catalog failures into the two errors the SDK
retries: `.rateLimited(retryAfterSeconds:)` and `.network(_:)`.

**Playlists.** `playlists()` reads the library on the main actor and returns identifier and name.

**Creating the playlist.** `createPlaylist(_:)` creates an empty imported playlist with the
requested name and description through `Library` (which persists every change through OpenTune's
store), verifies it exists, and stores the cover when one was supplied. A cover that cannot be
stored does not fail the transfer.

**Inserting.** `insert(_:at:intoPlaylist:)` first converts every track back to a `Song` (throwing
before anything is changed if one cannot be read), then, on the main actor, checks that the
playlist still exists and that `index` is within bounds, inserts the songs at `index`, writes the
new song list in one store write, and verifies the resulting count. Any failed check throws, so the
call is all-or-nothing.

**Reporting contents.** `trackIDs(inPlaylist:)` returns the video ids of the playlist's songs in
order: the same identifiers used for `OpenShareCatalogTrack.id`.

**Rollback.** `deletePlaylist(id:)` removes the playlist.

**Commit.** Not implemented; the default empty `commit` applies, because every insertion is
already persisted.

### How OpenTune wires it up

`OpenShareCenter` (`OpenTune/OpenTune/OpenShare/OpenShareCenter.swift`) builds the configuration
once: `[SpotifyEmbedProvider(), AppleMusicPageProvider()]` registered by default with no
client-id gating, the adapter as destination, `onCompletion` to re-index the library for Spotlight when a
playlist was created, and `onOpenPlaylist` to post OpenTune's own "open playlist" notification.
`RootView` presents the official interface:

```swift
.sheet(item: $openShare.presentation) { presentation in
    // The whole transfer experience is the SDK's; OpenTune only presents it.
    OpenShareTransferView(configuration: openShare.configuration, source: presentation.source)
}
```

The entry points are buttons labelled "Transfer Playlists with Open Share" in the library views
and in Settings, each calling `openShare.present()`. Settings also links to
`OpenShareHistoryView(configuration: openShare.configuration)`.

## Playlist library capability

Export, Sync and Merge need to read and update playlists that already exist in the host library.
That is a separate, optional protocol, so existing adapters keep compiling:

```swift
public protocol OpenSharePlaylistLibrary: OpenShareDestination {
    func libraryPlaylists() async throws -> [OpenShareLibraryPlaylist]
    func libraryPlaylist(id: String) async throws -> OpenShareLibraryPlaylistContents
    func replaceTracks(inPlaylist playlistID: String, with tracks: [OpenShareCatalogTrack]) async throws
    func updatePlaylist(id: String, _ update: OpenSharePlaylistUpdate) async throws
}
```

| Requirement | Used by | Notes |
| --- | --- | --- |
| `libraryPlaylists()` | Export, Sync, Merge | Id, name, description, track count and an artwork reference (an `https` URL) for each playlist. |
| `libraryPlaylist(id:)` | Export, Sync, Merge | `playlist.tracks` and `catalogTracks` must have the same count and order. Give every track a unique `id` per occurrence so duplicates survive, and fill in identifiers, durations, artwork references and source metadata where known. `catalogTracks[i]` is the track the host would accept back in `insert` or `replaceTracks`. Never include file paths or audio. |
| `replaceTracks(inPlaylist:with:)` | Sync | Replace the whole track list in **one write**: either all of it is stored or the playlist is unchanged. The default implementation throws `unsupportedOperation`; Sync then only supports plans that add songs without removing or reordering, using `insert`. |
| `updatePlaylist(id:_:)` | Sync | Rename, set the description (`updatesDescription`), set the cover. The default throws `unsupportedOperation`. |

`OpenShareDestination.playlistLibrary` returns the adapter as a library when it adopts the
protocol; `requirePlaylistLibrary()` throws `unsupportedOperation` otherwise.

Creating a playlist with artwork is already part of `OpenShareDestination.createPlaylist(_:)`
(`OpenSharePlaylistCreationRequest.artwork`); Merge uses it with `OpenSharePlaylistArtwork.custom(_:)`.

Sync relies on two existing capabilities: `.rollback` (restore the previous contents with a second
`replaceTracks` when the read-back does not match) and `.duplicateTracks` (whether the same song
may appear twice).

### OpenTune

`OpenTuneDestinationAdapter` adopts `OpenSharePlaylistLibrary`: `libraryPlaylists()` and
`libraryPlaylist(id:)` read `Library.playlists` on the main actor and build the Open Share models
off it; `replaceTracks` calls `Library.setSongs(_:forPlaylist:)` once and then confirms the
persisted order with `LibraryStore.persistedSongIDs`; `updatePlaylist` maps to
`renamePlaylist`, `setPlaylistDescription` and `setPlaylistArtwork`.
