import Foundation
import OpenShareCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Test doubles for transfers. They live in the test tree only: no product target links them.

/** A source provider serving one scripted playlist from links like `https://music.test/playlist/<id>`. */
public final class TestProvider: OpenShareProvider, @unchecked Sendable {
    public static let providerID = OpenShareProviderID("testmusic")

    public let id = TestProvider.providerID
    public let displayName = "Test Music"
    public let capabilities: OpenShareProviderCapabilities = [.publicPlaylists, .summaries, .artwork, .descriptions]
    public let urlPatterns = [OpenShareURLPattern(hosts: ["music.test"], example: "https://music.test/playlist/…")]
    public let authorizationRequirement: OpenShareAuthorizationRequirement
    public let metadataRetention: OpenShareMetadataRetention
    public let authenticator: (any OpenShareAuthenticationProvider)?

    private let lock = NSLock()
    private var _playlist: OpenSharePlaylist
    private var _error: OpenShareError?
    private var _fetchCount = 0
    private let pageSize: Int

    public init(
        playlist: OpenSharePlaylist, authenticator: TestAuthenticator? = nil,
        metadataRetention: OpenShareMetadataRetention = .allowed, pageSize: Int = 50
    ) {
        _playlist = playlist
        self.authenticator = authenticator
        authorizationRequirement = authenticator == nil ? .none : .required
        self.metadataRetention = metadataRetention
        self.pageSize = pageSize
    }

    public var fetchCount: Int { lock.withLock { _fetchCount } }

    /** Makes the next `playlist` calls throw [error] (nil restores normal behaviour). */
    public func setError(_ error: OpenShareError?) { lock.withLock { _error = error } }

    public func setPlaylist(_ playlist: OpenSharePlaylist) { lock.withLock { _playlist = playlist } }

    public static func link(_ id: String = "abc123") -> String { "https://music.test/playlist/\(id)" }

    public func recognize(_ input: String) -> OpenShareLinkRecognition {
        guard let components = URLComponents(string: input), components.host == "music.test" else { return .notRecognized }
        let path = components.path.split(separator: "/").map(String.init)
        guard path.count == 2, path[0] == "playlist" else {
            return .rejected(.notAPlaylist(reason: "That Test Music link doesn't point to a playlist."))
        }
        return .playlist(OpenSharePlaylistReference(
            provider: id, id: path[1], canonicalURL: URL(string: "https://music.test/playlist/\(path[1])")
        ))
    }

    public func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary {
        let (playlist, error) = lock.withLock { (_playlist, _error) }
        if let error { throw error }
        return OpenSharePlaylistSummary(
            title: playlist.title, description: playlist.description, source: playlist.source, artwork: playlist.artwork,
            trackCount: playlist.tracks.count
        )
    }

    public func playlist(
        for reference: OpenSharePlaylistReference, progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?
    ) async throws -> OpenSharePlaylist {
        let (playlist, error) = lock.withLock { () -> (OpenSharePlaylist, OpenShareError?) in
            _fetchCount += 1
            return (_playlist, _error)
        }
        if let error { throw error }
        var loaded = 0
        while loaded < playlist.tracks.count {
            try Task.checkCancellation()
            loaded = min(playlist.tracks.count, loaded + pageSize)
            progress?(OpenShareRetrievalProgress(loadedTracks: loaded, totalTracks: playlist.tracks.count))
            await Task.yield()
        }
        return playlist
    }
}

/** An authenticator whose sign-in succeeds or fails on demand. */
public final class TestAuthenticator: OpenShareAuthenticationProvider, @unchecked Sendable {
    public let provider = TestProvider.providerID
    private let lock = NSLock()
    private var authorized: Bool
    private var _authorizeCalls = 0
    public var failure: OpenShareError?

    public init(authorized: Bool = false, failure: OpenShareError? = nil) {
        self.authorized = authorized
        self.failure = failure
    }

    public var authorizeCalls: Int { lock.withLock { _authorizeCalls } }

    public func status() async -> OpenShareAuthorizationStatus {
        lock.withLock { authorized } ? .authorized(account: "tester") : .notAuthorized
    }

    public func authorize(using context: any OpenShareAuthorizationContext) async throws {
        lock.withLock { _authorizeCalls += 1 }
        if let failure { throw failure }
        lock.withLock { authorized = true }
    }

    public func signOut() async {
        lock.withLock { authorized = false }
    }
}

/** An authorization context that is never asked to open anything in these tests. */
public struct TestAuthorizationContext: OpenShareAuthorizationContext {
    public init() {}
    public func authenticate(at url: URL, callbackURL: URL) async throws -> URL { callbackURL }
}

/**
 * An in-memory destination application: a catalog to search and playlists to fill. Records every
 * call so tests can assert what the SDK asked for, and can be told to fail or stall on demand.
 */
public final class TestDestination: OpenShareDestination, @unchecked Sendable {
    public struct StoredPlaylist: Sendable {
        public var id: String
        public var name: String
        public var description: String?
        public var artwork: OpenSharePlaylistArtwork?
        public var trackIDs: [String]
    }

