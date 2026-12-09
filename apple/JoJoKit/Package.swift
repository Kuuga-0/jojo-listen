// swift-tools-version: 6.0
// JoJoKit — the shared Apple-side Swift package powering the macOS Native
// Shell (JoJoMac) and the iOS Companion Shell (JoJoIOS) for JoJo Listen.
// WebView-free: pure SwiftUI + AVFoundation + Security (Keychain).
//
// The real Rust core ships in as the prebuilt `JoJoCoreFFI` binary target
// (regenerate it with `scripts/build-apple-xcframework.sh` — see the root
// README); `JoJoCoreBindings` wraps the UniFFI-generated `JoJoCore.swift`
// (Swift 5 language mode — it is generated code), and `JoJoKit` wraps it
// again behind the `JoJoCoreClient` seam (`LiveJoJoCoreClient`).
import PackageDescription

let package = Package(
    name: "JoJoKit",
    platforms: [
        // @Observable / Observation requires macOS 14 / iOS 17.
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "JoJoKit", targets: ["JoJoKit"]),
    ],
    targets: [
        // The Rust core (`core/jojo-uniffi`), cross-compiled for
        // macOS + iOS + iOS Simulator and packaged by
        // `scripts/build-apple-xcframework.sh`. Regenerated, never committed.
        .binaryTarget(
            name: "JoJoCoreFFI",
            path: "Frameworks/JoJoCoreFFI.xcframework"
        ),
        // UniFFI-generated Swift over the FFI module. Generated code stays
        // in Swift 5 mode (Swift 6 strict concurrency is not its contract);
        // `JoJoKit` itself remains fully Swift 6.
        .target(
            name: "JoJoCoreBindings",
            dependencies: ["JoJoCoreFFI"],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        .target(
            name: "JoJoKit",
            dependencies: ["JoJoCoreBindings"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "JoJoKitTests",
            dependencies: ["JoJoKit"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
