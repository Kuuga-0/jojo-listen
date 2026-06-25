# State Management

> How state is split across `useState`, hooks, refs, SQLite, and OS keychain.

---

## Overview

JoJo Listen does **not** use Redux, Zustand, Jotai, or any state library.
All state lives in one of four layers:

| Layer | Used for | Example |
|-------|----------|---------|
| Local `useState` | Transient UI state owned by one component | `isVisible`, `isExiting` in `AnalysisCard` |
| Custom hook | State machines + cross-cutting flows | `useABLoop`, `useSubtitleAnalysis` |
| SQLite (via `tauri-plugin-sql`) | Persistent app state, history, settings | `videos`, `watch_progress`, `llm_cache`, `settings` |
| OS Keychain (`tauri-plugin-keychain`) | Secrets only | LLM API key |

There is no global React context for app state. The root `App.tsx`
coordinates by wiring hook returns into component props.

---

## Local Component State

Use `useState` for UI flags that no other component needs to read.

```tsx
const [isVisible, setIsVisible] = useState(false);
const [isExiting, setIsExiting] = useState(false);
```

Guidelines:
- One concern per state variable. Don't combine `loading + error + data`
  into a single discriminated object inside a component — promote that to a
  hook.
- Animation flags (`isVisible`, `isExiting`) drive inline-style transitions,
  not CSS classes.

---

## Hook-Owned State

When state is consumed by more than one component, or needs to coordinate
with refs / timers / event listeners, move it into a `useXxx` hook (see
`./hook-guidelines.md`).

Examples already in the codebase:
- `useABLoop` — owns A/B loop state machine + RAF detection.
- `useSubtitleAnalysis` — owns LLM request lifecycle, in-flight dedup map,
  and cache-hit path. Returns `{ response, isLoading, error, retry, ... }`.
- `useProgress` — debounced 5s writes to `watch_progress`, plus watch count.

---

## Persistent State (SQLite)

Persistent app state goes through `tauri-plugin-sql` on the JS side and
`rusqlite` on the Rust side. Tables defined in
`src-tauri/migrations/001_initial.sql`:

| Table | Purpose |
|-------|---------|
| `videos` | Imported video metadata + `watch_count`, `last_watched_at` |
| `subtitles` | Parsed subtitle cues per video |
| `watch_progress` | Per-video position + playback rate |
| `llm_cache` | DJB2-hash → analysis JSON cache |
| `ab_loops` | Persisted A/B loop points per video |
| `settings` | Key-value settings (subtitle mode, OSD, api_url, model, …) |

Rules:
- Never write the API key to `settings` or any SQLite table — that goes to
  Keychain (see below).
- Read settings via the `get_setting`/`set_setting` Tauri commands; the
  frontend never opens a SQLite connection directly except through the
  plugin.

---

## Secrets (OS Keychain)

The LLM API key is stored exclusively via `tauri-plugin-keychain`:

```ts
import { Keychain } from 'tauri-plugin-keychain';
await Keychain.set('jojo-listen-api-key', value);
const key = await Keychain.get('jojo-listen-api-key');
```

Plugin permissions in Tauri capabilities: `keychain:allow-get-item`,
`keychain:allow-save-item`, `keychain:allow-remove-item` (the bare
`allow-get` form is wrong — confirmed during T15 implementation).

Forbidden:
- API key in `tauri-plugin-store`
- API key in any SQLite column
- API key in any JSON config file or env file shipped with the app

---

## Caching + Dedup Pattern

For LLM requests (`useSubtitleAnalysis`):

1. Compute DJB2 hash of `sentence + context`.
2. Cache check: SELECT from `llm_cache`. On hit, return immediately.
3. In-flight dedup: a `Map<string, Promise<LLMResponse>>` keyed by hash.
   Same key while a request is in flight → reuse the same promise.
4. Cache miss + no in-flight → `invoke('analyze_sentence', ...)`.
5. On success → fire-and-forget `invoke('save_llm_cache', ...)`.

**Order matters**: in-flight dedup must come **after** the cache check, not
before — otherwise two near-simultaneous misses race the same insert.

---

## Forbidden Patterns

- No `useContext` for app state. (`ThemeProvider` is the only Context usage
  and exposes static design tokens, not mutable state.)
- No global module-level state (no `let currentVideo = ...` at the top of a
  module). State lives in hooks or persistence layers.
- No `localStorage` / `sessionStorage`. Use SQLite for persistence.
- No optimistic UI without a corresponding rollback path (we have none yet —
  if you add optimistic flows, document the rollback in the hook).
