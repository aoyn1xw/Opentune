// swift-tools-version:6.2
import PackageDescription

// The iOS app's logic that doesn't touch the screen or the speaker: the
// YouTube Music client, its page parsers, lyrics and the library on disk.
// Foundation only, so it builds and tests on Linux as well as on a Mac.
let package = Package(
    name: "OpenTuneCore",
    platforms: [.iOS(.v26), .macOS(.v13)],
    products: [
        .library(name: "OpenTuneCore", targets: ["OpenTuneCore"]),
    ],
    targets: [
        .target(name: "OpenTuneCore"),
        .testTarget(
            name: "OpenTuneCoreTests",
            dependencies: ["OpenTuneCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
