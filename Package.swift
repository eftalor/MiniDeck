// swift-tools-version:5.9
import PackageDescription

// Full data-race checking (as warnings, in the Swift 5 language mode).
let strict: [SwiftSetting] = [.enableExperimentalFeature("StrictConcurrency")]

let package = Package(
    name: "MiniDeck",
    platforms: [.macOS(.v14)],
    targets: [
        // Plain values and pure logic (parsers, fuzzy search, placement), testable on their own.
        .target(name: "MiniDeckCore", path: "Sources/MiniDeckCore", swiftSettings: strict),
        .executableTarget(
            name: "MiniDeck", dependencies: ["MiniDeckCore"], path: "Sources/MiniDeck",
            swiftSettings: strict
        ),
        // `swift run core-checks`: checks for MiniDeckCore. A plain executable, because the
        // Command Line Tools have neither XCTest nor a working Swift Testing (macros).
        .executableTarget(
            name: "core-checks", dependencies: ["MiniDeckCore"], path: "Sources/CoreChecks",
            swiftSettings: strict
        ),
    ]
)
