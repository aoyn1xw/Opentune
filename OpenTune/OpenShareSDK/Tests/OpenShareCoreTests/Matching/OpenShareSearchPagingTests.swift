import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import OpenShareCore

/** A paged catalog: pages are keyed by the continuation the previous page returned (nil for the first page). */
private actor MTPagedCatalog: OpenSharePagedCatalogSearchProvider {
    private let pages: [String?: OpenShareCatalogPage]
    private(set) var pageRequests: [(text: String, continuation: String?)] = []
    private(set) var singleShotSearches: [String] = []

    init(pages: [String?: OpenShareCatalogPage]) {
        self.pages = pages
    }

    func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack] {
        singleShotSearches.append(query.text)
        return pages[nil]?.tracks ?? []
    }

    func searchCatalogPage(_ query: OpenShareCatalogQuery, continuation: String?) async throws -> OpenShareCatalogPage {
        pageRequests.append((query.text, continuation))
        return pages[continuation] ?? OpenShareCatalogPage(tracks: [], continuation: nil)
    }

    var pageRequestCount: Int { pageRequests.count }
}

final class OpenShareSearchPagingTests: XCTestCase {
    private func track(_ id: String = "t") -> OpenShareTrack {
        mtTrack("Blinding Lights", ["The Weeknd"], ms: 200_040, id: id)
    }

    private func engine(
        _ catalog: any OpenShareCatalogSearchProvider, retry: OpenShareRetryPolicy = .none
    ) -> OpenShareMatchingEngine {
        OpenShareMatchingEngine(catalog: catalog, policy: .default, maxConcurrentSearches: 4, retry: retry, sleep: { _ in })
    }

    func testExactMatchOnSecondPageIsAccepted() async throws {
        let junk = mtCatalog("junk", "Blinding Lights (Karaoke)", ["The Weeknd"], 200_000)
        let exact = mtCatalog("bl", "Blinding Lights", ["The Weeknd"], 200_000, album: "After Hours")
        let catalog = MTPagedCatalog(pages: [
            nil: OpenShareCatalogPage(tracks: [junk], continuation: "page-2"),
            "page-2": OpenShareCatalogPage(tracks: [exact], continuation: nil),
        ])
        let result = try await engine(catalog).match(track())
        XCTAssertEqual(result.classification, .exact)
        XCTAssertEqual(result.accepted?.id, "bl")
        let pageRequestCount = await catalog.pageRequestCount
        XCTAssertEqual(pageRequestCount, 2)
    }

    func testPagingStopsAsSoonAsAMatchIsAccepted() async throws {
        let exact = mtCatalog("bl", "Blinding Lights", ["The Weeknd"], 200_000, album: "After Hours")
        let more = mtCatalog("more", "Blinding Lights", ["The Weeknd"], 200_000, album: "After Hours")
        let catalog = MTPagedCatalog(pages: [
            nil: OpenShareCatalogPage(tracks: [exact], continuation: "page-2"),
            "page-2": OpenShareCatalogPage(tracks: [more], continuation: "page-3"),
            "page-3": OpenShareCatalogPage(tracks: [more], continuation: nil),
        ])
        let result = try await engine(catalog).match(track())
        XCTAssertEqual(result.accepted?.id, "bl")
        // The second and third pages are never fetched: the first page already accepted.
        let pageRequestCount = await catalog.pageRequestCount
        XCTAssertEqual(pageRequestCount, 1)
    }

    func testPageCapIsThreePerPlan() async throws {
        var pages: [String?: OpenShareCatalogPage] = [:]
        var previous: String? = nil
        for index in 0..<5 {
            let token: String? = index < 4 ? "page-\(index + 1)" : nil
            pages[previous] = OpenShareCatalogPage(
                tracks: [mtCatalog("junk-\(index)", "Blinding Lights (Karaoke)", ["The Weeknd"], 200_000)], continuation: token
            )
            previous = token
        }
        let catalog = MTPagedCatalog(pages: pages)
        let result = try await engine(catalog).match(track())
        XCTAssertNotEqual(result.classification, .exact)
        // Only one plan exists here (the raw fallback duplicates the text plan, so it
        // is dropped), and it stops at the page cap.
        let pageRequestCount = await catalog.pageRequestCount
        XCTAssertEqual(pageRequestCount, OpenShareMatchingEngine.maxSearchPages)
        XCTAssertEqual(OpenShareMatchingEngine.maxSearchPages, 3)
    }

    func testNonPagedCatalogIsAskedOncePerPlan() async throws {
        let catalog = MTFakeCatalog(always: [mtCatalog("bl", "Blinding Lights", ["The Weeknd"], 200_000)])
        let result = try await engine(catalog).match(track())
        XCTAssertEqual(result.accepted?.id, "bl")
        let searchCount = await catalog.searchCount
        XCTAssertEqual(searchCount, 1)
    }

    func testPagesAreCachedAcrossIdenticalMatches() async throws {
        let exact = mtCatalog("bl", "Blinding Lights", ["The Weeknd"], 200_000, album: "After Hours")
        let catalog = MTPagedCatalog(pages: [
            nil: OpenShareCatalogPage(tracks: [mtCatalog("junk", "Blinding Lights (Karaoke)", ["The Weeknd"], 200_000)], continuation: "page-2"),
            "page-2": OpenShareCatalogPage(tracks: [exact], continuation: nil),
        ])
        let first = try await engine(catalog).match(track("a"))
        let second = try await engine(catalog).match(track("b"))
        XCTAssertEqual(first.accepted?.id, "bl")
        XCTAssertEqual(second.accepted?.id, "bl")
        // Both pages were fetched once for the first match and served from the cache after.
        let pageRequestCount = await catalog.pageRequestCount
        XCTAssertEqual(pageRequestCount, 2)
    }

    func testRepeatedContinuationEndsPaging() async throws {
        let junk = mtCatalog("junk", "Blinding Lights (Karaoke)", ["The Weeknd"], 200_000)
        let catalog = MTPagedCatalog(pages: [
            nil: OpenShareCatalogPage(tracks: [junk], continuation: "loop"),
            "loop": OpenShareCatalogPage(tracks: [junk], continuation: "loop"),
        ])
        let result = try await engine(catalog).match(track())
        XCTAssertNotEqual(result.classification, .exact)
        // The looping continuation is fetched once and then treated as the last page.
        let pageRequestCount = await catalog.pageRequestCount
        XCTAssertEqual(pageRequestCount, 2)
    }

    func testPagedCatalogFailureOnSecondPageThrows() async throws {
        actor FailingSecondPage: OpenSharePagedCatalogSearchProvider {
            func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack] { [] }
            func searchCatalogPage(_ query: OpenShareCatalogQuery, continuation: String?) async throws -> OpenShareCatalogPage {
                if continuation == nil {
                    return OpenShareCatalogPage(tracks: [mtCatalog("junk", "Blinding Lights (Karaoke)", ["The Weeknd"], 200_000)], continuation: "page-2")
                }
                throw OpenShareError.network("catalog went away")
            }
        }
        do {
            _ = try await engine(FailingSecondPage()).match(track())
            XCTFail("expected the page failure to throw")
        } catch let error as OpenShareError {
            XCTAssertEqual(error, .network("catalog went away"))
        }
    }
}
