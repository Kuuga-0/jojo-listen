# JoJo Listen — Android Companion (`android/`)

The pure **native Android Companion** for JoJo Listen (ADR-0003): the same
100LS study, running on a phone, kept in step with the desktop by LAN sync.
Kotlin + Jetpack Compose (Material3 styled with Night-Glass tokens, see
`ui/theme`) + Media3 ExoPlayer/MediaSessionService + Android Keystore +
`VibrationEffect` haptics. It replaces the Tauri/WebView shell on Android
entirely — no WebView anywhere.

## Layout

```
app/src/main/java/com/jojo/listen/
├── core/                 # pure-JVM domain layer (the UniFFI seam)
│   ├── Domain.kt        # Clip, Step, Pass, Drill, Needs-work, sync records
│   ├── JoJoCoreClient.kt # the boundary interface (suspend, mirroring Rust)
│   ├── InMemoryJoJoCoreClient.kt  # complete fake: tests + previews
│   ├── UniFfiJoJoCoreClient.kt    # T5 adapter shell + UniffiBridge seam
│   ├── PassTracker.kt   # ADR-0001 Step-5 pass trigger (pure state machine)
│   ├── AbLoopController.kt # A–B state machine + Step-4 Drill mode
│   ├── CueMath.kt, WordTiming.kt, EnglishWordSegmenter.kt
├── playback/            # JoJoPlaybackService (MediaSessionService),
│   │                    # PlayerEngineController (~50ms poll), PlaybackEngine seam
├── platform/            # HapticFeedbackController (VibratorManager/Vibrator)
├── security/             # KeystoreSecretStore — API key, Keystore ONLY
└── ui/                   # JoJoTheme + Library / Player / Settings screens
```

## Building

Requirements: **JDK 17+** and an Android SDK with platform 36 (compileSdk 36,
minSdk 26, targetSdk 35). On this machine JDK 17 comes from Homebrew
(`brew install openjdk@17` → `/opt/homebrew/opt/openjdk@17`), and the SDK
lives at `~/Library/Android/sdk`. AGP 8.9.1 / Kotlin 2.0.21 / Gradle 8.14.3
(wrapper included).

```sh
cd android
printf 'sdk.dir=%s\n' "$HOME/Library/Android/sdk" > local.properties  # if missing
JAVA_HOME=/opt/homebrew/opt/openjdk@17 ./gradlew :app:compileDebugKotlin
JAVA_HOME=/opt/homebrew/opt/openjdk@17 ./gradlew :app:testDebugUnitTest
```

`local.properties` is machine-local and git-ignored; the SDK path may also be
supplied via `ANDROID_HOME`.

## The UniFFI seam (T1 / T5)

Until the Rust core's bindings land, the app runs on
`InMemoryJoJoCoreClient` (seeded demo library). T5 wires the real core by
implementing `UniFfiJoJoCoreClient.UniffiBridge` over
`uniffi.jojo_uniffi.JoJoCore` and switching the `remember` in `ui/JoJoApp.kt`
to `UniFfiJoJoCoreClient(UniffiBridgeImpl(...))` — one file, one line; every
mapping in between is already implemented and unit-tested
(`UniFfiJoJoCoreClientTest`). The `net.java.dev.jna:jna@aar` dependency the
generated bindings need is already declared.

## Sync note

Sync itself (`syncNow`) is a desktop-side engine today (ADR-0003): the
Companion calls it over the seam and renders the quiet
`peers · merged · mirrored` summary. LAN transport client work arrives with
the Rust core integration (T5).
