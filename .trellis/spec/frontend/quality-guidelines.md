# Quality Guidelines

> Testing, type checking, and verification commands for JoJo Listen.

---

## Overview

JoJo Listen is TDD throughout: every component, hook, and lib module ships
with a co-located `__tests__/` Vitest file. Verification is fully agent-
executable (no "user manually tests this") per the MVP guardrails.

---

## Verification Commands

Run these from the repo root:

| Command | Purpose | Expected |
|---------|---------|----------|
| `npx vitest run` | All JS/TS unit + integration tests | Pass |
| `npx tsc --noEmit` | TypeScript strict type check | No errors |
| `cargo test --manifest-path src-tauri/Cargo.toml --lib` | Rust backend tests (LLM proxy, db) | Pass |
| `cargo check --manifest-path src-tauri/Cargo.toml` | Rust compile check | Pass (unused-struct warnings tolerated) |
| `npm run tauri build` | Production bundle | Build succeeds, installer produced |

CI on GitHub Actions runs the first three on every push (see
`.github/workflows/`).

---

## Test Layout

- `src/components/__tests__/<Name>.test.tsx` — per-component RTL tests.
- `src/hooks/__tests__/<useXxx>.test.ts` — per-hook tests using
  `renderHook` from `@testing-library/react`.
- `src/lib/<domain>/__tests__/<file>.test.ts` — per-module pure-logic tests.
- `src/__tests__/integration.test.tsx` — cross-component happy-path flows.
- `src/__tests__/edge-cases.test.tsx` — boundary conditions.
- `src/__tests__/setup.ts` — Vitest setup; jest-dom + jsdom shims.

`vitest.config.ts` requires explicit `include` patterns for every new test
directory (`src/lib/**`, `src/hooks/**`, `src/components/**`). When adding
a new top-level test directory, add it to the include list.

---

## TDD Loop

Every feature follows red → green → refactor:

1. **Red** — write a failing test that pins the contract.
2. **Green** — minimal implementation that passes.
3. **Refactor** — clean up while tests stay green.

The PRD's per-task "TDD" acceptance criteria require named test files; meet
them before claiming a task done.

---

## Testing Patterns

### Components (Vitest + RTL)

- Prefer `data-testid` over `getByText` for assertion targets. Text repeats
  in this app (LLM outputs, subtitle text) and breaks text-based selectors.
- Suppress React error-boundary noise with
  `vi.spyOn(console, 'error').mockImplementation(() => {})` when testing
  error paths.

### Hooks

- Use `renderHook` from `@testing-library/react` (not the deprecated
  `@testing-library/react-hooks`).
- For hooks that touch RAF or timers, stub them with `vi.useFakeTimers()`
  and advance via `vi.advanceTimersByTime`.
- For hooks that own a `RefObject<HTMLVideoElement>`, construct a minimal
  fake video object satisfying the subset of the HTMLVideoElement API the
  hook actually reads.

### Mocking Tauri / Network

- `vi.stubGlobal('fetch', fetchMock)` is the correct fetch mock. **Not**
  `global.fetch = ...`.
- `vi.mock('@tauri-apps/api/core', () => ({ invoke: vi.fn() }))` then
  `vi.mocked(invoke).mockResolvedValue(...)` for dynamic mocks. The
  `vi.mock` call is hoisted.

### jsdom Quirks

- `contentEditable` focus / `document.activeElement` needs manual mocking;
  jsdom doesn't drive activeElement from `.focus()` calls reliably.
- Inline-style RGB strings render differently than the CSS string you wrote
  (e.g. `rgba(20, 20, 30, 0.85)` may come back without spaces). Assert via
  `toHaveStyle({ background: expect.stringContaining('rgba') })`.

---

## Coverage Expectations

- Every public hook export has at least one test asserting each state-
  machine transition.
- Every component test exercises: default render, loading state, error
  state, and one user interaction (click / key press).
- Every `lib/` module has tests for: happy path, empty input, malformed
  input, and any explicit fallback path (e.g. `Intl.Segmenter` unavailable).
- The Wave-1 → MVP test count grew from 167 → 448. New work should add
  tests, not remove them.

---

## Forbidden Patterns

- No `it.skip` / `it.only` left in committed code.
- No `console.log` in production code paths. Tests may use `console.error`
  to assert error logging, but always restore.
- No commented-out test blocks. Delete or fix.
- No new top-level test directory without updating `vitest.config.ts`
  `include`.
- No "user manually verifies" acceptance criteria. All verification is
  agent-executable.
