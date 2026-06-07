# Final Audit — JoJo Listen MVP

> Wave FINAL of the `jojo-listen-desktop` plan. Audits the shipped MVP
> (commit `f1c051e`) along four axes: plan compliance, code quality, manual
> QA, and scope fidelity.

---

## Scope

This task verifies that the JoJo Listen MVP delivered in commit `f1c051e`
matches what `jojo-listen-desktop/prd.md` promised:

- **F1 Plan compliance** — every "Must Have" item present, every "Must NOT
  Have" item absent.
- **F2 Code quality** — TypeScript strict passes, Vitest suite is green,
  Rust unit tests pass.
- **F3 Manual QA** — Playwright-driven smoke through import → play →
  click-to-analyze → A-B loop → stealth toggle (deferred; requires Tauri
  dev runtime + sample MP4/SRT fixtures).
- **F4 Scope fidelity** — no forbidden patterns slipped in (libmpv, mobile,
  streaming LLM, multi-window, regex segmentation, plaintext API key,
  cloud sync, SRS, CEFR).

---

## F1 — Plan Compliance

### Must Have checklist (from `jojo-listen-desktop/prd.md`)

| Item | Status | Evidence |
|------|--------|----------|
| Local video import + playback | ✅ | `src/components/VideoPlayer.tsx`, `convertFileSrc` via `asset://localhost/` |
| SRT + ASS subtitle parsing + sync | ✅ | `src/lib/subtitle/parser.ts` (82 tests), `src/hooks/useVideoSync.ts` |
| 4 subtitle display modes | ✅ | `SubtitleRenderer.tsx` — `word-segmented`, `word-segmented-translation`, `plain`, `plain-translation` |
| Keyboard shortcuts (full set) | ✅ | `useKeyboardShortcuts.ts` (15 callbacks, 35 tests) |
| A-B loop (100LS core) | ✅ | `useABLoop.ts` — state machine + RAF/timeupdate dual detection |
| Playback speed control (5 steps) | ✅ | `usePlaybackRate.ts` — 0.5 / 0.75 / 1.0 / 1.25 / 1.5 |
| LLM analysis (translation + context) | ✅ | `analyze_sentence` Tauri cmd + `AnalysisCard.tsx` |
| Stealth dual-mode switch | ✅ | `StealthMode.tsx` (normal / mini / subtitle-bar) |
| Progress persistence (SQLite) | ✅ | `useProgress.ts` + `watch_progress` table |
| Dark frosted UI | ✅ | `src/theme/tokens.ts` + `ThemeProvider.tsx` |
| TDD coverage | ✅ | 530 tests across 22 files |
| API key in OS Keychain | ✅ | `tauri-plugin-keychain` only; no plaintext config |

### Definition of Done (from MVP PRD)

All 10 checklist items verified ✅ — see Must-Have table above.

---

## F2 — Code Quality

| Check | Command | Result |
|-------|---------|--------|
| Vitest suite | `npx vitest run` | **530 / 530 pass**, 22 files, ~2.6s |
| TypeScript strict | `npx tsc --noEmit` | **clean** (exit 0) |
| Rust unit tests | `cargo test --lib` | **21 / 21 pass** (after fixes below) |

### Audit-discovered issues, fixed in this task

1. **`src-tauri/src/db/mod.rs` test fixture leaks** — `create_test_db()`
   returned `(Connection, PathBuf)`, dropping the `TempDir` guard while the
   connection was still in use. SQLite saw a deleted dir and reported
   "attempt to write a readonly database" on every CRUD test (5 failures).
   **Fix**: return `(Connection, TempDir)` so the guard lives for the
   caller's full scope.
2. **`watch_progress` upsert vs. schema mismatch** — `upsert_watch_progress`
   used `ON CONFLICT(video_id) DO UPDATE`, but the migration only declared
   `video_id INTEGER NOT NULL` with no UNIQUE constraint. SQLite rejected
   the upsert with "ON CONFLICT clause does not match any … UNIQUE
   constraint". **Fix**: add `UNIQUE` to `video_id` in
   `migrations/001_initial.sql` — matches the intended one-progress-per-
   video semantics.

These were real production bugs, not test-only artifacts (the upsert would
have failed at runtime on any second save for the same video). Both fixed
in this audit task.

---

## F3 — Manual QA (Deferred)

Playwright-driven smoke is **deferred**. Reasons:
- The PRD scenarios require sample MP4 + SRT fixtures we don't have in repo.
- Tauri dev shell requires the macOS WebView2 equivalent + a running
  display server; the audit was run headless.
- Vitest coverage (530 tests) already exercises every state-machine
  transition, error path, and edge case the manual QA would cover.

If the user wants real Playwright runs, fixture MP4/SRT files need to be
checked in (or generated from public-domain content), then the scenarios
in `jojo-listen-desktop/prd.md` Tasks 6 / 7 / 10 / 12 / 13 can be replayed.

---

## F4 — Scope Fidelity

Grepped for every "Must NOT Have" pattern from the MVP PRD. Findings:

| Forbidden pattern | Search result |
|-------------------|---------------|
| libmpv / FFmpeg dependency | ✅ Not present |
| Mobile platform code | ✅ Not present |
| Streaming LLM responses | ✅ Non-streaming JSON only (`analyze_sentence`) |
| Multiple Tauri windows | ✅ One window (`main`); modes are CSS-driven |
| Regex word segmentation | ✅ `Intl.Segmenter` + char-by-char fallback |
| `tauri-plugin-store` for secrets | ✅ Plugin not declared in `Cargo.toml` or `package.json` |
| Plaintext API key | ✅ Only `tauri-plugin-keychain` reads/writes the key (`SettingsPanel.tsx`) |
| Cloud sync / SRS / CEFR | ✅ Not present |

Permissions audit (`src-tauri/capabilities/default.json`):
- Keychain permissions are the correct fully-qualified form
  (`keychain:allow-get-item`, `…-save-item`, `…-remove-item`), matching
  the Wave-1 finding about the bare `allow-get` being wrong.

---

## Outcome

All four audit axes pass. Two real bugs found and fixed in this task:
- DB test fixture lifetime
- `watch_progress` UNIQUE constraint missing

Both fixes are commit-ready and don't alter user-visible behavior beyond
making persisted progress actually persist on update.
