# Window Chrome

> The tray-icon + single-window surface contract for JoJo Listen.

---

## Overview

JoJo Listen is a tray-driven menubar utility, not a foreground app. The
process has no Dock entry on macOS (`LSUIElement = true`) and no taskbar
entry on Windows (`skipTaskbar: true`). All visible UI lives in one Tauri
window that reshapes between three surfaces at runtime. The OS-level tray
icon owns app lifecycle (Quit) and surface launching; the popover is the
primary control surface.

Single-window invariant: **no `WebviewWindow::new` calls.** Surface
switching is `setSize` / `setPosition` / `setDecorations` / `setVisible`
on the existing window.

---

## Surface Contract

| Surface | Geometry | Decorations | Always-on-top | Drag region | Notes |
|---------|----------|-------------|---------------|-------------|-------|
| `popover` | 360 × 480 | none | yes | none | Borderless, transparent, anchored under tray. Hidden on focus loss. |
| `mini` | 480 × 320 | none | yes | top 24px, `data-tauri-drag-region` | Video + cue overlay. Cmd+W hides. |
| `subtitle-bar` | 800 × 100 | none | yes | full container, `data-tauri-drag-region` | Click-through toggle flips `setIgnoreCursorEvents`. |

The frontend top-level `App.tsx` carries the `Surface` state machine:
`'popover' | 'mini' | 'subtitle-bar'`. There is no `'home'` or `'normal'`
mode. When the surface is `popover`, the player surfaces do not mount and
vice versa. The video element lives only inside `mini` / `subtitle-bar`.

### Drag region rules

- Use the native Tauri `data-tauri-drag-region` attribute. Do **not**
  build a `mousedown` + `window.move()` loop in React (the old StealthMode
  drag handler had a stale-closure bug).
- The drag region must not include interactive controls. Children of a
  drag region with their own pointer handlers will swallow the drag.

---

## Event Contract

All cross-process events follow the `<scheme>://<action>` naming convention.
Producers are Rust; consumers are the frontend unless noted otherwise.

### Tray events (Rust → frontend)

| Event | Payload | Trigger | Consumer |
|-------|---------|---------|----------|
| `tray://toggle-popover` | `()` | Left-click on tray icon | `App.tsx` |
| `tray://show-popover` | `()` | "Show popover" menu item | `App.tsx` |
| `tray://surface-mini` | `()` | "Mini player" menu item | `App.tsx` |
| `tray://surface-subtitle-bar` | `()` | "Subtitle bar" menu item | `App.tsx` |
| `tray://open-settings` | `()` | "Settings…" menu item | `App.tsx` |

The tray menu's `Quit` item is handled in Rust (`app.exit(0)`); it does
NOT emit an event.

### Popover lifecycle events (Rust → frontend)

| Event | Payload | Trigger | Consumer |
|-------|---------|---------|----------|
| `popover://visibility-changed` | `boolean` | Rust toggled visibility | `App.tsx` |

### Global shortcut events (Rust → frontend)

`shortcut://<action_id>` with no payload. Emitted by the global-shortcut
layer on key-down. Consumed by `useGlobalShortcutEvents.ts` which maps
each action_id to a `ShortcutCallbacks` key. Action ids must match the
SHORTCUTS table in `src-tauri/src/shortcuts.rs` and the
`ACTION_TO_CALLBACK` map in `useGlobalShortcutEvents.ts` exactly. See
the keybinding reference below.

### Frontend → Rust commands

| Command | Returns | Purpose |
|---------|---------|---------|
| `toggle_popover` | `bool` | Toggle popover visibility (mirror of tray click) |
| `is_first_launch` | `bool` | True when `onboarding_shown` setting is absent or not `"true"` |
| `mark_onboarding_shown` | `()` | Persist `onboarding_shown = "true"` |
| `get_global_shortcuts_enabled` | `bool` | Read master switch (default `true`) |
| `set_global_shortcuts_enabled` | `()` | Flip master switch + live re-register / unregister |

---

## Global Keybinding Reference

