# Window chrome redesign — implementation plan

## Scope shape

**Single task, phased.** Considered parent/child decomposition; rejected
because all candidate children share interlocking dependencies (no popover
without tray; no tray without `LSUIElement`; no global shortcuts without
the in-window shortcut hook being re-pointed). Splitting would invent
artificial cross-task PRDs to express ordering that lives more cleanly as
phases of one task.

Reverse-out plan: each phase ships as its own commit on a working branch
(`task/window-chrome-redesign`). Any phase can be `git revert`-ed without
unwinding earlier phases.

## Phase order

The phases are sequenced so the app builds and (mostly) runs at the end of
every phase. The user can stop at any phase boundary and have something
coherent.

### Phase 0 — Pre-flight (no code)

- [ ] Confirm PRD and design.md are approved.
- [ ] Create working branch `task/window-chrome-redesign` off `master`.
- [ ] Tag rollback point: `git tag chrome-redesign-base`.

### Phase 1 — Token extension (additive, low risk)

Files: `src/theme/tokens.ts`, `src/theme/ThemeProvider.tsx`.

- [ ] Add `spacing`, `radii.xs`, `radii.pill`, `motion.{fast,base,slow,spring}`,
      `chrome.*`, `fontMono` to `tokens.ts` per design.md "Extend" section.
- [ ] Mirror new tokens into `cssVariables` map.
- [ ] No existing tokens touched. No consumers updated yet.
- [ ] `npm run test` passes (no behavior change).

**Commit**: `feat(theme): extend tokens with spacing/motion/chrome scales`

### Phase 2 — Phosphor install + icon family swap

Files: `package.json`, `src/components/*.tsx` (emoji usage sites).

- [ ] `pnpm add @phosphor-icons/react`
- [ ] Replace emoji icons in `App.tsx` (`📂`, `📝`, `←`), `StealthMode.tsx`
      (`📌`), and anywhere else `git grep -nE '\\p{Extended_Pictographic}'`
      surfaces them in source files.
- [ ] Standardize `weight="regular"`, `size={16}` (or `20` for hero glyphs)
      across the codebase.
- [ ] `npm run test` passes (snapshot updates expected; review and accept).

**Commit**: `chore(icons): migrate emoji to Phosphor`

### Phase 3 — Window config reshape (the original bug)

File: `src-tauri/tauri.conf.json`.

- [ ] Initial window: `width: 360, height: 480, decorations: false,
      transparent: true, alwaysOnTop: true, visible: false, skipTaskbar:
      true, resizable: false` (size becomes resizable when entering
      mini/subtitle-bar; controlled in Rust at runtime).
- [ ] Add `macOSPrivateApi: false` (we are not reaching into private APIs;
      `tauri-nspanel` for popover panel behaviour will be added in Phase 5).
- [ ] Verify no `plugins.fs.scope` block (already moved to capabilities
      file in the earlier fix).

**Smoke**: `npm run tauri dev`. App should start with NO visible window.
Tray icon does not exist yet, so the app is effectively invisible. That is
the expected interim state. Quit via `pkill -f jojo-listen` or Activity
Monitor; tray icon arrives in Phase 4.

**Commit**: `feat(tauri): reshape initial window to hidden popover geometry`

### Phase 4 — macOS dock-hide + Windows taskbar-hide

Files: `src-tauri/Info.plist` (new or extended), `src-tauri/tauri.conf.json`
(bundle.macOS / bundle.windows blocks).

- [ ] macOS: set `LSUIElement = true` via `tauri.conf.json`'s
      `bundle.macOS.infoPlist` (or vendor an `Info.plist`).
- [ ] Windows: `skipTaskbar: true` already covers it (set in Phase 3).
- [ ] Verify on macOS: `npm run tauri dev`, observe no Dock icon, app does
      not appear in `Cmd+Tab`.

**Commit**: `feat(tauri): hide from macOS Dock and Windows taskbar`

### Phase 5 — Tray icon + native context menu

Files: `src-tauri/src/lib.rs`, `src-tauri/src/tray.rs` (new),
`src-tauri/icons/tray/*.png` (new — template image variants).

