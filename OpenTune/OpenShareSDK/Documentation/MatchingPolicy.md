# Matching policy

How the SDK decides whether a catalog track is the same recording as a source track.
The policy is `OpenShareMatchingPolicy`; the SDK's matching engine applies it, searching the
catalog for candidates and scoring each one against the policy.

Related pages: [Catalog search and matching](CatalogSearch.md),
[Track verification](TrackVerification.md), [Configuration](Configuration.md),
[Transfer lifecycle](TransferLifecycle.md).

## The policy

| Field | Default | Meaning |
| --- | --- | --- |
| `acceptsHighConfidence` | `true` | Accept `.highConfidence` matches automatically. Exact matches are always accepted. |
| `exactThreshold` | `0.97` | Score at or above which a candidate is exact, given the exactness rules also hold. |
| `highConfidenceThreshold` | `0.85` | Score at or above which a candidate is high confidence. |
| `candidateThreshold` | `0.60` | Score below which a candidate is not kept at all. |
| `ambiguityMargin` | `0.05` | Two top candidates closer than this, for different recordings, make the match ambiguous. |
| `durationToleranceMs` | `2_000` | Duration difference still counted as the same recording. |
| `weakDurationToleranceMs` | `5_000` | Duration difference beyond which a candidate cannot be auto-accepted. |
| `rejectDurationToleranceMs` | `10_000` | Duration difference beyond which a candidate is rejected outright. |
| `explicitCompatibility` | `.review` | How a clean source matched to an explicit candidate is treated (`.review`, `.accept`, `.reject`). |
| `maxCandidates` | `5` | Most candidates kept per track. |

`OpenShareMatchingPolicy.strict` is the same policy with `acceptsHighConfidence` set to `false`:
only exact matches are accepted and everything else is left for review.

Thresholds are clamped to 0...1 and into order (`exact` ≥ `high` ≥ `candidate`) when the
scorer reads them, and `weakDurationToleranceMs` is clamped to be at least
`durationToleranceMs` when the policy is created.

## Rules first, thresholds second

A candidate gets a tier from fixed rules. The policy's score thresholds can only lower that
tier, never raise it: the effective tier is the lower of the rule tier and the tier the
candidate's composite score reaches.

## The tier rules, in priority order

1. **Same ISRC on both sides with title and primary-artist agreement: exact** — also
   requiring no hard version or explicit conflict and a duration that doesn't contradict
   it. An unofficial upload with the same ISRC never reaches exact (it caps at review),
   and a same-ISRC candidate that disagrees on title or artist is rejected. A candidate
   whose ISRC differs from the source's never reaches exact.
2. **Exact normalized core title, primary-artist agreement, equal version tags and a duration
   within the strong tolerance** (`durationToleranceMs`): **exact**. This also requires no
   remaster difference, no explicit upgrade (an explicit candidate for a clean source), a
   non-unofficial candidate and an ISRC that does not differ.
3. **The same within the weak tolerance** (`weakDurationToleranceMs`), **or with only a
   remaster difference and agreeing duration**: **high confidence**. A fuzzy (non-identical)
   title reaches high confidence only with album and duration corroboration: title similarity
   at least 0.9, primary-artist agreement, equal version tags, a known duration within the
   strong tolerance, an album match and no remaster difference. A missing duration never
   reaches high confidence on its own: without album or ISRC corroboration it caps below
   auto-accept, and the evidence records that the duration could not be verified.
4. **Everything else plausible is at most a candidate for review.** Hard caps apply for: a
   live, remix, acoustic, instrumental, cover, karaoke, sped-up, slowed, extended, radio-edit
   or demo difference; a clean candidate for an explicit source; no artist overlap; a duration
   beyond the weak tolerance.

A title similarity below 0.6 never reaches even the candidate tier.

## The composite score

The score is an internal heuristic in 0...1, used for ordering and thresholds. It is not a
probability and must not be shown as a percentage.

```
quality = 0.5 × titleSimilarity + 0.3 × artistSimilarity + 0.2 × durationScore
        + 0.02 (album matches) + 0.02 (explicit flag agrees)
```

- Same ISRC forces the quality to 1, but only when the title and artist metadata agree and the candidate was not rejected on other grounds.
- Unofficial results lose 0.1.
- The result is clamped to 0...1, then placed inside its tier's band so the order the rules
  imposed is kept.

### Title similarity

Equal normalized cores score 1. Otherwise `OpenShareTrackNormalizer.similarity` takes the best
of a Levenshtein ratio on the text, the same on its sorted tokens, token overlap (Dice) and
token containment; identical token sets in a different order score 0.98.

### Artist similarity

- Source has no artists: 0.5. Candidate has no artists: 0.4.
- Primary artist matches: 0.9 plus 0.1 × (matched artists / source artists).
- Some artist matches (including a featured artist): 0.8.
- Otherwise the best Levenshtein ratio between artist names, scaled by 0.9 when it is at least
  0.85 and by 0.6 when it is not.

