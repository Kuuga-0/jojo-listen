# Component Guidelines

> How React components are built in JoJo Listen.

---

## Overview

Components are function components only (React 19). Each component lives in
its own `src/components/<Name>.tsx` and is exported as a named export with
the same PascalCase as the file. Props are typed with an exported
`<Name>Props` interface.

Styles are inline via a local `styles` constant of typed CSS-in-JS objects
that read from CSS variables (`var(--token-name)`). The project does not
use any UI library, CSS modules, Tailwind, or styled-components.

---

## Component Structure

Standard shape, mirrored from `src/components/AnalysisCard.tsx`:

```tsx
import { useEffect, useCallback, useState } from 'react';
import type { LLMResponse } from '../lib/llm/types';

export interface AnalysisCardProps {
  response: LLMResponse | null;
  isLoading: boolean;
  error: string | null;
  onClose: () => void;
  onRetry?: () => void;
}

/**
 * AnalysisCard displays LLM analysis results in a dark frosted glass style.
 * Full-screen overlay over the video area with fade + slide animation.
 */
export function AnalysisCard({
  response,
  isLoading,
  error,
  onClose,
  onRetry,
}: AnalysisCardProps) {
  const [isVisible, setIsVisible] = useState(false);
  // ...
  return (
    <div style={styles.overlay} data-testid="analysis-card-overlay" onClick={onClose}>
      <div style={styles.card} data-testid="analysis-card" onClick={(e) => e.stopPropagation()}>
        {/* ... */}
      </div>
    </div>
  );
}

const styles = {
  overlay: { /* ...uses var(--bg-primary) etc. */ },
  card:    { /* ... */ },
} as const;
```

Rules:
- Single top-level function component per file, named after the file.
- Props interface is **always** exported (`export interface XxxProps`).
- Each major DOM node carries a `data-testid` so tests don't depend on text
  matching (text repeats in this app — testid is the reliable selector).
- A short JSDoc above the component explains *what the component is for*,
  not implementation detail.

---

## Props Conventions

- Interface name: `<ComponentName>Props`, exported.
- Optional props end in `?:` and are nullable callbacks (`onRetry?: () => void`)
  or display flags.
- Boolean props read like state (`isLoading`, `isVisible`, `isExiting`), not
  as questions or commands.
- Callback props use `onXxx` (`onClose`, `onWordClick`, `onRetry`).
- Avoid `children: React.ReactNode` for components that own their layout
  (AnalysisCard, SubtitleRenderer). Use children only for shells like
  `ThemeProvider`.

---

## Styling Patterns

- All styling is inline via a `const styles = { ... } as const;` block at the
  bottom of the file.
- Colors, radii, blurs, transitions read from CSS variables defined in
  `src/theme/tokens.ts` (e.g. `background: 'var(--bg-primary)'`).
- Do **not** hardcode hex colors, rgba strings, or px radii in components —
  add a token to `tokens.ts` first, then reference it.
- Frosted glass effect: `backdropFilter: 'var(--blur-md)'` paired with a
  semi-transparent `var(--bg-primary)` background and `var(--border)`.
- Animations are driven by component state (`isVisible`, `isExiting`) and
  applied via inline style transitions that read `var(--duration-normal)`.

---

## Visual Design Conventions

