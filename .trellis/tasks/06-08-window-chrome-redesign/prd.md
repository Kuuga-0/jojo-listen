# Window chrome redesign

## Background

JoJo Listen is a single-window Tauri 2 desktop app. The window has three runtime
**modes** controlled by `src/components/StealthMode.tsx`:

| Mode | Size | Intent | Current chrome behavior |
|---|---|---|---|
| `normal` | 800 × 600 | Browse library, import, full player | Wants native chrome + non-pinned |
| `mini` | 480 × 320 | Compact floating player | Borderless + always-on-top |
| `subtitle-bar` | 800 × 100 | Subtitle-only overlay, optional click-through | Borderless + always-on-top |

`StealthMode` toggles `setDecorations` and `setAlwaysOnTop` on mode change. But
`src-tauri/tauri.conf.json` ships with the stealth defaults (`decorations:false`,
`alwaysOnTop:true`) as the **initial window state**. The user always lands on
the `home` view, which never enters `StealthMode`, so the very first window the
user sees is a chromeless always-on-top rectangle with no way to minimize,
close, or drag — that is the observed bug.

The user has asked to "redo this — I hadn't thought it through". The redesign
covers both the initial config defect and a rethink of how chrome should look
and behave across the three modes, applying the `design-taste-frontend` skill
in the design phase.

## Goal

Ship a window-chrome design where:

1. First launch lands in a window the user can immediately drag, minimize, and
   close with no confusion.
2. Switching between `normal` / `mini` / `subtitle-bar` modes feels deliberate
   and visually consistent, not like three different apps welded together.
3. The chrome itself looks intentional — not generic OS chrome bolted onto a
   custom UI, and not a half-finished frameless window.

## Confirmed facts (from code)

- Single Tauri window only; mode switching is CSS + runtime window calls, never
  multi-window (spec hard constraint, `frontend/index.md`).
- `tauri-plugin-window-state` is already wired (`src-tauri/src/lib.rs:22`) so
  size/position is restored across launches.
- `tauri-plugin-global-shortcut` is wired but no global shortcuts are
  registered yet — the `useKeyboardShortcuts` hook handles in-app shortcuts via
  DOM `keydown` only (`src/hooks/useKeyboardShortcuts.ts`).
- Mode cycle is already bound to `S` in-app (`StealthMode.tsx:213`), plus
  `App.tsx` `cycleStealthMode` via the shortcut hook.
- `App.tsx` has two views (`home` / `player`); `StealthMode` only wraps the
  `player` view. `home` is rendered as a normal page.
- Theme system uses CSS variables (`src/theme/`) — chrome should follow.
- macOS is the primary dev platform (Darwin 25.3.0).

## Direction (resolved)

**Tray-driven control surface.** Window-level chrome is replaced by an
OS-level tray icon that owns all window control:

- **macOS:** menubar icon (top-right system menubar area).
- **Windows:** system tray icon (bottom-right).
- The icon is the persistent, always-reachable control even when the window is
  hidden, minimized, or in `subtitle-bar` overlay mode.

This eliminates the entire chrome-strategy A/B/C debate — the window itself
stays borderless across all three modes, and traffic-light / minimize / close
controls live on the tray menu instead of in the window.

**App personality: tray-only (α).**
- macOS: `LSUIElement = true` → no Dock icon, no Cmd+Tab presence. App lives
  in the menubar.
- Windows: no taskbar window thumbnail; lives in the system tray.
- Closing the window hides it; the only way to truly quit is the tray menu
  "Quit" item (or Cmd+Q while a window is focused).
- Window state restored across launches via `tauri-plugin-window-state`.

**Window surfaces (post-redesign).** The existing single Tauri window takes
three runtime shapes (still complying with the spec's "no multiple windows"
constraint — only size/position/decorations change at runtime):

| Surface | Trigger | Geometry | Role |
|---|---|---|---|
| **popover** | Click menubar/tray icon | ~360 × 480, anchored under icon | Library, import, settings, switch into mini/subtitle-bar |
| **mini** | "Open mini" from popover | 480 × 320, always-on-top | "I want to see the video while listening" |
| **subtitle-bar** | "Subtitle-only" from popover or from mini | 800 × 100, always-on-top | Sub-only overlay, optional click-through |

The old `normal` mode (800 × 600 home page) is **deleted**. The current
`home` view in `App.tsx` collapses into the popover; the current `player`
view stays as the content of `mini` / `subtitle-bar`.