Unified prefix: macOS `Control+Command+`, Windows / Linux `Control+Alt+`.

| Action id | Key (macOS) | Key (Windows / Linux) | In-window bare key |
|-----------|-------------|-----------------------|--------------------|
| `play_pause` | `⌃⌘P` | `Ctrl+Alt+P` | `Space` |
| `seek_backward` | `⌃⌘[` | `Ctrl+Alt+[` | `ArrowLeft` |
| `seek_forward` | `⌃⌘]` | `Ctrl+Alt+]` | `ArrowRight` |
| `prev_subtitle` | `⌃⌘;` | `Ctrl+Alt+;` | `ArrowUp` |
| `next_subtitle` | `⌃⌘'` | `Ctrl+Alt+'` | `ArrowDown` |
| `set_a_point` | `⌃⌘A` | `Ctrl+Alt+A` | `1` |
| `set_b_point` | `⌃⌘B` | `Ctrl+Alt+B` | `2` |
| `toggle_ab_loop` | `⌃⌘L` | `Ctrl+Alt+L` | `3` |
| `clear_ab_loop` | `⌃⌘K` | `Ctrl+Alt+K` | `4` |
| `decrease_speed` | `⌃⌘-` | `Ctrl+Alt+-` | `[` |
| `increase_speed` | `⌃⌘=` | `Ctrl+Alt+=` | `]` |
| `cycle_mode` | `⌃⌘S` | `Ctrl+Alt+S` | `s` |
| `toggle_click_through` | `⌃⌘T` | `Ctrl+Alt+T` | `t` |
| `open_settings` | `⌃⌘,` | `Ctrl+Alt+,` | `,` |
| `escape` | `⌃⌘Esc` | `Ctrl+Alt+Esc` | `Escape` |
| `toggle_popover` | `⌃⌘J` | `Ctrl+Alt+J` | (no in-window twin) |

This table is authoritative for future agents. When changing a binding,
update **all four** of:

1. `src-tauri/src/shortcuts.rs` (SHORTCUTS table)
2. `src/hooks/useGlobalShortcutEvents.ts` (ACTION_TO_CALLBACK map)
3. `src/components/SettingsPanel.tsx` (KEYBINDINGS list shown to users)
4. This table

---

## First-Launch Contract

- Settings key: `onboarding_shown` (string `"true"` once dismissed).
- Rust command `is_first_launch` returns `true` when the row is absent or
  the value is not `"true"`.
- On launch with `is_first_launch == true`, Rust auto-fires
  `toggle_popover` to summon the popover.
- The popover renders the `Onboarding` banner inside the library screen
  when its own `is_first_launch` check returns `true`.
- Dismissing the banner calls `mark_onboarding_shown`. The banner never
  re-renders after that.

---

## Adding new surfaces or events

Pre-flight rules. If you are about to:

- **Add a new tray menu item** → add the id to `tray.rs` `MenuBuilder`,
  add a `tray://<id>` listener in `App.tsx`, add the id to the test
  allowlist in `tray.rs::tests::test_tray_event_ids_match_frontend_listeners`,
  and add a row in the Tray events table above.
- **Add a new global shortcut** → add the row to the SHORTCUTS table in
  `shortcuts.rs`, add the entry to `ACTION_TO_CALLBACK` in
  `useGlobalShortcutEvents.ts`, add the visible row to
  `SettingsPanel.tsx` KEYBINDINGS, and add the row to this spec's
  keybinding reference. Run a platform-conflict check (see the design
  doc for the redesign task for the avoidance list).
- **Add a new surface** → the single-window invariant must hold. Add the
  surface to the `Surface` union in `App.tsx`, add the row to the
  Surface Contract table above, and add the runtime resize call to the
  effect that owns surface transitions in `App.tsx`. Do **not** call
  `WebviewWindow::new`.

Every new event or surface needs a test. Component or hook level if the
contract is unit-testable; otherwise a `#[ignore]` Rust stub with a
manual verification step pinned in the PRD verification log.
