// swift-tools-version: 6.2
import PackageDescription

// The shared 3D core. It imports nothing from Apple's UI or graphics frameworks, so
// its tests run on Linux as well as on a Mac.
let package = Package(
    name: "ArtCore",
    platforms: [.iOS("27.0"), .macOS("26.0")],
    products: [
        .library(name: "ArtCore", targets: ["ArtCore"])
    ],
    targets: [
        .target(name: "ArtCore"),
        .executableTarget(name: "ArtExchange", dependencies: ["ArtCore"]),
        .executableTarget(name: "ArtBench", dependencies: ["ArtCore"]),
        .testTarget(name: "ArtCoreTests", dependencies: ["ArtCore"]),
    ]
)
