# Quick start

This page is a complete, minimal integration: a destination adapter for an imaginary in-memory
music library, the SDK configuration, and a button that presents the official transfer interface.
Every type the sample uses is defined on this page.

Prerequisites: the package is added to your target ([Installation](Installation.md)).

## 1. Import the SDK

```swift
import OpenShare        // everything an application needs, including the SwiftUI interface
import OpenShareApple   // optional: Apple Music as a source
import SwiftUI
```

## 2. A destination adapter

The adapter implements `OpenShareDestination`. The protocol refines
`OpenShareCatalogSearchProvider`, so it has one search method and the playlist methods. The SDK
calls these methods; the adapter never drives a transfer itself.

The imaginary application has a small catalog and stores playlists in memory:

```swift
struct MySong: Codable, Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    let durationMs: Int64
}

struct MyPlaylist: Sendable {
    let id: String
    var name: String
    var songIDs: [String]
}

actor MyLibrary {
    static let shared = MyLibrary()

    private let catalog: [MySong] = [
        MySong(id: "s1", title: "Blue Monday", artist: "New Order", durationMs: 449_000),
        MySong(id: "s2", title: "Heroes", artist: "David Bowie", durationMs: 371_000),
        MySong(id: "s3", title: "Dreams", artist: "Fleetwood Mac", durationMs: 257_000),
    ]
    private var playlists: [MyPlaylist] = []

    /// Songs whose title appears in the query text. A real application calls its search service here.
    func search(_ text: String, limit: Int) -> [MySong] {
        let query = text.lowercased()
        return Array(catalog.filter { query.contains($0.title.lowercased()) }.prefix(limit))
    }

    func allPlaylists() -> [MyPlaylist] { playlists }

    func createPlaylist(named name: String) -> MyPlaylist {
        let playlist = MyPlaylist(id: UUID().uuidString, name: name, songIDs: [])
        playlists.append(playlist)
        return playlist
    }

    /// Inserts all of `songIDs` at `index`, or throws and inserts none.
    func insert(_ songIDs: [String], at index: Int, intoPlaylist playlistID: String) throws {
        guard let position = playlists.firstIndex(where: { $0.id == playlistID }) else {
            throw OpenShareError.destination("The playlist no longer exists.")
        }
        guard index >= 0, index <= playlists[position].songIDs.count else {
            throw OpenShareError.destination("The playlist changed during the transfer.")
        }
        playlists[position].songIDs.insert(contentsOf: songIDs, at: index)
    }

    func songIDs(inPlaylist playlistID: String) throws -> [String] {
        guard let playlist = playlists.first(where: { $0.id == playlistID }) else {
            throw OpenShareError.destination("The playlist no longer exists.")
        }
        return playlist.songIDs
    }

    func deletePlaylist(_ playlistID: String) {
        playlists.removeAll { $0.id == playlistID }
    }
}
```

The adapter maps between that library and the SDK's types:

```swift
struct MyDestination: OpenShareDestination {
    let identity = OpenShareDestinationIdentity(id: "com.example.myapp", displayName: "My App")

    /// This library keeps repeated songs and can delete a playlist; it stores no covers or descriptions.
    let capabilities: OpenShareDestinationCapabilities = [.duplicateTracks, .rollback]

    let library: MyLibrary

    // Catalog search

    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack] {
        await library.search(query.text, limit: query.limit).map { song in
            OpenShareCatalogTrack(
                id: song.id,
                title: song.title,
                artists: [song.artist],
                durationMs: song.durationMs
            )
        }
    }

    // Playlists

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

    func commit(playlistID: String) async throws {
        // Nothing to do: every change above is already applied.
    }
}
```

`capabilities`, `deletePlaylist(id:)` and `commit(playlistID:)` have default implementations in a
protocol extension (capabilities `[.duplicateTracks]`, a `deletePlaylist` that throws, an empty
`commit`). They are written out here so that every member of the protocol is visible. Declare
`.rollback` only when `deletePlaylist(id:)` really deletes.

## 3. The configuration

`OpenShareConfiguration` carries the adapter, the providers and the callbacks. The callbacks run on
the main actor.

```swift
@MainActor
final class TransferModel: ObservableObject {
    @Published var showsOpenShare = false
    @Published var lastResult: OpenShareTransferResult?
    @Published var openedPlaylistID: String?

    private(set) lazy var configuration = OpenShareConfiguration(
        destination: MyDestination(library: .shared),
        providers: TransferModel.providers,
        onCompletion: { [weak self] result in
            // Called exactly once per transfer. Refresh your library views here.
            self?.lastResult = result
        },
        onResultUpdated: { [weak self] result in
            // Called when a retry or a manual match changes a delivered result.
            self?.lastResult = result
        },
        onOpenPlaylist: { [weak self] playlistID in
            // The SDK has already dismissed its interface.
            self?.openedPlaylistID = playlistID
        }
    )

    static var providers: [any OpenShareProvider] {
        [SpotifyEmbedProvider(), AppleMusicPageProvider()]
    }
}
```

The built-in providers need no setup: no client id, no sign-in, no token. See
[Provider authorization](ProviderAuthorization.md).

