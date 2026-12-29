// swift-tools-version: 6.2
import PackageDescription

// PeekTran is split into two targets (same shape as OmniVoice):
//
// - `PeekTranCore`: everything UI-agnostic — the `TextTranslator` backend
//   protocol, the custom-API backend, language/direction logic, settings
//   models. Unit-tested without AppKit.
// - `PeekTran`: the menu-bar app shell (SwiftUI + AppKit panels, global
//   hot keys, screen capture).
//
// Both use Swift 5 language mode: the AppKit/ScreenCaptureKit glue ported
// from OmniVoice predates strict concurrency checking.
let package = Package(
    name: "PeekTran",
    platforms: [.macOS(.v26)],
    targets: [
        .target(
            name: "PeekTranCore",
            path: "Sources/PeekTranCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "PeekTran",
            dependencies: ["PeekTranCore"],
            path: "Sources/PeekTran",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PeekTranCoreTests",
            dependencies: ["PeekTranCore"],
            path: "Tests/PeekTranCoreTests"
        ),
    ]
)
