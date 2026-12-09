package com.jojo.listen.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The A–B loop state machine and Step-4 Drill mode, as tests: the manual
 * idle → a_set → ab_set → looping cycle with cue snapping, the loop-boundary
 * wrap with its 200 ms cooldown, and Drill mode's auto-lock, adjacent-line
 * moves (emitting the cue being left), and manual-set rejection.
 */
class AbLoopControllerTest {

    private val cues = (0 until 4).map { i ->
        SubtitleCue(
            id = "cue-$i",
            startTimeMs = i * 10_000L,
            endTimeMs = i * 10_000L + 9_500L,
            text = "line $i",
        )
    }

    private var nowMs = 1_000L
    private val controller = AbLoopController(cues, clockMs = { nowMs })

    private fun jumpTarget(events: List<AbLoopController.Event>): Long? =
        events.filterIsInstance<AbLoopController.Event.JumpTo>().firstOrNull()?.positionMs

    private fun wrappedCue(events: List<AbLoopController.Event>): Int? =
        events.filterIsInstance<AbLoopController.Event.LoopWrapped>().firstOrNull()?.cueIndex

    private fun leftCue(events: List<AbLoopController.Event>): Int? =
        events.filterIsInstance<AbLoopController.Event.LeftCue>().firstOrNull()?.cueIndex

    // -- Manual A–B ----------------------------------------------------------

    @Test
    fun `set A snaps to the nearest cue start`() {
        val result = controller.setAPoint(4_000L) // nearer cue 0's start (0s) than cue 1's (10s)
        assertTrue(result is AbLoopController.SetPointResult.Set)
        assertEquals(AbLoopController.Status.A_SET, controller.state.status)
        assertEquals(0L, controller.state.aMs)
    }

    @Test
    fun `set B requires A first`() {
        val result = controller.setBPoint(5_000L)
        assertTrue(result is AbLoopController.SetPointResult.Rejected)
        assertEquals(AbLoopController.Status.IDLE, controller.state.status)
    }

    @Test
    fun `set B snaps to the nearest cue end and must be after A`() {
        controller.setAPoint(0L)
        val result = controller.setBPoint(5_500L)
        assertTrue(result is AbLoopController.SetPointResult.Set)
        assertEquals(9_500L, controller.state.bMs) // nearest end to 5.5s
        assertEquals(AbLoopController.Status.AB_SET, controller.state.status)
    }

    @Test
    fun `B before A is rejected`() {
        // A at 20s (cue 2 start); B at 12s snaps to cue 0/1 boundary 9.5s ≤ 20s.
        controller.setAPoint(20_500L)
        val result = controller.setBPoint(12_000L)
        assertTrue(result is AbLoopController.SetPointResult.Rejected)
        assertEquals(AbLoopController.Status.A_SET, controller.state.status)
    }

    @Test
    fun `A after B is rejected`() {
        controller.setAPoint(0L)
        controller.setBPoint(5_500L) // B = 9.5s
        val result = controller.setAPoint(25_000L) // snaps to 20s > 9.5s
        assertTrue(result is AbLoopController.SetPointResult.Rejected)
        assertEquals(0L, controller.state.aMs)
    }

    @Test
    fun `starting the loop jumps back to A`() {
        controller.setAPoint(0L)
        controller.setBPoint(5_500L)
        val events = controller.startLoop()
        assertEquals(AbLoopController.Status.LOOPING, controller.state.status)
        assertEquals(0L, jumpTarget(events))
    }

    @Test
    fun `reaching the B boundary wraps back to A as one repetition`() {
        controller.setAPoint(0L)
        controller.setBPoint(5_500L)
        controller.startLoop()
        val events = controller.onPlaybackPosition(9_200L) // ≥ B − 500ms
        assertEquals(0L, jumpTarget(events))
        assertEquals(null, wrappedCue(events)) // manual loop: no drill cue
    }

    @Test
    fun `the 200ms cooldown guards the wrap against a laggy engine`() {
        controller.setAPoint(0L)
        controller.setBPoint(5_500L)
        controller.startLoop()
        val first = controller.onPlaybackPosition(9_200L)
        assertTrue(first.isNotEmpty())
        // The engine hasn't actually moved yet (same wall-clock instant).
        assertTrue(controller.onPlaybackPosition(9_300L).isEmpty())
        nowMs += 250L
        // After the cooldown, still parked past B: one more wrap is issued.
        val again = controller.onPlaybackPosition(9_400L)
        assertEquals(0L, jumpTarget(again))
    }

    @Test
    fun `a playhead stranded before A is pulled back into the span`() {
        controller.setAPoint(10_000L)
        controller.setBPoint(25_000L)
        controller.startLoop()
        nowMs += 250L
        val events = controller.onPlaybackPosition(2_000L) // < A − 300ms
        assertEquals(10_000L, jumpTarget(events))
        assertTrue(wrappedCue(events) == null)
    }

    @Test
    fun `playback ended de-arms a running loop`() {
        controller.setAPoint(0L)
        controller.setBPoint(5_500L)
        controller.startLoop()
        controller.onPlaybackEnded()
        assertEquals(AbLoopController.Status.AB_SET, controller.state.status)
    }

    // -- Drill mode ------------------------------------------------------------

    @Test
    fun `entering drill mode auto-locks the loop to the cue`() {
        val events = controller.enterDrillMode(2)
        val state = controller.state
        assertEquals(AbLoopController.Status.DRILLING, state.status)
        assertEquals(2, state.drillCueIndex)
        assertEquals(20_000L, state.aMs)
        assertEquals(29_500L, state.bMs)
        assertEquals(20_000L, jumpTarget(events))
    }

    @Test
    fun `a drill wrap reports the drilled line for counting`() {
        controller.enterDrillMode(1)
        nowMs += 250L
        val events = controller.onPlaybackPosition(19_100L) // ≥ 19.5s − 500ms
        assertEquals(1, wrappedCue(events))
        assertEquals(10_000L, jumpTarget(events))
    }

    @Test
    fun `moving to the next line emits the cue being left and jumps to the new line`() {
        controller.enterDrillMode(1)
        nowMs += 250L
        val events = controller.moveDrill(+1)
        assertEquals(1, leftCue(events)) // leaving cue 1 — record its Drill count
        assertEquals(2, controller.state.drillCueIndex)
        assertEquals(20_000L, jumpTarget(events))
    }

    @Test
    fun `moving past the last drill line is a no-op`() {
        controller.enterDrillMode(3) // the final cue
        nowMs += 250L
        assertTrue(controller.moveDrill(+1).isEmpty())
        assertEquals(3, controller.state.drillCueIndex)
    }

    @Test
    fun `leaving drill mode emits the drilled line and clears the loop`() {
        controller.enterDrillMode(2)
        val events = controller.exitDrillMode()
        assertEquals(2, leftCue(events))
        assertEquals(AbLoopController.Status.IDLE, controller.state.status)
    }

    @Test
    fun `manual A–B is rejected while drilling`() {
        controller.enterDrillMode(0)
        assertTrue(controller.setAPoint(5_000L) is AbLoopController.SetPointResult.Rejected)
        assertTrue(controller.setBPoint(5_000L) is AbLoopController.SetPointResult.Rejected)
    }

    @Test
    fun `clearing the loop returns to idle`() {
        controller.setAPoint(0L)
        controller.setBPoint(5_500L)
        controller.clearLoop()
        assertEquals(AbLoopController.Status.IDLE, controller.state.status)
        assertEquals(null, controller.state.aMs)
    }
}
