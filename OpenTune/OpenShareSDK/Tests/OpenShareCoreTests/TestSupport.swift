import Foundation
@testable import OpenShareCore

func makeTrack(
    _ title: String, _ artist: String, seconds: Int = 200, isrc: String? = nil, sourceID: String? = nil, explicit: Bool? = nil,
    album: String? = nil, id: String = UUID().uuidString
) -> OpenShareTrack {
    OpenShareTrack(
        id: id, title: title, artists: [OpenShareArtist(name: artist)], album: album.map { OpenShareAlbum(title: $0) },
        durationMs: Int64(seconds) * 1000, isrc: isrc, sourceID: sourceID, isExplicit: explicit
    )
}

func catalogTrack(for track: OpenShareTrack, id: String? = nil) -> OpenShareCatalogTrack {
    OpenShareCatalogTrack(
        id: id ?? "cat-\(OpenShareTrackIdentity.syncKey(for: track, provider: .spotify))", title: track.title,
        artists: track.artists.map(\.name), album: track.album?.title, durationMs: track.durationMs, isrc: track.isrc,
        isExplicit: track.isExplicit
    )
}

func temporaryStorage() -> OpenShareStorage {
    OpenShareStorage(rootDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("OpenShareTests-\(UUID().uuidString)", isDirectory: true))
}

final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }

    func update(_ change: (inout Value) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&value)
    }
}

final class InMemoryDestination: OpenSharePlaylistLibrary, @unchecked Sendable {
    struct Playlist {
        var id: String
        var name: String
        var description: String?
        var tracks: [OpenShareCatalogTrack]
        var artwork: Data?
    }

    enum Fault {
        case none
        case replaceThrows
        case replaceCorrupts
        case insertThrows
    }

    let identity = OpenShareDestinationIdentity(id: "test.destination", displayName: "TestLibrary")
    var capabilities: OpenShareDestinationCapabilities = .all
    private let lock = NSLock()
    private var stored: [String: Playlist] = [:]
    private var order: [String] = []
    private var catalog: [OpenShareCatalogTrack] = []
    private var fault = Fault.none
    private(set) var replaceCalls = 0

    func setFault(_ fault: Fault) {
        lock.withLock { self.fault = fault }
    }

    func addToCatalog(_ tracks: [OpenShareCatalogTrack]) {
        lock.withLock { catalog.append(contentsOf: tracks) }
    }

    @discardableResult
    func seed(name: String, description: String? = nil, tracks: [OpenShareCatalogTrack]) -> String {
        lock.withLock {
            let id = "pl-\(order.count + 1)"
            stored[id] = Playlist(id: id, name: name, description: description, tracks: tracks)
            order.append(id)
            return id
        }
    }

    func playlist(_ id: String) -> Playlist? {
        lock.withLock { stored[id] }
    }

    func mutate(_ id: String, _ change: (inout Playlist) -> Void) {
        lock.withLock {
            guard var playlist = stored[id] else { return }
            change(&playlist)
            stored[id] = playlist
        }
    }

    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack] {
        let wanted = OpenShareTrackIdentity.titleKey(for: query.track)
        return lock.withLock {
            catalog.filter { OpenShareTrackNormalizer.normalizedTitle($0.title) == wanted }
        }
    }

    func playlists() async throws -> [OpenShareDestinationPlaylist] {
        lock.withLock { order.compactMap { stored[$0] }.map { OpenShareDestinationPlaylist(id: $0.id, name: $0.name) } }
    }

    func createPlaylist(_ request: OpenSharePlaylistCreationRequest) async throws -> OpenShareDestinationPlaylist {
        lock.withLock {
            let id = "pl-\(order.count + 1)"
            stored[id] = Playlist(id: id, name: request.name, description: request.description, tracks: [], artwork: request.artwork?.imageData)
            order.append(id)
            return OpenShareDestinationPlaylist(id: id, name: request.name, transferID: request.transferID)
        }
    }

    func insert(_ tracks: [OpenShareCatalogTrack], at index: Int, intoPlaylist playlistID: String) async throws {
        try lock.withLock {
            if case .insertThrows = fault { throw OpenShareError.destination("Insert failed.") }
            guard var playlist = stored[playlistID], index >= 0, index <= playlist.tracks.count else {
                throw OpenShareError.destination("Missing playlist.")
            }
            playlist.tracks.insert(contentsOf: tracks, at: index)
            stored[playlistID] = playlist
        }
    }

    func trackIDs(inPlaylist playlistID: String) async throws -> [String] {
        try lock.withLock {
            guard let playlist = stored[playlistID] else { throw OpenShareError.destination("Missing playlist.") }
            return playlist.tracks.map(\.id)
        }
    }

    func deletePlaylist(id: String) async throws {
        lock.withLock {
            stored[id] = nil
            order.removeAll { $0 == id }
        }
    }

    func libraryPlaylists() async throws -> [OpenShareLibraryPlaylist] {
        lock.withLock {
            order.compactMap { stored[$0] }.map {
                OpenShareLibraryPlaylist(id: $0.id, name: $0.name, description: $0.description, trackCount: $0.tracks.count)
            }
        }
    }

    func libraryPlaylist(id: String) async throws -> OpenShareLibraryPlaylistContents {
        try lock.withLock {
            guard let playlist = stored[id] else { throw OpenShareError.destination("Missing playlist.") }
            let tracks = playlist.tracks.enumerated().map { index, track in
                OpenShareTrackIdentity.track(describing: track, provider: .library, id: "\(index)-\(track.id)", position: index)
            }
            return OpenShareLibraryPlaylistContents(
                playlist: OpenSharePlaylist(
                    id: playlist.id, title: playlist.name, description: playlist.description,
                    source: OpenShareSource(provider: .library, playlistID: playlist.id), tracks: tracks
                ),
                catalogTracks: playlist.tracks
            )
        }
    }

    func replaceTracks(inPlaylist playlistID: String, with tracks: [OpenShareCatalogTrack]) async throws {
        try lock.withLock {
            replaceCalls += 1
            guard var playlist = stored[playlistID] else { throw OpenShareError.destination("Missing playlist.") }
            switch fault {
            case .replaceThrows:
                throw OpenShareError.destination("Disk is full.")
            case .replaceCorrupts:
                fault = .none
                playlist.tracks = Array(tracks.dropLast())
            case .none, .insertThrows:
                playlist.tracks = tracks
            }
            stored[playlistID] = playlist
        }
    }

    func updatePlaylist(id: String, _ update: OpenSharePlaylistUpdate) async throws {
        try lock.withLock {
            guard var playlist = stored[id] else { throw OpenShareError.destination("Missing playlist.") }
            if let name = update.name { playlist.name = name }
            if update.updatesDescription { playlist.description = update.description }
            if let artwork = update.artwork { playlist.artwork = artwork.imageData }
            stored[id] = playlist
        }
    }
}

