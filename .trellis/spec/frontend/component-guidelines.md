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
- No CSS files per component — `App.css` is the only stylesheet and contains
  resets only. Component styles live in the `styles` const.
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
