import Foundation

/**
 * OpenTune's catalog search as one service. The Search tab and the
 * OpenShare destination adapter all go through it, so every caller sees the same YouTube Music
 * results, caches and request policy (`MusicRepository`).
 *
 * The retry policy is the caller's: the Search tab uses the default (each request retries
 * inside `Innertube`), while a transfer passes `.none` — the OpenShare matching engine is
 * the only retry layer there (`OpenShareRetryPolicy`), so a transient failure is retried
 * three times by the engine instead of three times per layer.
 */
public struct MusicCatalogSearch: Sendable {
    public static let shared = MusicCatalogSearch()

    /** The Innertube filter for the songs-only search page. */
    public static let songsParams = "EgWKAQIIAWoMEA4QChADEAQQCRAF"

    public init() {}

    /** The mixed results page for a query: top result, songs, albums, artists, playlists. */
    public func results(_ query: String, retry: RetryPolicy = .default) async throws -> [SearchResult] {
        try await MusicRepository.search(query, retry: retry)
    }

    /** One filter's full page (songs only, albums only, …) with its next-page token. */
    public func page(_ query: String, params: String, retry: RetryPolicy = .default) async throws -> (results: [SearchResult], continuation: String?) {
        try await MusicRepository.searchPage(query, params: params, retry: retry)
    }

    /** The next page of a filtered search. */
    public func more(_ token: String, retry: RetryPolicy = .default) async throws -> (results: [SearchResult], continuation: String?) {
        try await MusicRepository.moreSearch(token, retry: retry)
    }

    /** Only the songs of a query's results, in order, first occurrence of each video id. */
    public func songs(_ query: String, retry: RetryPolicy = .default) async throws -> [Song] {
        Self.songs(from: try await results(query, retry: retry))
    }

    /** Search-term suggestions for [input], as the Search tab shows while typing. */
    public func suggestions(_ input: String) async throws -> [String] {
        try await MusicRepository.suggestions(input)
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
