// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "OpenShareSDK",
    platforms: [.iOS(.v26), .macOS(.v13)],
    products: [
        .library(name: "OpenShare", targets: ["OpenShare"]),
        .library(name: "OpenShareApple", targets: ["OpenShareApple"]),
    ],
    targets: [
        .target(name: "OpenShareCore"),
        .target(name: "OpenShare", dependencies: ["OpenShareCore"]),
        .target(name: "OpenShareApple", dependencies: ["OpenShareCore"]),
        .testTarget(name: "OpenShareCoreTests", dependencies: ["OpenShareCore"]),
    ]
)
