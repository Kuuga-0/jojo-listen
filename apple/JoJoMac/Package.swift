// swift-tools-version: 6.0
// JoJoMac — the pure-native macOS menubar shell for JoJo Listen
// (ADR-0004: AppKit + SwiftUI over the shared Apple-side core, zero
// WebView, zero Tauri). All testable shell logic lives in `JoJoMacCore`
// so `swift test` can drive it thoroughly; `JoJoMac` is the thin
// `NSApplication` entry point.
import PackageDescription

let package = Package(
    name: "JoJoMac",
    platforms: [
        // Matches JoJoKit (@Observable / Observation requires macOS 14).
        .macOS(.v14),
    ],
    products: [
        .library(name: "JoJoMacCore", targets: ["JoJoMacCore"]),
    ],
    dependencies: [
        // The shared Apple-side package: design system, domain seam
        // (`JoJoCoreClient`), playback, Keychain, cross-platform views.
        .package(path: "../JoJoKit"),
    ],
    targets: [
        .target(
            name: "JoJoMacCore",
            dependencies: [
                .product(name: "JoJoKit", package: "JoJoKit"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .executableTarget(
            name: "JoJoMac",
            dependencies: ["JoJoMacCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "JoJoMacTests",
            dependencies: [
                "JoJoMacCore",
                .product(name: "JoJoKit", package: "JoJoKit"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
