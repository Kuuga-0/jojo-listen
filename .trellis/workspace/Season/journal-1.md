# Journal - Season (Part 1)

> AI development session journal
> Started: 2026-05-20

---

## Session 1: Migrate .sisyphus → .trellis

**Date**: 2026-05-20
**Task**: workflow-migration
**Branch**: `master`

### Summary

Migrated the prior `.sisyphus` planning/notepad system into the new `.trellis` workflow. Plan and per-task implementation notes preserved under `.trellis/tasks/jojo-listen-desktop/`.

### Main Changes

- Created `.trellis/tasks/jojo-listen-desktop/` with `prd.md` (original plan, 1398 lines), `notes.md` (full wave-by-wave learnings, 546 lines), and `task.json` (status=completed, commit=f1c051e).
- Backfilled prior MVP work as Sessions 2-3 below (Wave 1 + Wave 2 summaries derived from notes.md).
- Removed `.sisyphus/` directory after migration.

### Status

[OK] **Completed**

---

## Session 2: Wave 1 — Foundation + Validation (backfilled)

**Date**: 2026-04-21 → 2026-04-22 (approx, 13 sisyphus sessions)
**Task**: jojo-listen-desktop
**Branch**: `master`
**Commit**: `2fee51c feat(core): JoJo Listen MVP - Wave 1 foundation`

### Summary

Built the project scaffold and five Wave-1 foundation modules: Tauri v2 + Vitest setup, SQLite schema/migrations, LLM API proxy, subtitle parser (SRT+ASS), HTML5 video playback demo, plus keyboard-shortcut system and word segmentation pulled forward from Wave 2.

### Main Changes

