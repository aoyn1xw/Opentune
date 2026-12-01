import Foundation

public extension OpenShareClient {
    func libraryPlaylists(in destination: any OpenShareDestination) async throws -> [OpenShareLibraryPlaylist] {
        try await destination.requirePlaylistLibrary().libraryPlaylists()
    }

    func libraryPlaylist(id: String, in destination: any OpenShareDestination) async throws -> OpenSharePlaylist {
        try await destination.requirePlaylistLibrary().libraryPlaylist(id: id).playlist
    }

    func exportPlaylists(
        ids: [String], from destination: any OpenShareDestination, format: OpenShareFileFormat,
        options: OpenShareEncodingOptions = .default
    ) async throws -> OpenShareExportBundle {
        let library = try destination.requirePlaylistLibrary()
        var playlists: [OpenSharePlaylist] = []
        var failures: [OpenShareExportBundle.Failure] = []
        for id in ids {
            try Task.checkCancellation()
            do {
                playlists.append(try await library.libraryPlaylist(id: id).playlist)
            } catch {
                failures.append(.init(playlistID: id, playlistName: id, message: OpenShareError.wrap(error) { .exportFailed($0) }.userMessage))
            }
        }
        var bundle = OpenShareExporter.export(playlists, format: format, options: options)
        bundle.failures.insert(contentsOf: failures, at: 0)
        return bundle
    }

    func exportPreview(for playlists: [OpenSharePlaylist], format: OpenShareFileFormat) -> OpenShareMetadataLossReport {
        OpenShareExporter.lossReport(for: playlists, format: format)
    }

    func writeTemporaryExport(_ files: [OpenShareEncodedFile]) throws -> [URL] {
        try OpenShareExporter.writeTemporaryFiles(files, storage: storage)
    }

    func removeTemporaryExports() {
        OpenShareExporter.removeTemporaryFiles(storage: storage)
    }

    var temporaryStorageUsage: (bytes: Int64, files: Int) { storage.temporaryUsage() }

    func removeTemporaryFiles() {
        storage.removeTemporaryFiles()
    }
}

public extension OpenShareClient {
    func syncLinks() async -> [OpenShareSyncLink] {
        await syncStore.links()
    }

    func syncLink(id: String) async -> OpenShareSyncLink? {
        await syncStore.link(id: id)
    }

    func syncLink(forTransfer id: String) async -> OpenShareSyncLink? {
        await syncStore.link(transferID: id)
    }

    func syncLink(forPlaylist playlistID: String, in destination: any OpenShareDestination) async -> OpenShareSyncLink? {
        await syncStore.link(destination: destination.identity, playlistID: playlistID)
    }

    func createSyncLink(
        from input: String, toPlaylist playlistID: String, in destination: any OpenShareDestination,
        policy: OpenShareSyncPolicy = .ask, matchingPolicy: OpenShareMatchingPolicy = .default
    ) async throws -> OpenShareSyncLink {
        let reference = try await resolve(input)
        return try await syncEngine.createLink(
            reference: reference, destinationPlaylistID: playlistID, destination: destination, policy: policy,
            matchingPolicy: matchingPolicy
        )
    }

    func removeSyncLink(id: String) async throws {
        try await syncStore.remove(id: id)
    }

    func setSyncPolicy(_ policy: OpenShareSyncPolicy, forLink id: String) async throws {
        guard var link = await syncStore.link(id: id) else { throw OpenShareError.syncLinkNotFound(id: id) }
        link.policy = policy
        try await syncStore.save(link)
    }

    func setIncludedInBackgroundSync(_ included: Bool, forLink id: String) async throws {
        guard var link = await syncStore.link(id: id) else { throw OpenShareError.syncLinkNotFound(id: id) }
        link.includedInBackgroundSync = included
        try await syncStore.save(link)
    }

    func syncSettings() async -> OpenShareSyncSettings {
        await syncStore.settings()
    }

    func setSyncSettings(_ settings: OpenShareSyncSettings) async throws {
        try await syncStore.setSettings(settings)
    }

