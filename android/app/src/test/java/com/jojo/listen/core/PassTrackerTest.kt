package com.jojo.listen.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * ADR-0001, stated as tests: a whole-clip Pass auto-increments only when
 * the Clip's Step is 5 and playback reaches the end after a *substantially
 * continuous* play-through — ≥90% of cues elapsed, no large forward seek,
 * with a jump back to the start (≤1s) opening a fresh play-through.
 */
class PassTrackerTest {

    private fun cues(count: Int): List<SubtitleCue> =
        (0 until count).map { i ->
            SubtitleCue(
                id = "cue-$i",
                startTimeMs = i * 10_000L,
                endTimeMs = i * 10_000L + 9_500L,
                text = "line $i",
            )
        }

    /** Play through cues [0, until), then end. */
    private fun passThrough(tracker: PassTracker, cues: List<SubtitleCue>, until: Int): Boolean {
        for (i in 0 until until) {
            tracker.onPosition(i * 10_000L + 5_000L)
        }
        return tracker.onEnded()
    }

    @Test
    fun `nine of ten cues elapsed earns a pass`() {
        val tracker = PassTracker(cues(10)).apply { engage() }
        assertTrue(passThrough(tracker, cues(10), until = 9))
    }

    @Test
    fun `eight of ten cues elapsed does not earn a pass`() {
        val tracker = PassTracker(cues(10)).apply { engage() }
        assertFalse(passThrough(tracker, cues(10), until = 8))
    }

    @Test
    fun `full play-through earns a pass`() {
        val tracker = PassTracker(cues(4)).apply { engage() }
        assertTrue(passThrough(tracker, cues(4), until = 4))
    }

    @Test
    fun `a large forward seek taints an otherwise complete play-through`() {
        val tracker = PassTracker(cues(10)).apply { engage() }
        // Seen every cue, then jumped past the tail just to fire `ended`.
        passThroughPositions(tracker, count = 10)
        tracker.onSeek(115_000L) // +15s forward from the last seen position
        assertFalse(tracker.onEnded())
    }

    @Test
    fun `a forward seek at the taint boundary does not taint`() {
        val tracker = PassTracker(cues(10)).apply { engage() }
        passThroughPositions(tracker, count = 10)
        tracker.onPosition(100_000L)
        tracker.onSeek(110_000L) // exactly LARGE_FORWARD_SEEK_MS: not "larger than"
        assertTrue(tracker.onEnded())
    }

    @Test
    fun `a backward seek of more than a second neither taints nor resets`() {
        val tracker = PassTracker(cues(10)).apply { engage() }
        passThroughPositions(tracker, count = 10)
        tracker.onSeek(50_000L) // rewinding mid-clip
        assertTrue(tracker.onEnded())
    }

    @Test
    fun `seeking back to the very start opens a fresh play-through`() {
        val tracker = PassTracker(cues(10)).apply { engage() }
        // Taint it first…
        passThroughPositions(tracker, count = 10)
        tracker.onSeek(115_000L)
        // …then start over from the top: the taint and the seen set clear.
        tracker.onSeek(500L)
        assertFalse(tracker.onEnded()) // nothing seen yet in this play-through
        assertTrue(passThrough(tracker, cues(10), until = 9)) // and a real run counts
    }

    @Test
    fun `onEnded resets the play-through either way`() {
        val tracker = PassTracker(cues(4)).apply { engage() }
        assertTrue(passThrough(tracker, cues(4), until = 4))
        // A second `ended` without replaying anything must not double-count.
        assertFalse(tracker.onEnded())
    }

    @Test
    fun `pass counting is gated on Step 5 only`() {
        assertTrue(PassTracker.passCountsForStep(StudyStep.STEP5))
        // Watch-throughs in Steps 1–4 never count (ADR-0001).
        assertFalse(PassTracker.passCountsForStep(StudyStep.STEP1))
        assertFalse(PassTracker.passCountsForStep(StudyStep.STEP2))
        assertFalse(PassTracker.passCountsForStep(StudyStep.STEP3))
        assertFalse(PassTracker.passCountsForStep(StudyStep.STEP4))
    }

    @Test
    fun `coverage requirement is exactly ceil of 90 percent`() {
        // 11 cues → ceil(9.9) = 10 seen required: 9 is not enough.
        val tracker = PassTracker(cues(11)).apply { engage() }
        assertFalse(passThrough(tracker, cues(11), until = 9))
        val fresh = PassTracker(cues(11)).apply { engage() }
        assertTrue(passThrough(fresh, cues(11), until = 10))
    }

    private fun passThroughPositions(tracker: PassTracker, count: Int) {
        for (i in 0 until count) {
            tracker.onPosition(i * 10_000L + 5_000L)
        }
    }
}
