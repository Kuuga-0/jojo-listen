package com.jojo.listen.core

/**
 * The A–B loop state machine, plus Step-4 **Drill mode** (CONTEXT.md):
 * manual A–B for arbitrary spans, and Drill mode where the loop auto-targets
 * the line under the playhead (no manual A/B) and next/prev moves the loop to
 * the adjacent line.
 *
 * Manual state machine (mirrors the desktop `useABLoop`):
 * ```
 *   idle     + setA      → a_set
 *   a_set    + setA      → a_set      (re-set A)
 *   a_set    + setB      → ab_set
 *   ab_set   + startLoop → looping   (jumps to A)
 *   looping  + stopLoop  → ab_set
 *   looping  + clear     → idle
 *   a_set    + clear      → idle
 *   idle     + clear      → idle      (no-op)
 * ```
 * A snaps to the nearest cue **start**, B to the nearest cue **end**, so a
 * loop always brackets whole lines.
 *
 * The controller never touches a player itself: every mutation returns the
 * [Event]s the caller must apply (seek targets, wrap notifications, drill
 * line hand-offs), which is what keeps it 100% JVM-unit-testable.
 */
class AbLoopController(
    private var cues: List<SubtitleCue> = emptyList(),
    private val clockMs: () -> Long = System::currentTimeMillis,
) {

    enum class Status { IDLE, A_SET, AB_SET, LOOPING, DRILLING }

    data class State(
        val status: Status = Status.IDLE,
        val aMs: Long? = null,
        val bMs: Long? = null,
        /** The line the Drill loop is locked to (Drill mode only). */
        val drillCueIndex: Int? = null,
    )

    /** What the caller (PlayerEngineController) must do. */
    sealed class Event {
        /** Seek the engine to [positionMs] (loop wrap / drill move). */
        data class JumpTo(val positionMs: Long) : Event()

        /**
         * One completed repetition (B → A). [cueIndex] is the drilled line
         * in Drill mode (the caller records a Drill count); null for a
         * manual loop.
         */
        data class LoopWrapped(val cueIndex: Int?) : Event()

        /**
         * Drill mode moved off [cueIndex] — the CONTEXT.md rule "leaving a
         * line records its Drill count". The caller finalizes that line's
         * tally.
         */
        data class LeftCue(val cueIndex: Int) : Event()
    }

    sealed class SetPointResult {
        data object Set : SetPointResult()
        data class Rejected(val reason: String) : SetPointResult()
    }

    var state: State = State()
        private set

    private var lastJumpAtMs = 0L

    /** A different Clip's cues: clear everything, snap against the new line. */
    fun resetForClip(cues: List<SubtitleCue>) {
        this.cues = cues
        state = State()
        lastJumpAtMs = 0L
    }

    // -- Manual A–B ---------------------------------------------------------

    fun setAPoint(atMs: Long): SetPointResult {
        if (state.status == Status.DRILLING) return SetPointResult.Rejected("Drill mode owns the loop")
        val a = CueMath.snapToStartTime(cues, atMs)
        val b = state.bMs
        if (b != null && a > b) return SetPointResult.Rejected("A must be before B")
        state = state.copy(status = Status.A_SET, aMs = a)
        return SetPointResult.Set
    }

    fun setBPoint(atMs: Long): SetPointResult {
        if (state.status == Status.DRILLING) return SetPointResult.Rejected("Drill mode owns the loop")
        val a = state.aMs ?: return SetPointResult.Rejected("Set A first")
        val b = CueMath.snapToEndTime(cues, atMs)
        if (b <= a) return SetPointResult.Rejected("B must be after A")
        state = state.copy(status = Status.AB_SET, bMs = b)
        return SetPointResult.Set
    }

    /** Begin looping the bracketed span; jumps back to A. */
    fun startLoop(): List<Event> {
        val a = state.aMs
        val b = state.bMs
        if (state.status != Status.AB_SET || a == null || b == null) return emptyList()
        state = state.copy(status = Status.LOOPING)
        return listOf(Event.JumpTo(a))
    }

    fun stopLoop() {
        if (state.status == Status.LOOPING) state = state.copy(status = Status.AB_SET)
    }

    fun clearLoop() {
        state = State()
    }

    /** Playback reached the Clip end while looping: back to the armed span. */
    fun onPlaybackEnded() {
        if (state.status == Status.LOOPING) state = state.copy(status = Status.AB_SET)
    }

    // -- Step-4 Drill mode --------------------------------------------------

    /**
     * Enter Drill mode locked to [cueIndex]. The loop auto-targets that line —
     * no manual A/B — and the playhead jumps to its start.
     */
    fun enterDrillMode(cueIndex: Int): List<Event> {
        if (cueIndex !in cues.indices) return emptyList()
        val cue = cues[cueIndex]
        state = State(
            status = Status.DRILLING,
            aMs = cue.startTimeMs,
            bMs = cue.endTimeMs,
            drillCueIndex = cueIndex,
        )
        return listOf(Event.JumpTo(cue.startTimeMs))
    }

    /**
     * Move the Drill loop to the adjacent line ([delta] = ±1). Emits
     * [Event.LeftCue] for the line being left (record its Drill count) then
     * [Event.JumpTo] the new line's start. No-op past the track ends — the
     * learner advances by hand only when they feel fluent, never auto.
     */
    fun moveDrill(delta: Int): List<Event> {
        if (state.status != Status.DRILLING) return emptyList()
        val from = state.drillCueIndex ?: return emptyList()
        val to = from + delta
        if (to !in cues.indices) return emptyList()
        state = state.copy(drillCueIndex = to, aMs = cues[to].startTimeMs, bMs = cues[to].endTimeMs)
        return listOf(Event.LeftCue(from), Event.JumpTo(cues[to].startTimeMs))
    }

    /** Leave Drill mode. Emits [Event.LeftCue] for the drilled line. */
    fun exitDrillMode(): List<Event> {
        if (state.status != Status.DRILLING) return emptyList()
        val left = state.drillCueIndex ?: run { state = State(); return emptyList() }
        state = State()
        return listOf(Event.LeftCue(left))
    }

    // -- Per-tick loop enforcement ------------------------------------------

    /**
     * The ~50ms playback tick. While LOOPING / DRILLING, wraps B → A (one
     * repetition) and pulls a playhead stranded before A back into the span.
     * A [LOOP_JUMP_COOLDOWN_MS] window after each jump guards against
     * re-triggering before the engine has actually moved.
     */
    fun onPlaybackPosition(positionMs: Long, nowMs: Long = clockMs()): List<Event> {
        val a = state.aMs
        val b = state.bMs
        if (state.status != Status.LOOPING && state.status != Status.DRILLING) return emptyList()
        if (a == null || b == null) return emptyList()
        if (nowMs - lastJumpAtMs < LOOP_JUMP_COOLDOWN_MS) return emptyList()

        if (positionMs >= b - END_MARGIN_MS) {
            lastJumpAtMs = nowMs
            return listOf(
                Event.JumpTo(a),
                Event.LoopWrapped(state.drillCueIndex),
            )
        }
        if (positionMs < a - START_MARGIN_MS) {
            lastJumpAtMs = nowMs
            return listOf(Event.JumpTo(a))
        }
        return emptyList()
    }

    companion object {
        /** Wraps only after this much stillness following a jump. */
        const val LOOP_JUMP_COOLDOWN_MS = 200L

        /** How far past B still counts as "at B" (wrap threshold). */
        const val END_MARGIN_MS = 500L

        /** How far before A still counts as "in the span". */
        const val START_MARGIN_MS = 300L
    }
}
