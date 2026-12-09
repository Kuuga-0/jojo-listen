package com.jojo.listen.ui.player

import com.jojo.listen.core.InMemoryJoJoCoreClient
import com.jojo.listen.core.StudyStep
import com.jojo.listen.core.SubtitleMode
import com.jojo.listen.playback.FakePlaybackEngine
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * The 100LS cockpit state, as tests: advisory Step → Subtitle-mode defaults,
 * manual Pass ±, Needs-work toggling, word-tap analysis with a missing vs
 * present API key, Drill counting, and the ADR-0001 Step-5 pass trigger
 * through a fake engine.
 */
class PlayerViewModelTest {

    private lateinit var client: InMemoryJoJoCoreClient
    private lateinit var engine: FakePlaybackEngine
    private lateinit var haptics: RecordingHaptics

    @Before
    fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        client = InMemoryJoJoCoreClient()
        engine = FakePlaybackEngine()
        haptics = RecordingHaptics()
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    private fun viewModel(
        clipId: Long = client.cafeClipId,
        apiKey: suspend () -> String? = { null },
    ): PlayerViewModel = PlayerViewModel(client, clipId, haptics, apiKey).also {
        it.attachEngine(engine)
    }

    // -- Advisory Step → Subtitle-mode defaults -------------------------------

    @Test
    fun `a Step-2 clip defaults its subtitle mode to Native`() {
        val vm = viewModel(clipId = client.cafeClipId)
        val state = vm.state.value
        assertEquals(StudyStep.STEP2, state.step)
        assertEquals(SubtitleMode.NATIVE, state.subtitleMode)
    }

    @Test
    fun `setting the Step follows it with the advisory subtitle default`() {
        val vm = viewModel(clipId = client.cafeClipId)

        vm.setStep(StudyStep.STEP1)
        assertEquals(SubtitleMode.OFF, vm.state.value.subtitleMode)

        vm.setStep(StudyStep.STEP3)
        assertEquals(SubtitleMode.TARGET, vm.state.value.subtitleMode)

        vm.setStep(StudyStep.STEP4)
        assertEquals(SubtitleMode.TARGET, vm.state.value.subtitleMode)

        vm.setStep(StudyStep.STEP5)
        assertEquals(SubtitleMode.OFF, vm.state.value.subtitleMode)
    }

    @Test
    fun `the restored position reaches the engine`() {
        val vm = viewModel(clipId = client.cafeClipId)
        assertEquals(63_000L, vm.state.value.positionMs)
        assertEquals(63_000L, engine.position)
    }

    // -- Manual Pass ± ---------------------------------------------------------

    @Test
    fun `manual pass correction floors at zero and persists`() {
        val vm = viewModel(clipId = client.subwayClipId) // seeded at 34 passes

        vm.adjustPass(+1)
        assertEquals(35, vm.state.value.passCount)

        vm.adjustPass(-100)
        assertEquals(0, vm.state.value.passCount)
        // The correction crossed the core (never negative there either).
        assertEquals(0, runBlocking { client.listClips().first { it.id == client.subwayClipId }.passCount })
    }

    // -- Needs-work --------------------------------------------------------------

    @Test
    fun `toggling needs-work flips the line under the playhead in state and core`() {
        val vm = viewModel(clipId = client.cafeClipId)
        // Cue 2 (12.5–18s) is seeded as Needs-work.
        engine.position = 15_000L
        vm.engineController!!.tick()

        assertEquals(2, vm.state.value.activeCueIndex)
        assertTrue(vm.state.value.lines[2]!!.needsWork)

        vm.toggleNeedsWork()
        assertFalse(vm.state.value.lines[2]!!.needsWork)
        assertFalse(runBlocking { client.getLineProgress(client.cafeClipId).first { it.cueIndex == 2 }.needsWork })

        vm.toggleNeedsWork()
        assertTrue(vm.state.value.lines[2]!!.needsWork)
    }

    // -- Word tap → LLM analysis ---------------------------------------------------

    @Test
    fun `a word tap pauses playback and opens the analysis sheet`() {
        val vm = viewModel(clipId = client.cafeClipId, apiKey = { "sk-test-key" })
        engine.position = 15_000L
        engine.playing = true
        vm.engineController!!.tick()

        val cue = vm.state.value.targetCues[2]
        vm.onWordTap("didn't", cue)

        assertFalse(engine.playing) // analysis pauses the clip
        val analysis = vm.state.value.analysis
        assertNotNull(analysis)
        assertFalse(analysis!!.loading)
        assertNull(analysis.error)
        assertEquals(cue.text, analysis.sentence)
        assertNotNull(analysis.response)
        assertTrue(analysis.response!!.translation.isNotEmpty())
    }

    @Test
    fun `without an API key the analysis says so quietly and never calls the LLM`() {
        val vm = viewModel(clipId = client.cafeClipId, apiKey = { null })

        val cue = vm.state.value.targetCues[0]
        vm.onWordTap("Morning", cue)

        val analysis = vm.state.value.analysis!!
        assertFalse(analysis.loading)
        assertNotNull(analysis.error)
        assertTrue(analysis.error!!.contains("API key"))
        assertNull(analysis.response)
    }

    // -- Drill mode ------------------------------------------------------------------

