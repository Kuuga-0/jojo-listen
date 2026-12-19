package com.jojo.listen.remote

import com.jojo.listen.core.AbLoopController
import com.jojo.listen.remote.RemoteProtocol.RemoteCommand
import com.jojo.listen.remote.RemoteProtocol.RemoteConnectionState.Connected
import com.jojo.listen.remote.RemoteProtocol.RemoteFeedback
import com.jojo.listen.remote.RemoteProtocol.RemoteFeedbackKind
import com.jojo.listen.remote.RemoteProtocol.RemoteState
import com.jojo.listen.remote.RemoteProtocol.SeqDeduplicator
import com.jojo.listen.ui.player.PlayerUiState
import com.jojo.listen.ui.player.PlayerViewModel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.launchIn
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.launch

/**
 * Asks the OS for the BLE runtime permissions when the learner taps
 * **Connect Remote** — and only then (never on first launch). The Android
 * implementation decides *which* permissions the current API level needs and
 * answers `all granted?`; the transport re-checks regardless, so a lying
 * answer can never crash the stack.
 */
fun interface PermissionRequester {
    fun request(onResult: (Boolean) -> Unit)
}

/** Auto-denies quietly — previews and pure JVM tests never scan. */
val NO_PERMISSIONS: PermissionRequester = PermissionRequester { }

/**
 * The Remote feature's brain (CONTEXT.md "Remote"): it bridges
 * [BleRemoteTransport] ↔ [PlayerViewModel] in both directions.
 *
 *  - **Inbound** — decodes CMD packets, drops BLE retransmission duplicates
 *    by `seq` ([SeqDeduplicator]), and dispatches every opcode onto the
 *    attached study surface; each accepted command earns a `CommandAck`
 *    pocket pulse.
 *  - **Outbound state** — watches the player's whole 100LS state and pushes
 *    a STATE packet whenever it *meaningfully* changes (position ticks are
 *    not part of the spec, so the wire stays quiet between line changes);
 *    a link (re)establishing or a `RequestStateSync` forces one fresh push.
 *  - **Outbound feedback** — derives the pocket events from state
 *    transitions: `LineCross` (a line went by while playing),
 *    `NeedsWorkCue` (the line entering is on the 待加强 list), `DrillWrap`
 *    (a completed Drill repetition of the locked line) and
 *    `PassIncremented` (the ADR-0001 whole-clip counter moved).
 *
 * The active study surface attaches on screen entry and detaches on exit;
 * with nothing attached the Remote is told the truth — an idle STATE.
 */
