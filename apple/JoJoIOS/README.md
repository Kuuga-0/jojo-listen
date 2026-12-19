# JoJoIOS

The native **iOS Companion shell** for **JoJo Listen** — the 100LS
listening-study tool, taken to the commute (`ADR-0003`). Pure SwiftUI +
AVFoundation + MediaPlayer + UIKit haptics importing the shared
[`JoJoKit`](../JoJoKit) package: **zero WebView, zero Tauri**
(`ADR-0004`).

The Companion is the same study running on a phone — the desktop's small
library **Mirrored** wholesale over the same WiFi (Sync now), 100LS state
reconciled by field-level **Merge**, playback that survives the pocket
(background audio session + lock-screen / headset media controls),
**pocket haptics** that mark line changes and Needs-work lines by feel,
and the **JoJo Remote** — hands-free BLE control from the M5Stack DinMeter
while the phone rides in the pocket (`CONTEXT.md` "Remote").

## Layout

| Directory | Contents |
|---|---|
| `Sources/JoJoIOSCore/App/` | `CompanionContainer` (DI bundle + `openLive()` / `makeLive(coreClient:)` factories), `CompanionCoordinator` (the two-screen flow, sync toasts, Audio/Video stage), `CompanionPlayerSession` (the player engine: playback + Now Playing + haptics + audio session wiring) |
| `Sources/JoJoIOSCore/AudioSession/` | `AudioSessionControlling` protocol + `IOSAudioSessionManager` (`AVAudioSession` `.playback`/`.spokenAudio` + Bluetooth options; headphone disconnect pauses cleanly, call interruptions pause and `.shouldResume` resumes) + the pure `InterruptionPolicy` |
| `Sources/JoJoIOSCore/NowPlaying/` | `NowPlayingPublishing` + `RemoteCommandRegistering` protocols + `IOSNowPlayingController` (`MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`) + the pure `NowPlayingMetadataBuilder` ("Step 5 · 12/100", rate 0 when paused) and `RemoteCommandRouter` (play / pause / toggle / next cue / prev cue / seek) |
| `Sources/JoJoIOSCore/Haptics/` | `CompanionHapticsProviding` protocol + `IOSHapticsEngine` (`UIImpactFeedbackGenerator`: light pulse per line, medium + 90 ms + heavy double pulse for Needs-work) + the pure `HapticCuePolicy` |
| `Sources/JoJoIOSCore/Remote/` | The JoJo Remote (M5Stack DinMeter) over BLE: `RemoteProtocol` (the frozen little-endian GATT contract v1 — CMD / STATE / FEEDBACK packets, `SeqDeduplicator`), `BleRemoteTransport` (+ `CoreBluetoothRemoteTransport`, the real `CBCentralManager` central; `RecordingBleRemoteTransport` on the host), `RemoteController` (seq-deduped command routing onto the cockpit, coalesced STATE pushes, pocket feedback in lockstep with cue crossings / drill wraps / earned passes) |
| `Sources/JoJoIOSCore/Views/` | `CompanionRootView` (NavigationStack: library → player + toasts + Settings sheet + the remote bootstrap task), `CompanionLibraryView` (the synced ledger + Sync now), `CompanionPlayerView` (subtitle stage, scrub + transport, the full 100LS cockpit, Video/Audio toggle, the quiet JoJo Remote status pill), `CompanionSettingsSheet` (JoJoKit `SettingsView` + the haptics toggle + the Remote section: status, battery, Connect / Disconnect, auto-connect) |
| `Sources/JoJoIOSApp/` | `JoJoIOSApp.swift` (`@main`, iOS-only) + `Resources/Info.plist` (`UIBackgroundModes = ["audio", "bluetooth-central"]`, `NSBluetoothAlwaysUsageDescription`, `NSBonjourServices = ["_jojo-sync._tcp"]`, dark appearance, bundle id `com.jojo.listen.ios`) |
| `Tests/JoJoIOSTests/` | Swift Testing suite (82 tests): Now Playing metadata + routing, haptics policy + session wiring, audio session routes + interruptions, coordinator flow / sync toasts / surface switching, the byte-for-byte BLE protocol + every remote opcode routed through the real cockpit |
| `scripts/typecheck-ios.sh` | The mandatory iOS 17 Simulator SDK typecheck (see below) |

## The core seam

`CompanionContainer.openLive()` wires the production bundle — the **live
Rust core** (`LiveJoJoCoreClient.openDefault()`, SQLite in the sandbox's
Application Support directory), `KeychainStore` for API keys (never
SQLite, never a file), the real `AVAudioSession`, `MPNowPlayingInfoCenter`,
and Taptic engines — over `any JoJoCoreClient`. The `@main` entry ties the
LAN sync listener to the scene phase (active → listening, background →
stopped); previews and the macOS-host unit tests keep
`InMemoryJoJoCoreClient` through `makeLive(coreClient: nil)`.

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
swift test $PLUGINS   # 82 tests in 5 suites
```

## iOS 17 Simulator SDK typecheck (mandatory)

`swift test` only exercises the macOS build — the `#if os(iOS)` code
(UIKit, AVAudioSession, MediaPlayer, the `@main` app) is verified by
typechecking every source file against the real iPhoneSimulator SDK:

```sh
./scripts/typecheck-ios.sh
```

Four phases (one `swiftc` invocation can't resolve cross-module imports
inline): emit `JoJoCoreBindings` as an iOS `.swiftmodule` (the `JoJoCoreFFI`
C module made visible through the xcframework's module map), emit
`JoJoKit` against it, emit `JoJoIOSCore` against both (a full semantic
check of every core file, CoreBluetooth included), then typecheck
`JoJoIOSApp` against all three. Zero errors, zero warnings.

## Shipping to a device

The Xcode project is generated from the declarative spec — never
hand-built:

```sh
xcodegen generate --spec apple/project.yml   # from the repo root
```

That writes `apple/JoJo.xcodeproj` with the `JoJoIOS` app target (iOS
17.0, `INFOPLIST_FILE` = `Sources/JoJoIOSApp/Resources/Info.plist`,
generated from the spec): open it, select a device, and Run. The
`JoJoMac` target lives in the same project.
