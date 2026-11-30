import Foundation

/**
 * One page of catalog results for a query: up to `query.limit` tracks, best first,
 * plus the token for the page after it, or nil when there is none.
 */
public struct OpenShareCatalogPage: Sendable {
    /** The page's tracks, best first. */
    public var tracks: [OpenShareCatalogTrack]
    /** Token for the next page, or nil when this is the last page. */
    public var continuation: String?

    public init(tracks: [OpenShareCatalogTrack], continuation: String? = nil) {
        self.tracks = tracks
        self.continuation = continuation
    }
}

/**
 * A catalog search provider that answers one page at a time.
 *
 * The matching engine pages a search (at most `OpenShareMatchingEngine.maxSearchPages`
 * pages per query plan) until a match is accepted or the pages run out, so an exact
 * match buried below junk on the first page is still found. A provider that doesn't
 * page keeps working unchanged: the engine calls `searchCatalog(_:)` once and treats
 * its result as the only page.
 *
 * Contract: call with `continuation == nil` for the first page; pass back the
 * continuation a page returned for the next one. Return `continuation == nil` on the
 * last page. Each page holds at most `query.limit` tracks. Throw
 * `OpenShareError.rateLimited` or `.network` for transient failures (the engine
 * retries those) and return an empty page for "no more results".
 */
public protocol OpenSharePagedCatalogSearchProvider: OpenShareCatalogSearchProvider {
    func searchCatalogPage(_ query: OpenShareCatalogQuery, continuation: String?) async throws -> OpenShareCatalogPage
}
