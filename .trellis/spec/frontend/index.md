# Frontend Development Guidelines

> Conventions for JoJo Listen's Tauri v2 + React 19 desktop frontend.

---

## Overview

JoJo Listen is a 100LS English-learning desktop app. The frontend is a flat-
by-feature React app: components + hooks + framework-agnostic `lib/` modules
+ a `theme/` design-token system. State lives in local `useState`, custom
hooks, SQLite (via `tauri-plugin-sql`), or the OS Keychain — never Redux,
Zustand, Context-for-app-state, or `localStorage`.

---

## Guidelines Index

| Guide | Description |
|-------|-------------|
| [Directory Structure](./directory-structure.md) | Flat-by-feature layout, naming conventions |
| [Component Guidelines](./component-guidelines.md) | Function components, props, inline styles via CSS vars |
| [Hook Guidelines](./hook-guidelines.md) | `useXxx.ts`, state machines, RAF + timeupdate, stable refs |
| [State Management](./state-management.md) | `useState` / hooks / SQLite / Keychain — no Redux |
| [Type Safety](./type-safety.md) | Strict TS, `interface` vs `type`, no `any`, no Zod |
| [Quality Guidelines](./quality-guidelines.md) | TDD, Vitest, `cargo test`, verification commands |
| [Window Chrome](./window-chrome.md) | Tray + surface contract, event names, global keybindings |

---

## Key Project Constraints

These are MVP guardrails — "Must NOT" items from the PRD. Violating any of
them is a regression:

- **No mobile code.** Desktop Tauri only.
- **No libmpv / FFmpeg.** HTML5 `<video>` is the only playback path.
- **No streaming LLM responses.** Single non-streaming JSON only.
- **No multiple Tauri windows.** The single window reshapes between popover,
  mini, and subtitle-bar surfaces via runtime `setSize` / `setPosition` /
  `setDecorations` / `setVisible` calls. See
  [Window Chrome](./window-chrome.md) for the surface contract.
- **Tray-only personality.** Window starts hidden; menubar (macOS) /
  system-tray (Windows) icon is the canonical entry point. No Dock icon
  (`LSUIElement = true`) and no taskbar entry (`skipTaskbar: true`).
- **No regex word segmentation.** Use `Intl.Segmenter` (with a char-by-char
  fallback).
- **No API key in plain text.** Keychain only — never `tauri-plugin-store`,
  never SQLite, never a config file.
- **No cloud sync, no SRS, no CEFR.**

---

## Language

All `.trellis/spec/` documentation is in English so it travels across
contributor locales without ambiguity.