Popover dismissal: click outside (auto-hide) or click the menubar icon
again (toggle).

**Popover identity: Mission Control (B) with collapse toggle.**

- Default layout, idle (no video loaded): library list + import + settings.
- Default layout, playing: **now-playing strip** at top (current video name,
  play/pause, prev/next sub, A-B status, speed, mode switch) + library list
  below.
- **Collapse toggle** (button on popover header, persisted in settings):
  hides the now-playing strip even when playing → popover becomes
  library/import/settings only.
- When collapsed, the user is in **"shortcut-only mode"**: all playback
  control happens via OS-level global keyboard shortcuts (see global
  shortcuts section). Popover is reserved for picking a new video, importing,
  and toggling settings.

**Global keyboard shortcuts: complete mirror (β).**

Every existing in-window shortcut gets an OS-level global twin using a unified
modifier prefix:

- macOS: `Cmd+Ctrl+<key>`
- Windows: `Ctrl+Alt+<key>`

The 15 in-window bindings from `useKeyboardShortcuts.ts` stay unchanged (bare
keys, fire only when window is focused and not typing). Global bindings are
**additive** and fire even when window is hidden or another app is focused.

One new global binding is added: **toggle popover** — summons or dismisses the
menubar popover without using the mouse (`Cmd+Ctrl+J` proposed; final keys
finalised in `design.md` after a platform-conflict pass — notably
`Cmd+Ctrl+Space` collides with macOS emoji picker and will be remapped).

Settings page has a single switch: "Enable global shortcuts" (default ON). When
off, only in-window shortcuts work — graceful escape hatch for users with
conflicts.

## Default behavioral spec (filled with sensible defaults; revisitable in design)

- **Default playback mode** on opening a video: `mini`. Subsequent video opens
  remember last-used mode (persisted in settings table).
- **Settings placement**: sub-screen within the popover (popover navigates
  push/back style — "Settings" entry on the main popover screen pushes the
  settings UI in place; back button returns to library). Same 360×480 footprint.
- **First-launch onboarding**: on first launch the popover auto-opens with a
  small arrow / annotation pointing at the menubar icon and a 3-line keyboard
  cheatsheet. Dismissable; never shown again (flag persisted in settings).
- **Quit**: tray menu "Quit" is canonical. `Cmd+Q` from a focused window also
  quits. Closing a window (mini / subtitle-bar) hides it but does NOT quit.
- **Click-through in subtitle-bar** (existing `T` shortcut): unchanged. With
  tray architecture this becomes truly safe — even fully click-through, the
  menubar icon is always reachable to recover.
- **Popover ↔ subtitle-bar transition**: opening the popover hides the
  subtitle-bar overlay (single window — same window reshapes). Video keeps
  playing (audio + cue index advance) so the user doesn't lose listening
  context while picking the next video. Closing popover restores the
  subtitle-bar to its last position/size.

## Requirements

### R1. Tray icon & menu
- R1.1 A menubar icon (macOS) / system tray icon (Windows) is present from
  launch and persists until quit.
- R1.2 Left-click toggles the popover (show / hide).
- R1.3 Right-click opens a native context menu with: current mode label,
  "Show popover", "Mini player", "Subtitle bar", separator, "Settings",
  "Quit JoJo Listen".
- R1.4 Icon supports macOS template-image tinting (auto light/dark).

### R2. App personality
- R2.1 macOS: `LSUIElement = true`. No Dock icon. Not in Cmd+Tab list.
- R2.2 Windows: no taskbar window thumbnail; tray icon only.
- R2.3 Initial window state at launch is **hidden**. App starts up in the
  background; user summons UI by clicking the menubar/tray icon.

### R3. Popover surface
- R3.1 Default size 360 × 480, borderless, transparent corners as visual
  affordance, always-on-top.
- R3.2 Anchored under the menubar icon (macOS) / above the tray icon (Windows).
- R3.3 Auto-dismisses on outside click or focus loss.
- R3.4 Idle state shows: library list (latest 10 watched + "All videos…"),
  import button, settings entry, mode-launch buttons (`Mini`, `Subtitle bar`).
- R3.5 Playing state shows: now-playing strip (title, play/pause, prev/next
  subtitle, A-B status, speed, current mode + switch buttons) above library.
- R3.6 Now-playing strip has a collapse toggle (button in popover header).
  Persisted in settings. When collapsed, the popover is library + import +
  settings only, regardless of playback state.

