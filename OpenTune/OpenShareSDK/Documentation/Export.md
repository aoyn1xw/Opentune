# Open Share Export

Open Share Export writes playlists from the host library into portable files. It exports metadata
only: titles, artists, albums, durations, identifiers, playlist names, artwork references (URLs)
and source metadata. Audio files, download paths and credentials are never written.

Related pages: [File formats](FileFormats.md), [Destination adapters](DestinationAdapters.md#playlist-library-capability),
[Official UI](OfficialUI.md#openshareexportview).

## Formats

The export interface offers five families (`OpenShareExportFormat`):

| Family | `OpenShareFileFormat` | Extension | Keeps |
| --- | --- | --- | --- |
| Open Share | `.openShare` | `openshare` | Every field. Versioned (`schemaVersion`), with a SHA-256 integrity digest. |
| Property List | `.propertyListXML` | `plist` | Every field (the same document as an XML property list). |
| XML | `.xml` | `xml` | Everything except free-form `metadata` dictionaries and the transfer record. |
| JSON | `.json` | `json` | Playlist name, description, source provider; per song: title, artists, album, duration, ISRC, source id, source link, release date, explicit flag, disc and track number. No artwork references or catalog identifiers. |
| CSV | `.csv` | `csv` | One row per song: title, artists, album, duration, ISRC, explicit flag, release date, disc and track number, source id, source link. No playlist-level fields, artwork references or catalog identifiers. |

What a format cannot carry is not hidden: `OpenShareClient.exportPreview(for:format:)` and
`OpenShareExporter.lossReport(for:format:)` return an `OpenShareMetadataLossReport` whose
`lostFieldNames` lists exactly the fields present in the selected playlists that the format drops.
The export screen shows that list before anything is saved.

All five formats preserve song order and intentional duplicates; this is covered by round-trip
tests (`ExportTests`).

None of the formats holds several playlists in one file when written, so exporting several
playlists produces one file per playlist. File names are made unique (`Road Trip.csv`,
`Road Trip (2).csv`).

## Where playlists come from

The SDK does not know the host's library. Local playlists are read through the optional
`OpenSharePlaylistLibrary` capability of the destination adapter (`libraryPlaylists()` and
`libraryPlaylist(id:)`). A destination that does not adopt it still compiles and works for
transfers; the export screen then explains that the app does not share its playlists.

## API

```swift
let client = configuration.client
let destination = configuration.destination

let playlists = try await client.libraryPlaylists(in: destination)
let bundle = try await client.exportPlaylists(ids: playlists.map(\.id), from: destination, format: .openShare)
for file in bundle.files {
    try file.data.write(to: folder.appendingPathComponent(file.suggestedFilename))
}
for failure in bundle.failures {
    print(failure.playlistName, failure.message)
}
```

- `OpenShareExporter.export(_:format:options:)` encodes `[OpenSharePlaylist]` into an
  `OpenShareExportBundle` (`files` plus per-playlist `failures`). A playlist that cannot be encoded,
  for example because a field looks like a credential, is reported and does not stop the others.
- `OpenShareExporter.writeTemporaryFiles(_:storage:)` writes the files under
  `OpenShareStorage.exportDirectory` (inside `Temporary/`) for `ShareLink`. Each preparation gets its own folder so concurrent exports cannot invalidate each other. The screen removes its previous files when it replaces a preparation or closes.

## Interface

`OpenShareExportView(configuration:)` (or `init(configuration:preselectedPlaylistIDs:)`) is the
whole flow: multi-selection of playlists with search, a format picker limited to the five
families, the metadata-loss preview, the system file exporter (`fileExporter`) and a `ShareLink`.
It declares no `NavigationStack`, so it can be pushed; `OpenShareExportSheet` wraps it for modal
presentation.
