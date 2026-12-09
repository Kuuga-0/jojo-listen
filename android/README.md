# JoJo Listen — Android Companion (`android/`)

The pure **native Android Companion** for JoJo Listen (ADR-0003): the same
100LS study, running on a phone, kept in step with the desktop by LAN sync.
Kotlin + Jetpack Compose (Material3 styled with Night-Glass tokens, see
`ui/theme`) + Media3 ExoPlayer/MediaSessionService + Android Keystore +
`VibrationEffect` haptics. It replaces the Tauri/WebView shell on Android
entirely — no WebView anywhere.

Since T3c the app runs on the **real shared Rust core**: `MainActivity`
opens `RealUniffiBridge.open(context)` (SQLite at
`files/jojo-listen.db`, clip Mirror root at `files/media`) and hands
`UniFfiJoJoCoreClient(…)` down to the Compose UI. Compose previews and
pure-JVM unit tests keep using `InMemoryJoJoCoreClient`.

## Layout

```
app/src/main/java/com/jojo/listen/
├── core/                 # pure-JVM domain layer (the UniFFI seam)
│   ├── Domain.kt        # Clip, Step, Pass, Drill, Needs-work, sync records
│   ├── JoJoCoreClient.kt # the boundary interface (suspend, mirroring Rust)
│   ├── InMemoryJoJoCoreClient.kt  # complete fake: tests + previews
│   ├── UniFfiJoJoCoreClient.kt    # adapter: wire records ⇄ domain, on IO
│   ├── RealUniffiBridge.kt        # the real bridge over dev.jojo.listen.core
│   ├── PassTracker.kt   # ADR-0001 Step-5 pass trigger (pure state machine)
│   ├── AbLoopController.kt # A–B state machine + Step-4 Drill mode
│   ├── CueMath.kt, WordTiming.kt, EnglishWordSegmenter.kt
├── playback/            # JoJoPlaybackService (MediaSessionService),
│   │                    # PlayerEngineController (~50ms poll), PlaybackEngine seam
├── platform/            # HapticFeedbackController, LanSyncMulticastLock
├── security/             # KeystoreSecretStore — API key, Keystore ONLY
└── ui/                   # JoJoTheme + Library / Player / Settings screens

app/src/main/java/dev/jojo/listen/core/jojo_uniffi.kt   # GENERATED (git-ignored)
app/src/main/jniLibs/{arm64-v8a,x86_64}/libjojo_uniffi.so  # GENERATED (git-ignored)
```

## Building

Requirements: **JDK 17+**, an Android SDK with platform 36 (compileSdk 36,
minSdk 26, targetSdk 35), the **Android NDK** (auto-detected from
`$ANDROID_NDK_HOME` or `~/Library/Android/sdk/ndk/*`), and the **Rust
toolchains** `cargo add target aarch64-linux-android x86_64-linux-android`
(see `scripts/build-android-libs.sh`, ADR-0004). On this machine JDK 17
comes from Homebrew (`brew install openjdk@17` →
`/opt/homebrew/opt/openjdk@17`), and the SDK lives at
`~/Library/Android/sdk`. AGP 8.9.1 / Kotlin 2.0.21 / Gradle 8.14.3
(wrapper included).

```sh
cd android
printf 'sdk.dir=%s\n' "$HOME/Library/Android/sdk" > local.properties  # if missing
JAVA_HOME=/opt/homebrew/opt/openjdk@17 ./gradlew :app:compileDebugKotlin
JAVA_HOME=/opt/homebrew/opt/openjdk@17 ./gradlew :app:testDebugUnitTest :app:assembleDebug
```

`local.properties` is machine-local and git-ignored; the SDK path may also
be supplied via `ANDROID_HOME`.

## The real Rust core via UniFFI (ADR-0004)

The app talks to `core/jojo-core` (SQLite + 100LS rules + Merge/Mirror LAN
sync + the LLM client) through the Kotlin bindings UniFFI generates from
`core/jojo-uniffi`:

- **Generated, never committed** (both git-ignored, reproducible):
  `app/src/main/java/dev/jojo/listen/core/jojo_uniffi.kt` (~201 KB — the
  `dev.jojo.listen.core` package: the `JoJoCore` facade, records, enums,
  `CoreException`, the `segmentWords`/`parseSubtitle` free functions) and
  `app/src/main/jniLibs/{arm64-v8a,x86_64}/libjojo_uniffi.so`.
- **The Gradle task `generateUniffiArtifacts`** (wired into `preBuild`)
  regenerates both automatically whenever they are missing, by running
  `scripts/build-android-libs.sh` with `JOJO_PROFILE=debug` by default
  (override with `-PjojoProfile=release`). A clean clone therefore builds
  with plain `./gradlew :app:assembleDebug` — no manual step, just the
  NDK + Rust prerequisites above.
- **Committed, hand-written**: `core/RealUniffiBridge.kt` (dumb per-method
  delegation to the generated `JoJoCore`, plus the mDNS multicast lock)
  and `core/UniFfiJoJoCoreClient.kt` (all wire ⇄ domain mapping: seconds
  ⇄ milliseconds, snake-case fields, clamps, API-key-per-call, error
  translation — pure Kotlin, fully unit-tested in
  `core/UniFfiJoJoCoreClientTest`).

Manual regeneration (e.g. after changing the Rust API):

```sh
JOJO_PROFILE=debug ./scripts/build-android-libs.sh   # from the repo root
```

The JNA dependency (`net.java.dev.jna:jna@aar`) the generated bindings load
the native library through is already declared in `app/build.gradle.kts`.

## LAN sync on Android (ADR-0003)

`syncNow()` (the Library's quiet round) and the background listener session
(`MainActivity` starts it in `onStart`, stops it in `onStop`) both run in
the Rust core, under the app's `WifiManager.MulticastLock`
(`platform/LanSyncMulticastLock.kt`, non-reference-counted, released on
completion/error). Android filters multicast packets by default — without
the lock the core's mDNS browser never sees `_jojo-sync._tcp` peers on a
real device, and sync would quietly report "no peers found". The manifest
already carries `CHANGE_WIFI_MULTICAST_STATE`.

The API key for LLM analysis travels **per call** from the Android Keystore
(`KeystoreSecretStore`) into the core — never SQLite, never plain prefs.