## 4. Presenting the official interface

```swift
struct ContentView: View {
    @StateObject private var model = TransferModel()

    var body: some View {
        VStack(spacing: 16) {
            Button("Transfer Playlists with Open Share") {
                model.showsOpenShare = true
            }

            if let result = model.lastResult {
                Text("\(result.transferredTracks.count) of \(result.totalTracks) songs transferred")
            }
            if let playlistID = model.openedPlaylistID {
                Text("Open playlist \(playlistID)")
            }
        }
        .sheet(isPresented: $model.showsOpenShare) {
            OpenShareTransferView(configuration: model.configuration)
        }
    }
}
```

`OpenShareTransferView` owns its navigation, toolbar, and every screen of the transfer. The
application only presents it.

## 5. Receiving the result

`onCompletion` receives an `OpenShareTransferResult` when the transfer first reaches a terminal
state:

```swift
onCompletion: { result in
    switch result.outcome {
    case .completed, .completedWithErrors:
        print("Created \(result.destinationPlaylistName ?? "playlist") with \(result.transferredTracks.count) songs")
    case .failed:
        print("Failed: \(result.failureMessage ?? "no playlist was created")")
    case .cancelled:
        print("Cancelled after \(result.transferredTracks.count) songs")
    }
    for failed in result.failedTracks {
        print("\(failed.source.title): \(failed.failure.message)")
    }
}
```

The adapter has already written the playlist into the library by the time the callback runs; use
the callback to refresh views, indexes or caches. See [Transfer results](TransferResults.md).

## 6. Opening the created playlist

When `onOpenPlaylist` is set and a playlist was created, the results screen shows an
**Open Playlist** button. Choosing it dismisses the SDK's interface and then calls the closure
with the identifier your adapter returned from `createPlaylist(_:)`:

```swift
onOpenPlaylist: { [weak self] playlistID in
    self?.openedPlaylistID = playlistID   // drive your own navigation from this value
}
```

When `onOpenPlaylist` is nil, the button is not shown.

## Where to go next

- [Destination adapters](DestinationAdapters.md): the full contract, and OpenTune's adapter.
- [Configuration](Configuration.md): options, capabilities, storage.
- [Official UI](OfficialUI.md): what the user sees.
- [Integration policy](IntegrationPolicy.md): what an application may and may not replace.

## 7. Export, Sync and Merge

Adopt `OpenSharePlaylistLibrary` in the adapter from step 2:

```swift
extension MyDestination: OpenSharePlaylistLibrary {
    func libraryPlaylists() async throws -> [OpenShareLibraryPlaylist] {
        await store.playlists().map {
            OpenShareLibraryPlaylist(id: $0.id, name: $0.name, trackCount: $0.songs.count)
        }
    }

    func libraryPlaylist(id: String) async throws -> OpenShareLibraryPlaylistContents {
        let playlist = try await store.playlist(id)
        let catalog = playlist.songs.map(catalogTrack)
        let tracks = catalog.enumerated().map { index, track in
            OpenShareTrackIdentity.track(describing: track, provider: "myapp", id: "\(index)-\(track.id)", position: index)
        }
        return OpenShareLibraryPlaylistContents(
            playlist: OpenSharePlaylist(
                id: playlist.id, title: playlist.name,
                source: OpenShareSource(provider: "myapp", playlistID: playlist.id), tracks: tracks
            ),
            catalogTracks: catalog
        )
    }

    func replaceTracks(inPlaylist playlistID: String, with tracks: [OpenShareCatalogTrack]) async throws {
        try await store.setSongs(tracks.map(song), inPlaylist: playlistID)
    }

    func updatePlaylist(id: String, _ update: OpenSharePlaylistUpdate) async throws {
        if let name = update.name { try await store.rename(id, to: name) }
        if update.updatesDescription { try await store.setDescription(update.description, for: id) }
        if let artwork = update.artwork { try await store.setCover(artwork.imageData, for: id) }
    }
}
```

Then push or present the views:

```swift
List {
    NavigationLink("Open Share Sync") { OpenShareSyncView(configuration: configuration) }
    NavigationLink("Open Share Merge") { OpenShareMergeView(configuration: configuration) }
    NavigationLink("Open Share Export") { OpenShareExportView(configuration: configuration) }
}
```

Background sync is opt-in for the user and scheduled by the application. On iOS:

```swift
BGTaskScheduler.shared.register(forTaskWithIdentifier: "com.example.openshare.sync", using: nil) { task in
    let work = Task {
        await configuration.client.runBackgroundSync(
            in: configuration.destination, deadline: Date().addingTimeInterval(120)
        ) { Task.isCancelled }
        task.setTaskCompleted(success: !Task.isCancelled)
    }
    task.expirationHandler = { work.cancel() }
}

if await configuration.client.hasBackgroundSyncWork(for: configuration.destination) {
    let request = BGProcessingTaskRequest(identifier: "com.example.openshare.sync")
    request.requiresNetworkConnectivity = true
    try? BGTaskScheduler.shared.submit(request)
}
```