class RemoteController(
    val transport: BleRemoteTransport,
    private val scope: CoroutineScope,
    private val permissionRequester: PermissionRequester = NO_PERMISSIONS,
    private val deduplicator: SeqDeduplicator = SeqDeduplicator(),
) {

    /** The link's lifecycle, for the Settings line and the Player pill. */
    val connectionState get() = transport.connectionState

    private var player: PlayerViewModel? = null
    private var playerJob: Job? = null
    private var commandJob: Job? = null
    private var linkJob: Job? = null

    /** The last STATE packet actually written — the coalescing baseline. */
    private var lastStatePacket: ByteArray? = null

    // -- feedback derivation memory -----------------------------------------

    private var lastCueIndex = -1
    private var lastPassCount = 0
    /** The (cue → drill count) pair the last DrillWrap check saw. */
    private var trackedDrillCue: Int? = null
    private var trackedDrillCount = 0

    /** The link's previous lifecycle — only *entering* Connected forces a push. */
    private var lastLinkConnected = false

    init {
        commandJob = transport.incomingCommands
            .onEach(::onIncomingCommand)
            .launchIn(scope)
        // A (re)established link always gets one fresh STATE — the pocket
        // display must never sit on a stale snapshot after a reconnect. A
        // battery-only update inside Connected re-pushes nothing.
        linkJob = transport.connectionState
            .onEach { state ->
                val connected = state is Connected
                if (connected && !lastLinkConnected) pushState(force = true)
                lastLinkConnected = connected
            }
            .launchIn(scope)
    }

    // -- Lifecycle -------------------------------------------------------------

    /** The study surface went live (PlayerScreen entry). */
    fun attachPlayer(viewModel: PlayerViewModel) {
        detachPlayerInternal()
        player = viewModel
        lastCueIndex = viewModel.state.value.activeCueIndex
        lastPassCount = viewModel.state.value.passCount
        trackedDrillCue = null
        trackedDrillCount = 0
        playerJob = scope.launch {
            viewModel.state.collect(::onPlayerState)
        }
    }

    /** The study surface went away (PlayerScreen exit) — tell the Remote. */
    fun detachPlayer(viewModel: PlayerViewModel? = null) {
        if (viewModel == null || player === viewModel) {
            detachPlayerInternal()
            pushIdleState()
        }
    }

    private fun detachPlayerInternal() {
        playerJob?.cancel()
        playerJob = null
        player = null
    }

    /** Composition teardown: stop bridging (the transport lives on). */
    fun dispose() {
        detachPlayerInternal()
        commandJob?.cancel()
        linkJob?.cancel()
        commandJob = null
        linkJob = null
    }

    // -- UI actions (the Settings "Connect Remote" flow) --------------------------

    /**
     * The learner tapped **Connect Remote**: ask for the BLE runtime
     * permissions (only now — never on launch), then scan. An answer of
     * "no" stays quiet: the status line keeps reading "not connected".
     */
    fun connect() {
        permissionRequester.request { granted ->
            if (granted) transport.startScan()
        }
    }

    fun disconnect() {
        transport.disconnect()
    }

    // -- Inbound (CMD) --------------------------------------------------------------

    private fun onIncomingCommand(bytes: ByteArray) {
        val packet = RemoteProtocol.decodeCommandPacket(bytes) ?: return
        if (!deduplicator.accept(packet.sequence)) return
        dispatch(packet.command)
        pushFeedback(RemoteFeedbackKind.COMMAND_ACK, activeCueIndex())
    }

    private fun dispatch(command: RemoteCommand) {
        val viewModel = player
        if (viewModel == null) {
            // No study surface live (the Library): still answer a sync ask —
            // with the honest idle snapshot.
            if (command is RemoteCommand.RequestStateSync) pushState(force = true)
            return
        }
        when (command) {
            is RemoteCommand.TogglePlayPause -> viewModel.playPause()
            is RemoteCommand.NextCue ->
                repeat(command.steps.coerceAtLeast(0)) { viewModel.nextCue() }
            is RemoteCommand.PrevCue ->
                repeat(command.steps.coerceAtLeast(0)) { viewModel.previousCue() }
            is RemoteCommand.ToggleDrill -> viewModel.toggleDrill()
            is RemoteCommand.ToggleNeedsWork -> viewModel.toggleNeedsWork()
            is RemoteCommand.CycleSpeed -> viewModel.cycleSpeed(command.delta)
            is RemoteCommand.CycleSubtitleMode -> viewModel.cycleSubtitleMode()
            is RemoteCommand.AdvanceAbLoop -> viewModel.abTap()
            is RemoteCommand.AdjustPass -> viewModel.adjustPass(command.delta)
            is RemoteCommand.RequestStateSync -> pushState(force = true)
        }
    }

    private fun activeCueIndex(): Int? =
        player?.state?.value?.activeCueIndex?.takeIf { it >= 0 }

    // -- Outbound: live 100LS state (coalesced) ---------------------------------

    private fun onPlayerState(ui: PlayerUiState) {
        deriveFeedback(ui)
        pushState(force = false)
    }

    /** The player's 100LS snapshot mapped onto the wire's 16-byte header. */
    private fun buildRemoteState(ui: PlayerUiState): RemoteState {
        val cueIndex = ui.activeCueIndex.takeIf { it >= 0 }
        return RemoteState(
            isPlaying = ui.isPlaying,
            drillMode = ui.drillEnabled,
            currentCueNeedsWork = cueIndex != null && (ui.lines[cueIndex]?.needsWork == true),
            audioOnly = !ui.videoVisible,
            abLoopActive = ui.abStatus == AbLoopController.Status.LOOPING,
            step = ui.step.value,
            subtitleMode = ui.subtitleMode.ordinal,
            passCount = ui.passCount,
            passTarget = ui.passTarget,
            cueIndex = cueIndex,
            cueTotal = ui.targetCues.size,
            drillCount = cueIndex?.let { ui.lines[it]?.drillCount ?: 0 } ?: 0,
            playbackRate = ui.playbackRate,
            title = ui.clip?.title ?: "",
        )
    }

    private fun pushState(force: Boolean) {
        if (transport.connectionState.value !is Connected) return
        val state = player?.state?.value?.let(::buildRemoteState) ?: idleState()
        val packet = RemoteProtocol.encodeState(state, transport.maxPayloadBytes)
        if (!force && packet.contentEquals(lastStatePacket)) return
        lastStatePacket = packet
        transport.writeState(packet)
    }

    /** No study surface: the honest "nothing playing" snapshot. */
    private fun pushIdleState() {
        if (transport.connectionState.value !is Connected) return
        val packet = RemoteProtocol.encodeState(idleState(), transport.maxPayloadBytes)
        if (packet.contentEquals(lastStatePacket)) return
        lastStatePacket = packet
        transport.writeState(packet)
    }

    private fun idleState(): RemoteState = RemoteState()

    // -- Outbound: pocket feedback (derived from transitions) ----------------------

    private fun deriveFeedback(ui: PlayerUiState) {
        val cueIndex = ui.activeCueIndex

        // A subtitle line went by (only meaningful while actually playing —
        // a paused seek answers with its CommandAck instead).
        if (cueIndex != lastCueIndex) {
            lastCueIndex = cueIndex
            if (cueIndex >= 0 && ui.isPlaying) {
                pushFeedback(RemoteFeedbackKind.LINE_CROSS, cueIndex)
                if (ui.lines[cueIndex]?.needsWork == true) {
                    pushFeedback(RemoteFeedbackKind.NEEDS_WORK_CUE, cueIndex)
                }
            }
        }

        // One completed Drill repetition of the line under the playhead.
        if (cueIndex >= 0) {
            val drillCount = ui.lines[cueIndex]?.drillCount ?: 0
            if (trackedDrillCue == cueIndex && drillCount > trackedDrillCount) {
                pushFeedback(RemoteFeedbackKind.DRILL_WRAP, cueIndex)
            }
            trackedDrillCue = cueIndex
            trackedDrillCount = drillCount
        } else {
            trackedDrillCue = null
            trackedDrillCount = 0
        }

        // The whole-clip Pass counter moved (ADR-0001 — hands-off, so the
        // pocket feels it happen).
        if (ui.passCount > lastPassCount) {
            pushFeedback(RemoteFeedbackKind.PASS_INCREMENTED)
        }
        lastPassCount = ui.passCount
    }

    private fun pushFeedback(kind: RemoteFeedbackKind, cueIndex: Int? = null) {
        if (transport.connectionState.value !is Connected) return
        transport.writeFeedback(RemoteProtocol.encodeFeedback(RemoteFeedback(kind, cueIndex)))
    }
}
