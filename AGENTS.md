# Agent Guide — JoJo Listen

JoJo Listen is a language-learning-by-listening app (the **100LS** method) built
for **covert at-work study** (an always-on-top subtitle overlay). Per
ADR-0004 the migration to **full-stack native shells over a shared Rust
core** is complete: `core/jojo-core` (pure domain logic) is exposed to
Swift/Kotlin through `core/jojo-uniffi`, and the native shells — macOS
(`apple/JoJoMac`, AppKit/SwiftUI), iOS (`apple/JoJoIOS`, SwiftUI), and
Android (`android/`, Jetpack Compose + Media3) — all run on it. There is
**zero Tauri, zero WebView, zero Node** anywhere in the repo; the legacy
Tauri/React app has been removed (T5).

## Project docs

- `PRODUCT.md` — product overview: 100LS, the two pillars, MVP scope
- `CONTEXT.md` — domain glossary (Clip, Pass, Surface, Panic, Audio-only, …)
- `DESIGN.md` — night-glass design system
- `docs/adr/` — architecture decisions; read `0004` before native-shell work
  and `0005` before BLE Remote / M5Stack DinMeter work
- `README.md` — architecture overview + exact build & test commands per
  platform

## Hard constraints (MVP guardrails)

- The **shared Rust core** (`core/jojo-core`) owns all non-UI logic (SQLite +
  migrations 001–004, Merge/Mirror/LAN sync, LLM client + cache, subtitle
  parsing + segmentation, 100LS rules, the `JoJoEngine` facade) with **zero
  UI crates**; the native shells own playback (`AVPlayer` on Apple, Media3
  ExoPlayer on Android), the OS Keychain/Keystore, menubar/tray + the three
  Surfaces, and media controls — ADR-0004 is the authority on the ownership
  boundary.
- Shells reach the core only through the per-shell client seam
  (`JoJoCoreClient` on Apple with `LiveJoJoCoreClient` as the production
  implementation, `UniFfiJoJoCoreClient` on Android) — never FFI calls in
  views or view models. Regenerate the bindings
  (`scripts/build-apple-xcframework.sh`, `scripts/build-android-libs.sh`)
  after any `core/` change; they are gitignored artifacts.
- Native shells never persist API keys — they pass them into core LLM calls
  per request from the OS Keychain/Keystore, never SQLite or a config file.
- On macOS, **one window** reshapes between Popover / Mini / Subtitle-bar
  Surfaces at runtime (`NightGlassPanel`, `NSWindow.SharingType.none` for
  content protection) — never multiple windows; playback is the platform
  player (AVPlayer / Media3 ExoPlayer), not libmpv / FFmpeg.
- State lives in SQLite (via the Rust core) and per-shell native state —
  never Redux/Zustand equivalents for global app state, never
  `localStorage`.
- The Xcode project is generated (`apple/project.yml` via XcodeGen) and the
  Info.plists are generated from the spec — never hand-edit
  `apple/JoJo.xcodeproj` (gitignored) or the plists.

- The **M5Stack DinMeter Remote** (`firmware/m5dinmeter/`, PlatformIO ESP32-S3)
  speaks the frozen bidirectional BLE GATT v1 protocol defined in ADR-0005 and
  `core/jojo-core/src/remote/`; iOS (`apple/JoJoIOS`) and Android (`android/`)
  both connect as BLE Centrals. Any protocol change must update Rust, C++,
  Swift, and Kotlin codecs together.

See `docs/adr/0004-full-stack-native-shells-over-rust-core.md` and
`docs/adr/0005-ble-remote-m5stack-dinmeter.md` for the full architecture, the
UniFFI API contract, the BLE GATT v1 protocol, and the build scripts.
