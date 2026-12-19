# JoJo Listen

A language-learning-by-listening app for the **100LS** method, built for
**covert at-work study**: a menubar/tray utility whose single window
reshapes between a Popover library, a Mini player, and an always-on-top
click-through Subtitle-bar — with a boss-key Panic, an audio-only ghost
mode, and LLM analysis of any tapped line. The same study continues on
the phone (the **Companion**) over local-first LAN sync. See
`PRODUCT.md` and `CONTEXT.md` for the product and its domain words.

## Architecture

Full-stack native shells over one shared Rust core (ADR-0004) — **zero
WebView, zero Tauri, zero Node**:

```
core/jojo-core       the domain engine: SQLite (migrations 001–004),
                     field-level Merge + Mirror + LAN mDNS/TCP sync,
                     LLM client + cache, SRT/ASS/VTT parsing + CJK/Latin
                     word segmentation, the 100LS rules (Step 1–5, Pass
                     tracker, Drill mode, A–B loop), JoJoEngine facade
core/jojo-uniffi     UniFFI bridge: the JoJoCore object + records/enums,
                     exposed to Swift and Kotlin
apple/               JoJoKit — the shared Swift package (domain seam,
                     design system, AVPlayer playback, Keychain)
                       JoJoMac — the macOS menubar shell (AppKit/SwiftUI,
                       one reshaping NightGlassPanel, Carbon shortcuts)
                       JoJoIOS — the iOS Companion shell (SwiftUI, Now
                       Playing, background audio, haptics)
                       project.yml — the XcodeGen spec for both apps
android/             the Android Companion (Jetpack Compose + Media3
                     ExoPlayer, Keystore, VibrationEffect haptics, BLE Remote)
firmware/m5dinmeter/ M5Stack DinMeter (ESP32-S3) bidirectional BLE GATT v1
                     Remote firmware (PlatformIO + NimBLE + Night-Glass TFT)
scripts/             cross-compile + packaging for both FFI targets
.github/workflows/   CI: rust-core, apple-shells, android-shell, dinmeter-firmware
```

**Ownership boundary:** the Rust core owns all non-UI logic; the shells
own playback (`AVPlayer` / Media3), the OS Keychain/Keystore (API keys
are passed into core LLM calls **per request** — never stored), the tray
and the three Surfaces, and media controls. Read
`docs/adr/0004-full-stack-native-shells-over-rust-core.md` for the full
contract.

Data lives in SQLite via the core — on macOS at
`~/Library/Application Support/JoJoListen/jojo-listen.db` (media under
`…/JoJoListen/media`), on iOS/Android inside the app sandbox.

## Building & testing

### 1. The Rust core

```sh
cargo test --workspace                       # the full core suite
cargo test -p jojo-core --lib -- --ignored   # real TCP + mDNS sync tests
cargo clippy --workspace --all-targets
```

### 2. The Apple shells (macOS + iOS)

First materialize the Rust core as an XCFramework + Swift bindings
(regenerated artifacts, gitignored):

```sh
JOJO_PROFILE=debug ./scripts/build-apple-xcframework.sh --all-targets
```

Then test every package — JoJoKit's suite includes end-to-end
Swift → UniFFI → Rust → SQLite tests of `LiveJoJoCoreClient`:

```sh
cd apple/JoJoKit && swift test
cd apple/JoJoMac && swift build && swift test
cd apple/JoJoIOS && swift test && ./scripts/typecheck-ios.sh
```

And generate the Xcode project from the declarative spec:

```sh
xcodegen generate --spec apple/project.yml   # writes apple/JoJo.xcodeproj (gitignored)
```

> **Local workaround (unaccepted Xcode license):** if
> `sudo xcodebuild -license` has not been run, `swift build`/`swift test`
> cannot find the SwiftUI/Observation macro plugins. Pass them explicitly:
>
> ```sh
> PLUGINS="-Xswiftc -plugin-path -Xswiftc /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
> swift test $PLUGINS
> ```
>
> After accepting the license (and `sudo xcode-select -s
> /Applications/Xcode.app/Contents/Developer`), plain `swift test` works.
> `scripts/build-apple-xcframework.sh` is unaffected either way (it falls
> back to SDKROOT paths).

### 3. The Android shell

Cross-compile the Rust core to JNI libraries + Kotlin bindings (needs an
NDK, auto-detected from `$ANDROID_NDK_HOME` or
`~/Library/Android/sdk/ndk/*`):

```sh
JOJO_PROFILE=debug ./scripts/build-android-libs.sh

cd android
JAVA_HOME=/opt/homebrew/opt/openjdk@17 ./gradlew :app:testDebugUnitTest :app:compileDebugKotlin :app:assembleDebug

# the real Rust core is inside the APK:
unzip -l app/build/outputs/apk/debug/app-debug.apk | grep libjojo_uniffi.so
```

### 4. The M5Stack DinMeter Remote firmware

The pocket/desk BLE Remote (`firmware/m5dinmeter/`, ADR-0005) runs on ESP32-S3
(`M5DinMeter`) via PlatformIO and speaks the frozen bidirectional BLE GATT v1
protocol with both the iOS and Android Companions:

```sh
cd firmware/m5dinmeter
pio test -e native        # pure C++17 host unit tests (protocol, gestures, display, feedback)
pio run -e m5dinmeter     # compile ESP32-S3 firmware
pio run -e m5dinmeter -t upload
```

## Regenerated, never committed

`apple/JoJoKit/Frameworks/JoJoCoreFFI.xcframework`,
`apple/JoJoKit/Sources/JoJoCoreBindings/JoJoCore.swift`,
`android/app/src/main/jniLibs/**.so`, and
`android/app/src/main/java/dev/**` are build artifacts of the two
scripts above — rerun them after any `core/` change. Fresh checkouts
must run the scripts before `swift test` / `./gradlew` will build.