    func hasBackgroundSyncWork(for destination: any OpenShareDestination) async -> Bool {
        guard await syncStore.settings().backgroundSyncEnabled else { return false }
        return await syncStore.links().contains { $0.includedInBackgroundSync && $0.destination == destination.identity }
    }

    func previewSync(
        linkID: String, in destination: any OpenShareDestination,
        progress: (@Sendable (OpenShareSyncProgress) -> Void)? = nil
    ) async throws -> OpenShareSyncPreview {
        try await syncEngine.preview(linkID: linkID, destination: destination, progress: progress)
    }

    func applySync(
        _ preview: OpenShareSyncPreview, decisions: OpenShareSyncDecisions = OpenShareSyncDecisions(),
        in destination: any OpenShareDestination, options: OpenShareTransferOptions = .automatic,
        progress: (@Sendable (OpenShareSyncProgress) -> Void)? = nil
    ) async throws -> OpenShareSyncResult {
        try await syncEngine.apply(
            preview, decisions: decisions, destination: destination, trigger: decisions.mode == .retryOnly ? .retry : .manual,
            matchingPolicy: options.matchingPolicy, maxConcurrentSearches: options.maxConcurrentSearches, progress: progress
        )
    }

    func retryFailedSyncTracks(
        linkID: String, in destination: any OpenShareDestination, options: OpenShareTransferOptions = .automatic,
        progress: (@Sendable (OpenShareSyncProgress) -> Void)? = nil
    ) async throws -> OpenShareSyncResult {
        let preview = try await syncEngine.preview(linkID: linkID, destination: destination, trigger: .retry, progress: progress)
        return try await syncEngine.apply(
            preview, decisions: .retryOnly, destination: destination, trigger: .retry, matchingPolicy: options.matchingPolicy,
            maxConcurrentSearches: options.maxConcurrentSearches, progress: progress
        )
    }

    @discardableResult
    func runBackgroundSync(
        in destination: any OpenShareDestination, deadline: Date, options: OpenShareTransferOptions = .automatic,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> [OpenShareSyncHistoryEntry] {
        await syncEngine.runBackground(
            destination: destination, deadline: deadline, isCancelled: isCancelled, matchingPolicy: options.matchingPolicy
        )
    }

    func syncHistory(linkID: String? = nil) async -> [OpenShareSyncHistoryEntry] {
        await syncStore.history(linkID: linkID)
    }

    func clearSyncHistory() async {
        await syncStore.clearHistory()
    }
}

public extension OpenShareClient {
    func mergeSource(libraryPlaylistID id: String, in destination: any OpenShareDestination) async throws -> OpenShareMergeSource {
        try await PlaylistMergeEngine.librarySource(playlistID: id, destination: destination)
    }

    func mergeSource(
        from input: String, matchingIn destination: any OpenShareDestination, options: OpenShareTransferOptions = .automatic,
        progress: (@Sendable (OpenShareMergeProgress) -> Void)? = nil
    ) async throws -> OpenShareMergeSource {
        let reference = try await resolve(input)
        return try await PlaylistMergeEngine.externalSource(
            reference: reference, registry: registry, destination: destination, policy: options.matchingPolicy,
            maxConcurrentSearches: options.maxConcurrentSearches, limiter: searchLimiter, progress: progress
        )
    }

    func mergePlan(
        sources: [OpenShareMergeSource], options: OpenShareMergeOptions = OpenShareMergeOptions(),
        matchingPolicy: OpenShareMatchingPolicy = .default
    ) -> OpenShareMergePlan {
        PlaylistMergeEngine.plan(sources: sources, options: options, policy: matchingPolicy)
    }

    func saveMerge(
        _ plan: OpenShareMergePlan, name: String, description: String? = nil, artworkData: Data? = nil,
        to destination: any OpenShareDestination, progress: (@Sendable (OpenShareMergeProgress) -> Void)? = nil
    ) async throws -> OpenShareMergeResult {
        try await PlaylistMergeEngine.save(
            plan, name: name, description: description, artwork: artworkData.map(OpenSharePlaylistArtwork.custom), to: destination,
            progress: progress
        )
    }
}
