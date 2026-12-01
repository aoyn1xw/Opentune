# Track verification

How the SDK checks that a catalog track is really the same recording as a source track
before it is inserted, what evidence it keeps, and what it cannot yet prove. There is no
separate verification engine type: the role is split across the matching engine (searches and
classifies), the scorer (scores and tiers candidates) and `OpenShareTrackNormalizer`
(normalizes titles and artists and reads version tags). The engine itself is internal to the
SDK; what an application sees is the evidence carried by each match candidate.

Related pages: [Matching policy](MatchingPolicy.md),
[Catalog search and matching](CatalogSearch.md), [Transfer lifecycle](TransferLifecycle.md),
[Transfer results](TransferResults.md).

## What "verified" means here

A source track is verified when the matcher classifies it `.exact` or `.highConfidence` and
the policy accepts that classification. Nothing else is inserted automatically. The check
happens per track, before insertion, and the decision is enforced at the insert boundary:
the transfer engine inserts only the accepted candidate from `OpenShareMatchResult.accepted`;
any other outcome fails the track with a reason derived from its classification, and the
candidates are kept for manual review.

| Classification | Inserted? | Failure reason |
| --- | --- | --- |
| `.exact` | Yes | — |
| `.highConfidence` | Yes, when `matchingPolicy.acceptsHighConfidence` is true (the default) | `ambiguousMatch` ("A likely match was found and needs your confirmation.") when the policy does not accept it |
| `.ambiguous` | No | `ambiguousMatch` |
| `.unmatched` | No | `notFound` |
| `.unavailable` | No | `unavailable` |
| `.unsupported` | No | `unsupportedTrack` |

The full rule set — tiers, thresholds, durations, ambiguity — is in
[Matching policy](MatchingPolicy.md). This page covers what the rules are checking and
where they are weak.

## Normalization

Text from different services is folded before it is compared
(`OpenShareTrackNormalizer`):

- Compatibility decomposition (full-width characters become ASCII), diacritics stripped
  ("Beyoncé" → "beyonce"), case folded, curly quotes and dashes unified.
- "&" and a free-standing "+" read as "and"; apostrophes and periods dropped ("Don't" →
  "dont", "R.E.M." → "rem"); "$" and "!" inside words read as letters ("Ke$ha" → "kesha",
  "P!nk" → "pink"); other punctuation becomes a space; whitespace collapsed.
- Featured artists are pulled out of the title ("(feat. X)", "[ft. X & Y]", "featuring X",
  "(with X)", pipe segments, dash segments, inline "Song feat. X") and compared as artist
  keys, not as title words.
- Recording-version tags are read out of the title instead of being stripped: bracketed
  segments, dash-separated segments, pipe segments and bare trailing tags ("Song Remix",
  "Song Sped Up", "Song Slowed + Reverb").
- Upload noise is dropped ("(Official Video)", "(Lyric Video)", "| Topic", "From
  \"Frozen\"").
- Unknown parentheticals stay part of the title: "(Taylor's Version)" or "(I Can't Get No)
  Satisfaction" name a different recording or the title itself.

Artist credits are split on ",", ";", "&", "×", " / " and the words "x", "and", "feat.",
"ft.", "featuring", "with" and "vs.", and compared both split and unsplit, with and without
a leading "the " ("The Weeknd" ↔ "Weeknd").

## Recording versions

`OpenShareRecordingVersion` is an option set of 14 flags: `live`, `remix`, `acoustic`,
`instrumental`, `remaster`, `explicit`, `clean`, `radioEdit`, `extended`, `cover`,
`karaoke`, `spedUp`, `slowed`, `demo`. The matcher reads them from a track's title and
combines them with the flags a source stated explicitly in
`OpenShareTrack.recordingVersion`.

Eleven of them are hard version tags — a difference means a different recording and is
never accepted automatically: `live`, `remix`, `acoustic`, `instrumental`, `cover`,
`karaoke`, `spedUp`, `slowed`, `extended`, `radioEdit`, `demo`.

The other three are handled separately:

- **`remaster`.** A remaster difference with agreeing duration is at most high confidence;
  it never reaches exact.
- **`explicit` / `clean`.** A clean candidate for an explicit source is never accepted
  automatically. An explicit candidate for a clean source blocks exact (it can still reach
  high confidence). When both sides agree on explicit, that agreement is a small positive
  signal in the composite score.

## ISRC

