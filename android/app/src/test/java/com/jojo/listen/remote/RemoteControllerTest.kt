package com.jojo.listen.remote

import com.jojo.listen.core.AbLoopController
import com.jojo.listen.core.InMemoryJoJoCoreClient
import com.jojo.listen.core.SubtitleMode
import com.jojo.listen.platform.HapticFeedback
import com.jojo.listen.playback.FakePlaybackEngine
import com.jojo.listen.remote.RemoteProtocol.RemoteCommand
import com.jojo.listen.remote.RemoteProtocol.RemoteConnectionState
import com.jojo.listen.remote.RemoteProtocol.RemoteConnectionState.Connected
import com.jojo.listen.remote.RemoteProtocol.RemoteConnectionState.Disconnected
import com.jojo.listen.remote.RemoteProtocol.RemoteFeedback
import com.jojo.listen.remote.RemoteProtocol.RemoteFeedbackKind
import com.jojo.listen.remote.RemoteProtocol.RemoteState
import com.jojo.listen.ui.player.PlayerViewModel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * The Remote bridge, as a pure JVM machine over a fake transport: every CMD
 * opcode lands on the [PlayerViewModel] exactly as the in-app controls do,
 * duplicates die by seq, the outbound STATE coalesces when nothing
 * meaningful changed, and the pocket feedback kinds fire on real state
 * transitions.
 */
class RemoteControllerTest {

    private lateinit var client: InMemoryJoJoCoreClient
    private lateinit var engine: FakePlaybackEngine
    private lateinit var fake: FakeTransport
    private lateinit var controller: RemoteController
    private var nextSeq = 0

    @Before
    fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        client = InMemoryJoJoCoreClient()
        engine = FakePlaybackEngine()
        fake = FakeTransport()
        controller = RemoteController(fake, CoroutineScope(UnconfinedTestDispatcher()))
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    /** A café Clip with the engine attached, bridged to the Remote. */
    private fun attachedPlayer(): PlayerViewModel {
        val viewModel = PlayerViewModel(client, client.cafeClipId, NO_HAPTICS)
        viewModel.attachEngine(engine)
        controller.attachPlayer(viewModel)
        return viewModel
    }

    private fun send(command: RemoteCommand) {
        fake.send(RemoteProtocol.encodeCommand(nextSeq++, command))
    }

    private fun feedbacks(): List<RemoteFeedback> =
        fake.feedbackWrites.mapNotNull { RemoteProtocol.decodeFeedback(it) }

    private fun lastStateWrite(): RemoteState =
        RemoteProtocol.decodeState(fake.stateWrites.last())!!

    // -- Connection lifecycle --------------------------------------------------

    @Test
    fun `an established link gets one fresh idle state when no study surface is live`() {
        fake.becomeConnected()
        assertEquals(1, fake.stateWrites.size)
        val pushed = lastStateWrite()
        assertEquals("", pushed.title)
        assertFalse(pushed.isPlaying)
        assertNull(pushed.cueIndex)
    }

    @Test
    fun `connecting after a player is attached pushes that clip's live snapshot`() {
        attachedPlayer()
        fake.becomeConnected()

        assertEquals(1, fake.stateWrites.size)
        val pushed = lastStateWrite()
        assertEquals("Café Encounter — Ep. 3", pushed.title)
        assertEquals(2, pushed.step) // café seeds on Step 2
        assertEquals(SubtitleMode.NATIVE.ordinal, pushed.subtitleMode)
        assertEquals(8, pushed.cueTotal)
        assertNull(pushed.cueIndex) // playhead sits past the last cue
    }

    @Test
    fun `a battery-only update inside a live link pushes no extra state`() {
        attachedPlayer()
        fake.becomeConnected()
        val writes = fake.stateWrites.size

        fake._connectionState.value = Connected("JoJo Remote", batteryPercent = 64)
        assertEquals(writes, fake.stateWrites.size)
    }

    @Test
    fun `detach tells the Remote the honest idle truth`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        assertTrue(lastStateWrite().title.isNotEmpty())