    public let identity = OpenShareDestinationIdentity(id: "test.destination", displayName: "TestTunes")
    public let capabilities: OpenShareDestinationCapabilities

    private let lock = NSLock()
    private var catalog: [OpenShareCatalogTrack]
    private var playlistsByID: [String: StoredPlaylist] = [:]
    private var order: [String] = []
    private var _searchQueries: [String] = []
    private var _insertCalls: [(tracks: [String], index: Int)] = []
    private var _createRequests: [OpenSharePlaylistCreationRequest] = []
    private var _commitCalls = 0
    private var _deleteCalls: [String] = []
    private var _maxConcurrentSearches = 0
    private var activeSearches = 0

    /** Titles (lowercased) whose searches throw these errors, one per attempt, before succeeding. */
    private var searchErrors: [String: [OpenShareError]] = [:]
    /** Catalog track ids whose insertion always fails. */
    private var failingInsertIDs: Set<String> = []
    private var createError: OpenShareError?
    /** Per-title search delay in nanoseconds. */
    private var searchDelays: [String: UInt64] = [:]
    private var defaultSearchDelay: UInt64 = 0
    /** Stall forever in `insert` once this many tracks are in a playlist: before or after applying the insertion. */
    private var stallAfterTrackCount: Int?
    private var stallAppliesInsertion = false
    private var stallCreation = false
    private var stallCreationAfterCreating = false
    private var _stalled = false

    public init(catalog: [OpenShareCatalogTrack], capabilities: OpenShareDestinationCapabilities = .all) {
        self.catalog = catalog
        self.capabilities = capabilities
    }

    // MARK: Scripting

    public func failSearch(forTitle title: String, with errors: [OpenShareError]) {
        lock.withLock { searchErrors[title.lowercased()] = errors }
    }

    public func failInsertion(of trackIDs: Set<String>) { lock.withLock { failingInsertIDs = trackIDs } }
    public func failCreation(with error: OpenShareError?) { lock.withLock { createError = error } }
    public func setSearchDelay(_ nanoseconds: UInt64, forTitle title: String? = nil) {
        lock.withLock {
            if let title { searchDelays[title.lowercased()] = nanoseconds } else { defaultSearchDelay = nanoseconds }
        }
    }
    public func stallInsertions(afterTrackCount count: Int?, applyingInsertionFirst: Bool = false) {
        lock.withLock {
            stallAfterTrackCount = count
            stallAppliesInsertion = applyingInsertionFirst
        }
    }
    public func stallPlaylistCreation(afterCreating: Bool) {
        lock.withLock {
            stallCreation = true
            stallCreationAfterCreating = afterCreating
        }
    }
    /** Clears every stall; calls already stalled stay stalled (they model a process that died). */
    public func removeStalls() {
        lock.withLock {
            stallAfterTrackCount = nil
            stallCreation = false
        }
    }
    public func addExistingPlaylist(id: String, name: String, trackIDs: [String] = []) {
        lock.withLock {
            playlistsByID[id] = StoredPlaylist(id: id, name: name, description: nil, artwork: nil, trackIDs: trackIDs)
            order.append(id)
        }
    }
    public func removePlaylist(id: String) {
        lock.withLock {
            playlistsByID[id] = nil
            order.removeAll { $0 == id }
        }
    }
    /** Removes a track behind the SDK's back, as a user editing the playlist would. */
    public func removeTrack(at index: Int, fromPlaylist id: String) {
        lock.withLock { _ = playlistsByID[id]?.trackIDs.remove(at: index) }
    }

    // MARK: Inspection

    public var storedPlaylists: [StoredPlaylist] { lock.withLock { order.compactMap { playlistsByID[$0] } } }
    public func storedPlaylist(_ id: String?) -> StoredPlaylist? { lock.withLock { id.flatMap { playlistsByID[$0] } } }
    public var searchQueries: [String] { lock.withLock { _searchQueries } }
    public var insertCalls: [(tracks: [String], index: Int)] { lock.withLock { _insertCalls } }
    public var createRequests: [OpenSharePlaylistCreationRequest] { lock.withLock { _createRequests } }
    public var commitCalls: Int { lock.withLock { _commitCalls } }
    public var deleteCalls: [String] { lock.withLock { _deleteCalls } }
    public var maxConcurrentSearches: Int { lock.withLock { _maxConcurrentSearches } }
    public var hasStalled: Bool { lock.withLock { _stalled } }

    // MARK: OpenShareCatalogSearchProvider