The source ISRC is normalized to 12 uppercase alphanumerics (hyphens and spaces dropped).
Same ISRC on both sides means exact — unless the candidate is an unofficial upload, which
reaches high confidence instead. A candidate whose ISRC differs from the source's never
reaches exact.

ISRCs are used for scoring and for de-duplicating searches, not for searching: the engine
issues text queries only, and the OpenTune adapter searches by text only. An adapter whose
catalog can search by ISRC can read `query.track.isrc`, but no built-in path does.

## Duration

A duration is only ever used when both sides supply one. A missing duration on either side
scores neutral (0.6) — it neither proves nor disproves the match — and the exact tier is
blocked without a known duration inside the strong tolerance. Durations are never invented:
a source that does not supply one stays unknown, and a candidate without one is scored the
same way.

## Evidence kept per track

Each candidate carries human-readable `reasons` — for example "Same ISRC", "Title and
artist match", "Duration within 2 s", "Live version differs", "Unofficial upload" — and the
transfer item keeps its `classification` and its candidate list. The review sheet shows the
reasons for tracks that failed.

What is **not** kept is structured verification evidence: there is no per-field record of
which signals agreed (title, artist, ISRC, duration, version) and no "duration unverified"
marker when a match was accepted without a duration. The reasons are free text, and the
classification vocabulary has no Rejected case — a candidate that is positively the wrong
recording is simply not accepted, not recorded as rejected. See the known gaps below.

## What the matcher does not use

- **Disc number, track number and release date** are parsed into `OpenShareTrack` and
  carried through the document, but the scorer does not read them.
- **Album** is a supporting signal only: an album match adds 0.02 to the composite score
  and is required for a fuzzy title to reach high confidence. It never decides a match on
  its own.
- **The source provider's own track id** (`sourceID`) is not a matching signal; it is
  carried for provenance.

## Repeated tracks and empty results

Repeated entries of the same recording in a source playlist are matched independently and
kept as separate tracks — each occurrence is inserted on its own. A catalog search that
returns nothing suitable classifies the track `.unmatched`; no playlist is created from
guesses, and the track fails with reason `notFound`.

## Former gaps, now fixed

The audit found four gaps in the verification engine; all four are fixed in the code this
document describes:

1. **Same ISRC no longer auto-accepts alone.** A same-ISRC candidate is exact only with
   title and primary-artist agreement, no hard version or explicit conflict, and a
   non-contradicting duration. An unofficial upload with the same ISRC never reaches
   exact, and a same-ISRC candidate that disagrees on title or artist is rejected.
2. **A missing duration can no longer reach high confidence on its own.** Without a
   known duration the tier caps below auto-accept unless album or ISRC corroboration
   exists, and the evidence records `durationVerified == false` with the reason
   "Duration could not be verified".
3. **Structured verification evidence and a Rejected classification exist.**
   `OpenShareVerificationEvidence` records per-signal outcomes, and
   `.rejected` classifies tracks whose candidates were positively rejected (never
   offered for manual review).
4. **An explicit-version policy knob exists.** `OpenShareMatchingPolicy.explicitCompatibility`
   (default `.review`) decides how a clean source matched to an explicit candidate is
   treated: review, accept at high confidence at most, or reject.

## Comparing two songs with each other

`OpenShareTrackIdentity.compare(_:_:policy:)` applies the verification rules to two
`OpenShareTrack` values instead of a source song and a catalog candidate. Merge uses it to find
duplicates, and its result is one of four relations:

| Relation | Evidence required |
| --- | --- |
| `sameRecording` | Title match, primary artist match, version match, and an ISRC match or a duration match without a conflicting ISRC. |
| `versionVariant` | Title and artist match, version mismatch (any hard version tag, or clean versus explicit). |
| `unverified` | Title and artist match, no version conflict, recording not confirmed. |
| `different` | Title or artist differ, the candidate was rejected, or the durations are too far apart. |

Live, remix, instrumental, acoustic and clean or explicit versions are therefore never treated as
the same recording as the original, even when both carry the same ISRC. Disc number, track number
and release year are ignored here, because the same recording often appears on several releases.

## Stable identity for sync

`OpenShareTrackIdentity.syncKey(for:provider:)` gives each source song a key that survives
re-reading the playlist: the provider's track id, else the ISRC, else normalized title, primary
artist, version tags and duration in seconds. See [Sync](Sync.md#stable-track-identity).