        controller.detachPlayer(viewModel)
        assertEquals("", lastStateWrite().title)
    }

    // -- Command dispatch: transport ---------------------------------------------

    @Test
    fun `TogglePlayPause drives the engine`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        assertFalse(engine.playing)

        send(RemoteCommand.TogglePlayPause)
        assertTrue(engine.playing)
        viewModel.engineController!!.tick() // the engine poll surfaces isPlaying in state
        assertTrue(viewModel.state.value.isPlaying)

        send(RemoteCommand.TogglePlayPause)
        assertFalse(engine.playing)
    }

    // -- Command dispatch: cue stepping ---------------------------------------------

    @Test
    fun `NextCue with steps jumps exactly that many lines`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        viewModel.seekTo(0)
        engine.seeks.clear()

        send(RemoteCommand.NextCue(3))
        assertEquals(18_500L, engine.position) // cue 3's start
        assertEquals(3, engine.seeks.size)
    }

    @Test
    fun `PrevCue with steps walks back the same way`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        viewModel.seekTo(18_500L) // exactly cue 3's start: "prev" restarts cue 2
        engine.seeks.clear()

        send(RemoteCommand.PrevCue(2))
        assertEquals(6_500L, engine.position) // cue 2's start, then cue 1's
        assertEquals(2, engine.seeks.size)
    }

    // -- Command dispatch: the 100LS controls ------------------------------------------

    @Test
    fun `ToggleDrill locks the loop to the line under the playhead`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        engine.position = 15_000L
        viewModel.engineController!!.tick()

        send(RemoteCommand.ToggleDrill)
        assertTrue(viewModel.state.value.drillEnabled)
        assertEquals(2, viewModel.engineController!!.abLoop.state.drillCueIndex)

        send(RemoteCommand.ToggleDrill)
        assertFalse(viewModel.state.value.drillEnabled)
    }

    @Test
    fun `ToggleNeedsWork flips the line under the playhead`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        engine.position = 15_000L
        viewModel.engineController!!.tick()
        assertTrue(viewModel.state.value.lines[2]!!.needsWork) // seeded

        send(RemoteCommand.ToggleNeedsWork)
        assertFalse(viewModel.state.value.lines[2]!!.needsWork)

        send(RemoteCommand.ToggleNeedsWork)
        assertTrue(viewModel.state.value.lines[2]!!.needsWork)
    }

    @Test
    fun `CycleSpeed steps the speed ladder in both directions`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        assertEquals(1.0f, viewModel.state.value.playbackRate)

        send(RemoteCommand.CycleSpeed(+1))
        assertEquals(1.25f, viewModel.state.value.playbackRate)
        assertEquals(1.25f, engine.rate)

        send(RemoteCommand.CycleSpeed(+1))
        assertEquals(1.5f, viewModel.state.value.playbackRate)

        send(RemoteCommand.CycleSpeed(-1))
        assertEquals(1.25f, viewModel.state.value.playbackRate)
    }

    @Test
    fun `CycleSubtitleMode advances Off-Native-Target-Dual`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        assertEquals(SubtitleMode.NATIVE, viewModel.state.value.subtitleMode)

        send(RemoteCommand.CycleSubtitleMode)
        assertEquals(SubtitleMode.TARGET, viewModel.state.value.subtitleMode)

        send(RemoteCommand.CycleSubtitleMode)
        assertEquals(SubtitleMode.DUAL, viewModel.state.value.subtitleMode)
    }

    @Test
    fun `AdvanceAbLoop walks the one-tap A-B cycle`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        assertEquals(AbLoopController.Status.IDLE, viewModel.state.value.abStatus)

        send(RemoteCommand.AdvanceAbLoop)
        assertEquals(AbLoopController.Status.A_SET, viewModel.state.value.abStatus)
    }

    @Test
    fun `AdjustPass nudges the whole-clip counter in both directions`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        assertEquals(0, viewModel.state.value.passCount)

        send(RemoteCommand.AdjustPass(+1))
        assertEquals(1, viewModel.state.value.passCount)

        send(RemoteCommand.AdjustPass(+1))
        assertEquals(2, viewModel.state.value.passCount)

        send(RemoteCommand.AdjustPass(-1))
        assertEquals(1, viewModel.state.value.passCount)
    }

    @Test
    fun `RequestStateSync forces a fresh state packet even when nothing changed`() {
        attachedPlayer()
        fake.becomeConnected()
        val writes = fake.stateWrites.size

        send(RemoteCommand.RequestStateSync)
        assertEquals(writes + 1, fake.stateWrites.size)
        assertEquals("Café Encounter — Ep. 3", lastStateWrite().title)
    }

    @Test
    fun `RequestStateSync with no study surface answers with the idle snapshot`() {
        fake.becomeConnected()
        fake.stateWrites.clear()

        send(RemoteCommand.RequestStateSync)
        assertEquals(1, fake.stateWrites.size)
        assertEquals("", lastStateWrite().title)
    }

    // -- Dedup + ack -------------------------------------------------------------

    @Test
    fun `every accepted command earns one CommandAck`() {
        attachedPlayer()
        fake.becomeConnected()

        send(RemoteCommand.TogglePlayPause)
        send(RemoteCommand.ToggleDrill)
        val acks = feedbacks().count { it.kind == RemoteFeedbackKind.COMMAND_ACK }
        assertEquals(2, acks)
    }

    @Test
    fun `a re-notified duplicate seq is dropped without dispatch or ack`() {
        attachedPlayer()
        fake.becomeConnected()
        val bytes = RemoteProtocol.encodeCommand(nextSeq, RemoteCommand.TogglePlayPause)

        fake.send(bytes)
        assertTrue(engine.playing)
        val acksAfterFirst = feedbacks().count { it.kind == RemoteFeedbackKind.COMMAND_ACK }

        fake.send(bytes) // BLE retransmission
        assertTrue(engine.playing) // not toggled twice
        val acksAfterDuplicate = feedbacks().count { it.kind == RemoteFeedbackKind.COMMAND_ACK }
        assertEquals(acksAfterFirst, acksAfterDuplicate)
    }

    // -- Outbound STATE coalescing ------------------------------------------------

    @Test
    fun `position-only changes do not push a state packet`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        val writes = fake.stateWrites.size

        viewModel.seekTo(25_000L) // position is not part of the STATE spec
        viewModel.seekTo(30_000L)

        assertEquals(writes, fake.stateWrites.size)
    }

    @Test
    fun `a meaningful change pushes exactly one state packet`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        val writes = fake.stateWrites.size

        viewModel.adjustPass(+1)
        assertEquals(writes + 1, fake.stateWrites.size)
        assertEquals(1, lastStateWrite().passCount)
    }

    // -- Pocket feedback -----------------------------------------------------------

    @Test
    fun `a line crossing while playing pushes LineCross`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        engine.position = 15_000L
        engine.playing = true

        viewModel.engineController!!.tick() // → cue 2
        val lineCross = feedbacks().first { it.kind == RemoteFeedbackKind.LINE_CROSS }
        assertEquals(2, lineCross.cueIndex)
    }

    @Test
    fun `entering a Needs-work line pushes NeedsWorkCue after LineCross`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        engine.position = 15_000L
        engine.playing = true

        viewModel.engineController!!.tick() // cue 2 is seeded Needs-work
        val kinds = feedbacks().map { it.kind }
        val lineCross = kinds.indexOf(RemoteFeedbackKind.LINE_CROSS)
        val needsWork = kinds.indexOf(RemoteFeedbackKind.NEEDS_WORK_CUE)
        assertTrue(lineCross >= 0)
        assertTrue(needsWork > lineCross)
    }

    @Test
    fun `a completed Drill repetition pushes DrillWrap for the locked line`() {
        val viewModel = attachedPlayer()
        fake.becomeConnected()
        engine.position = 15_000L
        viewModel.engineController!!.tick()
        send(RemoteCommand.ToggleDrill)
        engine.playing = true
        engine.position = 15_000L
        viewModel.engineController!!.tick() // tracker sees cue 2 at 3 drills
        val drillWrapsBefore = feedbacks().count { it.kind == RemoteFeedbackKind.DRILL_WRAP }

        // Loop wrap: playhead past B − 500ms jumps home and counts +1.
        engine.position = 17_800L
        viewModel.engineController!!.tick()

        val drillWrapsAfter = feedbacks().count { it.kind == RemoteFeedbackKind.DRILL_WRAP }
        assertEquals(drillWrapsBefore + 1, drillWrapsAfter)
        assertEquals(4, viewModel.state.value.lines[2]!!.drillCount) // seeded 3 + 1
    }

    @Test
    fun `an earned Step-5 pass pushes PassIncremented`() {
        val viewModel = PlayerViewModel(client, client.subwayClipId, NO_HAPTICS)
        viewModel.attachEngine(engine) // Subway seeds on Step 5: passes count
        controller.attachPlayer(viewModel)
        fake.becomeConnected()
        val passesBefore = feedbacks().count { it.kind == RemoteFeedbackKind.PASS_INCREMENTED }

        // A substantially continuous play-through: 9 of 10 cues, then end.
        engine.playing = true
        for (cue in 0 until 9) {
            engine.position = cue * 10_000L + 5_000L
            viewModel.engineController!!.tick()
        }
        engine.position = 100_000L
        engine.ended = true
        viewModel.engineController!!.tick()

        assertEquals(35, viewModel.state.value.passCount) // seeded 34 + 1 (ADR-0001)
        val passesAfter = feedbacks().count { it.kind == RemoteFeedbackKind.PASS_INCREMENTED }
        assertEquals(passesBefore + 1, passesAfter)

        // Clip-level event: no cue rides the packet.
        val packet = feedbacks().first { it.kind == RemoteFeedbackKind.PASS_INCREMENTED }
        assertNull(packet.cueIndex)
    }

    @Test
    fun `no feedback is pushed while the link is down`() {
        val viewModel = attachedPlayer() // still disconnected

        engine.position = 15_000L
        engine.playing = true
        viewModel.engineController!!.tick() // a line goes by — to nobody

        assertTrue(fake.feedbackWrites.isEmpty())
        assertTrue(fake.stateWrites.isEmpty())
    }

    // -- The fake + haptics --------------------------------------------------------

    private object NO_HAPTICS : HapticFeedback {
        override fun lightTick() = Unit
        override fun needsWorkPulse() = Unit
    }

    /** A recording stand-in for the Android BLE Central. */
    private class FakeTransport : BleRemoteTransport {
        val _connectionState = MutableStateFlow<RemoteConnectionState>(Disconnected)
        override val connectionState: StateFlow<RemoteConnectionState> =
            _connectionState.asStateFlow()

        val _incoming = MutableSharedFlow<ByteArray>(extraBufferCapacity = 64)
        override val incomingCommands: SharedFlow<ByteArray> = _incoming.asSharedFlow()

        override val maxPayloadBytes: Int = 182

        val stateWrites = mutableListOf<ByteArray>()
        val feedbackWrites = mutableListOf<ByteArray>()
        var startScans = 0
        var disconnects = 0

        override fun startScan() {
            startScans++
        }

        override fun stopScan() = Unit

        override fun disconnect() {
            disconnects++
        }

        override fun writeState(bytes: ByteArray) {
            stateWrites += bytes
        }

        override fun writeFeedback(bytes: ByteArray) {
            feedbackWrites += bytes
        }

        override fun close() = Unit

        fun send(bytes: ByteArray) {
            // emit (not tryEmit) so the unconfined collector finishes before
            // the test asserts anything.
            runBlocking { _incoming.emit(bytes) }
        }

        fun becomeConnected() {
            _connectionState.value = Connected("JoJo Remote", batteryPercent = 87)
        }
    }
}
