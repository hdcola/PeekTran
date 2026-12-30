// swift-tools-version: 6.2
import Foundation
import PackageDescription

// PeekTran is split into two targets (same shape as OmniVoice):
//
// - `PeekTranCore`: everything UI-agnostic — the `TextTranslator` backend
//   protocol, the custom-API and local-model (llama.cpp) backends,
//   model download, language/direction logic, settings models. Unit-tested without AppKit.
// - `PeekTran`: the menu-bar app shell (SwiftUI + AppKit panels, global
//   hot keys, screen capture).
//
// Both use Swift 5 language mode: the AppKit/ScreenCaptureKit glue ported
// from OmniVoice predates strict concurrency checking.
// The local-model backend runs HY-MT1.5 in-process through llama.cpp's C ABI.
// `CLlamaCpp` is a header-only shim over `third_party/llama.cpp`, which is NOT
// committed: `Scripts/setup_third_party.sh` clones the pinned commit and
// builds `libllama.dylib` (+ ggml) into `third_party/llama.cpp/build/bin`.
// SwiftPM has no optional native dependency, so building the package at all
// requires that to have run once. `Scripts/build_app.sh` copies the dylibs
// into the .app and rewrites the rpath so the bundle is self-contained.
let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let llamaCppRoot = packageDir.appendingPathComponent("third_party/llama.cpp")
let llamaCppInclude = llamaCppRoot.appendingPathComponent("include").path
// llama.h includes ggml.h, which lives in a separate include tree.
let ggmlInclude = llamaCppRoot.appendingPathComponent("ggml/include").path
let llamaCppLibDir = llamaCppRoot.appendingPathComponent("build/bin").path
let llamaCppIncludeFlags = ["-I", llamaCppInclude, "-I", ggmlInclude]
let llamaCppSwiftIncludeFlags = ["-Xcc", "-I", "-Xcc", llamaCppInclude, "-Xcc", "-I", "-Xcc", ggmlInclude]

let package = Package(
    name: "PeekTran",
    platforms: [.macOS(.v26)],
    targets: [
        .target(
            name: "CLlamaCpp",
            cSettings: [.unsafeFlags(llamaCppIncludeFlags)]
        ),
        .target(
            name: "PeekTranCore",
            dependencies: ["CLlamaCpp"],
            path: "Sources/PeekTranCore",
            cSettings: [.unsafeFlags(llamaCppIncludeFlags)],
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .unsafeFlags(llamaCppSwiftIncludeFlags),
            ],
            linkerSettings: [
                .linkedLibrary("llama"),
                .unsafeFlags(["-L", llamaCppLibDir, "-Xlinker", "-rpath", "-Xlinker", llamaCppLibDir]),
            ]
        ),
        .executableTarget(
            name: "PeekTran",
            dependencies: ["PeekTranCore"],
            path: "Sources/PeekTran",
            // unsafeFlags on dependencies don't propagate: the module map for
            // CLlamaCpp needs the include paths again in every dependent target.
            cSettings: [.unsafeFlags(llamaCppIncludeFlags)],
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .unsafeFlags(llamaCppSwiftIncludeFlags),
            ]
        ),
        .testTarget(
            name: "PeekTranCoreTests",
            dependencies: ["PeekTranCore"],
            path: "Tests/PeekTranCoreTests",
            cSettings: [.unsafeFlags(llamaCppIncludeFlags)],
            swiftSettings: [.unsafeFlags(llamaCppSwiftIncludeFlags)]
        ),
    ]
)
