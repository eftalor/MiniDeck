// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MiniDeck",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(
        name: "MiniDeck", path: "Sources/MiniDeck",
        // Full data-race checking (as warnings, in the Swift 5 language mode).
        swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
    )]
)
