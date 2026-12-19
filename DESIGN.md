---
name: JoJo Listen
description: A dark frosted-glass menubar utility for learning by listening — the night-glass teleprompter.
colors:
  iris: "#6c63ff"
  iris-hover: "#7b73ff"
  iris-soft: "#6c63ff4d"
  night-base: "#14141ed9"
  night-raised: "#1e1e2de6"
  night-panel: "#282837f2"
  ink: "#e8e8f0"
  ink-muted: "#a0a0b0"
  ink-faint: "#666666"
  scrim: "#00000080"
  hairline: "#ffffff1a"
  glass-fill: "#ffffff0d"
  error: "#f87171"
  success: "#4ade80"
  warning: "#fbbf24"
typography:
  display:
    fontFamily: "-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif"
    fontSize: "24px"
    fontWeight: 500
    lineHeight: 1.4
    letterSpacing: "normal"
  headline:
    fontFamily: "-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif"
    fontSize: "20px"
    fontWeight: 500
    lineHeight: 1.3
    letterSpacing: "normal"
  title:
    fontFamily: "-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif"
    fontSize: "14px"
    fontWeight: 600
    lineHeight: 1.3
    letterSpacing: "normal"
  body:
    fontFamily: "-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif"
    fontSize: "14px"
    fontWeight: 400
    lineHeight: 1.5
    letterSpacing: "normal"
  label:
    fontFamily: "-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif"
    fontSize: "12px"
    fontWeight: 600
    lineHeight: 1.3
    letterSpacing: "0.04em"
  caption:
    fontFamily: "-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif"
    fontSize: "12px"
    fontWeight: 400
    lineHeight: 1.3
    letterSpacing: "normal"
  mono:
    fontFamily: "ui-monospace, SFMono-Regular, 'SF Mono', Menlo, Consolas, monospace"
    fontSize: "12px"
    fontWeight: 400
    lineHeight: 1.3
    letterSpacing: "normal"
rounded:
  xs: "4px"
  sm: "8px"
  md: "12px"
  lg: "16px"
  pill: "999px"
spacing:
  "1": "4px"
  "2": "8px"
  "3": "12px"
  "4": "16px"
  "5": "20px"
  "6": "24px"
  "8": "32px"
components:
  button-primary:
    backgroundColor: "{colors.glass-fill}"
    textColor: "{colors.ink}"
    typography: "{typography.body}"
    rounded: "{rounded.sm}"
    padding: "0 12px"
    height: "32px"
  button-primary-hover:
    backgroundColor: "{colors.night-raised}"
    textColor: "{colors.ink}"
  pill-secondary:
    backgroundColor: "transparent"
    textColor: "{colors.ink}"
    typography: "{typography.caption}"
    rounded: "{rounded.pill}"
    padding: "0 12px"
    height: "28px"
  pill-secondary-disabled:
    textColor: "{colors.ink-faint}"
  icon-button:
    backgroundColor: "transparent"
    textColor: "{colors.ink}"
    rounded: "{rounded.xs}"
    height: "28px"
    width: "28px"
  input-field:
    backgroundColor: "{colors.glass-fill}"
    textColor: "{colors.ink}"
    typography: "{typography.caption}"
    rounded: "{rounded.sm}"
    padding: "8px 10px"
  library-row:
    backgroundColor: "transparent"
    textColor: "{colors.ink-muted}"
    typography: "{typography.body}"
    height: "36px"
    padding: "8px 12px 8px 16px"
---

# Design System: JoJo Listen

## 1. Overview

**Creative North Star: "The Night-Glass Teleprompter"**

JoJo Listen is a dark, frosted pane of glass that floats over whatever you are
already doing and feeds you one line at a time. Everything in the system is
built so the *subtitle* is the only thing that ever feels bright — the chrome is
night-toned translucent glass (`data-theme="dark-frosted"`), the controls are
weightless and hairline-drawn, and the single Iris accent appears only to mark
the live moment. The window is borderless across all three shapes (popover, mini,
subtitle-bar); identity is carried entirely by surface, type, and motion, never
by OS chrome.

