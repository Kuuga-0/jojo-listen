# JoJoKit

The shared Apple-side Swift package for **JoJo Listen** — the 100LS
listening-study tool. JoJoKit powers **both** the macOS Native Shell
(`apple/JoJoMac`) and the iOS Companion Shell (`apple/JoJoIOS`),
completely free of WebView/Tauri: pure SwiftUI, AVFoundation, and the OS
Keychain.

## Layout

| Directory | Contents |
|---|---|
| `Sources/JoJoKit/Domain/` | Domain models, `JoJoCoreClient` protocol, `LiveJoJoCoreClient` (the production client over the real Rust core via UniFFI), `InMemoryJoJoCoreClient` (previews/tests), `PassTracker` (ADR-0001), `AbLoopController` (manual A–B + Step-4 Drill mode), SRT parser, word segmenter |
| `Sources/JoJoKit/DesignSystem/` | Night-Glass tokens (`DESIGN.md`) and primitives: `NightGlassSurface`, `HairlineButtonStyle`, `PillButtonStyle`, `IconActionButton`, `FlowLayout`, reduced-motion helpers |
| `Sources/JoJoKit/Security/` | `SecretStore` protocol, `KeychainStore` (Security.framework), `InMemorySecretStore` — API keys live **only** in the OS Keychain |
| `Sources/JoJoKit/Playback/` | `PlaybackController` — `AVPlayer` wrapper: rate ladder 0.5×–2×, cue stepping, audio-only ghost flag, A–B/Drill loop enforcement on 50 ms ticks, Step-5 Pass tracking, `onCueChanged` line-cross callback |
| `Sources/JoJoKit/ViewModels/` | `@MainActor @Observable` `LibraryViewModel`, `PlayerViewModel`, `SettingsViewModel` |
| `Sources/JoJoKit/Views/` | Cross-platform SwiftUI: `SubtitleOverlayView`, `AnalysisCardView`, `LearningControlsView`, `SettingsView`, `OnboardingBannerView`, `ToastOverlayView` |
| `Tests/JoJoKitTests/` | Swift Testing suite (91 tests): ADR-0001 Pass rules, A–B/Drill state machine, ViewModels, design tokens, segmentation/SRT, core contract, plus `LiveJoJoCoreClientTests` — real end-to-end Swift → UniFFI → Rust → SQLite tests |

## The core seam

`JoJoCoreClient` mirrors the Rust core's command surface. `LiveJoJoCoreClient`
is the production implementation: it wraps the UniFFI-generated `JoJoCore`
object from the `JoJoCoreFFI.xcframework` (built by
`scripts/build-apple-xcframework.sh` — run that first), hops every blocking
SQLite/LLM/network call off the main actor, passes API keys per call from
the Keychain, and exposes the LAN sync listener lifecycle.
`InMemoryJoJoCoreClient` stays the complete stand-in for previews and
unit tests.

## Building on this machine

`xcode-select` points at CommandLineTools, which lacks the SwiftUI /
Testing macro plugin dylibs. Until Xcode's license is accepted and
`xcode-select` switched to `/Applications/Xcode.app`, pass the plugin
paths explicitly (both are inside the already-installed Xcode 27.1):

```sh
cd apple/JoJoKit
PLUGINS="-Xswiftc -plugin-path -Xswiftc /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
swift build $PLUGINS
swift test $PLUGINS
```

After `sudo xcodebuild -license` + `sudo xcode-select -s
/Applications/Xcode.app/Contents/Developer`, plain `swift build && swift
test` works with no flags.

iOS compatibility is verified by typechecking every source file —
`JoJoCoreBindings` included — against Xcode's iPhoneSimulator SDK (no
license gate):

```sh
../JoJoIOS/scripts/typecheck-ios.sh
```

The package imports only SwiftUI, Foundation, AVFoundation, Security, and
Observation — no AppKit/UIKit anywhere — so both platforms compile from
one source tree. The single `#if os(macOS)` site (popover vs sheet in
`LearningControlsView`) is the only platform conditional.