### R4. Mini surface (player with video)
- R4.1 480 × 320, borderless, always-on-top.
- R4.2 No in-window chrome; drag region across top 24px (visually subtle).
- R4.3 Closing this window (Cmd+W / window close gesture) hides it; reopened
  from popover or `Cmd+Ctrl+S` (cycle mode).

### R5. Subtitle-bar surface
- R5.1 800 × 100, borderless, always-on-top.
- R5.2 Subtitle rendering unchanged. Click-through toggle behaviour
  unchanged.
- R5.3 No in-window chrome at all. Tray icon is the only path back.

### R6. Initial config & old chrome cleanup
- R6.1 `tauri.conf.json` ships with the **popover** geometry as default, hidden
  on launch. `decorations: false`, `alwaysOnTop: true`, `visible: false`.
- R6.2 `StealthMode.tsx`'s `normal` mode (and the entire `home` view in
  `App.tsx`) are removed. The popover replaces them.
- R6.3 No regression in spec rule "no multiple Tauri windows".

### R7. Global shortcut layer
- R7.1 All 15 in-window actions have global `Cmd+Ctrl+<key>` (macOS) /
  `Ctrl+Alt+<key>` (Windows) twins.
- R7.2 Plus `<modifier>+J` (proposed) toggles popover globally.
- R7.3 Single settings switch "Enable global shortcuts" turns the whole layer
  on/off (default ON).
- R7.4 Final binding table — including platform conflict resolution
  (`Cmd+Ctrl+Space` → emoji picker collision) — locked in `design.md`.

### R8. First-launch & quit
- R8.1 First launch: popover auto-opens once with onboarding annotation.
- R8.2 Tray menu "Quit" and `Cmd+Q` exit the process; window close does not.

## Acceptance criteria

- [ ] AC1. Fresh-install launch: app process running, no Dock icon (macOS) /
      no taskbar entry (Windows), menubar/tray icon visible.
- [ ] AC2. Clicking menubar/tray icon shows popover anchored under/above the
      icon; clicking icon again hides it; clicking outside hides it.
- [ ] AC3. From popover idle state, "Import video" opens a file dialog;
      selected file enters the library list and starts playback in default
      mode (`mini` on first time, otherwise last-used).
- [ ] AC4. With a video playing, popover shows the now-playing strip; toggling
      Play/Pause from the strip mirrors video state in mini/subtitle-bar.
- [ ] AC5. Collapsing the now-playing strip from the popover header persists
      across popover open/close cycles and across app restarts.
- [ ] AC6. With popover collapsed AND `subtitle-bar` mode active AND
      click-through ON, all 15 playback actions are still reachable via
      `Cmd+Ctrl+<key>` / `Ctrl+Alt+<key>` global shortcuts.
- [ ] AC7. `Cmd+Ctrl+J` (or chosen toggle binding) summons popover from
      anywhere — including when another app is focused.
- [ ] AC8. Right-click tray icon → "Quit" exits the process; closing
      mini/subtitle-bar windows does not exit.
- [ ] AC9. App relaunch restores last-used mode and window position; popover
      onboarding does NOT re-show.
- [ ] AC10. Settings → toggle "Enable global shortcuts" OFF makes all
      `Cmd+Ctrl+*` bindings inactive without restart; toggling ON re-registers
      them.
- [ ] AC11. Spec compliance: only one Tauri window exists at all times; mode
      switching is via `setSize`/`setPosition`/`setDecorations`/`setVisible`
      on the single window. No `WebviewWindow::new` calls added.
- [ ] AC12. `cargo test` and `vitest run` both pass; no new TypeScript errors.

## Out of scope (v1)

- Adding new Tauri windows (banned by spec).
- User-configurable shortcut remapping UI (defer; ship a documented default
  table).
- Linux support specifics (Tauri tray on Linux works but appindicator setup
  varies by DE — document as "best effort" for v1).
- Window-management features beyond the three existing modes (workspace
  snapping, multi-monitor anchoring, etc.).
- Anything touching player / subtitle parsing / LLM analysis logic — this
  task is chrome / surface management only.

## Deferred to design.md

- Final visual language of the popover and now-playing strip (calls
  `design-taste-frontend` skill).
- Final global keybinding table with platform-conflict resolution.
- Transition motion (popover open/close, mode-to-mode resize animation).
- Settings sub-screen layout.
- First-launch onboarding visuals.
- Rust-side architecture for the tray icon + global shortcut registration.
