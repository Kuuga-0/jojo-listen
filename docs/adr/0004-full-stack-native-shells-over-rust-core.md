# Full-stack native shells over a shared Rust core (no WebView)

The desktop app is a Tauri 2 + React menubar app, and ADR-0003 committed us to a
mobile Companion with no Tauri mobile scaffold. We decided to replace the
WebView layer **entirely**: every surface — macOS (AppKit/SwiftUI), iOS
(SwiftUI), Android (Jetpack Compose + Media3) — becomes a **thin native shell**
over one **shared Rust core**, `core/jojo-core`, exposed to Swift and Kotlin
through UniFFI (`core/jojo-uniffi`). The WebView stops being an app platform and
the Rust that already carries the product (SQLite, Merge/Mirror/sync, LLM,
subtitles, 100LS rules) becomes the product.

Why: a WebView is the wrong shell for a menubar/tray covert-study app —
`NSWindow.SharingType.none`, click-through, global shortcuts, lock-screen media
controls, and haptics are all native APIs the web layer wrapped awkwardly; a
separate React Native/Flutter shell would fork the UI stack three ways while
reimplementing the same domain; and the sync engine (ADR-0003) is already pure
Rust, so the least-duplicated architecture is one Rust core plus three thin
shells that each feel at home on their platform. Recorded because it is
expensive to reverse: it re-homes all persistence/logic code, reshapes the
repo layout, and retires the Tauri app (T5 removes `src/` + `src-tauri/`).

## Monorepo layout

    Cargo.toml                  # workspace: core/jojo-core + core/jojo-uniffi
    core/jojo-core/             # the shared domain engine (zero UI)
      migrations/               # 001–004, byte-identical to the Tauri app's
      src/db/                   # SQLite: CRUD, clip_state merge metadata
      src/sync/                 # merge, mirror, two-phase sync, mDNS discovery
      src/llm/                   # reqwest(rustls) client + cache + prompts
      src/subtitle/             # SRT/ASS/VTT parser, segmenter, cue lookup
      src/study/                # Step/SubtitleMode, PassTracker, AB loop, Drill, rates
      src/engine.rs             # JoJoEngine facade (thread-safe)
    core/jojo-uniffi/           # UniFFI bridge: JoJoCore object + records/enums
      src/bin/uniffi-bindgen.rs # cargo-run bindgen binary (no global CLI needed)
    apple/                      # JoJoKit (shared Swift package), JoJoMac
                                # (macOS), JoJoIOS (iOS), project.yml (XcodeGen)
    android/                    # Jetpack Compose + Media3 shell
    scripts/                    # build-apple-xcframework.sh, build-android-libs.sh
    .github/workflows/ci.yml    # rust-core + apple-shells + android-shell jobs

## Ownership boundary

**The Rust core owns** (in `core/jojo-core`): SQLite persistence + migrations
001–004; field-level Merge + Mirror + LAN mDNS/TCP sync (`merge`, `mirror`,
`sync`, `discovery` — unchanged wire protocol); the LLM HTTP client
(`reqwest`, `default-features = false`, `rustls-tls` so it cross-compiles to
iOS/Android without OpenSSL) + prompt building + the SQLite `llm_cache`
(including the ADR-0002 hybrid Native translation); subtitle parsing
(SRT, ASS/SSA, VTT) and CJK/Latin word segmentation; the pure 100LS domain
logic (Step 1–5 advisory defaults, the ADR-0001 Pass tracker, Drill mode +
A–B loop state machines, playback-rate helpers); and the `JoJoEngine` facade
that wraps it all behind one thread-safe object.

**The native shells own** (T2–T4): video/audio playback (`AVPlayer` on Apple,
Media3 ExoPlayer on Android); the OS Keychain/Keystore for API keys — sourced
by the shell and passed into core LLM calls **per request**, never persisted;
the macOS menubar/tray + the three window Surfaces (Popover / Mini /
Subtitle-bar) with `NSWindow.SharingType.none`, click-through, and the global
shortcuts (Panic, Audio-only); mobile lock-screen/headset media controls,
haptics, and file import dialogs.

## UniFFI API contract

`core/jojo-uniffi` (uniffi 0.29, proc-macro mode, namespace `jojo_uniffi`)
exports one object plus plain data:

- **Object `JoJoCore`** (constructed with `new(db_path, media_dir)` or
  `new_in_memory()`): clip import (`import_clip` + adjacent-subtitle discovery,
  `attach_subtitle_file`/`attach_subtitle_content`), `list_clips` /
  `get_clip`, onboarding (`is_first_launch`, `mark_onboarding_shown`),
  settings (`get_setting`/`set_setting`), learning state
  (`set_clip_step`, `increment_pass`, `set_pass_count`, `set_pass_target`,
  `increment_drill`/`increment_drill_by`, `set_needs_work`,
  `get_line_progress`), progress (`save_progress`, `get_progress`),
  A–B loops (`insert_ab_loop`, `delete_ab_loop`, `get_ab_loops`), LLM
  (`analyze_sentence`, `analyze_word`, `translate_native_lines` — each with a
  per-call `api_key`), and sync (`sync_now`, `start_sync_listener`,
  `stop_sync_listener`).
