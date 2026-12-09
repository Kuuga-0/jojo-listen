# JoJoIOS

The native **iOS Companion shell** for **JoJo Listen** — the 100LS
listening-study tool, taken to the commute (`ADR-0003`). Pure SwiftUI +
AVFoundation + MediaPlayer + UIKit haptics importing the shared
[`JoJoKit`](../JoJoKit) package: **zero WebView, zero Tauri**
(`ADR-0004`).

The Companion is the same study running on a phone — the desktop's small
library **Mirrored** wholesale over the same WiFi (Sync now), 100LS state
reconciled by field-level **Merge**, playback that survives the pocket
(background audio session + lock-screen / headset media controls), and
**pocket haptics** that mark line changes and Needs-work lines by feel
(`CONTEXT.md` "Remote").

## Layout

| Directory | Contents |
|---|---|
| `Sources/JoJoIOSCore/App/` | `CompanionContainer` (DI bundle + `makeLive(coreClient:)` factory), `CompanionCoordinator` (the two-screen flow, sync toasts, Audio/Video stage), `CompanionPlayerSession` (the player engine: playback + Now Playing + haptics + audio session wiring) |
| `Sources/JoJoIOSCore/AudioSession/` | `AudioSessionControlling` protocol + `IOSAudioSessionManager` (`AVAudioSession` `.playback`/`.spokenAudio` + Bluetooth options; headphone disconnect pauses cleanly, call interruptions pause and `.shouldResume` resumes) + the pure `InterruptionPolicy` |
| `Sources/JoJoIOSCore/NowPlaying/` | `NowPlayingPublishing` + `RemoteCommandRegistering` protocols + `IOSNowPlayingController` (`MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`) + the pure `NowPlayingMetadataBuilder` ("Step 5 · 12/100", rate 0 when paused) and `RemoteCommandRouter` (play / pause / toggle / next cue / prev cue / seek) |
| `Sources/JoJoIOSCore/Haptics/` | `CompanionHapticsProviding` protocol + `IOSHapticsEngine` (`UIImpactFeedbackGenerator`: light pulse per line, medium + 90 ms + heavy double pulse for Needs-work) + the pure `HapticCuePolicy` |
| `Sources/JoJoIOSCore/Views/` | `CompanionRootView` (NavigationStack: library → player + toasts + Settings sheet), `CompanionLibraryView` (the synced ledger + Sync now), `CompanionPlayerView` (subtitle stage, scrub + transport, the full 100LS cockpit, Video/Audio toggle), `CompanionSettingsSheet` (JoJoKit `SettingsView` + the haptics toggle) |
| `Sources/JoJoIOSApp/` | `JoJoIOSApp.swift` (`@main`, iOS-only) + `Resources/Info.plist` (`UIBackgroundModes = ["audio"]`, `NSBonjourServices = ["_jojo-sync._tcp"]`, dark appearance, bundle id `com.jojo.listen.ios`) |
| `Tests/JoJoIOSTests/` | Swift Testing suite (44 tests): Now Playing metadata + routing, haptics policy + session wiring, audio session routes + interruptions, coordinator flow / sync toasts / surface switching |
| `scripts/typecheck-ios.sh` | The mandatory iOS 17 Simulator SDK typecheck (see below) |

## The core seam

`CompanionContainer.makeLive(coreClient:)` wires the production bundle —
`KeychainStore` for API keys (never SQLite, never a file), the real
`AVAudioSession`, `MPNowPlayingInfoCenter`, and Taptic engines — over any
`any JoJoCoreClient`. Until T5 the in-memory core drives everything;
plugging in the live UniFFI bindings is one line:

```swift
CompanionContainer.makeLive(coreClient: LiveJoJoCoreClient(...))
```

Every OS integration sits behind a protocol (`AudioSessionControlling`,
`NowPlayingPublishing` / `RemoteCommandRegistering`,
`CompanionHapticsProviding`), so the entire shell — sessions, coordinator,
routing, haptics, interruption semantics — runs its unit tests on the
macOS host with recording stand-ins, while the real iOS implementations
are proven by the Simulator SDK typecheck below.

## Building & testing on this machine

Per `apple/JoJoKit/README.md` — `xcode-select` points at CommandLineTools,
so pass the macro plugin paths explicitly (both live inside the installed
Xcode 27.1):

```sh
cd apple/JoJoIOS
PLUGINS="-Xswiftc -plugin-path -Xswiftc /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
swift test $PLUGINS   # 44 tests in 4 suites
```

## iOS 17 Simulator SDK typecheck (mandatory)

`swift test` only exercises the macOS build — the `#if os(iOS)` code
(UIKit, AVAudioSession, MediaPlayer, the `@main` app) is verified by
typechecking every source file against the real iPhoneSimulator SDK:

```sh
./scripts/typecheck-ios.sh
```

Three phases (one `swiftc` invocation can't resolve cross-module imports
inline): emit `JoJoKit` as an iOS `.swiftmodule`, emit `JoJoIOSCore`
against it (a full semantic check of every core file), then typecheck
`JoJoIOSApp` against both. Zero errors, zero warnings.

## Shipping to a device

This package carries no Xcode project yet (T5 / the integration task
assembles `apple/project.yml`): create an app target that links the
`JoJoIOSCore` library, uses `Sources/JoJoIOSApp/Resources/Info.plist` as
its `INFOPLIST_FILE`, and points `CFBundleExecutable` at a binary whose
`@main` is `JoJoIOSApp` (or generate the target from this package with
`swift package generate-xcodeproj` / XcodeGen).