final class ScriptedProvider: OpenShareProvider, @unchecked Sendable {
    let id: OpenShareProviderID = .spotify
    var capabilities: OpenShareProviderCapabilities = [.publicPlaylists, .batches]
    let urlPatterns = [OpenShareURLPattern(hosts: ["open.spotify.com"], example: "https://open.spotify.com/playlist/abc")]
    let authorizationRequirement = OpenShareAuthorizationRequirement.none

    private let state: Locked<(title: String, description: String?, tracks: [OpenShareTrack], error: OpenShareError?, batchError: OpenShareError?, pageSize: Int)>

    init(title: String = "Source", tracks: [OpenShareTrack]) {
        state = Locked((title, nil, tracks, nil, nil, 100))
    }

    func set(tracks: [OpenShareTrack]) { state.update { $0.tracks = tracks } }
    func set(title: String) { state.update { $0.title = title } }
    func set(description: String?) { state.update { $0.description = description } }
    func set(error: OpenShareError?) { state.update { $0.error = error } }
    func set(batchError: OpenShareError?) { state.update { $0.batchError = batchError } }
    func set(pageSize: Int) { state.update { $0.pageSize = pageSize } }

    static let reference = OpenSharePlaylistReference(
        provider: .spotify, id: "abc", canonicalURL: URL(string: "https://open.spotify.com/playlist/abc")
    )

    func recognize(_ input: String) -> OpenShareLinkRecognition {
        input.contains("open.spotify.com/playlist/abc") ? .playlist(Self.reference) : .notRecognized
    }

    func playlist(
        for reference: OpenSharePlaylistReference, progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?
    ) async throws -> OpenSharePlaylist {
        let current = state.get()
        if let error = current.error { throw error }
        let first = Array(current.tracks.prefix(current.pageSize))
        var metadata: OpenShareMetadata = ["expectedTotal": .number(Double(current.tracks.count))]
        if current.tracks.count > first.count {
            metadata["possiblyTruncated"] = .bool(true)
            metadata["nextBatchOffset"] = .number(Double(first.count))
        }
        return OpenSharePlaylist(
            id: "spotify:playlist:abc", title: current.title, description: current.description,
            source: OpenShareSource(provider: .spotify, playlistID: "abc", url: reference.canonicalURL), tracks: first,
            metadata: metadata
        )
    }

    func playlistBatch(for reference: OpenSharePlaylistReference, offset: Int, limit: Int) async throws -> OpenSharePlaylistBatch {
        let current = state.get()
        if let error = current.batchError { throw error }
        let slice = Array(current.tracks.dropFirst(offset).prefix(min(limit, current.pageSize)))
        let next = offset + slice.count
        return OpenSharePlaylistBatch(tracks: slice, totalTracks: current.tracks.count, nextOffset: next < current.tracks.count ? next : nil)
    }
}

func baseSnapshot(_ tracks: [OpenShareTrack], name: String = "Source", failing: Set<Int> = []) -> OpenShareSyncSnapshot {
    let entries = OpenSharePlaylistDiff.entries(for: tracks, provider: .spotify)
    return OpenShareSyncSnapshot(
        name: name,
        tracks: entries.enumerated().map { index, entry in
            var track = entry.snapshotTrack
            if failing.contains(index) {
                track.failure = OpenShareTrackFailure(reason: .notFound)
            } else {
                track.destinationTrackID = catalogTrack(for: entry.track).id
            }
            return track
        }
    )
}

func sourceState(_ tracks: [OpenShareTrack], name: String = "Source", complete: Bool = true) -> OpenShareSyncSourceState {
    OpenShareSyncSourceState(
        name: name, entries: OpenSharePlaylistDiff.entries(for: tracks, provider: .spotify), isComplete: complete,
        incompleteReason: complete ? nil : "Only part of the playlist could be read."
    )
}

func localState(_ tracks: [OpenShareTrack], name: String = "Source") -> OpenShareSyncLocalState {
    OpenShareSyncLocalState(
        name: name,
        tracks: tracks.map { track in
            let catalog = catalogTrack(for: track)
            return OpenShareSyncLocalTrack(id: catalog.id, title: catalog.title, artist: catalog.artistText)
        }
    )
}