    @Test
    fun `drill mode locks to the active line and counts each wrap`() {
        val vm = viewModel(clipId = client.cafeClipId)
        engine.position = 15_000L
        vm.engineController!!.tick()

        vm.toggleDrill()
        val state = vm.state.value
        assertTrue(state.drillEnabled)
        assertEquals(2, vm.engineController!!.abLoop.state.drillCueIndex)
        // The playhead jumped to the drilled line's start (12.5s).
        assertEquals(12_500L, engine.position)

        // Loop wrap: playhead past B − 500ms → jump back to A, one Drill count.
        engine.position = 17_800L
        vm.engineController!!.tick()
        assertEquals(12_500L, engine.position)
        // Seeded drill count for cue 2 was 3; the wrap recorded a fourth.
        assertEquals(4, vm.state.value.lines[2]!!.drillCount)
        assertEquals(4, runBlocking { client.getLineProgress(client.cafeClipId).first { it.cueIndex == 2 }.drillCount })

        // Leaving drill mode is by hand only.
        vm.toggleDrill()
        assertFalse(vm.state.value.drillEnabled)
    }

    @Test
    fun `drill next moves the loop to the adjacent line`() {
        val vm = viewModel(clipId = client.cafeClipId)
        engine.position = 15_000L
        vm.engineController!!.tick()
        vm.toggleDrill()

        vm.nextCue()
        assertEquals(3, vm.engineController!!.abLoop.state.drillCueIndex)
        assertEquals(18_500L, engine.position) // cue 3 start

        vm.previousCue()
        assertEquals(2, vm.engineController!!.abLoop.state.drillCueIndex)
        assertEquals(12_500L, engine.position)
    }

    // -- ADR-0001 pass trigger through the engine ----------------------------------------

    @Test
    fun `a continuous Step-5 play-through earns a Pass at the clip end`() {
        val vm = viewModel(clipId = client.subwayClipId) // Step 5, 34 passes, 10 cues
        assertEquals(StudyStep.STEP5, vm.state.value.step)
        assertTrue(vm.engineController!!.passTrackingEnabled)

        engine.playing = true
        // Play through 9 of 10 cues (≥ ceil(0.9 × 10)).
        for (i in 0 until 9) {
            engine.position = i * InMemoryJoJoCoreClient.SUBWAY_CUE_SPACING_MS + 5_000L
            vm.engineController!!.tick()
        }
        engine.ended = true
        vm.engineController!!.tick()

        assertEquals(35, vm.state.value.passCount)
        assertEquals(35, runBlocking { client.listClips().first { it.id == client.subwayClipId }.passCount })
        assertTrue(vm.state.value.toast!!.contains("Pass"))
    }

    @Test
    fun `a large forward seek near the end disqualifies the Pass`() {
        val vm = viewModel(clipId = client.subwayClipId)
        engine.playing = true
        for (i in 0 until 9) {
            engine.position = i * InMemoryJoJoCoreClient.SUBWAY_CUE_SPACING_MS + 5_000L
            vm.engineController!!.tick()
        }
        // Already ≥90% covered, then jumped past the tail to fire the end.
        vm.seekTo(99_600L)
        engine.ended = true
        vm.engineController!!.tick()

        assertEquals(34, vm.state.value.passCount) // unchanged
    }

    @Test
    fun `watch-throughs off Step 5 never count`() {
        val vm = viewModel(clipId = client.subwayClipId)
        vm.setStep(StudyStep.STEP4)
        engine.playing = true
        for (i in 0 until 10) {
            engine.position = i * InMemoryJoJoCoreClient.SUBWAY_CUE_SPACING_MS + 5_000L
            vm.engineController!!.tick()
        }
        engine.ended = true
        vm.engineController!!.tick()

        assertEquals(34, vm.state.value.passCount) // the Step gate held
    }

    // -- Haptics ------------------------------------------------------------------------

    @Test
    fun `cue changes fire a light tick, needs-work lines a double pulse`() {
        val vm = viewModel(clipId = client.cafeClipId)
        // The attach-time tick restored the playhead into cue 6 — start the
        // haptic log from a clean slate.
        haptics.pulses.clear()

        engine.position = 15_000L // cue 2 — seeded Needs-work
        vm.engineController!!.tick()
        assertEquals(listOf("double"), haptics.pulses)

        engine.position = 31_000L // cue 5 — unmarked
        vm.engineController!!.tick()
        assertEquals(listOf("double", "tick"), haptics.pulses)
    }

    // -- transport -------------------------------------------------------------------------

    @Test
    fun `cue stepping jumps between line starts`() {
        val vm = viewModel(clipId = client.cafeClipId)
        engine.position = 15_000L
        vm.engineController!!.tick()

        vm.nextCue() // from inside cue 2 → cue 3 start
        assertEquals(18_500L, engine.position)

        vm.previousCue() // from exactly a cue start → the line before it
        assertEquals(12_500L, engine.position)

        vm.previousCue()
        assertEquals(6_500L, engine.position)
    }

    @Test
    fun `the speed cycler runs 0_5x to 2x and wraps`() {
        val vm = viewModel(clipId = client.cafeClipId)
        // Starts at 1.0×; each tap advances, wrapping after 2.0×.
        val seen = mutableListOf<Float>()
        repeat(PlayerViewModel.PLAYBACK_RATES.size) {
            vm.cycleSpeed()
            seen += vm.state.value.playbackRate
        }
        assertEquals(listOf(1.25f, 1.5f, 2.0f, 0.5f, 0.75f, 1.0f), seen)
        vm.cycleSpeed()
        assertEquals(1.25f, vm.state.value.playbackRate)
    }

    /** Records haptic pulses by name — the JVM stand-in for the Vibrator. */
    private class RecordingHaptics : com.jojo.listen.platform.HapticFeedback {
        var enabled = true
        val pulses = mutableListOf<String>()
        override fun lightTick() {
            if (enabled) pulses += "tick"
        }
        override fun needsWorkPulse() {
            if (enabled) pulses += "double"
        }
    }
}
