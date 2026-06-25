# JoJo Listen

A Tauri 2 menubar/tray desktop utility for **learning a language by listening**,
built around two pillars: the **100LS** study method and **covert at-work
study** (running discreetly as an always-on-top overlay while doing other work).

## Language

### The method (100LS)

**100LS**:
The study method this app implements — *100 Listening & Speaking*: pick one piece
of material and run it through five Steps, ending in 100 shadowing passes.
_Avoid_: "the algorithm", "the course".

**Step**:
One of the five canonical 100LS stages (1 blind-watch → 2 native-subtitle watch →
3 target-subtitle + lookup → 4 line-by-line shadowing → 5 subtitle-off ×100). A
**Clip** carries a single *current Step* (1–5) that the learner advances **by
hand**; the app only uses it as an advisory default (e.g. Step 2 defaults the
subtitle mode to Native) and never gates or locks any tool.
_Avoid_: stage, phase, level.

**Pass**:
One full play-through of a Clip start→end while its current Step is **5**. The
Pass is the unit of the headline "100": each Clip counts `n / 100` Passes. A Pass
auto-increments only when (a) the Clip's current Step = 5 and (b) playback reaches
the Clip end after a *substantially continuous* play-through (no large forward
seeks; ~≥90% of cues elapsed). Subtitle mode does not affect counting. Always
manually adjustable (+/−). Watch-throughs in Steps 1–3 never count.
_Avoid_: rep, loop, round (for the whole-clip count).

**Drill count**:
The per-line shadowing tally for Step 4 — how many times a single subtitle line
has been looped. Has *no* fixed target ("until fluent"), and is distinct from the
per-Clip Pass count.
_Avoid_: rep, pass (for the per-line count).

**Drill mode**:
The Step-4 working state: the A–B loop auto-targets the line under the playhead
(no manual A/B), and next/prev moves the loop to the adjacent line. The learner
advances by hand when they feel fluent — never auto-advanced. Leaving a line
records its Drill count.
_Avoid_: practice mode, loop mode.

**Needs-work** (待加强):
A learner-set mark on a single subtitle line flagging it for extra drilling /
later review. The set of marked lines forms the **Needs-work list**.
_Avoid_: bookmark, favourite, flagged.

### Material

**Clip**:
The unit of study material — one imported video (ideally a few minutes). Carries
its own current Step, Pass count, progress, saved A–B loops, and Needs-work list.
In code this is the `Video` record; "Clip" is the domain word for the thing a
learner runs the 100LS method on.
_Avoid_: lesson, track, item.

**Subtitle mode**:
Which subtitle track is shown: **Off** (blind), **Native** (learner's language),
**Target** (language being learned), or **Dual** (both). A Clip may carry two
subtitle tracks — one Native, one Target. The Native view comes from a real
attached subtitle file when one exists; otherwise it is **LLM-generated** per
line and cached (so a Clip with only a Target track still has a Native view).
_Avoid_: caption setting, sub toggle.

### Surfaces (the one window's three shapes)

**Surface**:
One of the three runtime shapes the single window takes — **Popover**, **Mini**,
or **Subtitle-bar**. Same tool changing posture, not three apps.
_Avoid_: view, screen, mode (reserve "mode" for Subtitle mode / click-through).

**Subtitle-bar**:
The sub-only always-on-top overlay Surface used while doing other work; can be
made **click-through** (mouse passes through to the app underneath).
_Avoid_: ticker, banner.

### Covert use (stealth)

**Panic** (老板键 / boss-key):
The emergency global shortcut that instantly hides every Surface **and** pauses
**and** mutes. The same shortcut (or a tray click) restores the exact prior
Surface, position, and Step. The maximally-safe stealth escape.
_Avoid_: hide, minimise.

**Audio-only** (ghost):
A deliberate state with **zero visible window** where audio keeps playing,
driven entirely by tray + global shortcuts. Distinct from Panic (which pauses):
Audio-only keeps going. Used for Step-1 blind listening and Step-5 by-ear
shadowing with no on-screen footprint.
_Avoid_: background mode, headless.

**Content protection**:
The always-on, all-Surface flag that excludes JoJo windows from every screen
capture, recording, and screen-share (macOS `NSWindowSharingNone` / Windows
`SetWindowDisplayAffinity`). A passerby's screenshare never shows the subtitles.
_Avoid_: privacy mode, blur.
