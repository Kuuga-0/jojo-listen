# Product

## Register

product

## Users

Language learners, learner-first but dual-context. Their core job is studying
listening comprehension through foreign-language video + subtitles: loop the
hard lines (A–B), slow the speed, and lean on LLM analysis to break down meaning
they couldn't catch by ear. The second context matters just as much to the
shape of the product: they run jojo-listen *during other work or downtime*, as a
discreet always-on-top / click-through subtitle overlay — so the tool has to be
reachable and controllable even when its window is hidden, minimized, or sitting
silently over another app.

## Product Purpose

jojo-listen is a native menubar/tray desktop utility for learning by listening — a shared Rust core driving native shells on macOS (AppKit/SwiftUI), iOS (SwiftUI), and Android (Jetpack Compose). A single window takes three runtime shapes — **popover** (library, import,
settings, mode switching), **mini** (compact floating player), and
**subtitle-bar** (sub-only overlay, optional click-through) — backed by subtitle
parsing/segmentation, LLM-driven analysis, A–B looping, and playback-rate
control over the platform players (`AVPlayer` / Media3 ExoPlayer). All window
control lives on an OS-level tray icon plus global keyboard shortcuts, so the
app is operable hands-on-keyboard without ever surfacing chrome. Success looks
like a learner reaching for it daily and forgetting it's running until they
need a control — the tool keeps up with the listening instead of demanding
attention.

## Brand Personality

**Quiet · precise · trusted.** An instrument that recedes — sharp where it
counts, silent everywhere else; the tool you forget is there until you reach for
it. Voice is calm and unhurried, never chatty, never congratulatory. Emotional
goal: **calm & invisible** — the content is the star, the chrome whispers.

## Anti-references

- **Generic SaaS dashboard.** No boxy card grids, no left-sidebar nav, no
  gradient hero-metrics, no settings-panel sprawl.
- **Gamified language app.** No Duolingo-style streaks, badges, mascots,
  confetti, or reward loops. The learner is an adult; respect that.
- **Half-finished frameless window.** No chromeless rectangle with no clear
  drag/close affordance, no generic OS chrome bolted onto custom UI. (The
  original window-chrome bug.)
- **Three apps welded together.** popover / mini / subtitle-bar must not look
  like three different products sharing a binary.

## Design Principles

1. **Recede by default.** Chrome whispers; the subtitle and video are the star.
   When in doubt, remove an element rather than style it.
2. **One app, three shapes.** popover, mini, and subtitle-bar are the same tool
   changing posture — shared tokens, shared motion language, continuous
   identity. Switching modes should feel deliberate, never jarring.
3. **Reachable without the mouse.** Control never depends on a visible window.
   Tray icon + global shortcuts are first-class; the window is optional.
4. **Precision over decoration.** Every control earns its place. Dense and exact
   where the work happens, silent everywhere else. No ornament for its own sake.
5. **Trust through restraint.** No gamification, no dashboards, no nudging. The
   tool is honest, predictable, and gets out of the way.

## Accessibility & Inclusion

Target **WCAG 2.1 AA**: body text ≥4.5:1 against its (often translucent/blurred)
background, large text ≥3:1, full keyboard operability (in-app + global
shortcuts already core to the product). **Reduced motion is a priority, not an
afterthought** — this is an always-on-top overlay with spring/blur motion that
can sit in a motion-sensitive user's peripheral vision; every animation needs a
`prefers-reduced-motion: reduce` path (crossfade or instant). Verify contrast
specifically over the glass/blur surfaces, where translucency is most likely to
sink text below threshold.
