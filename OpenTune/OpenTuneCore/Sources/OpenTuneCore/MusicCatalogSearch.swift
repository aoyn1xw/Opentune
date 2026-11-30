import Foundation

/**
 * OpenTune's catalog search as one service. The Search tab, OpenTune Transfer's matcher and the
 * OpenShare destination adapter all go through it, so every caller sees the same YouTube Music
 * results, caches and request policy (`MusicRepository`).
 */
public struct MusicCatalogSearch: Sendable {
    public static let shared = MusicCatalogSearch()

    public init() {}

    /** The mixed results page for a query: top result, songs, albums, artists, playlists. */
    public func results(_ query: String) async throws -> [SearchResult] {
        try await MusicRepository.search(query)
    }

    /** One filter's full page (songs only, albums only, …) with its next-page token. */
    public func page(_ query: String, params: String) async throws -> (results: [SearchResult], continuation: String?) {
        try await MusicRepository.searchPage(query, params: params)
    }

    /** The next page of a filtered search. */
    public func more(_ token: String) async throws -> (results: [SearchResult], continuation: String?) {
        try await MusicRepository.moreSearch(token)
    }

    /** Only the songs of a query's results, in order, first occurrence of each video id. */
    public func songs(_ query: String) async throws -> [Song] {
        Self.songs(from: try await results(query))
    }

    /** Songs from `.topTrack` and `.track` results, order kept, first occurrence of each videoId only. */
    public static func songs(from results: [SearchResult]) -> [Song] {
        var seen = Set<String>()
        var songs: [Song] = []
        for result in results {
            switch result {
            case let .topTrack(song), let .track(song):
                guard !song.videoId.isEmpty, seen.insert(song.videoId).inserted else { continue }
                songs.append(song)
            case .browse:
                continue
            }
        }
        return songs
    }
}
