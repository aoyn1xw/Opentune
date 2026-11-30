# Catalog search and matching

For every source track, the SDK asks the host application to search its catalog and then decides,
with fixed rules, whether one of the results is the same recording. This page describes what the
SDK asks for, what it expects back, and how it decides.

Related pages: [Destination adapters](DestinationAdapters.md), [Configuration](Configuration.md),
[Transfer lifecycle](TransferLifecycle.md), [Error handling](ErrorHandling.md).

## OpenShareCatalogSearchProvider

```swift
public protocol OpenShareCatalogSearchProvider: Sendable {
    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack]
}
```

`OpenShareDestination` refines this protocol, so a destination adapter is also a catalog search
provider. A type that implements only `OpenShareCatalogSearchProvider` can be used for standalone
matching (see [Matching without a transfer](#matching-without-a-transfer)).

Implement it by calling the same search service the application's own search screen uses.

## OpenSharePagedCatalogSearchProvider

```swift
public struct OpenShareCatalogPage: Sendable {
    public var tracks: [OpenShareCatalogTrack]
    public var continuation: String?
}

public protocol OpenSharePagedCatalogSearchProvider: OpenShareCatalogSearchProvider {
    func searchCatalogPage(_ query: OpenShareCatalogQuery, continuation: String?) async throws -> OpenShareCatalogPage
}
```

An adapter that can page its catalog implements this instead of answering every query with
one page. The engine fetches up to three pages per query plan (`OpenShareMatchingEngine.maxSearchPages`),
stopping as soon as a page produces a match the policy accepts, so an exact match buried below
junk on the first page is still found. Call with `continuation == nil` for the first page and pass
back the continuation a page returned for the next one; return `continuation == nil` on the last
page. Each page holds at most `query.limit` tracks. A provider that doesn't page keeps working
unchanged: the engine calls `searchCatalog(_:)` once and treats its result as the only page.

`OpenShareDestination` does not require paging; the OpenTune adapter implements it with the
songs-only YouTube Music page and its continuations (see [Destination adapters](DestinationAdapters.md)).

## OpenShareCatalogQuery

| Property | Meaning |
| --- | --- |
| `text` | Free text built from the source track, for example "Song Title Primary Artist". |
| `track` | The source `OpenShareTrack` being matched, for adapters that can search by ISRC, album or other fields. |
| `limit` | The most results the SDK looks at per page. The matching engine passes `max(20, policy.maxCandidates)`. |
| `kind` | What the adapter should search by: `.text`, `.isrc` or `.titleArtistAlbum`. |

## Which queries are issued

`OpenShareMatchingEngine.queries(for:)` returns the queries the engine would issue for a track,
most specific first, in up to four plans:

1. The core title, then version words, then the primary artist. The core title is the title
   without featured-artist credits, recording-version tags and upload noise such as
   "(Official Video)". Version words are added for the versions the title or the track's
   `recordingVersion` names: "live", "remix", "acoustic", "instrumental", "cover", "karaoke",
   "sped up", "slowed", "extended", "radio edit", "demo".
2. An ISRC query, when the source track carries an ISRC.
3. A title + artist + album query, when the source track has an album.
4. The raw title followed by all artist names.

Identical queries are issued once. A track without a title produces no query and is classified
`.unsupported`.

Each later plan is issued only when the earlier ones did not produce a match that the policy accepts
automatically.

```swift
let track = OpenShareTrack(title: "Heroes - Live", artists: [OpenShareArtist(name: "David Bowie")])
let queries = OpenShareMatchingEngine.queries(for: track)
```

## Result expectations

- Return catalog tracks best first; return `[]` for "no results".
- Give every track a stable `id`. Results with the same `id` are scored once per source track.
- Fill in `durationMs`, `isrc`, `album` and `isExplicit` when the catalog has them. Leave them nil
  otherwise.
- Set `isUnofficial` for results that are not the official audio recording.
- Put whatever the adapter needs for insertion into `payload`.

## Rate limiting and transient failures

Throw `OpenShareError.rateLimited(retryAfterSeconds:)` when the catalog asks the caller to slow
down and `OpenShareError.network(_:)` for transient network failures. The engine retries these
according to its `OpenShareRetryPolicy` (default: three retries, 0.5 s doubling up to 8 s, 20 %
jitter). A `retryAfterSeconds` of at most `maxRetryAfter` (30 s) is waited out as given; a longer
one ends the retries. `URLError` timeouts, lost or refused connections and bad server responses are
also retried. Cancellation is never retried.

When retries are exhausted, `match` throws. In a transfer, that track ends in the Error state with
reason `providerRestriction` (rate limit) or `networkFailure`, and the transfer continues. Both
reasons are retryable from the interface.

The engine is the only retry layer for catalog searches. An adapter must not retry a search
itself: the OpenTune adapter passes `RetryPolicy.none` to the catalog, so a transient failure is
retried three times by the engine (a `Retry-After` of at most 30 s waited out as given), not three
times per layer. A catalog that retries internally would turn those three engine retries into up
to sixteen attempts.

## What the SDK does for you

`OpenShareMatchingEngine` wraps the adapter's search with:

- **Bounded concurrency.** At most `maxConcurrentSearches` searches run at once (in a transfer:
  `OpenShareTransferOptions.maxConcurrentSearches`, 1...8, default 4). Waiters are served first
  in, first out.
- **Request de-duplication.** Identical searches from different tracks share one in-flight
  request. Two searches are identical when their query text matches case-insensitively (whitespace
  collapsed) and their source tracks have the same ISRC or both have none.
- **A result cache.** Pages are cached per search key (and continuation) for one hour, up to
  1 000 entries; expired entries are evicted first, then the least recently used. `clearCache()`
  empties it. The cache belongs to one engine instance; a transfer run creates its own engine.
- **Paging.** A paged adapter's search is fetched up to three pages per query plan, stopping as
  soon as a page produces an accepted match. A non-paged adapter is asked once per plan.
- **Retry** as described above.
- **Prompt cancellation.** A cancelled match throws `CancellationError` without waiting for a
  shared search to finish; a shared search nobody is waiting for is cancelled.

Adapters therefore do not need their own throttle, cache or retry loop for transfers.

## `isUnofficial`

A result marked `isUnofficial` never reaches the exact tier, and ranks below catalog tracks that
otherwise agree. OpenTune sets it for music-video uploads.

## ISRC

- The source ISRC is normalized to 12 uppercase alphanumerics
  (`OpenShareTrackNormalizer.normalizedISRC(_:)`).
- When the source track and a candidate carry the same ISRC, the candidate is exact —
  unless the candidate is an unofficial upload, which reaches high confidence instead.
- A candidate whose ISRC differs from the source's never reaches exact.
- An adapter whose catalog can search by ISRC can read `query.track.isrc`. The ISRC is part of the
  search key, so results for the same text with different ISRCs are not shared.
- OpenTune's catalog (YouTube Music) has no ISRC index and its results carry no ISRCs, so the
  OpenTune adapter answers the ISRC plan empty: the track's candidates were already searched by
  the text plan, and the scorer still corroborates an ISRC whenever a candidate carries one.

Spotify and Apple Music both supply ISRCs for catalog tracks where the service has them. A catalog
that has none still matches by title, artist, duration and version.

## Matching rules

Matching is deterministic. A candidate gets a tier from rules; the policy's score thresholds can
only lower that tier, never raise it. In priority order:

1. Same ISRC on both sides **with title and primary-artist agreement**, no hard version or
   explicit conflict, and a duration that doesn't contradict it: **exact**. An unofficial upload
   with the same ISRC is never exact; a same-ISRC candidate that disagrees on title or artist is
   rejected.
2. Exact normalized core title, primary-artist agreement, equal version tags and a duration within
   the strong tolerance (`durationToleranceMs`): **exact**.
3. The same within the weak tolerance (`weakDurationToleranceMs`), or with only a remaster
   difference and agreeing duration: **high confidence**. A fuzzy (non-identical) title reaches
   high confidence only with album and duration corroboration. A missing duration never reaches
   high confidence on its own — it caps below auto-accept unless album or ISRC corroboration
   exists, and the result records that the duration could not be verified.
4. Everything else plausible is at most a candidate for review. Hard caps apply for: a live,
   remix, acoustic, instrumental, cover, karaoke, sped-up, slowed, extended, radio-edit or demo
   difference; a clean candidate for an explicit source; no artist overlap; a duration beyond the
   weak tolerance.

Text is compared after normalization (`OpenShareTrackNormalizer`): case and diacritics folded,
punctuation unified, "&" read as "and", featured artists and version tags separated from the
title. Unknown parentheticals stay part of the title: "(Taylor's Version)" names a different
recording.

Each candidate carries human-readable `reasons`, for example "Same ISRC", "Title and artist
match", "Duration within 2 s", "Live version differs", "Unofficial upload", plus structured
`OpenShareVerificationEvidence` (per-signal title/artist/duration/ISRC/album/version/explicit
outcomes and whether the duration was verified). The review sheet shows the reasons.

## Classifications

`OpenShareMatchClassification`:

| Case | Meaning | In a transfer |
| --- | --- | --- |
| `.exact` | Same recording identifier, or exact title, primary artist and version with agreeing duration. | Always accepted and inserted. |
| `.highConfidence` | Strong agreement. | Accepted when `matchingPolicy.acceptsHighConfidence` is true (the default). Otherwise the track fails with reason `ambiguousMatch` and the message "A likely match was found and needs your confirmation." |
| `.ambiguous` | Plausible candidates exist but none is reliable enough, or the top two are within `ambiguityMargin` and are different recordings. | Error state, reason `ambiguousMatch`; candidates are kept for manual review. |
| `.rejected` | Catalog results were found, but verification rejected them as the wrong recording. | Error state, reason `ambiguousMatch`; rejected candidates are never offered for manual review. |
| `.unmatched` | The search returned nothing suitable. | Error state, reason `notFound`. |
| `.unavailable` | The catalog has the recording but reports it cannot be used. | Error state, reason `unavailable`. The built-in engine never produces this tier; it is reserved for adapters that know a recording cannot be used. |
| `.unsupported` | The source entry cannot be matched at all (no title). | Error state, reason `unsupportedTrack`. |

`OpenShareMatchResult` holds the `classification`, the `accepted` candidate (non-nil only when the
policy accepts the classification automatically) and `candidates`, best first, at or above the
candidate threshold and at most `maxCandidates`.

## Tuning the policy

```swift
var policy = OpenShareMatchingPolicy.default
policy.acceptsHighConfidence = false      // same as OpenShareMatchingPolicy.strict
policy.durationToleranceMs = 2_000
policy.maxCandidates = 8

let options = OpenShareTransferOptions(matchingPolicy: policy)
```

The fields and defaults are listed in [Configuration](Configuration.md#matching-policy).

## Version distinctions

`OpenShareRecordingVersion` is an option set: `live`, `remix`, `acoustic`, `instrumental`,
`remaster`, `explicit`, `clean`, `radioEdit`, `extended`, `cover`, `karaoke`, `spedUp`, `slowed`,
`demo`. The matcher reads the flags from a track's title
(`OpenShareTrackNormalizer.version(of:isExplicit:)`) and combines them with the flags a source
stated explicitly in `OpenShareTrack.recordingVersion`.

A difference in any flag other than `remaster`, `explicit` and `clean` means a different recording
and is never accepted automatically. A remaster difference with agreeing duration is at most high
confidence. A clean candidate for an explicit source is never accepted automatically.

## Scores are heuristics

`OpenShareMatchCandidate.score` is an internal value in 0...1 used for ordering and thresholds. It
is not a probability and must not be shown as a percentage. The official interface shows the
classification's consequences and the reasons, never the score.

## Matching without a transfer

`OpenShareClient.match` runs the matcher over a list of tracks without creating anything:

```swift
let client = OpenShareClient()
let document = try await client.read(fileURL)
let results = try await client.match(
    document.playlist.tracks,
    in: catalog,                 // any OpenShareCatalogSearchProvider
    policy: .strict,
    maxConcurrentSearches: 4
)
for (track, result) in zip(document.playlist.tracks, results) {
    print(track.title, result.classification, result.accepted?.track.id ?? "-")
}
```

Results line up with the input tracks. The call throws when a search keeps failing after retries
or the task is cancelled.

`OpenShareMatchingEngine` can also be used directly:

```swift
let engine = OpenShareMatchingEngine(catalog: catalog, policy: .default, maxConcurrentSearches: 4)
let result = try await engine.match(track)
let ranked = engine.rank(candidates, for: track)   // scores a given list without searching
```
