# File formats

Open Share's own format is the `.openshare` document. The SDK also reads and writes common playlist
formats, detects a file's format from its content, converts between formats and reports what a
conversion cannot preserve.

Related pages: [Transfer results](TransferResults.md), [Privacy and security](PrivacyAndSecurity.md),
[Error handling](ErrorHandling.md), [Installation](Installation.md#declaring-the-openshare-type).

## The `.openshare` document

An `.openshare` file is UTF-8 JSON of the `OpenShareDocument` model: playlist metadata only.

| Constant | Value |
| --- | --- |
| `OpenShareDocument.formatName` | `OpenShare` |
| `OpenShareDocument.currentSchemaVersion` | `1` |
| `OpenShareDocument.fileExtension` | `openshare` |
| `OpenShareDocument.typeIdentifier` | `org.openshare.playlist` (conforms to `public.json`) |
| `OpenShareDocument.mimeType` | `application/vnd.openshare+json` |
| `OpenShareDocument.defaultGenerator` | `OpenShareSDK/1.0.0` |

### Example

The following is an illustrative schema example. It was produced by exporting a hand-written
`OpenShareDocument` as `.openshare`; the playlist, identifiers and names in it are invented for illustration and are not real transfer data.

```json
{
  "exportedAt" : "2025-11-29T21:30:00Z",
  "format" : "OpenShare",
  "generator" : "OpenShareSDK/1.0.0",
  "integrity" : {
    "algorithm" : "sha256",
    "digest" : "00526ef71292c9c1bb8bc7f1419be450c8ccc72f491a52b9721ee369e68d6f0c"
  },
  "playlist" : {
    "artwork" : {
      "height" : 640,
      "url" : "https://example.com/cover.jpg",
      "width" : 640
    },
    "description" : "Songs for the drive.",
    "id" : "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M",
    "source" : {
      "ownerName" : "alex",
      "playlistID" : "37i9dQZF1DXcBWIGoYBM5M",
      "provider" : "spotify",
      "url" : "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"
    },
    "title" : "Road Trip",
    "tracks" : [
      {
        "album" : {
          "releaseDate" : "1977-10-14",
          "title" : "\"Heroes\""
        },
        "artists" : [
          {
            "identifiers" : [
              {
                "provider" : "spotify",
                "value" : "0oSGxfWSnnOXhD2fKuz2Gy"
              }
            ],
            "name" : "David Bowie"
          }
        ],
        "discNumber" : 1,
        "durationMs" : 371000,
        "id" : "spotify:0:4uLU6hMCjMI75M1A2tKUQC",
        "isExplicit" : false,
        "isrc" : "USJT11700012",
        "position" : 0,
        "recordingVersion" : 16,
        "releaseDate" : "1977-10-14",
        "sourceID" : "4uLU6hMCjMI75M1A2tKUQC",
        "sourceURL" : "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC",
        "title" : "Heroes - 2017 Remaster",
        "trackNumber" : 3
      },
      {
        "artists" : [
          {
            "name" : "Unknown Band"
          }
        ],
        "id" : "spotify:1:local",
        "position" : 1,
        "title" : "Demo Tape"
      }
    ]
  },
  "schemaVersion" : 1,
  "transfer" : {
    "completedAt" : "2025-11-29T21:31:12Z",
    "destination" : "My App",
    "destinationPlaylistID" : "pl-42",
    "destinationPlaylistName" : "Road Trip",
    "outcome" : "completedWithErrors",
    "transferID" : "6F9619FF-8B86-D011-B42D-00C04FC964FF",
    "transferredTrackIDs" : [
      "spotify:0:4uLU6hMCjMI75M1A2tKUQC"
    ],
    "unmatched" : [
      {
        "message" : "Song not found in the catalog.",
        "reason" : "notFound",
        "trackID" : "spotify:1:local"
      }
    ]
  }
}
```

Keys are written sorted; dates are ISO-8601; slashes are not escaped; output is pretty-printed
unless `OpenShareEncodingOptions.prettyPrinted` is false. Optional fields without a value are
omitted, never written as placeholders.

In the tables below, "yes" in the Required column means the key must be present for the file to
be read. "Written always" means this SDK always writes the key but reads leniently, so that
hand-written and older documents load (`OpenShareTrack.init(from:)`,
`OpenSharePlaylist.init(from:)`).

### Top level (`OpenShareDocument`)

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `format` | string | yes | Always `"OpenShare"`. A missing or different value is rejected. |
| `schemaVersion` | integer | yes | The schema version; this SDK writes `1`. |
| `generator` | string | no | Name and version of the software that wrote the document. |
| `exportedAt` | date | yes | When the document was written. |
| `playlist` | object | yes | The playlist. |
| `transfer` | object | no | What happened when this playlist was transferred. |
| `integrity` | object | no | A checksum of the playlist. |

### `playlist` (`OpenSharePlaylist`)

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `id` | string | written always | Stable Open Share identifier of the playlist (not the provider's). When reading, a missing `id` gets a fresh one. |
| `title` | string | yes | The playlist's title. An empty title is a validation warning. |
| `description` | string | no | Description. |
| `source` | object | yes | Where the playlist came from. |
| `artwork` | object | no | A reference to the cover. The image itself is never stored. |
| `createdAt`, `modifiedAt` | date | no | Dates the source reported. |
| `tracks` | array | written always | Tracks in playlist order. When reading, a missing key is an empty playlist. |
| `metadata` | object | no | Application-defined JSON values. |

### `source` (`OpenShareSource`)

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `provider` | string | yes | `OpenShareProviderID`: `"spotify"`, `"appleMusic"`, `"file"` or a custom id. |
| `playlistID` | string | no | The provider's playlist identifier. |
| `url` | URL | no | The playlist's link. Must be http or https. |
| `storefront` | string | no | Apple Music storefront ("us", "gb", …) or a comparable region code. |
| `ownerName` | string | no | The owner's or curator's name. |

### `artwork` (`OpenShareArtwork`)

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `url` | URL | yes | http or https link to the image. |
| `width`, `height` | integer | no | Pixel size, when known. |

### Track (`OpenShareTrack`)

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `id` | string | written always | Unique per playlist entry within the document. Repeated entries of the same recording have different ids. When reading, a missing `id` gets a fresh one. |
| `title` | string | yes | Must not be empty. |
| `artists` | array of `{ "name", "identifiers"? }` | written always | Performing artists in the source's order; the first is the primary artist. May be empty. When reading, a missing key is an empty list. |
| `album` | object | no | `title` (required), `artists`, `releaseDate`, `upc`, `identifiers`. |
| `durationMs` | integer | no | Duration in milliseconds; must not be negative. |
| `isrc` | string | no | International Standard Recording Code, uppercase without separators. |
| `sourceID` | string | no | The source provider's identifier for the track. |
| `sourceURL` | URL | no | The track's link at the source. http or https. |
| `releaseDate` | string | no | "YYYY", "YYYY-MM" or "YYYY-MM-DD", as the source gave it. |
| `isExplicit` | boolean | no | The source's explicit flag. |
| `recordingVersion` | integer | no | Bit set of version flags the source stated explicitly (see below). |
| `discNumber`, `trackNumber` | integer | no | Position on the album. |
| `artwork` | object | no | Same shape as the playlist's artwork. |
| `position` | integer | written always | 0-based position in the playlist; equals the array index. When reading, a missing key is 0 and positions are renumbered by array order. |
| `identifiers` | array of `{ "provider", "value" }` | no | Other providers' identifiers for the same recording. |
| `metadata` | object | no | Application-defined JSON values. |

`recordingVersion` bits: live 1, remix 2, acoustic 4,
instrumental 8, remaster 16, explicit 32, clean 64, radioEdit 128, extended 256, cover 512,
karaoke 1024, spedUp 2048, slowed 4096, demo 8192.

### `transfer`

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `transferID` | string | yes | The transfer's identifier. |
| `destination` | string | yes | The destination application's name. |
| `destinationPlaylistID`, `destinationPlaylistName` | string | no | The created playlist. |
| `completedAt` | date | no | When the transfer reached a terminal state. |
| `outcome` | string | no | `completed`, `completedWithErrors`, `failed` or `cancelled`. |
| `transferredTrackIDs` | array of string | yes | Track ids that were committed to the destination playlist. |
| `unmatched` | array | yes | For each track that was not transferred: `trackID`, `reason` (a reason string) and an optional `message`. |

### `integrity`

| Key | Type | Meaning |
| --- | --- | --- |
| `algorithm` | string | Always `"sha256"` in schema version 1. |
| `digest` | string | Lowercase hex SHA-256 of the canonical playlist encoding. |

### What a document never contains

- No credentials or tokens. Encoding refuses a document whose metadata has a credential-looking
  key (`token`, `secret`, `password`, `authorization`, `apiKey`, `cookie`, anything ending in
  `token`, `secret` or `password`, …) with `OpenShareError.validationFailed`.
- No audio and no image data. Artwork is a URL reference.
- No executable content. Reading a document never opens the URLs or paths it mentions.

## Versioning and compatibility

- `schemaVersion` is an integer. This SDK writes version 1 and fully understands version 1.
- **Forward compatibility.** Readers ignore keys they do not know, and fields added in later
  schema versions are optional. A document with a newer `schemaVersion` is decoded best-effort and
  a warning is reported: "This document uses schema version N; this version of Open Share
  understands up to 1. Newer fields were ignored."
- **Backward compatibility.** Older documents are migrated step by step before decoding.

### Migrations

Older documents are migrated step by step before decoding. One migration exists:

- **Version 0 → 1** (the pre-release shape): the top-level `version` key becomes `schemaVersion`;
  each track's single `"artist": "A, B"` string becomes `"artists": [{"name": "A"}, {"name":
  "B"}]`; tracks without `id` or `position` get them; a playlist without `id` gets one.

A migrated document reports the warning "Migrated the document from schema version 0 to 1." A
version for which no migration step exists throws `OpenShareError.malformedFile`.

```swift
let decoded = try await client.readAll(fileURL)   // a migration warning, if any, is in decoded.warnings
```

Dates are accepted as ISO-8601 with or without fractional seconds. A byte-order mark or UTF-16
input is converted to UTF-8 first.

## Integrity digest

The digest is SHA-256 over a canonical JSON encoding of the
playlist (sorted keys, ISO-8601 dates, no pretty printing). The encoding uses
`JSONEncoder` defaults, including escaping `/` as `\/`; a verifier implemented from this
page alone must apply the same escaping or its digest will not match. It covers the
`playlist` object only, not the transfer record. It detects accidental corruption. It is
not a signature and proves nothing about who wrote the file.

- Writing: the digest is added unless `OpenShareEncodingOptions.includesIntegrity` is false.
- Reading: a mismatch is a warning by default ("The integrity digest doesn't match the playlist;
  the document was changed or damaged after it was written."). There is no application-facing
  way to require a valid digest on read.
- A document with no integrity record is accepted; an unknown algorithm is reported the same
  way as a mismatch.

## Validation rules

`client.validate(_:)` returns an `OpenShareValidationReport`. Its `errors` and `warnings` list
the issues, each with a `message` and a `path` such as `playlist.tracks[3].title`.

| Rule | Severity |
| --- | --- |
| `format` is not "OpenShare" | error |
| `schemaVersion` below 1 | error |
| `schemaVersion` newer than this SDK understands | warning |
| Playlist has no title | warning |
| More than `OpenShareLimits.maxTracksPerPlaylist` tracks | error |
| A URL (playlist source, playlist artwork, track source, track artwork) is not http or https, or contains a user name or password | error |
| A credential-looking key in playlist or track metadata (nested objects included) | error |
| A track has no title | error |
| A track has no id, or an id used by another track | error |
| Track positions do not match the track order | error |
| Negative duration | error |
| ISRC is not 12 letters and digits | warning |
| Negative disc or track number | warning |
| Integrity algorithm not supported, or digest does not match | error |

At most 200 issues are listed; a final warning
says how many were left out.

When a file is read (`client.readAll`), positions that do not
match the track order are renumbered with a warning instead of failing, and the remaining errors
throw.

```swift
let report = client.validate(document)
if !report.isValid {
    for issue in report.errors { print(issue.path ?? "-", issue.message) }
}
let fileReport = try client.validate(fileURL)   // parse, migrate and validate a file
```

## All formats

Each format is read and written by the SDK's built-in codecs. The formats an application can
use are the cases of `OpenShareFileFormat`; the Read and Write columns below say which
directions each one supports.

| Format | `OpenShareFileFormat` (raw value) | Extensions | MIME type | Read | Write |
| --- | --- | --- | --- | --- | --- |
| Open Share | `.openShare` (`openshare`) | `openshare` | `application/vnd.openshare+json` | Yes | Yes |
| JSON | `.json` (`json`) | `json` | `application/json` | Yes | Yes |
| CSV | `.csv` (`csv`) | `csv`, `tsv` | `text/csv` | Yes | Yes |
| Open Share XML | `.xml` (`xml`) | `xml` | `application/xml` | Yes | Yes |
| Property List (XML) | `.propertyListXML` (`plist`) | `plist` | `application/x-plist` | Yes | Yes |
| Property List (binary) | `.propertyListBinary` (`bplist`) | `bplist` | `application/x-bplist` | Yes | Yes |
| M3U | `.m3u` (`m3u`) | `m3u` | `audio/x-mpegurl` | Yes | Yes |
| M3U8 | `.m3u8` (`m3u8`) | `m3u8` | `application/vnd.apple.mpegurl` | Yes | Yes |
| PLS | `.pls` (`pls`) | `pls` | `audio/x-scpls` | Yes | Yes |
| XSPF | `.xspf` (`xspf`) | `xspf` | `application/xspf+xml` | Yes | Yes |
| Plain Text | `.plainText` (`txt`) | `txt`, `text` | `text/plain` | Yes | Yes |
| Apple Music Library XML | `.appleMusicXML` (`applemusicxml`) | `xml` | `application/xml` | Yes | No |
| Spotify Account Data | `.spotifyExport` (`spotifyexport`) | `json` | `application/json` | Yes | No |

Encoding a read-only format throws `OpenShareError.unsupportedFormat` ("… files can be read but not
written.").

### Field coverage

Each codec declares `supportedFields`, a set of `OpenShareField`. A field a document uses that the
target format does not support is reported as lost.

| `OpenShareField` | Open Share, Property List | Open Share XML | JSON | CSV | XSPF | M3U / M3U8 | PLS | Plain Text | Apple Music XML (read) | Spotify export (read) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `playlistTitle` | Yes | Yes | Yes | No | Yes | Yes | Yes | No | Yes | Yes |
| `playlistDescription` | Yes | Yes | Yes | No | Yes | No | No | No | Yes | Yes |
| `playlistSource` | Yes | Yes | Yes | No | No | No | No | No | Yes | Yes |
| `playlistArtwork` | Yes | Yes | No | No | Yes | No | No | No | No | No |
| `playlistDates` | Yes | Yes | No | No | No | No | No | No | No | Yes |
| `playlistMetadata` | Yes | No | No | No | No | No | No | No | No | No |
| `trackTitle` | Yes | Yes | Yes | Yes | Yes | Yes | Yes | Yes | Yes | Yes |
| `trackArtists` | Yes | Yes | Yes | Yes | Yes | Yes | Yes | Yes | Yes | Yes |
| `trackAlbum` | Yes | Yes | Yes | Yes | Yes | Yes | No | No | Yes | Yes |
| `trackDuration` | Yes | Yes | Yes | Yes | Yes | Yes | Yes | No | Yes | No |
| `trackISRC` | Yes | Yes | Yes | Yes | Yes | No | No | No | No | No |
| `trackSourceID` | Yes | Yes | Yes | Yes | No | No | No | No | Yes | Yes |
| `trackSourceURL` | Yes | Yes | Yes | Yes | Yes | Yes | Yes | No | No | Yes |
| `trackReleaseDate` | Yes | Yes | Yes | Yes | No | No | No | No | Yes | No |
| `trackExplicit` | Yes | Yes | Yes | Yes | No | No | No | No | Yes | No |
| `trackRecordingVersion` | Yes | Yes | No | No | No | No | No | No | No | No |
| `trackDiscNumber` | Yes | Yes | Yes | Yes | No | No | No | No | Yes | No |
| `trackNumber` | Yes | Yes | Yes | Yes | Yes | No | No | No | Yes | No |
| `trackArtwork` | Yes | Yes | No | No | Yes | No | No | No | No | No |
| `trackIdentifiers` | Yes | Yes | No | No | No | No | No | No | Yes | No |
| `trackMetadata` | Yes | No | No | No | No | No | No | No | No | No |
| `transferRecord` | Yes | No | No | No | No | No | No | No | No | No |

A "Yes" can still be partial; the loss report's `notes` say so. Examples from the codecs: JSON
writes only the source's provider name; Open Share XML keeps artist names and the album's title,
date and UPC but not artist or album identifiers; XSPF keeps artwork links without pixel sizes;
M3U and PLS store durations in whole seconds and several artists as one credit; XML property lists
store dates to the second.

### Detection

When a file is read (`client.readAll`), its format is detected from content and file name:
every readable format is scored from 0 to 100 based on the content and the file name, and the
best wins; the detected format is `decoded.format`. On equal scores, a format whose extensions
include the file's extension wins. Content signatures beat extensions: an Open Share document
saved as `.json` is read as Open Share (it declares `"format": "OpenShare"`), and an Apple
Music library saved as `.xml` is read as an Apple Music library. A file no format recognises
is refused with `OpenShareError.unsupportedFormat`.

Text files are decoded with encoding detection: byte-order marks (UTF-8, UTF-32, UTF-16), UTF-16
without a mark, valid UTF-8, then Windows-1252 and ISO Latin-1. Line endings are normalized.

### Format notes

**JSON**. A simple, tool-friendly shape:

```json
{
  "description" : "Songs for the drive.",
  "name" : "Road Trip",
  "source" : "spotify",
  "tracks" : [
    {
      "album" : "\"Heroes\"",
      "artists" : [ "David Bowie" ],
      "discNumber" : 1,
      "durationMs" : 371000,
      "explicit" : false,
      "id" : "4uLU6hMCjMI75M1A2tKUQC",
      "isrc" : "USJT11700012",
      "releaseDate" : "1977-10-14",
      "title" : "Heroes - 2017 Remaster",
      "trackNumber" : 3,
      "url" : "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC"
    }
  ]
}
```

`id` is the source provider's track identifier and `url` the track's source URL. Reading is
tolerant: that shape, a bare array of track objects or of "Artist - Title" strings,
`{"playlists": […]}` or an array of playlist objects, common key variants (`name` / `title` /
`trackName` / `track_name`; `artist` / `artists` / `artistName` / `artist_name`; `album` /
`albumName`; `duration` / `duration_ms` / `durationMs`; `isrc`), and Spotify Web API–style nesting
(`{"track": {…}}`, `album: {name}`, `external_ids: {isrc}`).

**CSV / TSV**. RFC 4180: quoted fields, doubled quotes, line breaks inside
quoted cells, CRLF or LF records, an optional UTF-8 byte-order mark.

- Written header:
  `Position,Title,Artists,Album,Duration (ms),ISRC,Explicit,Release Date,Disc,Track,Source ID,Source URL`.
  `Position` is 1-based. Several artists are joined with "; ".
- The delimiter is `OpenShareEncodingOptions.csvDelimiter` when writing (default comma). When
  reading it is detected (comma, semicolon, tab or pipe).
- Reading recognises a header row by many common column names, including Exportify's and
  TuneMyMusic's, and splits rows into several playlists when there is a `Playlist` column. Rows
  without a title are skipped with a warning.
- **Formula-injection guard.** Cells that a spreadsheet would run as a formula (starting with `=`,
  `+`, `-`, `@`, tab or CR, optionally after apostrophes) are written with one apostrophe in
  front. Reading removes exactly that apostrophe, so Open Share's own files round-trip. A foreign
  file whose cell really starts with `'=` loses that apostrophe.
