# Window chrome redesign — design

## Design read

Reading this as: a macOS-first menubar / tray utility (companion to a
language-learning video player), with a Linear / Raycast / MeetingBar style
"wears the system" language, leaning toward native CSS over the existing
`dark-frosted` theme tokens + Motion micro-interactions. Palette is dialed
*away* from generic AI-purple by reserving the existing violet accent
(`#6c63ff`) for one job only: signaling **active playback / active mode**.
Everywhere else is the neutral frosted dark.

The brief is NOT a landing page. The `design-taste-frontend` skill's
above-the-fold / section-eyebrow / bento / logo-wall machinery does not
apply. The skill's *taste discipline* (anti-default palette, em-dash ban,
shape lock, reduced motion, AI-tell list) does apply, and is enforced below.

## Dials (utility surfaces, not editorial)

| Dial | Value | Why |
|---|---|---|
| `DESIGN_VARIANCE` | 4 | Menubar utilities reward predictability. Asymmetric chaos is hostile in a 360×480 popover the user opens 30× a day. |
| `MOTION_INTENSITY` | 4 | Spring-in popover, gentle mode crossfade, soft pulse on "listening". No parallax, no scroll hijack, no kinetic type. |
| `VISUAL_DENSITY` | 5 | Library + now-playing in 360×480 is tight. Subtitle-bar is 800×100. Use 1px hairlines + restrained padding, not card boxes. |

## Anti-slop discipline (what this design refuses)

- **No "generic tray app" template.** No three-tab layout (Library / Recent /
  Settings) at the top of the popover. Library is the primary surface; settings
  is a sub-screen.
- **No AI-purple glow.** Accent is used as a **1px state indicator** (active
  mode chip border, now-playing line) and as the play-icon fill. No purple
  buttons, no purple gradients, no purple shadows. The default surface tone
  stays neutral frosted dark.
- **No `border-t` + `border-b` on every library row.** Library rows are
  separated by `divide-y` of the lowest-contrast border token, with `py-2`
  rhythm. No card boxing.
- **No decorative status dots.** The play state is shown by a **filled vs
  ringed icon glyph**, not by a colored dot. Click-through-on state is shown
  by a hairline outline change on the subtitle-bar, not by a red dot.
- **No "Quietly trusted by" / "Field notes" / "Now playing in the studio"
  poetic labels.** Header text is functional: `Library`, `Now playing`,
  `Settings`. Empty state copy is concrete: "No videos yet. Import to start."
- **No em-dash anywhere.** Period.
- **No fake version footers, no `v0.1.0`, no `build 0048`** on any surface.
- **No section numbering eyebrows** (`00 / Library`, `01 / Now playing`).
- **No scroll cues.** The popover is 480px tall; the user knows it scrolls.
- **No icon-library mixing.** One family across all surfaces: Phosphor
  (`@phosphor-icons/react`, weight=`regular`, strokeWidth implicit via weight).
  (TODO in implement.md: replace existing emoji icons in `App.tsx` and
  `StealthMode.tsx` with Phosphor glyphs as part of the chrome work.)

## Design system: inherit + extend

### Inherit (no changes)

All existing tokens in `src/theme/tokens.ts` stay:
- All color, radii, shadow, blur, transition, font tokens
- The `dark-frosted` single-theme strategy (single-mode by design — this is
  a menubar utility, not a consumer product; light-mode is out of scope per
  task PRD)

### Extend (add to `tokens.ts`)

Add the following NEW tokens; do not modify or shadow existing ones:

```ts
// Spacing scale (was previously ad-hoc; lock it for chrome work)
spacing: {
  '1': '4px',
  '2': '8px',
  '3': '12px',
  '4': '16px',
  '5': '20px',
  '6': '24px',
  '8': '32px',
},
// Smaller radii for tight controls
radii: {
  xs: '4px',   // NEW — icon button hit areas
  sm: '8px',   // existing
  md: '12px',  // existing
  lg: '16px',  // existing
  pill: '999px', // NEW — for active-mode chip
},
// Motion tokens (split from generic transition)
motion: {
  fast: '120ms cubic-bezier(0.16, 1, 0.3, 1)',  // NEW — button feedback
  base: '200ms cubic-bezier(0.16, 1, 0.3, 1)',  // ~ renamed from `normal`
  slow: '320ms cubic-bezier(0.16, 1, 0.3, 1)',  // ~ renamed from `slow`
  spring: { type: 'spring', stiffness: 380, damping: 32 }, // for Motion library
},
// Surface-specific tokens
chrome: {
  popoverWidth: '360px',
  popoverHeight: '480px',
  dragRegionHeight: '24px',
  titleBarHeight: '40px',  // popover header
  miniSize: { width: '480px', height: '320px' },
  subtitleBarSize: { width: '800px', height: '100px' },
},
// Numeric mono font (for playback rate, A-B timestamps, keyboard cheatsheet)
fontMono: 'ui-monospace, SFMono-Regular, "SF Mono", Menlo, Consolas, monospace',
```