Primary-artist agreement means the first credited source artist shares a normalized key with
any candidate artist. Keys are compared both split and unsplit, and with and without a leading
"the ".

### Duration score

| Situation | Score |
| --- | --- |
| Duration known on both sides, difference within `durationToleranceMs` (2 s) | 1 |
| Difference within `weakDurationToleranceMs` (5 s) | 0.75 |
| Difference up to 20 s | 0.3 |
| Difference over 20 s | 0 |
| Duration unknown on either side | 0.6 (neutral) |

An unknown duration therefore neither proves nor disproves a match. See
[Track verification](TrackVerification.md) for the known gap this leaves: a missing duration
can still reach high confidence on title, artist and version alone.

## Classification

From the ranked candidates (best first: tier, then score, then agreeing supporting signals —
ISRC, album, explicit flag — then input order), keeping only candidates above the candidate
tier and at most `maxCandidates` of them:

| Classification | When |
| --- | --- |
| `.exact` | The top candidate's tier is exact. An exact top candidate is never ambiguous. |
| `.highConfidence` | The top candidate's tier is high and the top two are not ambiguously close. |
| `.ambiguous` | The top two candidates are within `ambiguityMargin` (0.05) and are different recordings, or the best candidate is not reliable enough (tier below high). |
| `.rejected` | All candidates failed verification (wrong recording). |
| `.unmatched` | Nothing reaches the candidate tier. |
| `.unavailable` | The built-in engine never produces this; it is reserved for adapters that know a recording cannot be used. |
| `.unsupported` | The source entry has no title and cannot be matched at all. |

Two candidates are different recordings when their ISRCs differ (or are absent) and any of
these holds: their hard version tags differ; their durations differ by more than
`durationToleranceMs`; their core titles differ; or their artist keys are disjoint. Two
candidates with the same ISRC are never different recordings.

## Acceptance

| Classification | Accepted automatically? |
| --- | --- |
| `.exact` | Always. |
| `.highConfidence` | Only when `acceptsHighConfidence` is true (the default). Otherwise the track fails with reason `ambiguousMatch` and the message "A likely match was found and needs your confirmation." |
| `.ambiguous`, `.unmatched`, `.unavailable`, `.unsupported` | Never. The track fails and its candidates are kept for manual review. |
| `.rejected` | Never. The track fails and its candidates are not offered for manual review. |

Acceptance is enforced at the insert boundary: `TransferEngine` inserts only the accepted
candidate and fails the track otherwise. See [Track verification](TrackVerification.md).

## What the engine does around the policy

- **Queries.** Up to four plans per track, in order: primary text ("core title + version words +
  primary artist"), ISRC, title + artist + album, then the raw "title artists" — each only
  when the previous ones produced no automatically accepted match. The engine passes
  `limit: max(20, policy.maxCandidates)` to the catalog.
- **De-duplication.** Identical searches from different tracks share one in-flight request.
  Two searches are identical when their query text matches case-insensitively (whitespace
  collapsed) and their source tracks have the same ISRC or both have none.
- **Cache.** Results are cached per search key for one hour, up to 1 000 entries; expired
  entries are evicted first, then the least recently used.
- **Bounded concurrency.** At most `maxConcurrentSearches` catalog searches run at once
  (default 4, range 1...8). Waiters are served first in, first out.
- **Retry.** Rate limits and transient network failures are retried per
  `OpenShareRetryPolicy` (default: three retries, 0.5 s doubling up to 8 s, 20 % jitter; a
  `Retry-After` of at most 30 s is waited out as given, a longer one ends the retries).
  Cancellation is never retried.
- **Search by ISRC and album.** Besides text queries, the engine issues an ISRC query when
  the source carries one and a title + artist + album query when the source has an album.
  The OpenTune adapter searches by text only; the query object (`OpenShareCatalogQuery`)
  carries the kind so adapters that can search by ISRC or album can use it. See
  [Track verification](TrackVerification.md).

## Tuning

```swift
var policy = OpenShareMatchingPolicy.default
policy.acceptsHighConfidence = false      // same as OpenShareMatchingPolicy.strict
policy.durationToleranceMs = 2_000
policy.maxCandidates = 8

let options = OpenShareTransferOptions(matchingPolicy: policy)
```

Tightening the thresholds lowers tiers; it never invents a match the rules did not allow.
Loosening them raises nothing above what the rules allow either — the rules are the ceiling.

## The policy in Sync and Merge

Sync and Merge use the same engine and the same `OpenShareMatchingPolicy`
(`OpenShareConfiguration.options.matchingPolicy`):

- New source songs found by a sync and songs from playlist links in a merge are searched and
  classified by `OpenShareMatchingEngine` exactly like songs in a transfer. Only accepted matches
  (`exact`, and `highConfidence` when `acceptsHighConfidence` is on) are written.
- When a playlist is linked manually, existing songs are mapped to source songs with
  `OpenShareTrackVerificationEngine.verify(_:candidates:)` under the same policy.
- Duplicate detection in a merge reads the scorer's evidence rather than its score; see
  [Merge](Merge.md#identity-rules).
