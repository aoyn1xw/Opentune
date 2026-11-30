import Foundation

public struct OpenShareCatalogPage: Sendable {
    public var tracks: [OpenShareCatalogTrack]
    public var continuation: String?

    public init(tracks: [OpenShareCatalogTrack], continuation: String? = nil) {
        self.tracks = tracks
        self.continuation = continuation
    }
}

public protocol OpenSharePagedCatalogSearchProvider: OpenShareCatalogSearchProvider {
    func searchCatalogPage(_ query: OpenShareCatalogQuery, continuation: String?) async throws -> OpenShareCatalogPage
}