- [ ] Author 16×16 and 32×32 template-image PNGs for macOS (single-channel,
      black with alpha). Author 24×24 ARGB PNGs for Windows (idle and
      playing variants).
- [ ] Implement `tray.rs`:
  - `build_tray(app: &AppHandle)` constructs `TrayIconBuilder` with the
    template icon (`icon_as_template(true)` on macOS).
  - Context menu built with `MenuBuilder` per design.md "Surface 4" table.
  - Left-click handler emits a `tray://popover/toggle` event.
  - Right-click on macOS opens the native menu (default Tauri behaviour).
- [ ] Wire `tray.rs::build_tray` from `lib.rs::run`'s `.setup` block.
- [ ] In the frontend, listen for the popover-toggle event via
      `@tauri-apps/api/event::listen` and toggle a top-level state.

**Smoke**: launch app; tray icon appears in menubar (macOS) / tray
(Windows). Left-click does nothing visible yet (popover surface not built
until Phase 7). Right-click shows the context menu. "Quit" exits.

**Commit**: `feat(tray): add menubar/tray icon with native context menu`

### Phase 6 — Global shortcut layer + master switch

Files: `src-tauri/src/shortcuts.rs` (new), `src-tauri/src/lib.rs`,
`src-tauri/src/db/commands.rs` (extend settings command), `src/lib/settings.ts`
(if exists) or extend in-place.

- [ ] `shortcuts.rs` registers the 16 bindings from design.md "Global
      keybinding table" via `tauri_plugin_global_shortcut::GlobalShortcutExt`.
- [ ] Each binding emits a `shortcut://<action>` event to the frontend.
- [ ] Settings reads `global_shortcuts_enabled` from the `settings` SQLite
      table (default `'true'`). When false, `shortcuts.rs::unregister_all`
      runs; when toggled true, `register_all` runs. No app restart.
- [ ] Frontend subscribes to `shortcut://*` events with the same callbacks
      as `useKeyboardShortcuts` (extract callbacks into a single dispatch
      function so DOM and global both reuse it).
- [ ] In-window `useKeyboardShortcuts` keeps current bare-key bindings,
      unchanged.

**Smoke**: launch app; with no window visible, press `Ctrl+Cmd+J` (mac)
or `Ctrl+Alt+J` (win) — popover-toggle event fires (visible in dev
console). Other shortcuts fire their events too. Settings toggle off →
events stop.

**Commit**: `feat(shortcuts): register OS-level global shortcut twins`

### Phase 7 — Popover surface (idle state)

Files: `src/components/Popover.tsx` (new), `src/App.tsx` (rewrite top-level
state machine), `src/components/__tests__/Popover.test.tsx` (new).

- [ ] Top-level `App.tsx` swaps from `View = 'home' | 'player'` to
      `Surface = 'popover' | 'mini' | 'subtitle-bar'`. Delete `renderHome`
      and the `home` branch.
- [ ] `Popover` component implements design.md "Surface 1" idle layout:
      header (title + collapse + settings), action row (import + Mini +
      Subtitle bar buttons), library section (`divide-y` rows).
- [ ] Wire library row click → `setSurface('mini')` + load video.
- [ ] Wire Phosphor icon usage from Phase 2.
- [ ] Tests cover: idle render, empty-state copy, library row click.

**Smoke**: tray click opens popover at hardcoded position (real anchoring
in Phase 9). Library list renders.

**Commit**: `feat(popover): implement idle-state surface`

### Phase 8 — Now-playing strip + collapsed mode

Files: `src/components/NowPlayingStrip.tsx` (new), `src/components/Popover.tsx`,
SQLite settings extension for `now_playing_collapsed` flag.

- [ ] `NowPlayingStrip` reads from existing hooks (`usePlaybackRate`,
      `useABLoop`, `useVideoSync`, `useProgress`) via props passed down
      from `App.tsx`.
- [ ] Row 1: file name + mono timestamps. Row 2: 5 controls. Row 3: 2 mode
      pills.
- [ ] Accent left-line element (2px). A-B looping state applies a 1.6s
      opacity pulse animation, gated by `useReducedMotion`.
