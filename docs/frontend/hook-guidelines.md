# Hook Guidelines

> Custom hook conventions in JoJo Listen.

---

## Overview

All custom hooks live in `src/hooks/`, one file per hook, named `useXxx.ts`.
Hooks own their own state machines (A-B loop, playback rate, subtitle
analysis flow). Components consume hooks via destructured returns and stay
thin.

---

## File Structure

Standard shape, mirrored from `src/hooks/useABLoop.ts`:

```ts
import { useState, useCallback, useRef, useEffect } from 'react';
import type { SubtitleCue } from '../lib/subtitle/types';

// State machine transitions documented as a comment block at the top.
//   idle     + setAPoint  → a_set
//   a_set    + setBPoint  → ab_set
//   ...

export type ABLoopStatus = 'idle' | 'a_set' | 'ab_set' | 'looping';

export interface ABLoopState {
  status: ABLoopStatus;
  aTime: number | null;
  bTime: number | null;
}

export interface UseABLoopOptions {
  videoRef: React.RefObject<HTMLVideoElement | null>;
  cues?: SubtitleCue[];
}

export interface UseABLoopReturn extends ABLoopState {
  setAPoint: (time: number) => void;
  // ...
  osdMessage: string | null;
}

const OSD_DISPLAY_DURATION = 2000;
const LOOP_JUMP_COOLDOWN_MS = 200;

export function useABLoop({ videoRef, cues }: UseABLoopOptions): UseABLoopReturn {
  // ...
}
```

Rules:
- Single hook per file. File and exported function share the same name.
- Hook export is **always** a named function: `export function useXxx(...)`.
- Options interface: `Use<Name>Options`, exported (even if only used internally
  by tests).
- Return interface: `Use<Name>Return`, exported and explicitly typed on the
  function signature (`function useXxx(...): UseXxxReturn`).
- State machines are documented as a transition table at the top of the file.
- Tunable constants (`OSD_DISPLAY_DURATION`, `LOOP_JUMP_COOLDOWN_MS`,
  `START_MARGIN`, `END_MARGIN`) live as top-level `const`s above the hook.

---

## Stable Refs Pattern

For hooks that register DOM event listeners (`useKeyboardShortcuts`,
`useABLoop`), keep the callbacks in a ref so the `useEffect` registration
doesn't re-run when callback identity changes:

```ts
const callbacksRef = useRef(callbacks);
callbacksRef.current = callbacks;
```

This is intentional and required — switching to plain dependency arrays
re-registers DOM listeners on every render and drops events.

---

## RAF + timeupdate Dual Detection

For sub-second video state detection (used in `useABLoop`, `useVideoSync`),
combine the slow `timeupdate` event (~4 Hz) with `requestAnimationFrame`
(60 Hz). RAF only runs while the relevant feature is active (e.g. loop
is in `looping` state) to avoid burning frames.

When updating state inside a RAF callback, **use the functional updater**
form of `setState` to avoid stale closures:

```ts
setState((prev) => ({ ...prev, status: 'looping' }));
```

This is load-bearing for `useABLoop` — switching to the value form was a
prior bug source.

---

## Cleanup

- Every `useEffect` that adds a listener returns a cleanup function.
- Every `setTimeout`/`setInterval`/RAF handle is cleared in cleanup.
- `useKeyboardShortcuts` keeps timer refs (`osdTimerRef`) so cleanup can
  cancel pending OSD dismissals.

---

## Forbidden Patterns

- No hooks that return arrays (`[state, setState]` style). Always return a
  named object so call sites are self-documenting.
- No anonymous hooks (`export default () => {}`). Named exports only.
- No hooks that touch the DOM via `document.querySelector` — receive a
  `videoRef: RefObject<...>` from the caller.
- No `useEffect` with empty deps that calls a callback prop directly without
  going through a ref — that captures the first render's callback forever.
