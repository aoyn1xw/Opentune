# Getting Started with OpenShare

Add playlist transfers to an application: write a destination adapter, build a configuration and present the official interface.

## Overview

An integration has three parts:

1. A type that conforms to ``OpenShareDestination`` and connects OpenShare to your catalog search
   and your library.
2. An ``OpenShareConfiguration`` that names the adapter, the source providers your application is
   authorized to use, and callbacks for the result.
3. A place in your interface that presents ``OpenShareTransferView``.

OpenShare does everything between the pasted link and the finished playlist. Your application
does not build transfer screens of its own.

### Add the Package

Add the `OpenShareSDK` package to your project and link the `OpenShare` product. Link
`OpenShareApple` as well to offer Apple Music as a source. The package supports iOS 16 and
macOS 13 and later.

```swift
.package(path: "../OpenShareSDK")
// …
.product(name: "OpenShare", package: "OpenShareSDK"),
.product(name: "OpenShareApple", package: "OpenShareSDK"),
```

### Write a Destination Adapter

The adapter performs catalog searches and playlist operations when OpenShare asks for them.

```swift
import OpenShare

struct MyDestination: OpenShareDestination {
    let identity = OpenShareDestinationIdentity(id: "com.example.myapp", displayName: "My App")
    let capabilities: OpenShareDestinationCapabilities = [.duplicateTracks, .rollback]
    let library: MyLibrary

    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack] {
        await library.search(query.text, limit: query.limit).map { song in
            OpenShareCatalogTrack(id: song.id, title: song.title, artists: [song.artist], durationMs: song.durationMs)
        }
    }

    func playlists() async throws -> [OpenShareDestinationPlaylist] {
        await library.allPlaylists().map { OpenShareDestinationPlaylist(id: $0.id, name: $0.name) }
    }

    func createPlaylist(_ request: OpenSharePlaylistCreationRequest) async throws -> OpenShareDestinationPlaylist {
        let created = await library.createPlaylist(named: request.name)
        return OpenShareDestinationPlaylist(id: created.id, name: created.name)
    }

    func insert(_ tracks: [OpenShareCatalogTrack], at index: Int, intoPlaylist playlistID: String) async throws {
        try await library.insert(tracks.map(\.id), at: index, intoPlaylist: playlistID)
    }

    func trackIDs(inPlaylist playlistID: String) async throws -> [String] {
        try await library.songIDs(inPlaylist: playlistID)
    }

    func deletePlaylist(id: String) async throws {
        await library.deletePlaylist(id)
    }
}
```

`MyLibrary` stands for your own library type; the package's `Documentation/QuickStart.md` defines
a complete in-memory example. See <doc:DestinationAdapters> for the full contract.

### Build the Configuration

Pass the providers your application is authorized to use. Spotify needs your own Spotify client
id and redirect URI; Apple Music needs `NSAppleMusicUsageDescription` and the MusicKit App Service
for your bundle identifier.

```swift
import OpenShare
import OpenShareApple

var providers: [any OpenShareProvider] = [AppleMusicProvider()]
let spotify = OpenShareSpotifyConfiguration(
    clientID: "<your client id>",
    redirectURI: URL(string: "myapp://spotify-auth")!
)
if spotify.isValid {
    providers.append(SpotifyProvider(configuration: spotify))
}

let configuration = OpenShareConfiguration(
    destination: MyDestination(library: .shared),
    providers: providers,
    onCompletion: { result in
        // Called once per transfer, on the main actor. Refresh your library here.
        print(result.outcome, result.transferredTracks.count, result.failedTracks.count)
    },
    onOpenPlaylist: { playlistID in
        // The interface has been dismissed; show the playlist.
    }
)
```

``OpenShareConfiguration/options`` holds the ``OpenShareTransferOptions`` (matching policy, name
conflict policy, description and artwork, document retention, search concurrency).
``OpenShareConfiguration/capabilities`` switches optional actions of the interface off.

### Present the Official Interface

```swift
.sheet(isPresented: $showsOpenShare) {
    OpenShareTransferView(configuration: configuration)
}
```

Use ``OpenShareTransferSource`` to start with a link, a playlist file or an existing transfer:

```swift
OpenShareTransferView(configuration: configuration, source: .link(sharedLink))
OpenShareTransferView(configuration: configuration, source: .file(fileURL))
OpenShareTransferView(configuration: configuration, source: .transfer(id: transferID))
```

``OpenShareHistoryView`` lists finished and interrupted transfers. Push it from a settings screen
or present it inside a `NavigationStack`.

### Receive the Result

``OpenShareConfiguration/onCompletion`` receives an ``OpenShareTransferResult`` when a transfer
first reaches a terminal state. ``OpenShareConfiguration/onResultUpdated`` receives a new result
each time a retry or a manual match changes it; ``OpenShareTransferResult/revision`` increases
with each update.

```swift
onCompletion: { result in
    switch result.outcome {
    case .completed, .completedWithErrors:
        print("Created \(result.destinationPlaylistName ?? "playlist")")
    case .failed:
        print(result.failureMessage ?? "No playlist was created.")
    case .cancelled:
        print("Cancelled")
    }
}
```

### Use the Client for History and Files

``OpenShareConfiguration/client`` is the ``OpenShareClient`` behind the interface. Use it to list
history, resume or delete transfers, and read or convert playlist files.

```swift
let client = configuration.client
let interrupted = await client.resumableTransfers()
let finished = await client.history()
let document = try await client.read(fileURL)
let csv = try await client.export(document, format: .csv)
```

The client's headless transfer methods (``OpenShareClient/transfer(from:to:options:playlistName:authorization:)``
and related) exist for command-line tools, automation, tests and platforms without SwiftUI.
Applications with a user interface present ``OpenShareTransferView``.