Density is deliberately low and the type scale is small and fixed (10–24px, no
fluid clamps): this is a utility that sits in a corner, not a page you scroll.
The frosted translucency is **functional, not decorative** — the app is an
always-on-top overlay, so seeing the desktop blurred behind it is what makes it
feel like a heads-up layer rather than an opaque box stealing your screen. The
system explicitly rejects the **generic SaaS dashboard** (no card grids, no
sidebar nav, no hero-metrics) and the **gamified language app** (no streaks, no
badges, no confetti). It also refuses the **half-finished frameless window**:
every surface has a deliberate shape, notch, and shadow so it reads as designed,
not unfinished.

**Key Characteristics:**
- Frosted dark glass surfaces (`backdrop-filter: blur(20–40px)`) over a
  translucent night-toned base — functional overlay material, not decoration.
- One accent (Iris `#6c63ff`), reserved for the live/active moment only.
- Small fixed type scale; the subtitle is the largest, brightest element on
  screen by design.
- Weightless controls: hairline 1px borders, fills that appear on interaction.
- Spring-and-crossfade motion with a full `prefers-reduced-motion` path on every
  animation.

## 2. Colors

A nocturnal, near-monochrome palette: layered translucent blue-blacks for every
surface, a cool ink ramp for text, and a single violet accent that is the only
saturated color in the system.

### Primary
- **Iris** (`#6c63ff`): The one accent. Used exclusively for the *live moment* —
  the active subtitle word's highlight fill, the primary action's intent, focus
  state. Never decorative, never a fill for large areas.
- **Iris Hover** (`#7b73ff`): A single step brighter, for accent hover only.
- **Iris Soft** (`#6c63ff4d`, 30% Iris): The click-through tell — the
  subtitle-bar border swaps to this tint when the surface goes click-through, so
  the user can see the overlay is "passthrough" without any text label.

### Neutral
The surfaces are a three-step translucent ramp over the desktop behind them —
darkness *and* opacity increase together as a surface comes forward:
- **Night Base** (`#14141ed9`, ~85% opaque): The popover surface and primary
  glass. The furthest-back, most see-through layer.
- **Night Raised** (`#1e1e2de6`, ~90% opaque): The subtitle-bar overlay and
  raised panels. Slightly more opaque to keep subtitle text legible over busy
  desktops.
- **Night Panel** (`#282837f2`, ~95% opaque): The most-forward, near-solid
  layer for dense controls.
- **Ink** (`#e8e8f0`): Primary text — titles, the subtitle line, active labels.
- **Ink Muted** (`#a0a0b0`): Secondary text — library row names at rest, meta,
  helper copy. (≥4.5:1 over all three night surfaces.)
- **Ink Faint** (`#666666`): Disabled state, the faintest hints. Decorative /
  large-text use only — below AA for body, so never use it for readable copy.
- **Hairline** (`#ffffff1a`, 10% white): Every border, divider, and notch
  stroke. The system draws structure in 1px hairlines, not fills.
- **Glass Fill** (`#ffffff0d`, 5% white): The faint translucent fill of inputs
  and the primary button — a whisper of a surface, not a solid.
- **Scrim** (`#00000080`, 50% black): The dimming layer behind the subtitle
  renderer card so text floats clear of video.

### Semantic
- **Error** (`#f87171`), **Success** (`#4ade80`), **Warning** (`#fbbf24`):
  Status only. These are the only other saturated colors permitted, and only in
  status context — never as accents or fills.

### Named Rules
**The One Live Moment Rule.** Iris marks exactly one thing at a time: the word
you are hearing right now, or the action you are about to take. If two Iris
elements are lit on one surface, one is wrong. Its rarity is what makes the
active word readable at a glance.

**The Ink Floor Rule.** Readable text is `Ink` or `Ink Muted` — never
`Ink Faint`. `#666` is for disabled controls and decoration only; it falls below
4.5:1 and is forbidden for any copy the user must read.

## 3. Typography

**Body / Display Font:** System sans — `-apple-system, BlinkMacSystemFont,
"Segoe UI", Roboto` (native on every platform).
**Numeric / Mono Font:** `ui-monospace, SF Mono, Menlo, Consolas`.

**Character:** One humanist system sans does all the structural work — there is
no display pairing, because a utility this small gains nothing from a second
voice. Contrast comes from weight and size, not font changes. Mono is reserved
strictly for *numbers that change* (playback rate, progress %, timestamps) so
they don't reflow as digits tick.

