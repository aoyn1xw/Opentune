# Track verification

How the SDK checks that a catalog track is really the same recording as a source track
before it is inserted, what evidence it keeps, and what it cannot yet prove. There is no
type named `OpenShareTrackVerificationEngine`: the role is split across
`OpenShareMatchingEngine` (searches and classifies),
`OpenShareMatchScorer` (scores and tiers candidates) and
`OpenShareTrackNormalizer` (normalizes titles and artists and reads version tags), all
under `Sources/OpenShareCore/Matching/`.

Related pages: [Matching policy](MatchingPolicy.md),
[Catalog search and matching](CatalogSearch.md), [Transfer lifecycle](TransferLifecycle.md),
[Transfer results](TransferResults.md).

## What "verified" means here

A source track is verified when the matcher classifies it `.exact` or `.highConfidence` and
the policy accepts that classification. Nothing else is inserted automatically. The check
happens per track, before insertion, and the decision is enforced at the insert boundary:
`TransferEngine` inserts only the accepted candidate from `OpenShareMatchResult.accepted`;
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

## Known gaps

These are gaps in the verification engine found by the audit, under remediation. This
document describes the behavior the code implements today; it will be updated when the
code changes land.

1. **Same ISRC auto-accepts with zero corroboration.** A candidate with the same ISRC is
   accepted as exact (or high confidence when unofficial) on the identifier alone, with
   the composite quality forced to 1. Nothing else about the candidate is checked.
2. **A missing duration can still reach high confidence.** Title, artist and version
   agreement alone reach `.high` when the source duration is unknown, and nothing records
   that the duration was unverified.
3. **No structured verification evidence and no Rejected classification.** The only
   evidence is free-text reasons, and the classification set
   (`.exact`, `.highConfidence`, `.ambiguous`, `.unmatched`, `.unavailable`,
   `.unsupported`) has no case for a candidate that was positively rejected.
4. **No explicit-version policy knob.** A clean source matched to an explicit candidate
   is accepted at high confidence under the default policy, with no setting to forbid it.