- CSV has no place for the playlist's title; it is kept in the file name only.
- Line breaks inside a cell are read back as "\n", and surrounding whitespace of a cell is not
  kept.

**Open Share XML**. Open Share's own vocabulary: an `<openshare>` root with
`schemaVersion`, `generator` and `exportedAt` attributes, `<playlist>` elements, and `<track>`
elements inside `<tracks>`. A file may hold several `<playlist>` elements. It carries everything
except free-form metadata, the transfer record, and identifiers of artists and albums.

**XML entity safety** (Open Share XML and XSPF). Reading uses `XMLParser` with external entity
resolution off, and refuses any document that declares entities (`<!ENTITY`), so neither external
entities (XXE) nor expanding ones ("billion laughs") are processed. Text is written escaped
(`& < > " '`), and characters XML 1.0 cannot represent are dropped.

**Property lists**. The whole `OpenShareDocument` as an XML or
binary property list. Lossless, except that XML property lists store dates to the second.

**M3U / M3U8**. Extended M3U: `#EXTM3U`, `#PLAYLIST:`,
`#EXTINF:<seconds>,<Artist> - <Title>`, `#EXTART:` and `#EXTALB:`. Both variants are written as
UTF-8.

- **Tracks without a real media URL are omitted.** A media playlist must only reference real
  media, so an entry's location is the track's `sourceURL` and nothing else. Tracks without an
  http(s) source URL are left out and counted in `omittedTrackCount`, with the note "M3U entries
  need a media location. N tracks have no source URL and were left out; no URL is made up." No
  playable URL is ever fabricated.
