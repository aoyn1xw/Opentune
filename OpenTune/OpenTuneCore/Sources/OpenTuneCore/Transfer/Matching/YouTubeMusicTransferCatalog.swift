import Foundation

/** OpenTune's YouTube Music catalog as a `TransferCatalog`: song results of a search, in order, deduplicated. */
public struct YouTubeMusicTransferCatalog: TransferCatalog {
    private let search: @Sendable (String) async throws -> [SearchResult]

    public init() {
        self.search = { try await MusicCatalogSearch.shared.results($0) }
    }

    /** For a different search backend (e.g. a `MusicCatalogProvider`). */
    public init(search: @escaping @Sendable (String) async throws -> [SearchResult]) {
        self.search = search
    }

    public func searchSongs(_ query: String) async throws -> [Song] {
        Self.songs(from: try await search(query))
    }

    /** Songs from `.topTrack` and `.track` results, order kept, first occurrence of each videoId only. */
    public static func songs(from results: [SearchResult]) -> [Song] {
        MusicCatalogSearch.songs(from: results)
    }
}