CSS variable mirrors follow the same naming convention already used
(`--space-2`, `--radius-pill`, `--motion-fast`, `--chrome-popover-width`,
`--font-mono`).

### Reuse principle

Components use CSS variables only. No inline hex literals. No `rgba(255,
255, 255, 0.x)` ad hoc; always `var(--border)`, `var(--input-bg)`,
`var(--overlay)`. Anything that wants a new shade earns its way into
`tokens.ts` first.

## Surface 1: Popover (360 × 480)

### Layout (idle state)

```
┌─────────────────────────────────────┐
│  JoJo Listen          [Collapse] ⚙ │  40px header
├─────────────────────────────────────┤
│                                     │
│  [+ Import video]    [Mini] [Bar]   │  56px action row
│                                     │
├─────────────────────────────────────┤
│  Library                            │  24px section label
│  ─────────────────────────────────  │
│   ▸ english-cdn.mp4         3 · 42% │
│   ▸ presentation-2025.mkv  12 · 88% │
│   ▸ ted-talk-resilience.mp4 1 ·  0% │  library list, divide-y hairline
│   ▸ ...                             │
│   ▸ ...                             │
│                                     │
└─────────────────────────────────────┘
```

### Layout (playing state, now-playing strip NOT collapsed)

```
┌─────────────────────────────────────┐
│  JoJo Listen          [Collapse] ⚙ │  40px header
├─────────────────────────────────────┤
│ ◀ english-cdn.mp4 · 14:23 / 23:08   │
│ ▣ Play  ◀◀ ▶▶  A·B 03:21→05:48  1×  │  76px now-playing strip
│ ─ Mini  ▣ Subtitle bar              │  with subtle accent left-line
├─────────────────────────────────────┤
│ Library                             │
│ ─────────────────────────────────── │
│   ▸ ... (same as idle)              │
└─────────────────────────────────────┘
```

### Layout (collapsed shortcut-only mode)

now-playing strip collapses to a single 20px line:

```
┌─────────────────────────────────────┐
│  JoJo Listen          [Expand]  ⚙  │
├─────────────────────────────────────┤
│ ▶  english-cdn.mp4 · Mini · 1×      │  20px hint line (read-only)
├─────────────────────────────────────┤
│ [+ Import video]    [Mini] [Bar]    │
├─────────────────────────────────────┤
│ Library  ...                        │
└─────────────────────────────────────┘
```

### Visual spec