- Reading never opens a location. http(s) locations become `sourceURL`; local paths and other
  schemes are not kept as URLs (a file name supplies the title only when there is no `#EXTINF`).
  A second `#PLAYLIST:` starts another playlist.

Output for the example document above (the second track has no source URL and is omitted):

```text
#EXTM3U
#PLAYLIST:Road Trip
#EXTINF:371,David Bowie - Heroes - 2017 Remaster
#EXTALB:"Heroes"
https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC
```

**PLS**. An INI file with a `[playlist]` section of `FileN=`, `TitleN=` and
`LengthN=` keys (seconds, -1 for unknown). The playlist's name is written as `X-PlaylistName=`.
As with M3U, every entry needs a location, which is the track's `sourceURL` and nothing else:
tracks without one are omitted and counted. Reading keeps only http(s) locations.

**XSPF**. `<playlist version="1" xmlns="http://xspf.org/ns/0/">` with
`<title>`, `<annotation>`, `<image>` and a `<trackList>`. `<location>` is optional in XSPF, so
every track is written; the location is present only for tracks with a `sourceURL`. ISRCs are
written as `<identifier>isrc:…</identifier>`; durations are in milliseconds.

**Plain text**. One track per line. Written as
"Artist, Artist - Title", or just "Title" when no artist is known. Reading understands
"Artist - Title" (also with en and em dashes), "Title by Artist", tab-separated columns, numbered
lines, bullets and a trailing clock time, and skips blank lines and `#` / `//` comments. When the
order of a line cannot be told, "Artist - Title" is assumed and the number of such lines is
reported as a warning.