    public func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack] {
        let title = query.track.title.lowercased()
        let (delay, error) = lock.withLock { () -> (UInt64, OpenShareError?) in
            _searchQueries.append(query.text)
            activeSearches += 1
            _maxConcurrentSearches = max(_maxConcurrentSearches, activeSearches)
            var error: OpenShareError?
            if var queued = searchErrors[title], !queued.isEmpty {
                error = queued.removeFirst()
                searchErrors[title] = queued
            }
            return (searchDelays[title] ?? defaultSearchDelay, error)
        }
        defer { lock.withLock { activeSearches -= 1 } }
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        if let error { throw error }
        return lock.withLock { catalog.filter { $0.title.lowercased() == title } }
    }

    // MARK: OpenShareDestination

    public func playlists() async throws -> [OpenShareDestinationPlaylist] {
        lock.withLock { order.compactMap { playlistsByID[$0] }.map { OpenShareDestinationPlaylist(id: $0.id, name: $0.name) } }
    }

    public func createPlaylist(_ request: OpenSharePlaylistCreationRequest) async throws -> OpenShareDestinationPlaylist {
        let (error, stall, stallAfter) = lock.withLock { () -> (OpenShareError?, Bool, Bool) in
            _createRequests.append(request)
            return (createError, stallCreation, stallCreationAfterCreating)
        }
        if let error { throw error }
        if stall, !stallAfter { await stallForever() }
        let created = lock.withLock { () -> OpenShareDestinationPlaylist in
            let id = "playlist-\(order.count + 1)-\(UUID().uuidString.prefix(6))"
            playlistsByID[id] = StoredPlaylist(id: id, name: request.name, description: request.description, artwork: request.artwork, trackIDs: [])
            order.append(id)
            return OpenShareDestinationPlaylist(id: id, name: request.name)
        }
        if stall, stallAfter { await stallForever() }
        return created
    }

    public func insert(_ tracks: [OpenShareCatalogTrack], at index: Int, intoPlaylist playlistID: String) async throws {
        enum Step { case proceed, stallBefore, stallAfter, fail(OpenShareError) }
        let step = lock.withLock { () -> Step in
            _insertCalls.append((tracks.map(\.id), index))
            guard var playlist = playlistsByID[playlistID] else { return .fail(.destination("The playlist no longer exists.")) }
            if tracks.contains(where: { failingInsertIDs.contains($0.id) }) { return .fail(.destination("TestTunes refused this song.")) }
            guard index >= 0, index <= playlist.trackIDs.count else { return .fail(.destination("Index out of range.")) }
            if let limit = stallAfterTrackCount, playlist.trackIDs.count + tracks.count > limit {
                guard stallAppliesInsertion else { return .stallBefore }
                playlist.trackIDs.insert(contentsOf: tracks.map(\.id), at: index)
                playlistsByID[playlistID] = playlist
                return .stallAfter
            }
            playlist.trackIDs.insert(contentsOf: tracks.map(\.id), at: index)
            playlistsByID[playlistID] = playlist
            return .proceed
        }
        switch step {
        case .proceed: return
        case .stallBefore, .stallAfter: await stallForever()
        case let .fail(error): throw error
        }
    }

    public func trackIDs(inPlaylist playlistID: String) async throws -> [String] {
        try lock.withLock {
            guard let playlist = playlistsByID[playlistID] else { throw OpenShareError.destination("The playlist no longer exists.") }
            return playlist.trackIDs
        }
    }

    public func deletePlaylist(id: String) async throws {
        lock.withLock {
            _deleteCalls.append(id)
            playlistsByID[id] = nil
            order.removeAll { $0 == id }
        }
    }

    public func commit(playlistID: String) async throws {
        lock.withLock { _commitCalls += 1 }
    }

    /** Never returns: stands in for a process that was terminated mid-call. */
    private func stallForever() async {
        lock.withLock { _stalled = true }
        while true {
            try? await Task.sleep(nanoseconds: 3_600_000_000_000)
        }
    }
}

/** Builders for scripted playlists and catalogs. */
public enum TestMusic {
    public static func track(_ title: String, artist: String = "The Testers", durationMs: Int64? = 200_000, position: Int = 0, id: String? = nil) -> OpenShareTrack {
        OpenShareTrack(
            id: id ?? UUID().uuidString, title: title, artists: [OpenShareArtist(name: artist)],
            album: OpenShareAlbum(title: "Test Album"), durationMs: durationMs, position: position
        )
    }

    /** The catalog entry that matches `track(title, artist:)` exactly. */
    public static func catalogTrack(_ title: String, artist: String = "The Testers", durationMs: Int64? = 200_000, id: String? = nil) -> OpenShareCatalogTrack {
        OpenShareCatalogTrack(id: id ?? "cat-\(title.lowercased().replacingOccurrences(of: " ", with: "-"))", title: title, artists: [artist], album: "Test Album", durationMs: durationMs)
    }

    public static func playlist(
        titles: [String], name: String = "Road Trip", description: String? = "Songs for the road", artwork: URL? = nil
    ) -> OpenSharePlaylist {
        OpenSharePlaylist(
            title: name, description: description,
            source: OpenShareSource(provider: TestProvider.providerID, playlistID: "abc123", url: URL(string: TestProvider.link())),
            artwork: artwork.map { OpenShareArtwork(url: $0) },
            tracks: titles.enumerated().map { track($1, position: $0) }
        )
    }

    /** "Song 1" … "Song n". */
    public static func titles(_ count: Int) -> [String] { (1...max(1, count)).map { "Song \($0)" } }

    public static func temporaryStorage() -> OpenShareStorage {
        OpenShareStorage(rootDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("OpenShareTests-\(UUID().uuidString)", isDirectory: true))
    }
}
