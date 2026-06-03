# Type Safety

> TypeScript conventions in JoJo Listen.

---

## Overview

TypeScript ~5.8, strict mode, React 19 types. Every domain has a `types.ts`
that holds only `interface` and `type` declarations — no runtime code. The
project ships **without** Zod or any runtime schema library; validation
happens at the SQLite/Tauri boundary inside Rust.

---

## Where Types Live

| Location | What goes there |
|----------|-----------------|
| `src/lib/<domain>/types.ts` | Public domain types (`SubtitleCue`, `LLMResponse`) |
| `src/hooks/<useXxx>.ts` | `Use<Name>Options`, `Use<Name>Return`, hook-local types |
| `src/components/<Xxx>.tsx` | `<Name>Props` interface |
| Inline | Closure-local helper types only |

Domain types are always re-exported via `lib/<domain>/index.ts`.

---

## Interface vs Type

Defaults:
- **`interface`** for object shapes that are likely to be extended or that
  represent a public API (props, hook options, hook returns, domain entities).
- **`type`** for unions, discriminated unions, and aliases of primitives or
  computed types.

Examples from the codebase:

```ts
// interface — entity
export interface SubtitleCue {
  id: string;
  startTime: number;
  endTime: number;
  text: string;
  originalText: string;
}

// type — union
export type SubtitleFormat = 'srt' | 'ass';
export type ABLoopStatus = 'idle' | 'a_set' | 'ab_set' | 'looping';
export type DisplayMode =
  | 'word-segmented'
  | 'word-segmented-translation'
  | 'plain'
  | 'plain-translation';
```

---

## State Machine Types

State machines are encoded as a string literal union (`ABLoopStatus`) plus a
state object that the union narrows. Document transitions as a comment table
at the top of the hook file:

```ts
//   idle     + setAPoint  → a_set
//   a_set    + setBPoint  → ab_set
//   ...
```

The comment is the source of truth — the implementation must match it. When
you change a transition, update the comment in the same edit.

---

## Tauri Invoke Types

Type the result of every `invoke` call:

```ts
const response = await invoke<LLMResponse>('analyze_sentence', {
  sentence,
  context,
});
```

The argument object should match the Rust command signature in
`src-tauri/src/llm/mod.rs` (camelCase on the JS side, the Tauri bridge
maps to snake_case Rust params).

---

## Optional vs Nullable

- Use `T | null` for "intentionally absent" values that are part of the API
  shape (e.g. `aTime: number | null`).
- Use `?:` for optional callbacks and config (e.g. `onRetry?: () => void`,
  `cues?: SubtitleCue[]`).
- Avoid `T | undefined` in props — prefer `?:`.

---

## `as const` and Literal Inference

Use `as const` for:
- Design token objects in `src/theme/tokens.ts`
- Inline `styles` objects in components
- Frozen tuples used for keyboard-shortcut maps

This keeps literal types (e.g. `'word-segmented'` instead of `string`) so
the compiler catches typos in display modes, statuses, and CSS variable
names.

---

## Type Assertions

- Avoid `as Something` casts. Where unavoidable (Intl.Segmenter not in ES2020
  lib), document the reason inline: `(Intl as any)['Segmenter']`.
- Never use `as unknown as T` to silence errors — fix the source type.
- Test fixtures may use minimal partial objects, but cast through the public
  type, not `any`.

---

## Forbidden Patterns

- No `any` in production code. The only allowed escape hatches:
  - `Intl.Segmenter` access (documented above)
  - Mock implementations inside `__tests__/` files
- No `// @ts-ignore` / `// @ts-expect-error` without a one-line comment
  explaining what the upstream issue is.
- No re-declaring shared domain types in multiple files. Import from the
  domain's `types.ts`.
- No widening props to `Record<string, unknown>` — be explicit.