**Apple Music / iTunes library XML** (read-only). The Music app's
"Export Playlist… (XML)" and library exports: a property list with a "Tracks" dictionary and a
"Playlists" array. Built-in library lists and folders are skipped, as are podcast, video and
audiobook entries. A track's "Location" is never opened.

**Spotify account data** (read-only). The JSON files inside
Spotify's "Download your data" export: `Playlist1.json`, `Playlist2.json`, … and
`YourLibrary.json`. Saved tracks become a playlist titled "Liked Songs". Podcast episodes, audiobooks and local files are
skipped and counted in a warning; saved albums list no songs and are skipped with a warning;
streaming-history files are refused. The export arrives as a zip; extract it first, because the
codec reads the JSON files only.

## Export formats

Open Share Export offers five of these formats (`OpenShareExportFormat`): `.openShare`,
`.propertyListXML`, `.xml`, `.json` and `.csv`. The other writable formats (binary property list,
M3U, M3U8, PLS, XSPF, plain text) remain available through `OpenShareClient.export` and
`convert`. Which fields each export format keeps, and how the loss preview is produced, is
described in [Export](Export.md).

All five export formats keep song order and repeated songs. The `.openshare` and property list
formats round-trip a playlist without any loss; this is asserted by `ExportTests`.

## Conversion APIs