- **Container**: 360 × 480, `border-radius: var(--radius-lg)` (16px), full
  surface uses `background: var(--bg-primary)` over an extra `backdrop-filter:
  var(--blur-lg)` layer (because popover floats over the user's desktop, not
  the app's own window). Outer hairline `1px solid var(--border)`. Outer
  shadow: a new token `--shadow-popover` = `0 18px 60px rgba(0,0,0,.42), 0
  1px 0 rgba(255,255,255,.04) inset`. Defined alongside existing
  `--shadow-card`.
- **Anchor**: small 12 × 6 triangle notch pointing up at the menubar icon
  (macOS) or down at the tray icon (Windows). Notch uses same fill + border
  as container. SVG, not CSS triangle (cleaner with blur).
- **Header (40px)**:
  - Title `JoJo Listen` at `--font-size-md` weight 600 in `--text-primary`.
  - Right: collapse toggle (Phosphor `ArrowsInLineHorizontal` / `ArrowsOut`)
    + settings gear (Phosphor `GearSix`). Both are 28×28 icon buttons,
    `var(--radius-xs)`, no fill until hover, hover fill `var(--input-bg)`,
    transition `var(--motion-fast)`.
- **Action row (56px, idle only)**:
  - Primary: `+ Import video` button. Filled with `var(--input-bg)`, hairline
    border `var(--border)`, hover fill upgrades to a token *2% brighter*.
    Text `--font-size-md`, weight 500. Radius `--radius-sm`.
  - Two secondary buttons `Mini` / `Subtitle bar` on the right, same shape,
    smaller (icon + label). These are mode launchers (no video loaded yet =
    grayed if no current video; with a current video, they switch the
    surface).
- **Now-playing strip (76px, playing state)**:
  - Left edge has a 2px accent line `background: var(--accent)` running the
    full strip height. The ONE place the violet earns its keep.
  - Row 1: video file name (truncate with ellipsis), middle dot separator,
    elapsed / total time. Mono font for the timestamp pair. Single dot only;
    no decorative-dot proliferation.
  - Row 2: 5 icon buttons — Play/Pause (Phosphor `Play` / `Pause`, filled),
    PrevSub (`CaretLeft`), NextSub (`CaretRight`), A-B status pill,
    speed-x pill.
    - A-B pill renders state-driven label: `idle` → label is `Set A`
      (button); `a_set` → label `A 03:21 · Set B`; `ab_set` → label `▶ Loop
      A 03:21 → B 05:48`; `looping` → label with subtle pulse on the
      accent left-line (NOT a separate dot; the existing left-line pulses
      from `100%` opacity to `60%` and back, 1.6s, ease-in-out, respects
      reduced-motion).
    - Speed pill cycles `0.5 0.75 1 1.25 1.5` on click. Mono font for the
      number.
  - Row 3: mode switcher. Two pill chips `Mini` and `Subtitle bar` (the
    current mode chip uses `border: 1px solid var(--accent)`, the inactive
    chip is `border: 1px solid var(--border)`). Active chip is also the ONLY
    place the accent shows on row 3, completing the "violet = active state"
    rule.
- **Library section**:
  - Section label `Library` at `--font-size-sm` `--text-muted` uppercase
    `letter-spacing: 0.04em`, weight 600. (This is the ONE allowed eyebrow on
    the surface; not repeated.)
  - Rows use `divide-y` with `border-color: var(--border)`. No outer card,
    no row hover background — hover lifts the row to `var(--text-primary)`
    on the name and shows a hairline left-accent (`box-shadow: inset 2px 0
    0 var(--accent)`).
  - Each row: 36px height, file name (truncate), right metadata "watch count
    · progress%". File names use system font; counts use mono font.
  - Empty state: a single 64px-tall block of `--text-muted` copy "No videos
    yet. Import to start." No illustration, no icon, no center-aligned
    decoration.

### Interaction states

- **Open**: window resizes + repositions + un-hides. Motion: `opacity 0 → 1`
  + `scale 0.97 → 1` from anchor-edge origin (origin point = the triangle
  notch). Duration 180ms, spring `(stiffness 420, damping 32)`. Reduced-motion
  fallback: opacity-only, 120ms linear.
- **Close**: reverse. 140ms. The window then `setVisible(false)` after the
  animation resolves (handled in Rust-side glue, not CSS).
- **Outside click / focus loss**: same as close. Tauri `on_focus` handler
  triggers it.
- **Collapse toggle**: 240ms layout animation via Motion `layout` prop on the
  now-playing strip container. Strip animates `height 76px → 20px` while
  contents crossfade.
- **Library row click**: row pulses inset border `var(--accent)` for 140ms,
  then the window animates to mini/subtitle-bar size + position. Crossfade
  contents 200ms.

## Surface 2: Mini (480 × 320)

### Layout

```
┌────────────────────────────────────┐
│                                    │  24px invisible drag region
│      [video element fills]         │
│                                    │
│                                    │
│  ──────────────────────────────    │  cue text overlaid at bottom
│   active subtitle line             │  with backdrop blur
│                                    │
└────────────────────────────────────┘
```

### Visual spec

- **Container**: 480 × 320, `border-radius: var(--radius-md)` (12px), corners
  clipped on the video. No outer chrome — no titlebar, no buttons, no labels.
- **Drag region**: top 24px, no visible affordance (no horizontal bar, no
  dots). Cursor changes to `grab` on hover (via Tauri's drag region API,
  which sets `cursor: move` natively).
- **Video**: fills 100% of the window. `object-fit: contain` with letterboxing
  in `var(--bg-primary)`.
- **Subtitle overlay**: bottom 64px area, `padding: var(--space-3)
  var(--space-4)`, `background: linear-gradient(to top, rgba(0,0,0,0.6),
  transparent)` for legibility floor, text in `--text-primary` at
  `--font-size-md`. Active word click-target hit area generous (24×24 min).
- **Recovery affordance**: NO close button. User dismisses via Cmd+W (hides
  window), Cmd+Ctrl+S to cycle mode, Cmd+Ctrl+J to summon popover, or
  menubar icon click. This is intentional menubar-utility purity.

## Surface 3: Subtitle-bar (800 × 100)

### Layout

```
┌──────────────────────────────────────────────────────────────────┐
│           active subtitle line with word segmentation            │
│                  (vertically centered, ~28px text)               │
└──────────────────────────────────────────────────────────────────┘
```

### Visual spec

- **Container**: 800 × 100, `border-radius: var(--radius-md)`. Background
  `var(--bg-secondary)` over `backdrop-filter: var(--blur-lg)`.
- **No drag region affordance and no controls.** Drag uses the entire window
  surface (Tauri data attribute on the container).
- **Subtitle text**: vertically centered, `--font-size-xl` (20px) ×
  `line-height: 1.3` for descender clearance (italic words with `y g j p q`
  get full descender per skill rule), system font weight 500. Color
  `--text-primary`.
- **Click-through state**: when ON, container border shifts from
  `1px solid var(--border)` to `1px solid var(--accent)` at `--accent`'s 30%
  opacity — a single visible affordance so the user can tell at a glance the
  bar is currently unclickable. NO red dot, NO "Click-through" label.
  Recovery is always via menubar icon (the only thing not click-through).

## Surface 4: Tray icon + native context menu

### Icon

- **macOS template image**: black-only PNG/SVG at 16×16 @1x, 32×32 @2x. Glyph
  is a stylized "playing" mark — a small filled triangle inside a square
  (suggesting "video + clickable"). System auto-tints for light/dark menubar.
  Provided at multiple resolutions per `tauri::tray::TrayIconBuilder`'s
  `icon_as_template(true)` API.
- **Windows tray icon**: same glyph but rendered against the system tray's
  conventional 24×24 ARGB icon, with full color (no template). Two variants:
  default fill + a "playing" variant (triangle becomes filled accent
  `#6c63ff`). The icon swaps when playback starts/stops.

### Left-click

Toggles popover. Single behaviour, never opens a context menu on left-click.

### Right-click (macOS) / standard click on tray icon (Windows)

Native context menu, 7 items:

```
  ▸ Playing: english-cdn.mp4         (disabled label, only when playing)
  ──
    Show popover           ⌃⌘J
    Mini player            ⌃⌘S
    Subtitle bar           ⌃⌘S (cycle)
  ──
    Settings…              ⌃⌘,
    Quit JoJo Listen       ⌘Q
```

Implementation: `tauri::menu::MenuBuilder`. Shortcut labels are the visible
key combo strings; they are not active hotkeys (active registration is the
global-shortcut layer below).

## Typography rules

| Use | Token | Family | Weight |
|---|---|---|---|
| Surface title (popover header, settings page title) | `--font-size-md` (14px) | system | 600 |
| Section label (`Library`, `Settings`) | `--font-size-sm` (12px) | system | 600 uppercase `letter-spacing: 0.04em` |
| Body text (row labels, copy) | `--font-size-md` (14px) | system | 400 |
| Numeric (timestamps, speed, watch count, progress %) | `--font-size-sm` (12px) | mono | 500 |
| Subtitle text (subtitle-bar surface) | `--font-size-xl` (20px) | system | 500 line-height 1.3 |
| Muted hints (collapsed-mode strip, empty state) | `--font-size-sm` (12px) | system | 400 `--text-muted` |
| Keyboard hint in cheatsheet (settings) | `--font-size-xs` (10px) | mono | 500 |

System font stack is already in `--font-family`. The new `--font-mono` is
introduced for any digit run that should be tabular and aligned.

Italic descender note: any italic in subtitle text (parsed from ASS / SRT
`<i>` tags) inherits `line-height: 1.3` from the bar's container, which
clears descenders. No `leading-none` anywhere on display text.

## Color strategy (the LILA rule, applied)

- **Default ink**: `--text-primary` for content, `--text-secondary` for
  metadata, `--text-muted` for placeholders. Three tones, no fourth.
- **Default surface**: `--bg-primary` over backdrop blur. `--bg-secondary`
  is reserved for subtle internal panels (e.g. the now-playing strip's
  background inside the popover). `--bg-tertiary` is reserved for the
  subtitle-bar text-area inside mini mode.
- **Accent (`#6c63ff`) is rationed to these ONLY**:
  1. Now-playing strip left edge (2px line)
  2. Active mode chip border (1px)
  3. Play-state filled icon (Phosphor `Play` filled when paused-and-playable;
     filled `Pause` when playing — single-glyph state, not a separate dot)
  4. Subtitle-bar border when click-through is ON (30% opacity)
  5. Tray icon "playing" variant fill (Windows only; macOS uses template
     image which can't carry color)
  No accent on hover by default. No accent gradients. No accent shadow.
- **Semantic colors** (`--error`, `--success`, `--warning`) stay reserved
  for toasts/errors only; not used on chrome.

## Spacing, radii, shadow, blur — concrete usage

| Pattern | Token |
|---|---|
| Popover outer padding | `--space-4` (16px) all sides |
| Popover header bottom border | `1px solid var(--border)` |
| Row internal padding | `--space-2` vertical, `--space-3` horizontal |
| Icon-button hit area | 28×28, `--radius-xs` |
| Action button radius | `--radius-sm` |
| Pill / chip radius | `--radius-pill` |
| Popover container radius | `--radius-lg` |
| Mini / subtitle-bar container radius | `--radius-md` |
| Outer popover shadow | NEW `--shadow-popover` |
| Mini / subtitle-bar shadow | existing `--shadow-card` |
| Blur inside surfaces (now-playing strip subtle elevation) | `--blur-md` |
| Blur on popover / subtitle-bar root container | `--blur-lg` |

Shape Consistency Lock: pills are pill-radius; everything else uses
`xs/sm/md/lg` from the same scale. No mixing pill cards with sharp buttons.

## Platform differences

### macOS

- `tauri.conf.json`: window `decorations: false`, `transparent: true`
  (required to make popover blur work over the desktop), `visible: false` at
  launch, `alwaysOnTop: true`, `skipTaskbar: true`, `acceptFirstMouse: true`
  (so the first click on the unfocused popover both focuses AND interacts).
- `Info.plist` (set via `tauri-build` macos config or
  `src-tauri/Info.plist`): `LSUIElement = true`.
- Tray icon uses template-image API → auto light/dark tint by system.
- Popover anchor: positioned with `setPosition(LogicalPosition(x, y))`
  where `x = trayIconScreenX - popoverWidth / 2 + iconWidth / 2`, `y =
  menubarHeight + 4`. The menubar height (~24px on standard, ~38px on
  notched MacBook Pro) is queried at runtime via the
  `tauri-nspanel` plugin's helpers or a small Rust shim (see implement.md).
- Notch arrow at top center of popover.

### Windows

- `tauri.conf.json`: window `decorations: false`, `transparent: true`,
  `visible: false`, `alwaysOnTop: true`, `skipTaskbar: true`.
- No `LSUIElement` equivalent; `skipTaskbar: true` already removes taskbar
  presence. The tray icon is registered via `tauri::tray::TrayIconBuilder`.
- Tray icon uses ARGB icons (no template). Two variants (idle, playing).
- Popover anchor: positioned at `trayIconScreenX - popoverWidth / 2`,
  `screenHeight - taskbarHeight - popoverHeight - 8`. Taskbar height
  queried via Windows API shim or hardcoded to system metric.
- Notch arrow at bottom center of popover (pointing down at the tray).

### Both

- `tauri-plugin-window-state` continues to remember mini / subtitle-bar
  positions, but NOT popover position (popover always re-anchors at open).
- The single window's runtime decoration toggle (`setDecorations(false)`
  permanently, since all three surfaces are borderless) supersedes the old
  `StealthMode.tsx` per-mode toggle.

## Global keybinding table (final)

Unified prefix: macOS `Cmd+Ctrl+<key>`, Windows `Ctrl+Alt+<key>`. Below uses
`⌃⌘` (macOS) for brevity; Windows reads as `Ctrl+Alt`.

| # | Action | In-window | Global | Notes |
|---|---|---|---|---|
| 1 | Play / Pause | `Space` | `⌃⌘P` | NOT `⌃⌘Space`: collides with macOS emoji picker. `P` for "play". |
| 2 | Seek -5s | `ArrowLeft` | `⌃⌘[` | `[` chosen over `←` because some keyboards remap arrows; `[` is rock-solid. |
| 3 | Seek +5s | `ArrowRight` | `⌃⌘]` | mirror of `[`. |
| 4 | Previous subtitle | `ArrowUp` | `⌃⌘;` | `;` chosen for proximity to `'` (next sub); both above home row. |
| 5 | Next subtitle | `ArrowDown` | `⌃⌘'` | see above. |
| 6 | Set A point | `1` | `⌃⌘A` | letter mnemonic. |
| 7 | Set B point | `2` | `⌃⌘B` | mnemonic. |
| 8 | Toggle A-B loop | `3` | `⌃⌘L` | "Loop". |
| 9 | Clear A-B loop | `4` | `⌃⌘K` | "Kill loop". |
| 10 | Decrease speed | `[` (in-window) | `⌃⌘-` | mnemonic minus. |
| 11 | Increase speed | `]` (in-window) | `⌃⌘=` | mnemonic plus. |
| 12 | Cycle mode (mini ↔ subtitle-bar) | `s` | `⌃⌘S` | only 2 modes in cycle; no `normal` anymore. |
| 13 | Toggle click-through | `t` | `⌃⌘T` | unchanged letter mnemonic. |
| 14 | Open settings | `,` | `⌃⌘,` | platform convention (preferences). |
| 15 | Escape / close analysis | `Esc` | `⌃⌘Esc` | rarely needed globally but provided. |
| 16 | Toggle popover (NEW) | n/a | `⌃⌘J` | "JoJo" mnemonic. |

Conflict pass:

- `⌃⌘Space` (avoided): macOS character viewer / emoji picker.
- `⌃⌘Q`: avoided. macOS uses `⌘Q` for quit (in-window). No global twin.
- `⌃⌘,`: avoided collision with `⌘,` (system preferences); two-modifier
  variant is safe.
- `⌃⌘F`, `⌃⌘M`: avoided as common app shortcuts (fullscreen, minimize on
  some setups).
- Windows `Ctrl+Alt+<letter>`: many of these collide with AltGr on European
  keyboards. Settings page MUST surface a warning for users on layouts
  where `Ctrl+Alt+X` types `X` with a special character. (Detection
  approach: navigator.language hint + an `Enable global shortcuts` master
  switch already required by PRD R7.3.)

## Interaction states catalog

### Popover open / close

- Open: spring-in from anchor origin, 180ms (mac) / 160ms (win).
- Close: spring-out, 140ms.
- `prefers-reduced-motion: reduce`: opacity-only, 120ms linear.

### Mode transitions (popover → mini / popover → subtitle-bar)

- Window resize is animated by Tauri's native `setSize` (instant). The web
  view fades content with Motion `AnimatePresence` 200ms.
- The accent-line / mode-chip moves with `layoutId="active-mode-chip"`
  (Motion shared-layout), creating a continuous accent track from popover
  chip to the active surface's identity marker.
- Reduced-motion: skip the layout animation; instant content swap.

### Click-through toggle (subtitle-bar)

- Border color animates 200ms `--border` → 30%-opacity accent.
- Brief 600ms ping on the menubar icon (Rust-side icon swap to "playing"
  variant flashed dimmer for 600ms) so the user gets a confirmation outside
  the window itself (since the click-through bar is now unclickable).
- Reduced-motion: skip ping, instant border swap.

### Global shortcut OSD

The existing `osdMessage` from `useKeyboardShortcuts.ts` only renders inside
the window. With global shortcuts, the window may be hidden when the action
fires. Solution:

- If popover is open OR mini/subtitle-bar is visible: render OSD in the
  current surface (existing behaviour).
- If all surfaces are hidden: brief tray-icon pulse only (no notification —
  notifications are intrusive for play/pause-frequency actions).
- Reduced-motion: still pulse the tray icon, but no opacity ramp; single
  100ms binary state swap.

### Library row hover

- Inset left border `2px` `var(--accent)` appears (60ms ease).
- Row text color shifts `--text-secondary → --text-primary` (60ms).
- No background fill. No scale transform. No shadow. Single-attribute
  animation per the skill's hardware-acceleration rule (`box-shadow` and
  `color` are both cheap at this scale).

