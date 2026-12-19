# The 100-Pass counter is tied to the manual Step-5 marker

The headline "100" in 100LS counts whole-clip shadowing **Passes**, and we need a
trustworthy trigger for `n → n+1`. We considered counting any subtitle-off
play-through, and a per-clip-end confirmation prompt. We chose: a Pass
auto-increments **only when the Clip's current Step = 5** and playback reaches the
Clip end after a *substantially continuous* play-through (no large forward seeks,
~≥90% of cues elapsed), with manual +/− always available.

Why: it is hands-off (essential for covert, hands-on-keyboard use), yet it never
mis-counts plot-watching in Steps 1–3 as shadowing, because the learner opts in by
advancing the (manual, advisory) Step marker to 5. This deliberately couples the
signature counter to the Step marker — the reason the otherwise-advisory Step
field carries weight. Changing the trigger later means migrating how every Clip's
Pass history was accrued, so it is recorded here.

_Considered options:_ count any subtitle-off full play-through (rejected: stingy
if the learner shadows with subs on, and counts early plot-watches); per-clip-end
"+1?" confirmation (rejected: breaks the hands-off covert flow every ~3 minutes).