All file operations go through `OpenShareClient`. The serialization, file IO and converter
types behind it are internal to the SDK.

### Reading and writing

```swift
let client = OpenShareClient()

// Detect and decode. A file can hold several playlists.
let decoded = try await client.readAll(fileURL)
print(decoded.format, decoded.documents.count, decoded.warnings)

// Encode one document.
let encoded = try await client.export(decoded.documents[0], format: .xspf)
print(encoded.suggestedFilename)

// Or write it straight into a folder.
let url = try await client.export(decoded.documents[0], format: .xspf, toDirectory: folder)
```

Reading enforces the limits (file size, tracks per playlist, playlists per file) and throws
`OpenShareError` (`unsupportedFormat`, `malformedFile`, `fileTooLarge`,
`validationFailed`). Nothing a file refers to is ever opened. Exporting throws
`unsupportedFormat` for unknown or read-only formats and `validationFailed` when the document
holds credentials.

Writing into a directory creates it if needed and writes atomically under a safe, unique file
name (no path separators, control characters, leading dots or reserved names; length-capped;
"Playlist" as the fallback) with the format's extension. It never replaces an existing file
(" 2", " 3", … is appended) and guarantees that the result is inside the directory.

### Converting files

```swift
// A batch of files; one failing file does not stop the rest.
let results = await client.convert([fileURL], to: .openShare, directory: folder)
for result in results {
    print(result.source.lastPathComponent, result.outputs.count, result.error?.userMessage ?? "ok")
}
```