- **T1 Scaffold**: Tauri v2 frameless window (alwaysOnTop, minWidth:320, minHeight:200, CSP with http/https); Cargo plugins: fs, dialog, sql, keychain, global-shortcut, window-state; Vitest + jsdom + RTL.
- **T2 SQLite**: `src-tauri/src/db/{mod,migrations,models}.rs` + `migrations/001_initial.sql`. Tables: videos, subtitles, watch_progress, llm_cache, ab_loops, settings. rusqlite (bundled) for backend; tauri-plugin-sql for frontend.
- **T3 LLM proxy**: `src-tauri/src/llm/` — `analyze_sentence` Tauri command, retry w/ exponential backoff (1s→2s→4s→8s, max 10s), 30s timeout, OpenAI-compatible chat completion, JSON `response_format`. API key fetched from keychain on JS side and passed as parameter.
- **T4 Subtitle parser**: `src/lib/subtitle/parser.ts` — `parseSubtitle()`, `parseSRT()`, `parseASS()`, `detectSubtitleFormat()`, `stripHtmlTags()`, `stripBOM()`. ASS Format-line aware; SRT comma-ms vs ASS dot-cs handled. 82 tests.
- **T5 Video demo**: `src-tauri/src/lib.rs` `convert_file_src` using `asset://localhost/` protocol (Tauri v2 doesn't expose `PathResolver::convert_file_src` as static); `src/components/VideoDemo.tsx`; 13 tests for `convertFileSrc` + `PLAYBACK_RATES`.
- **T8 Keyboard shortcuts**: `src/hooks/useKeyboardShortcuts.ts` — 15 callbacks, ref-stable listeners, OSD with 2s auto-dismiss, Escape always active even in inputs. Mapping: Space play/pause, ←/→ ±5s, ↑/↓ prev/next cue, 1-4 A/B/toggle/clear, [/] speed −/+, Esc, s, t, `,`. 35 tests.
- **T9 Word segmentation**: `src/lib/subtitle/segmenter.ts` — `Intl.Segmenter` primary + char-by-char fallback. Contraction re-merge ("don't"), greedy hyphen chaining, decimal merge. 55 tests.

### Key Findings (consolidated)

- Tauri v2 `convert_file_src` must use `asset://localhost/` protocol directly — `PathResolver::convert_file_src` is not a static method.
- `tauri-plugin-keychain` permissions are `keychain:allow-get-item` / `allow-save-item` / `allow-remove-item` (the bare `allow-get` form is wrong).
- `Intl.Segmenter` types are not in ES2020 lib → access via `(Intl as any)['Segmenter']`.
- `setIgnoreCursorEvents` bug #11052 worked around with `decorations: false`.
- Vitest needs explicit `include` patterns for every new test directory (`src/lib/**`, `src/hooks/**`, `src/components/**`).

### Testing

- [OK] `cargo test --lib -- llm::` — 14 tests
- [OK] `npx vitest run` — 167 tests total at end of Wave 1

### Status

[OK] **Completed**

---

## Session 3: Wave 2 — Core Modules + UI (backfilled)

**Date**: 2026-04-22 → 2026-05-19 (approx, 10 sisyphus sessions)
**Task**: jojo-listen-desktop
**Branch**: `master`
**Commit**: `f1c051e feat(mvp): JoJo Listen MVP complete - all 13 features implemented`

### Summary

Completed all remaining MVP modules: video player + import flow, subtitle renderer (4 display modes), A-B loop + playback speed, LLM analysis card, subtitle-click → analysis hook, settings panel (LLM/keys/display tabs), dark frosted-glass theme system, stealth dual-mode.

### Main Changes

- **T6 VideoPlayer**: `src/components/VideoPlayer.tsx` + `src/hooks/useVideoSync.ts`. Dialog-based import (.mp4/.webm/.mkv, .srt/.ass); state machine idle→playing↔paused→ended; `useImperativeHandle` exposes play/pause/seek/setPlaybackRate/getCurrentTime/setVolume. RAF + timeupdate dual-sync for active-cue detection, 100ms debounce.
- **T7 SubtitleRenderer**: 4 modes (word-segmented, word-segmented-translation, plain, plain-translation). Word timing = evenly distribute cue duration; punctuation borrows previous word timing; `>=` start / `<` end for active-word detection. Fade transition 200ms.
- **T10 A-B Loop + Speed**: `useABLoop` state machine idle→a_set→ab_set→looping; dual detection timeupdate (~4Hz) + RAF (60Hz); 200ms cooldown; margins START=0.3s, END=0.5s; A>B rejection; snap-to-subtitle. `usePlaybackRate` cycles 0.5/0.75/1.0/1.25/1.5. 55 tests.
- **T11 AnalysisCard**: Full-screen overlay (rgba(20,20,30,0.85) + 20px blur), loading skeleton + spinner, error + retry, Esc-to-close, fade+slide 200ms, scrollable body. Renders Translation / UsageContext / GrammarNotes / Vocabulary. 14 tests.
- **T12 useSubtitleAnalysis**: Word click → pause video → build context (±2 cues) → cache check (DJB2 hash) → in-flight dedup (`Map<string, Promise>`) → `invoke('analyze_sentence')` → fire-and-forget `invoke('save_llm_cache')`. 30 tests.
- **T15 SettingsPanel**: 3 tabs (LLM Config / Keybindings / Display). API key via keychain; api_url, model, subtitle_mode, playback_speed, osd_enabled via SQLite `get_setting`/`set_setting`. Slides in from right with frosted glass. 37 tests. Also fixed pre-existing bugs: `state.lock()` → `state.0.lock()` (DbState tuple struct), corrupted `main.rs` library path.
- **T16 Theme system**: `src/theme/{tokens.ts,ThemeProvider.tsx}` — CSS variables injected via `<style>` element, `data-theme="dark-frosted"` on `<html>`, `useTheme()` hook returns tokens. Migrated AnalysisCard, StealthMode, SettingsPanel, VideoPlayer off hardcoded colors.

### Key Findings (consolidated)

- React `setState` functional updater required inside RAF loop callbacks to avoid stale closure (used heavily in `useABLoop`).
- In-flight dedup must come after cache check, not before — prevents racing identical requests after a miss.
- jsdom quirks: `contentEditable` focus/activeElement needs manual mocking; inline-style RGB strings render differently than CSS strings; `data-testid` is more reliable than text matchers when text repeats.
- `vi.stubGlobal('fetch', ...)` is the correct fetch mock (not `global.fetch = ...`); `vi.mock` is hoisted — use `vi.mocked(mod).mockResolvedValue()` for dynamic mock behavior.
- `vi.spyOn(console, 'error').mockImplementation(() => {})` suppresses React error-boundary noise in tests.
- React inline styles accept CSS `var(--token-name)` strings directly — no special handling needed.

### Testing

- [OK] `npx vitest run` — 448 tests at MVP completion
- [OK] `npx tsc --noEmit` — clean
- [OK] `cargo check` — clean (only unused-struct warnings)

### Status

[OK] **Completed** — MVP shipped in commit `f1c051e`.

### Next Steps

- Full detail per-task lives in `.trellis/tasks/jojo-listen-desktop/notes.md`.
- Original plan in `.trellis/tasks/jojo-listen-desktop/prd.md` (waves 3–5 + edge-case task list).
- Future work (mobile, libmpv fallback, streaming LLM, multi-window stealth) intentionally out of MVP scope per Must-NOT list in prd.md.

---

## Session 4: Bootstrap guidelines + Final audit

**Date**: 2026-06-04
**Tasks**: `00-bootstrap-guidelines` (archived) + `05-20-final-audit` (completed)
**Branch**: `master`
**Goal**: 把剩余的完成 — finish remaining open tasks.

### Summary

- Populated all six `.trellis/spec/frontend/*.md` files (index, directory-structure, component-guidelines, hook-guidelines, state-management, type-safety, quality-guidelines) with real patterns extracted from the shipped MVP. Replaced template placeholders with concrete examples from `AnalysisCard`, `useABLoop`, `useKeyboardShortcuts`, `useSubtitleAnalysis`, `theme/tokens.ts`, `lib/subtitle/types.ts`, etc.
- Archived `00-bootstrap-guidelines` (auto-commit `f1fb5e2`).
- Wrote `.trellis/tasks/05-20-final-audit/prd.md` covering F1 plan compliance, F2 code quality, F3 deferred manual QA, F4 scope fidelity.
- Curated `implement.jsonl` / `check.jsonl` for the audit task.
- Ran verification: `npx vitest run` → **530/530 pass**, `npx tsc --noEmit` → clean, `cargo test --lib` → discovered **2 real bugs**.

### Audit-found bugs (fixed)

1. **`src-tauri/src/db/mod.rs` test fixture lifetime**: `create_test_db()` returned `(Connection, PathBuf)`, dropping the `TempDir` guard while the connection was still live. Five CRUD tests failed with "attempt to write a readonly database". Fix: return `(Connection, TempDir)` so the guard outlives the test.
2. **`src-tauri/migrations/001_initial.sql` missing UNIQUE**: `upsert_watch_progress` uses `ON CONFLICT(video_id) DO UPDATE`, but the `watch_progress` schema declared `video_id INTEGER NOT NULL` with no UNIQUE constraint, so SQLite rejected the upsert at runtime. Fix: add `UNIQUE` to `video_id`. This was a real production bug — second progress save for the same video would have failed silently.

After fixes: `cargo test --lib` → **21/21 pass**.

### Scope fidelity (F4)

Grepped every Must-NOT item from `jojo-listen-desktop/prd.md`. All clean:
- No libmpv/FFmpeg dependency
- No mobile platform code (iOS/Android)
- No streaming LLM (non-streaming JSON `analyze_sentence` only)
- One Tauri window (modes are CSS-driven)
- `Intl.Segmenter` + char fallback, no regex segmentation
- `tauri-plugin-store` not present; API key only via `tauri-plugin-keychain`
- Keychain permissions are the fully-qualified form (`keychain:allow-get-item`, etc.)
- No cloud sync / SRS / CEFR

### Status

[OK] **Completed** — bootstrap archived, final-audit closed.

### Uncommitted (for the user to decide)

- `src-tauri/migrations/001_initial.sql` + `src-tauri/src/db/mod.rs` — the two audit bug fixes
- `.trellis/spec/frontend/*.md` — six populated spec files
- `.trellis/tasks/05-20-final-audit/` — task directory (prd.md, jsonl, task.json)
- A pile of pre-existing untracked Trellis-init scaffolding (`.trellis/scripts/`, `.trellis/workflow.md`, `.claude/`, `.github/`, `AGENTS.md`, etc.) that was present at session start.


## Session 4: Trellis adoption + final audit wrap-up

**Date**: 2026-06-08
**Task**: Trellis adoption + final audit wrap-up
**Branch**: `master`

### Summary

Populated frontend spec and recorded the final-audit task (e66d0c9); adopted Trellis workflow infrastructure under .claude/.trellis/.github and retired the legacy .sisyphus plan/notes by migrating them into .trellis/tasks/jojo-listen-desktop (5f2982f). Archived both completed tasks (05-20-final-audit, jojo-listen-desktop).

### Main Changes

(Add details)

### Git Commits

| Hash | Message |
|------|---------|
| `e66d0c9` | (see git log) |
| `5f2982f` | (see git log) |

### Testing

- [OK] (Add test results)

### Status

[OK] **Completed**

### Next Steps

- None - task complete


## Session 5: Window chrome re-art-direction + Night-Glass design system

**Date**: 2026-06-13
**Task**: Window chrome re-art-direction + Night-Glass design system
**Branch**: `task/window-chrome-redesign`

### Summary

Ran impeccable init + document to author PRODUCT.md and DESIGN.md (the 'Night-Glass Teleprompter' visual system) plus the .impeccable/design.json sidecar. Then re-art-directed all three window surfaces (popover, mini, subtitle-bar) to that system via trellis-implement + trellis-check: iris-reserved-for-live-moment accent discipline, hairline progress textures (no card boxing), rim-lit floating glass, hover-reveal mini transport, display-size teleprompter subtitle line, global focus-visible ring, dual-path reduced motion, additive tokens. Captured the enforcing code conventions into frontend/component-guidelines.md. 534 tests pass, tsc clean, vite build ok.

### Main Changes

(Add details)

### Git Commits

| Hash | Message |
|------|---------|
| `4140120` | (see git log) |
| `032b62c` | (see git log) |

### Testing

- [OK] (Add test results)

### Status

[OK] **Completed**

### Next Steps

- None - task complete
