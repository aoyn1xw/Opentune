import XCTest
@testable import OpenShare

final class OpenShareModuleTests: XCTestCase {
    func testReexportsCore() {
        XCTAssertEqual(OpenShareDocument.fileExtension, "openshare")
    }
}