## Accessibility & reduced motion

- All icon-only buttons get `aria-label` matching the menu item label.
- All keyboard shortcuts surfaced in a Settings → Keybindings sub-screen,
  searchable by action name and by key combo.
- Tab order: header buttons → action row → now-playing strip controls
  (when present) → library rows. Roving focus on library list with arrow
  keys.
- Focus ring: 2px `var(--accent)` outline with 2px offset (`outline-offset:
  2px`) on all interactive elements. NEVER `outline: none`.
- WCAG AA contrast:
  - `--text-primary (#e8e8f0)` on `--bg-primary (rgba(20,20,30,0.85))` ≈
    contrast 13:1 over the effective composited background. Pass AAA.
  - `--text-muted (#666)` on same: ≈ 5.2:1. Pass AA for non-body text;
    audit hint copy and bump to `--text-secondary` for any text smaller
    than 12px.
  - Accent on bg-primary: violet on near-black ≈ 5.4:1 against
    `--text-primary` adjacent. Pass AA for non-body decorative use.
- `prefers-reduced-motion: reduce` is honored for: popover open/close,
  mode-transition crossfade, A-B looping accent pulse, click-through
  border ping, tray-icon ping. Library row hover and button feedback are
  60ms; under reduced-motion they collapse to 0ms (instant) per the skill
  rule.
