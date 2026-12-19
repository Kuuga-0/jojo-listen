// swift-tools-version: 6.0
// JoJoIOS — the native iOS Companion shell for JoJo Listen (ADR-0003 /
// ADR-0004): pure SwiftUI + AVFoundation + MediaPlayer + UIKit haptics,
// importing the shared `JoJoKit` package. Zero WebView, zero Tauri.
//
// `JoJoIOSCore` carries every screen and every protocol-backed iOS
// integration; `JoJoIOSApp` is the `@main` entry point (iOS-only, guarded
// with `#if os(iOS)` so the whole package still builds and its unit tests
// run directly via `swift test` on the macOS host).
import PackageDescription

let package = Package(
    name: "JoJoIOS",
    platforms: [
        // @Observable / Observation requires macOS 14 / iOS 17.
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "JoJoIOSCore", targets: ["JoJoIOSCore"]),
    ],
    dependencies: [
        // The shared Apple-side package (domain, playback, design system).
        .package(path: "../JoJoKit"),
    ],
    targets: [
        .target(
            name: "JoJoIOSCore",
            dependencies: [
                .product(name: "JoJoKit", package: "JoJoKit"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "JoJoIOSApp",
            dependencies: ["JoJoIOSCore"],
            // Info.plist is the app bundle's manifest (used by the future
            // Xcode project), not a package resource — keep SwiftPM away.
            exclude: ["Resources/Info.plist"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "JoJoIOSTests",
            dependencies: [
                "JoJoIOSCore",
                .product(name: "JoJoKit", package: "JoJoKit"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
