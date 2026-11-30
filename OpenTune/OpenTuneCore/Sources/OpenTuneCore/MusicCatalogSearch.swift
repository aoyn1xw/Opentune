import Foundation

public struct MusicCatalogSearch: Sendable {
    public static let shared = MusicCatalogSearch()

    public static let songsParams = "EgWKAQIIAWoMEA4QChADEAQQCRAF"

    public init() {}

    public func results(_ query: String, retry: RetryPolicy = .default) async throws -> [SearchResult] {
        try await MusicRepository.search(query, retry: retry)
    }

    public func page(_ query: String, params: String, retry: RetryPolicy = .default) async throws -> (results: [SearchResult], continuation: String?) {
        try await MusicRepository.searchPage(query, params: params, retry: retry)
    }

    public func more(_ token: String, retry: RetryPolicy = .default) async throws -> (results: [SearchResult], continuation: String?) {
        try await MusicRepository.moreSearch(token, retry: retry)
    }

    public func songs(_ query: String, retry: RetryPolicy = .default) async throws -> [Song] {
        Self.songs(from: try await results(query, retry: retry))
    }

    public func suggestions(_ input: String) async throws -> [String] {
        try await MusicRepository.suggestions(input)
    }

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
