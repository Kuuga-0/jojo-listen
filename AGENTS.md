# Agent Guide — JoJo Listen

JoJo Listen is a language-learning-by-listening app (the **100LS** method) built
for **covert at-work study** (an always-on-top subtitle overlay). As of
ADR-0004 the app is migrating from the Tauri 2 + React desktop to **full-stack
native shells over a shared Rust core**: `core/jojo-core` (pure domain logic)
exposed to Swift/Kotlin through `core/jojo-uniffi`, with native shells in
`apple/` (macOS JoJoMac, iOS JoJoIOS) and `android/` being built next. Until
the migration completes, `src/` + `src-tauri/` are the **legacy reference** —
read them to port behaviors; do not extend them; T5 removes them.

## Project docs

- `PRODUCT.md` — product overview: 100LS, the two pillars, MVP scope
- `CONTEXT.md` — domain glossary (Clip, Pass, Surface, Panic, Audio-only, …)
- `DESIGN.md` — night-glass design system
- `docs/adr/` — architecture decisions; read `0004` before native-shell work
- `docs/frontend/` — legacy Tauri frontend guidelines (still the reference for
  porting UI behavior; the native shells are new code, not React ports).

## Hard constraints (MVP guardrails)

- The **shared Rust core** (`core/jojo-core`) owns all non-UI logic (SQLite +
  migrations 001–004, Merge/Mirror/LAN sync, LLM client + cache, subtitle
  parsing + segmentation, 100LS rules, the `JoJoEngine` facade) with **zero
  Tauri crates**; the native shells own playback (`AVPlayer` / Media3), the
  Keychain/Keystore, menubar/tray + the three Surfaces, and media controls —
  ADR-0004 is the authority on the ownership boundary.
- The legacy Tauri app (`src/`, `src-tauri/`) is frozen reference — port from
  it, don't grow it; final removal is T5.
- Native shells never persist API keys — they pass them into core LLM calls
  per request from the OS Keychain/Keystore, never SQLite or a config file.
- On macOS, one window reshapes between Popover / Mini / Subtitle-bar Surfaces
  at runtime — never multiple windows; playback is the platform player
  (AVPlayer / Media3), not libmpv / FFmpeg.
- State lives in SQLite (via the Rust core) and per-shell native state — never
  Redux/Zustand equivalents for global app state, never `localStorage`.

See `docs/adr/0004-full-stack-native-shells-over-rust-core.md` for the full
architecture, the UniFFI API contract, and the build scripts.