Each `OpenShareConversionResult` has the `source`, the `outputs` written (one per playlist in the
input), the `warnings` from reading, and an `error` when the file was not (fully) converted.
Files not yet converted when the task is cancelled are returned with `error == .cancelled`.

### Previewing, reading and generating

```swift
let document = try await client.read(fileURL)            // first playlist of any readable file
let all = try await client.readAll(fileURL)              // every playlist, format and warnings

let preview = client.conversionPreview(for: document, format: .m3u)
if preview.omittedTrackCount > 0 || !preview.notes.isEmpty {
    print(preview.omittedTrackCount, preview.notes)
}
```

`generateDocument(from:)` and `generateFile(from:format:directory:)` resolve a playlist link,
retrieve the playlist (the provider must already be authorized) and return it as a validated
document or write it as a file.

## Metadata-loss reports

`OpenShareMetadataLossReport` says what a format cannot carry for a particular document.
What an application can read from it:

| Field | Meaning |
| --- | --- |
| `format` | The target format. |
| `omittedTrackCount` | Tracks left out entirely (M3U and PLS entries without a source URL). |
| `notes` | Plain-language notes about partial loss. |

The report also tracks which fields the document actually uses that the format cannot
represent — a field the document does not use is never counted — but that per-field list is
not exposed to applications; the field-coverage table above says, per format, which fields it
can carry. Every `OpenShareEncodedFile` carries its `lossReport`.

`client.conversionPreview(for:format:)` computes the same report without encoding. For a format
that cannot be written, the preview's `notes` say "This format can't be written."

For the example document above, converting to M3U cannot carry eleven of the fields the
document uses (`playlistDescription`, `playlistSource`, `playlistArtwork`, `trackISRC`,
`trackSourceID`, `trackReleaseDate`, `trackExplicit`, `trackRecordingVersion`,
`trackDiscNumber`, `trackNumber`, `transferRecord`) and omits one track; the preview reports
the omitted track in `omittedTrackCount` and the reason in `notes`.

## Custom formats

There is no public way to add a custom format: the SDK's built-in formats are the complete
set, and the codec registry is internal. A format the SDK does not read has to be converted
outside the SDK first — into CSV or JSON, which the SDK reads — and then handed to
`client.readAll`.