- [ ] Collapse toggle in popover header persists via `settings` table.
      When collapsed, render the 20px hint line variant.
- [ ] Tests: now-playing rendering across A-B states, collapse persistence.

**Commit**: `feat(now-playing): strip + collapsed shortcut-only mode`

### Phase 9 — Popover anchoring + open/close motion

Files: `src-tauri/src/window_anchor.rs` (new), `src-tauri/src/tray.rs`,
`src/components/Popover.tsx`.

- [ ] Rust shim `window_anchor::anchor_popover_under_tray` computes screen
      coords per design.md "Platform differences" formulas. On macOS,
      query the menubar height via `NSStatusBar.systemStatusBar.thickness`.
      On Windows, query taskbar via `SHAppBarMessage(ABM_GETTASKBARPOS)`.
- [ ] Tray left-click handler: anchor → `setSize(popover)` → `show()` →
      emit `popover-opened`. Outside-click / focus-loss handler:
      `setVisible(false)` after exit animation.
- [ ] Frontend: open/close motion via Motion (`motion/react`). Spring
      `(stiffness 420, damping 32)` per design.md. Origin = top center
      (macOS) or bottom center (Windows). Reduced-motion fallback: opacity
      120ms linear.
- [ ] Triangle notch SVG element inside popover root.

**Smoke**: click tray → popover springs in anchored under the icon. Click
outside → it dismisses.

**Commit**: `feat(popover): anchor + open/close motion`

### Phase 10 — Mini surface refactor (delete normal mode)

Files: `src/components/StealthMode.tsx` → `src/components/PlayerSurface.tsx`
(rename + rewrite), `src/App.tsx`.

- [ ] Rename `StealthMode` to `PlayerSurface`; remove the `normal` mode
      branch entirely. Remove the `subtitleOverlay` indirection (mini has
      a clean overlay; subtitle-bar is a separate surface).
- [ ] Per-mode runtime calls collapse to two:
      `mini`: setSize(480, 320), setDecorations(false), setAlwaysOnTop(true)
      `subtitle-bar`: setSize(800, 100), setDecorations(false),
      setAlwaysOnTop(true).
- [ ] Drag region: 24px invisible top strip, `data-tauri-drag-region`
      attribute (replaces the React-managed `mousedown`+`window.move()`
      flow currently in `StealthMode.tsx`). Native Tauri drag handling is
      smoother and avoids the `isDragging` state bug in the current code
      (see `StealthMode.tsx:79` — `if (!isDragging) return` uses stale
      closure, currently broken).
- [ ] No close button. No mode indicator label. No "Always on Top" pin
      icon (the design eliminates these entirely).
- [ ] Tests: surface renders with video element, drag region present,
      mode transitions don't unmount video.

**Commit**: `refactor(player-surface): delete normal mode, simplify chrome`

### Phase 11 — Subtitle-bar refactor

Files: `src/components/PlayerSurface.tsx`, `src/components/SubtitleBar.tsx`
(extracted).

- [ ] Extract subtitle-bar render path into its own component for
      clarity.
- [ ] Click-through indicator: 1px border swap (`var(--border)` →
      `var(--accent)` at 30% opacity). NOT a red dot, NOT a label.
