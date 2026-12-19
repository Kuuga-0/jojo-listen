package com.jojo.listen.core

import kotlin.math.ceil

/**
 * Step-5 Pass auto-increment trigger (ADR-0001), as a pure, JVM-testable
 * state machine fed by the playback engine.
 *
 * A whole-clip Pass counts **only** when the playhead reaches the Clip end
 * after a *substantially continuous* play-through — never on a bare "ended"
 * (which would also reward a skip-to-the-end). "Substantially continuous" is:
 *
 *  - **≥90% of the Target cues elapsed** (the primary guard — skipping a
 *    chunk forward leaves cues unseen, so coverage drops below the bar), and
 *  - **no large forward seek** (a secondary taint rejecting the case where
 *    the learner had already seen ≥90% and then jumped past the tail just to
 *    fire `ended`).
 *
 * A seek back to the very start (≤ [SEEK_RESET_THRESHOLD_MS]) opens a fresh
 * play-through, clearing both the taint and the seen-cue set. Manual +/−
 * correction of the Pass count lives elsewhere (the ViewModel).
 *
 * The Step gate is explicit: the caller only *engages* tracking while the
 * Clip is on Step 5 — see [passCountsForStep].
 */
class PassTracker(private val cues: List<SubtitleCue>) {

    private val seenCues = mutableSetOf<Int>()
    private var tainted = false
    private var lastPositionMs = 0L

    /** A fresh play-through begins whenever tracking (re-)engages. */
    fun engage(atPositionMs: Long = 0L) {
        reset()
        lastPositionMs = atPositionMs
    }

    /** Clear the play-through: no cues seen, no taint. */
    fun reset() {
        seenCues.clear()
        tainted = false
    }

    /** Playback tick: mark the cue under the playhead as seen. */
    fun onPosition(positionMs: Long) {
        CueMath.activeCueIndex(cues, positionMs)?.let { seenCues += it }
        lastPositionMs = positionMs
    }

    /**
     * A seek. Jumping back to the very start opens a new play-through; a
     * forward jump beyond [LARGE_FORWARD_SEEK_MS] taints this one; anything
     * else just moves the reference point.
     */
    fun onSeek(positionMs: Long) {
        when {
            positionMs <= SEEK_RESET_THRESHOLD_MS -> reset()
            positionMs - lastPositionMs > LARGE_FORWARD_SEEK_MS -> tainted = true
        }
        lastPositionMs = positionMs
    }

    /**
     * The Clip ended. Returns `true` iff this play-through earns a Pass
     * (Step gate applied by the caller). Whether or not it counted, the
     * next play-through starts clean.
     */
    fun onEnded(): Boolean {
        val needed = neededCueCoverage()
        val pass = !tainted && seenCues.size >= needed
        reset()
        return pass
    }

    /** ceil(totalCues × [MIN_CUE_COVERAGE]) in exact integer arithmetic. */
    private fun neededCueCoverage(): Int = ceil(cues.size * MIN_CUE_COVERAGE).toInt()

    companion object {
        /** A forward jump larger than this disqualifies the play-through. */
        const val LARGE_FORWARD_SEEK_MS = 10_000L

        /** Fraction of the Target cues that must elapse for the Pass to count. */
        const val MIN_CUE_COVERAGE = 0.9

        /** Jumps back to at most this position open a new play-through. */
        const val SEEK_RESET_THRESHOLD_MS = 1_000L

        /**
         * ADR-0001's Step gate: Passes accrue only while the Clip's current
         * Step is 5 (the manual "subtitle-off ×100" marker). Watch-throughs
         * in Steps 1–3 never count.
         */
        fun passCountsForStep(step: StudyStep): Boolean = step == StudyStep.STEP5
    }
}
