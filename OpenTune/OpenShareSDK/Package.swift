// swift-tools-version:6.0
import PackageDescription

// OpenShareSDK: universal music playlist interchange and migration.
//
// - `OpenShareCore`: Foundation-only models, providers, serialization, matching and the
//   transfer state machine. Builds and tests on Apple platforms and Linux.
// - `OpenShare`: the product applications import. Re-exports `OpenShareCore` and, where
//   SwiftUI exists, adds the official transfer interface (`OpenShareTransferView`).
// - `OpenShareApple`: optional MusicKit integration for Apple Music playlists.
let package = Package(
    name: "OpenShareSDK",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "OpenShare", targets: ["OpenShare"]),
        .library(name: "OpenShareApple", targets: ["OpenShareApple"]),
    ],
    targets: [
        .target(name: "OpenShareCore"),
        .target(name: "OpenShare", dependencies: ["OpenShareCore"]),
        .target(name: "OpenShareApple", dependencies: ["OpenShareCore"]),
        // In-memory providers and destinations shared by both test targets; never part of a product.
        .target(name: "OpenShareTestSupport", dependencies: ["OpenShareCore"], path: "Tests/OpenShareTestSupport"),
        .testTarget(name: "OpenShareCoreTests", dependencies: ["OpenShareCore", "OpenShareTestSupport"]),
        .testTarget(name: "OpenShareTests", dependencies: ["OpenShare", "OpenShareTestSupport"]),
    ]
)
