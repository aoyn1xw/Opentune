# Writing a Destination Adapter

Connect OpenShare to your application's catalog search, playlists and persistence.

## Overview

A destination adapter is a type that conforms to ``OpenShareDestination``. OpenShare decides when
each operation happens; the adapter only performs it. The protocol refines
``OpenShareCatalogSearchProvider``, so an adapter has one search method and five playlist methods,
plus an identity and a set of capabilities.

Adapter methods may be called from any task, and searches run concurrently. The adapter must be
`Sendable`; hop to your own actor inside it.

### Call Order

During a transfer OpenShare calls:

1. ``OpenShareCatalogSearchProvider/searchCatalog(_:)`` concurrently, bounded by
   ``OpenShareTransferOptions/maxConcurrentSearches``.
2. ``OpenShareDestination/playlists()`` and ``OpenShareDestination/createPlaylist(_:)`` once, when
   the first matched track is ready.
3. ``OpenShareDestination/insert(_:at:intoPlaylist:)`` for runs of matched tracks in source order,
   one call at a time.
4. ``OpenShareDestination/trackIDs(inPlaylist:)`` and ``OpenShareDestination/commit(playlistID:)``
   at the end.

``OpenShareDestination/deletePlaylist(id:)`` is called only to roll back a playlist the transfer
created and into which nothing was committed, and only when the adapter declares
``OpenShareDestinationCapabilities/rollback``.

### Search the Catalog

Implement search with the same service your application's own search screen uses. Return tracks
best first and an empty array for no results. Throw ``OpenShareError/rateLimited(retryAfterSeconds:)``
or ``OpenShareError/network(_:)`` for transient failures; OpenShare retries those with backoff.

Each result is an ``OpenShareCatalogTrack``:

- ``OpenShareCatalogTrack/id`` is your catalog's identifier. It must be the same value that
  ``OpenShareDestination/trackIDs(inPlaylist:)`` returns for that track.
- Supply ``OpenShareCatalogTrack/durationMs``, ``OpenShareCatalogTrack/isrc`` and
  ``OpenShareCatalogTrack/album`` when the catalog has them. Leave them nil otherwise.
- Set ``OpenShareCatalogTrack/isUnofficial`` for results that are not the official audio
  recording. Such results are never accepted as exact matches.
- ``OpenShareCatalogTrack/payload`` can carry your native track model. OpenShare hands the same
  track back to ``OpenShareDestination/insert(_:at:intoPlaylist:)``, so no second lookup is
  needed. The payload is persisted with the transfer; do not put credentials in it.

OpenShare bounds concurrency, shares identical in-flight searches, caches results and retries
transient failures. The adapter does not need its own throttle or cache.

### Create the Playlist

``OpenShareDestination/createPlaylist(_:)`` receives an ``OpenSharePlaylistCreationRequest``. Its
``OpenSharePlaylistCreationRequest/name`` is final: OpenShare has already called
``OpenShareDestination/playlists()`` and applied the ``OpenShareConflictPolicy``. Create an empty
playlist, persist it, and return its identifier and name. The method is called at most once per
transfer. Existing playlists are never modified.

The request's description and artwork are set only when the adapter declares
``OpenShareDestinationCapabilities/playlistDescriptions`` and
``OpenShareDestinationCapabilities/playlistArtwork``.

### Insert Tracks

``OpenShareDestination/insert(_:at:intoPlaylist:)`` inserts the given tracks, in order, so that the
first lands at the given index, and persists the change before returning. The call is
all-or-nothing: insert every track, or throw and insert none. When a batch throws, OpenShare
retries its tracks one by one to isolate the track the destination refused.

The index is explicit because searches finish in any order. The destination playlist always keeps
the source order, and a track retried later is inserted at its original relative position. A track
is reported as Done only after the call returned without throwing.

### Declare Capabilities

``OpenShareDestinationCapabilities`` tells OpenShare what the destination supports:

- ``OpenShareDestinationCapabilities/playlistArtwork``: covers are stored. Without it, no artwork
  is loaded or passed.
- ``OpenShareDestinationCapabilities/playlistDescriptions``: descriptions are stored.
- ``OpenShareDestinationCapabilities/rollback``: ``OpenShareDestination/deletePlaylist(id:)`` is
  implemented. Without it, an empty playlist left by a failed or cancelled transfer stays.
- ``OpenShareDestinationCapabilities/duplicateTracks``: a playlist may hold the same track more
  than once. Without it, repeats are reported as errors rather than dropped silently.

The default is `[.duplicateTracks]`.

### Report the Truth for Recovery

A transfer can be interrupted at any point. OpenShare recovers by asking the adapter what the
library really holds:

- ``OpenShareDestination/playlists()`` lets it recognise a playlist whose creation was interrupted,
  instead of creating a second one.
- ``OpenShareDestination/trackIDs(inPlaylist:)`` lets it recognise an insertion that landed before
  the interruption, queue tracks the playlist no longer contains, and verify the final result.

Persist in ``OpenShareDestination/createPlaylist(_:)`` and
``OpenShareDestination/insert(_:at:intoPlaylist:)`` before returning, and make
``OpenShareDestination/trackIDs(inPlaylist:)`` reflect durable state. An adapter that batches
persistence finishes it in ``OpenShareDestination/commit(playlistID:)``.

### Report Errors

Throw ``OpenShareError`` or any other error; other errors are wrapped with
``OpenShareError/wrap(_:fallback:)`` and reported as ``OpenShareError/destination(_:)``. An error
from search or insertion fails that track and the transfer continues. An error from
``OpenShareDestination/playlists()`` or ``OpenShareDestination/createPlaylist(_:)`` fails the
whole transfer. ``OpenShareError/userMessage`` is shown to the user.

### A Reference Adapter

The OpenTune application in this repository contains a complete adapter,
`OpenTune/OpenTune/OpenShare/OpenTuneDestinationAdapter.swift`. It delegates search to the same
service the application's Search tab uses, carries the application's song model in
``OpenShareCatalogTrack/payload``, and performs each playlist operation on the main actor. The
package's `Documentation/DestinationAdapters.md` reproduces and explains it.

## Topics

### Protocols

- ``OpenShareDestination``
- ``OpenShareCatalogSearchProvider``

### Values

- ``OpenShareDestinationIdentity``
- ``OpenShareDestinationCapabilities``
- ``OpenShareDestinationPlaylist``
- ``OpenSharePlaylistCreationRequest``
- ``OpenSharePlaylistArtwork``
- ``OpenShareCatalogQuery``
- ``OpenShareCatalogTrack``
