// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "OpenTuneCore",
    platforms: [.iOS(.v26), .macOS(.v13)],
    products: [
        .library(name: "OpenTuneCore", targets: ["OpenTuneCore"]),
    ],
    targets: [
        .target(name: "OpenTuneCore"),
        .testTarget(name: "OpenTuneCoreTests", dependencies: ["OpenTuneCore"]),
    ]
)