### Hierarchy
- **Display** (500, 24px, 1.4): The active subtitle word in `SubtitleRenderer` —
  the literal star of the product, the largest and brightest type on screen.
- **Headline** (500, 20px, 1.3): The subtitle line in the `subtitle-bar`
  overlay surface.
- **Title** (600, 14px): Surface titles — "JoJo Listen", settings headers.
- **Body** (400, 14px, 1.5): Library row names, button labels, the working text
  of the interface.
- **Label** (600, 12px, uppercase, 0.04em): Section markers like "LIBRARY".
  The only uppercase-tracked type in the system; used sparingly as a quiet
  divider, not above every block.
- **Caption** (400, 12px): Pills, hints, secondary helper copy.
- **Mono** (400, 12px, `SF Mono`): Playback rate, progress percent, A–B
  timestamps — anything numeric and live.

### Named Rules
**The Mono-for-Numbers Rule.** Any value that ticks or counts (1.5x, 47%,
00:12) is set in mono so its width is stable. Prose and labels are never mono.

**The Fixed-Scale Rule.** Type sizes are fixed px, never fluid `clamp()`. This
is a corner utility at a constant size; a heading that shrinks in the mini player
would look broken, not responsive.

## 4. Elevation

A frosted-glass elevation model: depth is conveyed by **translucency + backdrop
blur + a single soft ambient shadow**, layered over hairline borders — not by
stacked drop-shadows. A surface feels "forward" because it is more opaque, more
blurred behind, and lifted by one large soft shadow with a 1px inset highlight
along its top edge (the classic frosted-glass rim-light).

### Shadow Vocabulary
- **Popover Lift** (`box-shadow: 0 18px 60px rgba(0,0,0,0.42), inset 0 1px 0 rgba(255,255,255,0.04)`):
  The floating popover. A deep, soft, far-cast shadow plus an inset top
  hairline that catches "light" on the glass edge.
- **Card** (`box-shadow: 0 8px 32px rgba(0,0,0,0.3)`): Raised cards and the
  subtitle-bar overlay.
- **Button** (`box-shadow: 0 2px 8px rgba(0,0,0,0.2)`): Reserved for the rare
  control that must read as pressable off the glass.

### Blur Vocabulary
- **Blur Medium** (`backdrop-filter: blur(20px)`): Raised panels.
- **Blur Large** (`backdrop-filter: blur(40px)`): The popover surface — the
  desktop behind it dissolves into soft color so the controls read clearly.

### Named Rules
**The Functional-Glass Rule.** Blur and translucency exist because this app
floats over your desktop — they earn their place by showing context behind an
overlay. They are forbidden as decoration on any surface that isn't actually
floating over other content.

**The Rim-Light Rule.** Forward glass surfaces carry a `inset 0 1px 0
rgba(255,255,255,0.04)` top highlight. It's the one detail that separates
"designed frosted panel" from "div with a blur filter."

## 5. Components

Components are **ambient and weightless**: hairline 1px borders, transparent or
5%-white fills, and state shown through quiet background and border shifts rather
than heavy color. Nothing has a solid colored fill except the live subtitle word.

### Buttons
- **Shape:** Gently rounded (8px / `rounded.sm` for the primary button; `4px`
  for icon buttons).
- **Primary** ("Import video"): 5%-white glass fill (`glass-fill`), 1px hairline
  border, `ink` text + leading 16px icon, 32px tall, `0 12px` padding. Reads as
  a faint raised pane, not a saturated CTA.