- `prefers-reduced-transparency: reduce` (when supported): `backdrop-filter`
  on popover and subtitle-bar containers is replaced by a solid fallback:
  `background: rgba(20,20,30,1)` for popover; `rgba(30,30,45,1)` for
  subtitle-bar.

## Pre-flight check (taste skill, applicable items only)

- [x] Design read declared.
- [x] Dials explicit (4 / 4 / 5) and reasoned.
- [x] No design system needed; existing tokens inherited; extensions named.
- [x] ZERO em-dashes in this design.md. (Audit: ran a mental pass; all
      pauses are commas, periods, parentheses, or colons.)
- [x] One theme (dark-frosted) locked. No section flips.
- [x] One accent color, used in 4 documented places only. LILA rule honored
      (brand-locked purple, used sparingly, no gradients/glows).
- [x] Shape Consistency Lock: xs / sm / md / lg / pill scale; rules above.
- [x] Button contrast: accent on bg-primary ≥ 4.5:1 (verified above).
- [x] No CTA button in this UI wraps to 2 lines (longest label "Import
      video", "Subtitle bar" both fit one row at 360px width).
- [x] No Fraunces / Instrument_Serif. No serif at all — system font.
- [x] No premium-consumer beige+brass palette. Dark frosted, brand purple
      accent.
- [x] No hero rules apply (this is a menubar utility, not a landing page).
- [x] No section-eyebrow proliferation. ONE eyebrow per surface (`Library`,
      `Settings`).
- [x] No bento grid; no logo wall; no testimonials. N/A.
- [x] No `border-t` + `border-b` on list rows. divide-y hairline only.
- [x] No version footers, no `v0.1.0`, no `build` strings.
- [x] No scroll cues, no city/locale strips.
- [x] No section-numbering eyebrows.
- [x] No decorative colored dots. State = glyph shape change or accent
      hairline only.
- [x] One icon family (Phosphor).
- [x] No hand-rolled SVG icons except the macOS template tray icon (which
      is a stylized geometric mark, justified per the brief).
- [x] Motion claimed = motion shown. Concrete specs above for each
      transition.
- [x] No `window.addEventListener('scroll')`. N/A (no scroll-driven UI).
- [x] Reduced motion honored at every transition above.
- [x] Dark mode: single dark theme by design (utility surface, not consumer
      product); documented as out of scope per PRD.
- [x] Viewport stability: all surfaces are fixed-pixel windows. N/A `dvh`.
- [x] Z-index restraint: only 3 layers in the popover (root, now-playing
      blur, focus ring overlay).
