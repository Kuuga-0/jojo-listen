# Agent Guide — JoJo Listen

JoJo Listen is a Tauri 2 + React 19 menubar/tray desktop app for learning a
language by listening (the **100LS** method) and **covert at-work study** (an
always-on-top subtitle overlay).

## Project docs

- `PRODUCT.md` — product overview: 100LS, the two pillars, MVP scope
- `CONTEXT.md` — domain glossary (Clip, Pass, Surface, Panic, Audio-only, …)
- `DESIGN.md` — night-glass design system
- `docs/frontend/` — frontend coding guidelines; read the relevant file before
  writing UI code. Start at `docs/frontend/index.md`. Covers directory
  structure, components, hooks, state management, type safety, quality, and the
  window-chrome surface contract (`docs/frontend/window-chrome.md`).

## Hard constraints (MVP guardrails)

- Desktop Tauri is the home of the app. A mobile **Companion** is a deliberate,
  scoped addition (ADR-0003), not scope creep — but it is **not built yet**. The
  desktop already carries the sync *engine* (field-level state Merge + the LAN
  session/transport in `src-tauri/src/{merge,sync,discovery,mirror}.rs`); the
  phone client, and any new mobile UI, stay out of scope until explicitly taken
  up. Don't add mobile code casually — check ADR-0003 first.
- HTML5 `<video>` is the only playback path — no libmpv / FFmpeg.
- A single Tauri window reshapes between Popover / Mini / Subtitle-bar surfaces
  at runtime — never multiple windows.
- State lives in `useState` / custom hooks / SQLite (`tauri-plugin-sql`) / the
  OS Keychain — never Redux, Zustand, Context-for-app-state, or `localStorage`.
- API keys in the OS Keychain only — never plain text, `tauri-plugin-store`,
  SQLite, or a config file.

See `docs/frontend/index.md` for the full constraint list.