- [ ] Remove the existing `subtitleBarLabel` and `modeIndicator` ("Subtitle
      Bar" small caps strip) — these are explicit AI-tell violations per
      design.md.
- [ ] Tests: render with cues, click-through border swap, no-cue empty
      state.

**Commit**: `refactor(subtitle-bar): clean visual + click-through hairline`

### Phase 12 — Settings as popover sub-screen

Files: `src/components/SettingsPanel.tsx` (rewrite), `src/components/Popover.tsx`.

- [ ] Remove modal overlay / dialog framing.
- [ ] Settings becomes a swap-in screen inside the popover root. Header
      gets a back caret + "Settings" title; body renders inside the same
      360 × 480 footprint, scrollable.
- [ ] Tabs stay (`llm` / `keybindings` / `display`) but render as inline
      sections separated by hairlines, not tabs (popover is narrow; tabs
      would be cramped).
- [ ] Add "Enable global shortcuts" toggle in the `keybindings` section
      (binds to Phase 6's master switch).
- [ ] Keybindings list shows both bare-key in-window and `⌃⌘<key>` global
      twin for each action.
- [ ] Tests: navigate popover → settings → back; toggle global shortcuts.

**Commit**: `refactor(settings): popover sub-screen, no modal`

### Phase 13 — First-launch onboarding

Files: `src/components/Onboarding.tsx` (new), `src/components/Popover.tsx`,
SQLite `onboarding_shown` flag in settings.

- [ ] On first launch (flag absent), Rust auto-fires `tray://popover/toggle`
      after `Show window` setup completes.
- [ ] Popover renders with a thin top banner (40px) containing arrow
      pointer + "Find JoJo Listen in your menubar." + 3-line keyboard hint
      (`⌃⌘J` show / hide · `Space` play · `⌃⌘P` play from anywhere).
- [ ] Dismiss button writes `onboarding_shown = true`.
- [ ] Tests: first-run flag flow.

**Commit**: `feat(onboarding): first-launch menubar pointer`

### Phase 14 — Test suite update + spec sync

Files: `src/**/__tests__/*.test.tsx`, `src-tauri/src/**/tests`,
`.trellis/spec/frontend/*.md`.

- [ ] Update tests that mocked `home` view / `normal` mode.
- [ ] Add tests for new acceptance criteria where unit-testable:
      AC4 (now-playing mirrors video state), AC5 (collapse persistence),
      AC8 (close-hides-not-quits), AC10 (global shortcut master switch).
- [ ] Spec updates per `trellis-update-spec` skill:
  - `frontend/index.md`: update the "Must NOT" note from "No multiple Tauri
    windows. Mode switching is CSS-only." to reflect runtime `setSize` /
    `setVisible` are part of the single-window pattern (current spec phrasing
    is too narrow given existing `StealthMode` reality).
  - Add `frontend/window-chrome.md` documenting the popover / mini /
    subtitle-bar surface contract.

**Commit**: `test+spec: align with new surface model`

### Phase 15 — Manual verification

Per PRD AC1–AC12. Run through on both macOS and Windows (or document
Windows as untested if VM unavailable; PRD R-section notes Linux is best
effort).

- [ ] AC1–AC12 ticked off in a verification note appended to PRD.

**Commit**: `chore(task): verification log`

## Validation commands

Run at every phase boundary:

```bash
# JS / TS
pnpm install
pnpm run test                      # vitest
pnpm run build                     # tsc + vite production build (catches type errors)

# Rust
cd src-tauri && cargo test
cargo clippy -- -D warnings        # warnings as errors

# Smoke (manual)
pnpm run tauri dev
```

Acceptance-criteria smoke script (Phase 15): documented as a sequence of
manual steps in the PRD verification log section.

## Risky files / rollback points

| File | Risk | Rollback path |
|---|---|---|
| `src-tauri/tauri.conf.json` | Window config; getting `transparent: true` wrong breaks the popover | Revert to `chrome-redesign-base` tag; re-apply in isolation |
| `src-tauri/src/lib.rs` | Tray + shortcut registration must run in `setup`; getting order wrong panics on launch | Phase 4 / 5 commits revertable independently |
| `src/App.tsx` | Top-level state machine rewrite | Phase 7 commit; can revert and keep tray idle for a session |
| `src/components/StealthMode.tsx` → `PlayerSurface.tsx` | Active drag-window code; broken closure (`isDragging` stale ref) replaced by native Tauri drag region | Phase 10 commit; revert restores the buggy-but-working stealth |

## Pre-`task.py start` checklist

- [x] `prd.md` complete with R1–R8 and AC1–AC12.
- [x] `design.md` complete with surface specs, token extensions, keybinding
      table, pre-flight checklist.
- [x] `implement.md` (this file) complete with phased plan, validation, risks.
- [ ] User reviewed all three artifacts and approved.
- [ ] `implement.jsonl` and `check.jsonl` curated for sub-agent context.
- [ ] Working branch created from `master`.

After all boxes ticked, run `python3 ./.trellis/scripts/task.py start
06-08-window-chrome-redesign` to move status to `in_progress`.
