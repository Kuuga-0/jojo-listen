// swift-tools-version: 6.0
// JoJoKit — the shared Apple-side Swift package powering the macOS Native
// Shell (JoJoMac) and the iOS Companion Shell (JoJoIOS) for JoJo Listen.
// WebView-free: pure SwiftUI + AVFoundation + Security (Keychain).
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
        .target(
            name: "JoJoKit",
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