- **Hover / Focus:** Background lifts to `night-raised` over `120ms` ease-out
  (`--motion-fast`). Focus-visible draws a 2px Iris ring (see Do's).
- **Icon buttons:** 28×28, fully transparent at rest, `4px` radius, hover paints
  a faint glass fill. Used for collapse toggle, settings gear, back.

### Chips / Pills
- **Secondary pill** ("Mini" / "Subtitle bar" surface launchers): transparent,
  1px hairline border, fully `pill`-rounded (999px), 28px tall, `caption` type.
- **Hover:** Border brightens (no fill). **Disabled:** `ink-faint` text, 0.6
  opacity, `not-allowed` cursor — the surface launchers are dim until a video is
  loaded.

### Cards / Containers (the surfaces themselves)
- **Corner Style:** Popover 16px (`rounded.lg`); subtitle-bar 12px
  (`rounded.md`).
- **Background:** Translucent night ramp (`night-base` / `night-raised`) +
  `backdrop-filter` blur.
- **Shadow Strategy:** Popover Lift / Card from Elevation. Never stack multiple
  shadows.
- **Border:** Always a single 1px `hairline`. The subtitle-bar border swaps to
  `iris-soft` in click-through mode.
- **Internal Padding:** `space-4` (16px) horizontal gutters; `space-3` (12px)
  vertical rhythm.

### Inputs / Fields
- **Style:** 5%-white `glass-fill`, 1px hairline border, 8px radius, `8px 10px`
  padding, `caption` type, no default outline.
- **Focus:** Border shifts toward `ink` / Iris over `120ms`; pair with a visible
  focus ring for keyboard users (the bare border shift alone is not enough for
  AA).

### List rows (Library)
- **Style:** Full-width transparent button, 36px tall, name (`ink-muted` →
  `ink` on hover) on the left, mono meta (watch count · progress %) right-aligned.
- **Dividers:** 1px `hairline` top border between rows — no card boxing. The
  list is a quiet ledger, not a grid of cards.
- **Empty state:** Centered `ink-faint` copy that teaches the next step — "No
  videos yet. Import to start." — never a bare "nothing here."

### Signature: The Popover
The 360×480 frosted floating panel is the identity of the app. A top-center
triangular **notch** (filled `night-base`, hairline stroke) ties it to the
menubar icon. It springs in (`scale 0.97 → 1`, `opacity 0 → 1`, spring stiffness
420 / damping 32) from `transform-origin: top center`, and crossfades between its
library and settings sub-screens. Reduced motion replaces the spring with a
120ms linear opacity fade and drops the scale entirely.

### Signature: The Active-Word Highlight
In `SubtitleRenderer`, the word currently being spoken gets an Iris background
fill with a `150ms` background+color transition; words are individually
clickable to trigger LLM analysis. This is the single most important interaction
in the product — the Iris fill is the "live moment" the One Live Moment Rule
protects.

## 6. Do's and Don'ts

### Do:
- **Do** keep Iris (`#6c63ff`) for the live moment only — the active subtitle
  word, the primary intent, focus. One lit Iris element per surface, maximum.
- **Do** draw structure in 1px `hairline` (`rgba(255,255,255,0.1)`) borders and
  dividers. Hairlines and tonal layering carry the whole system.
- **Do** set every ticking number (rate, %, timestamps) in mono so widths stay
  stable.
- **Do** give every animation a `prefers-reduced-motion: reduce` path —
  crossfade or instant. This is an always-on-top overlay in peripheral vision;
  reduced motion is a requirement, not a nicety.
- **Do** add a visible focus ring (2px Iris) for keyboard users on every
  interactive control; the resting hairline border is not a focus indicator.
- **Do** keep the subtitle the brightest, largest element on every surface.
  Chrome recedes; content leads.

### Don't:
- **Don't** build a **generic SaaS dashboard** — no card grids, no left-sidebar
  nav, no hero-metric blocks, no settings-panel sprawl. The library is a hairline
  ledger, not a grid of cards.
- **Don't** add **gamified language-app** ornament — no streaks, badges,
  mascots, confetti, or reward animations. The learner is an adult.
- **Don't** ship a **half-finished frameless window** — every surface needs a
  deliberate shape, notch, and shadow. A bare blurred rectangle with no notch or
  rim-light reads as unfinished.
- **Don't** use frosted glass / blur decoratively. It is functional overlay
  material here; on any surface not floating over other content, it's banned.
- **Don't** use `Ink Faint` (`#666`) for any text the user must read — it's
  below 4.5:1. Disabled and decoration only.
- **Don't** introduce a second accent or fill large areas with Iris. The only
  saturated fill in the system is the active word.
- **Don't** revive `src/App.css` — its light-mode `:root` (`#f6f6f6` bg,
  `#0f0f0f` ink, Inter) is dead Tauri starter boilerplate that fights this dark
  token system. The real source of truth is `src/theme/tokens.ts`.
- **Don't** use fluid `clamp()` type. Sizes are fixed px; a heading that shrinks
  in the mini player looks broken, not responsive.