- **Handle objects** the shells tick from player callbacks: `PassTrackerHandle`
  (ADR-0001 continuity guard), `AbLoopHandle` (manual loop state machine,
  `tick()` returns a `LoopAction`), `DrillModeHandle` (Step-4 auto-locked
  loop; `move_next`/`move_prev`/`leave` emit a `DrillDeparture` — the cue index
  + wrap count to record as the line's Drill count).
- **Records**: `ClipSummary`, `SubtitleTrack`, `SubtitleCue`, `WordToken`,
  `LineProgress`, `WatchProgress`, `AbLoop`, `LlmResponse` (+ `UsageContext`,
  `GrammarNote`, `VocabularyItem`), `LlmConfig`, `SyncRoundOutcome`
  (peers found / clips merged / mirrored in / mirrored out / errors / status),
  `DrillDeparture`, `DrillMove`.
- **Enums**: `CoreError` (Database/Io/Llm/Sync/InvalidInput/NotFound),
  `StudyStep` (1–5), `SubtitleMode` (Off/Native/Target/Dual), `SubtitleFormat`
  (Srt/Ass/Vtt), `SubtitleRole` (Native/Target), `AbLoopStatus`,
  `LoopAction`.
- **Free functions**: `parse_subtitle`, `detect_subtitle_format`,
  `segment_words`, `find_cue_at_time`/`find_next_cue`/`find_prev_cue`,
  `default_subtitle_mode_for_step`, `cycle_subtitle_mode`,
  `playback_rates`/`next_playback_rate`/`prev_playback_rate`/
  `clamp_playback_rate`, `pass_tracking_constants`.

## Compatibility

The SQLite schema (migrations 001–004) and the LAN sync wire protocol
(ADR-0003: mDNS `_jojo-sync._tcp`, the two-phase States→Clips exchange, the
content-hash Clip identity) are preserved **exactly** from the Tauri app, so
the native macOS shell and the Companions interoperate on the same databases
and the same LAN — and a database created by the old desktop keeps working.
The LLM cache keys keep the frontend's DJB2 hash (UTF-16 code units, JS
signed-hex formatting) and `native:<text>` scheme so existing cached rows
stay valid.

_Considered options:_ keep Tauri + ship Tauri mobile (rejected: WebView is the
poor fit the move exists to fix, and the tray/overlay/lock-screen surfaces
fight it); React Native / Flutter everywhere (rejected: three-platform shell
fidelity *and* a JS bridge over the Rust core — the worst of both); Rust UI
frameworks like egui/iced (rejected: menubar, media sessions, and keychain
integration still need per-platform native glue, and the UI toolkits are far
from AppKit/Compose parity for a polished consumer app).

_Consequences:_ three shells must be written and kept in step (the shared
core is what keeps that cost flat); playback lives per-platform (AVPlayer /
Media3) which is the correct seam anyway; the Tauri app was removed from the
tree in T5 (no WebView, no Node anywhere in the repo); `uniffi-bindgen`
ships as a crate binary so nobody installs a global CLI; builds need the
Android NDK for `.so` targets and Xcode for the `.xcframework`, scripted
once in `scripts/`.

_Status (complete — T1 through T5):_ the migration is finished. `core/jojo-core`
ports the full non-UI logic with its tests (277 passing: db, merge/mirror/sync,
subtitles, segmenter, study rules, LLM cache keys — desktop-compatible) and
`core/jojo-uniffi` generates clean Swift (`JoJoCoreBindings` over the
`JoJoCoreFFI` binary target) and Kotlin (`dev.jojo.listen.core`) bindings,
cross-compiling for `aarch64-apple-darwin`, `aarch64-apple-ios`,
`aarch64-apple-ios-sim`, `aarch64-linux-android`, and `x86_64-linux-android`.
All three shells ship and run on the **real** core: JoJoMac (macOS, 61 tests)
opens `LiveJoJoCoreClient.openDefault()` and anchors the LAN sync listener;
JoJoIOS (44 tests + the iOS Simulator SDK typecheck) and the Android shell
(gradle unit tests) run the same client over their own adapters. JoJoKit's
91-test suite includes 14 end-to-end Swift → UniFFI → Rust → SQLite tests of
the live client. `apple/project.yml` (XcodeGen) defines both app targets, and
CI (`.github/workflows/ci.yml`) exercises the Rust core, the Apple shells, and
the Android shell on every push. The Tauri/React/WebView/Node tree is deleted.