> The full visual system lives in the root **`DESIGN.md`** ("The Night-Glass
> Teleprompter") and `.impeccable/design.json`. That file is the visual
> authority; the rules below are the *code-level* contracts that enforce it.
> Established during the window-chrome re-art-direction (Popover, PlayerSurface,
> SubtitleBar).

### Convention: Accent is the live moment only

**What**: `var(--accent)` (Iris `#6c63ff`) marks exactly ONE live thing per
surface at rest — the active subtitle word, the playing transport glyph, the
now-playing left-line, or `:focus-visible`. A resting (non-playing) control is
never accent-colored.

**Why**: The accent's rarity is what makes "what is live right now" readable at
a glance. Purple buttons/gradients/shadows dilute it and read as generic
AI-purple (a named anti-reference).

**Forbidden**: accent fills on large areas, accent on resting controls, a
second accent hue. Status colors (`--error`/`--success`/`--warning`) are status
only, never accents.

### Convention: Global focus ring, never per-component

**What**: A single `:focus-visible { outline: 2px solid var(--accent);
outline-offset: 2px; }` rule in `App.css` covers every control. Custom
non-`<button>` controls that must be keyboard-operable (e.g. clickable subtitle
words) get `role="button"`, `tabIndex={0}`, and an Enter/Space `onKeyDown` so
they inherit it.

**Why**: One source of truth for focus. `:focus` (not `-visible`) would flash on
mouse click. The resting hairline border is NOT a focus indicator.

### Convention: Reduced motion is a dual path

**What**: Every animation needs BOTH:
1. a JS branch via `useReducedMotion()` (motion/react) for Motion-driven
   springs/staggers — collapse to opacity-only or instant, AND
2. the global `@media (prefers-reduced-motion: reduce)` collapse in `App.css`
   for CSS transitions/keyframes.

**Why**: This is an always-on-top overlay in peripheral vision; reduced motion
is a requirement, not a nicety. JS motion and CSS motion are separate engines —
covering only one leaves the other animating.

> **Warning**: Never gate content *visibility* on a class-triggered reveal.
> Transitions pause on hidden tabs and headless renders, so the reveal never
> fires and the surface ships blank. Reveals enhance an already-visible default.

### Convention: Additive tokens only

**What**: Never modify or shadow an existing token in `tokens.ts`. Add a NEW
key, then mirror it into the `cssVariables` map in the same edit (that map is
what `ThemeProvider` injects on `:root[data-theme="dark-frosted"]`).

**Why**: Surfaces share tokens — changing a value silently re-skins every
surface. A forgotten `cssVariables` mirror means `var(--x)` resolves to nothing.

**Example**: `--shadow-card-rim` and `--font-size-display` were added this way.

### Convention: Structure in hairlines, depth in glass, never boxes

**What**: Draw structure with 1px `var(--border)` dividers and tonal layering.
Forward/floating glass surfaces carry a rim-light (`inset 0 1px 0
rgba(255,255,255,0.04)`, see `--shadow-card-rim` / `--shadow-popover`). Data
textures (e.g. library-row progress) are 1px underlays, not filled or boxed
bars.

**Why**: Card boxing in a 360x480 popover the user opens 30x a day reads as
heavy and generic. Hairlines keep density without weight.

**Forbidden**: bordered/shadowed "cards" around list rows; `border-left` /
`border-right` greater than 1px as a colored accent stripe.

---

## Accessibility

- Every interactive control (`button`) carries an `aria-label` when the
  visible label is an icon or symbol (`aria-label="Close analysis"` on the
  `✕` button in AnalysisCard).
- Modal-style overlays handle Escape via a `keydown` listener registered on
  `document` and removed on unmount.
- Click-outside-to-close is implemented by attaching `onClick={onClose}` to
  the overlay and `onClick={(e) => e.stopPropagation()}` to the card.

---

## Forbidden Patterns

- No default exports (`export default function ...`). Always named exports
  so refactors don't silently rename imports.
- No CSS files per component — `App.css` is the only stylesheet. It contains
  exactly: the transparent borderless-window reset, the global `:focus-visible`
  ring, and the `@media (prefers-reduced-motion)` collapse. Component styles
  live in the `styles` const.
- Never reintroduce a light-mode `:root`, a `prefers-color-scheme` block, or
  Tauri starter boilerplate (`.logo`, `.container`, greet-input) into `App.css`.
  It was deleted during the chrome re-art-direction because its light defaults
  (`#f6f6f6` bg, `#0f0f0f` ink, Inter) fought the dark `dark-frosted` token
  system. Single-theme by design — light mode is out of scope per PRD.
- No em-dash anywhere — not in copy, strings, or comments. Use periods, commas,
  or colons. (A stray em-dash in an `App.css` comment was the only anti-slop
  violation caught in review.)
- No third-party UI libraries (shadcn, MUI, Chakra, Mantine). MVP guardrail:
  "完全自定义样式".
- No prop drilling more than one level — lift to a hook (`useABLoop`,
  `useSubtitleAnalysis`) or to `App.tsx` if it crosses two components.
- No `React.FC<>` — use the `function Component(props: Props)` form.

---

## Common Mistakes (to avoid)

- Hardcoding rgba/hex in components — add a token instead.
- Using `getByText` in tests when the text appears multiple times — prefer
  `getByTestId`.
- Forgetting to `stopPropagation` on the inner card of an overlay — clicking
  inside dismisses the modal otherwise.
