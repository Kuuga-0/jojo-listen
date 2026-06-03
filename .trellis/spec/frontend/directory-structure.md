# Directory Structure

> How frontend code is organized in JoJo Listen.

---

## Overview

JoJo Listen is a Tauri v2 + React 19 desktop app. The frontend (`src/`) is a
flat-by-feature layout: components, hooks, and `lib/` modules are split by
concern, with `__tests__/` co-located in every directory that contains
testable code.

Rust backend lives in `src-tauri/src/` (see `db/`, `llm/`, `lib.rs`).

---

## Directory Layout

```
src/
├── App.tsx                     # Root component — composes player + UI shell
├── main.tsx                    # React entry point
├── App.css                     # Global resets only; theme owned by src/theme/
├── vite-env.d.ts
├── assets/                     # Static assets (icons)
├── __tests__/                  # Top-level integration + edge-case tests
│   ├── setup.ts                # Vitest setup (jest-dom, jsdom shims)
│   ├── setup.test.tsx
│   ├── integration.test.tsx
│   └── edge-cases.test.tsx
├── components/                 # React components (1 file per component)
│   ├── AnalysisCard.tsx
│   ├── ErrorBoundary.tsx
│   ├── LoadingSpinner.tsx
│   ├── SettingsPanel.tsx
│   ├── StealthMode.tsx
│   ├── SubtitleRenderer.tsx
│   ├── Toast.tsx
│   ├── VideoDemo.tsx
│   ├── VideoPlayer.tsx
│   └── __tests__/
├── hooks/                      # Custom React hooks (1 file per hook)
│   ├── useABLoop.ts
│   ├── useKeyboardShortcuts.ts
│   ├── usePlaybackRate.ts
│   ├── useProgress.ts
│   ├── useSubtitleAnalysis.ts
│   ├── useVideoSync.ts
│   └── __tests__/
├── lib/                        # Framework-agnostic modules (pure TS)
│   ├── llm/        { api.ts, types.ts, index.ts, __tests__/ }
│   ├── player/     { video.ts, index.ts, __tests__/ }
│   ├── stealth/    { index.ts }
│   ├── storage/    { index.ts }
│   └── subtitle/   { parser.ts, segmenter.ts, types.ts, index.ts, __tests__/ }
└── theme/                      # Design tokens + ThemeProvider (CSS vars)
    ├── tokens.ts
    ├── ThemeProvider.tsx
    └── __tests__/

src-tauri/src/
├── lib.rs                      # Tauri command registration + asset:// helper
├── main.rs                     # Process entry (delegates to lib.rs)
├── db/      { mod.rs, migrations.rs, models.rs }
└── llm/     { mod.rs, ... }    # analyze_sentence command + retry/timeout
```

---

## Module Organization

- **`components/`** — visual React components. One `.tsx` per component, named
  PascalCase (`AnalysisCard.tsx` exports `AnalysisCard`). No nested feature
  folders — the project is small enough that a flat list is easier to scan.
- **`hooks/`** — custom hooks, one per file, named `useXxx.ts`. Pure logic,
  no JSX. Hooks own their own state machines (`useABLoop` has `idle → a_set →
  ab_set → looping`).
- **`lib/`** — framework-agnostic modules grouped by domain (`subtitle/`,
  `llm/`, `player/`, etc.). Each domain folder has:
  - `types.ts` — TypeScript interfaces only, no runtime code
  - one or more implementation files (e.g. `parser.ts`, `segmenter.ts`)
  - `index.ts` — re-exports the public surface
  - `__tests__/` — Vitest tests, one per implementation file
- **`theme/`** — design tokens (`tokens.ts`) + `ThemeProvider` that injects
  CSS variables on `<html data-theme="dark-frosted">`. All component colors
  go through `var(--token-name)`, never hardcoded.

---

## Naming Conventions

| Kind | Convention | Example |
|------|------------|---------|
| Component file | PascalCase, `.tsx` | `AnalysisCard.tsx` |
| Component export | PascalCase, same as file | `export function AnalysisCard()` |
| Hook file | camelCase, `useXxx.ts` | `useABLoop.ts` |
| Hook export | camelCase, named export | `export function useABLoop()` |
| Pure module file | camelCase, `.ts` | `segmenter.ts` |
| Types file | always `types.ts` per domain | `lib/subtitle/types.ts` |
| Test file | `<name>.test.ts(x)` in `__tests__/` | `useABLoop.test.ts` |
| Domain barrel | always `index.ts` | `lib/subtitle/index.ts` |

---

## Examples

- Well-organized domain module: `src/lib/subtitle/` — parser + segmenter +
  shared `types.ts` + `index.ts` re-export, with co-located `__tests__/`.
- Well-organized hook: `src/hooks/useABLoop.ts` — single file, state machine
  documented at the top, options/return interfaces exported.

---

## Forbidden

- No nested feature folders inside `components/` or `hooks/` — keep flat.
- No deep barrel chains. `lib/<domain>/index.ts` re-exports its own folder
  only, never aggregates other domains.
- No mixing of Rust and TS configuration files in `src/` — Rust code lives
  exclusively in `src-tauri/`.
