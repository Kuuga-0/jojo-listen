package com.jojo.listen.playback

import com.jojo.listen.core.AbLoopController
import com.jojo.listen.core.CueMath
import com.jojo.listen.core.LineProgress
import com.jojo.listen.core.PassTracker
import com.jojo.listen.core.SubtitleCue
import com.jojo.listen.platform.HapticFeedback
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * The playback engine driver: owns the ~50 ms poll while playing, enforces
 * A–B / Drill loop bounds, drives the Step-5 [PassTracker] (ADR-0001),
 * detects subtitle cue transitions, and fires the pocket haptics on them.
 *
 * It never touches a Player directly — only the [PlaybackEngine] seam — so
 * the entire machine is pure JVM and unit-testable (tests drive [tick]
 * directly with a fake engine).
 *
 * Lifecycle: [onClipLoaded] when a Clip opens (restoring its last position),
 * [start] when a surface engages, [stop] when it goes away. While running it
 * registers itself as the [PlaybackCommandRouter] navigator, so lock-screen
 * / Bluetooth next & prev step subtitle lines (or Drill cues).
 */
class PlayerEngineController(
    private val engine: PlaybackEngine,
    private val haptics: HapticFeedback,
    private val listener: Listener,
    private val scope: CoroutineScope,
    private val clockMs: () -> Long = System::currentTimeMillis,
) : PlaybackCommandRouter.Navigator {

    interface Listener {
        /** Every poll while a surface is live (drives scrub bar + saving). */
        fun onPositionTick(positionMs: Long, isPlaying: Boolean, durationMs: Long)

        /** The active cue changed ([cueIndex] = -1 in a gap). */
        fun onCueChanged(cueIndex: Int)

        /** One A–B repetition completed ([cueIndex] = drilled line in Drill mode). */
        fun onLoopWrapped(cueIndex: Int?)

        /** Drill mode left [cueIndex] — record that line's Drill count. */
        fun onDrillLeft(cueIndex: Int)

        fun onClipEnded()

        /** ADR-0001: a qualifying Step-5 play-through reached the end. */
        fun onPassEarned()
    }

    /** The Target-track cues — cue detection, loop snapping, pass coverage. */
    var cues: List<SubtitleCue> = emptyList()
        private set

    /** Per-line state, consulted for Needs-work haptics on cue change. */
    var lineProgress: Map<Int, LineProgress> = emptyMap()

    /** The Settings "haptics_enabled" toggle. */
    @Volatile
    var hapticsEnabled: Boolean = true

    /** ADR-0001 Step gate: the caller sets this to (step == Step 5). */
    @Volatile
    var passTrackingEnabled: Boolean = false

    val abLoop = AbLoopController(clockMs = clockMs)

    private var passTracker = PassTracker(emptyList())
    private var ticker: Job? = null
    private var lastCueIndex = -1
    private var endedSignaled = false

    // -- Lifecycle ----------------------------------------------------------

    /**
     * A Clip opened: reset every per-clip machine (pass tracker, loops, cue
     * memory) and restore the saved position. The restored position becomes
     * the tracker's baseline — not a "seek" — matching the desktop, where
     * the position is applied before tracking engages.
     */
    fun onClipLoaded(cues: List<SubtitleCue>, restorePositionMs: Long = 0L) {
        this.cues = cues
        passTracker = PassTracker(cues)
        passTracker.engage(restorePositionMs)
        abLoop.resetForClip(cues)
        lastCueIndex = -1
        endedSignaled = false
        if (restorePositionMs > 0L) engine.seekTo(restorePositionMs)
    }

    fun start() {
        ticker?.cancel()
        ticker = scope.launch {
            while (isActive) {
                tick()
                // 50 ms while playing (tight enough to catch cue edges and
                // loop bounds); a slow heartbeat otherwise.
                delay(if (engine.isPlaying) POLL_PLAYING_MS else POLL_IDLE_MS)
            }
        }
        PlaybackCommandRouter.register(this)
    }

    fun stop() {
        ticker?.cancel()
        ticker = null
        PlaybackCommandRouter.unregister(this)
    }

    // -- The poll -----------------------------------------------------------

    /**
     * One engine poll. Public (not just the ticker's body) because the unit
     * tests drive it deterministically instead of racing a coroutine clock.
     */
    fun tick(nowMs: Long = clockMs()) {
        val positionMs = engine.currentPositionMs
        val isPlaying = engine.isPlaying
        listener.onPositionTick(positionMs, isPlaying, engine.durationMs)

        // Pass coverage (only meaningful while Step 5 is engaged, but cheap).
        if (isPlaying) passTracker.onPosition(positionMs)

        // A–B / Drill loop enforcement.
        abLoop.onPlaybackPosition(positionMs, nowMs).forEach(::applyAbEvent)

        // Cue transition + haptics: a light tick per line change, a double
        // pulse when the line entering is on the Needs-work list.
        val cueIndex = CueMath.activeCueIndex(cues, positionMs) ?: -1
        if (cueIndex != lastCueIndex) {
            lastCueIndex = cueIndex
            if (cueIndex >= 0 && hapticsEnabled) {
                if (lineProgress[cueIndex]?.needsWork == true) {
                    haptics.needsWorkPulse()
                } else {
                    haptics.lightTick()
                }
            }
            listener.onCueChanged(cueIndex)
        }

        // Clip end: signal once per ending; the next play-through re-arms.
        if (engine.isEnded) {
            if (!endedSignaled) {
                endedSignaled = true
                if (passTrackingEnabled && passTracker.onEnded()) {
                    listener.onPassEarned()
                }
                listener.onClipEnded()
            }
        } else {
            endedSignaled = false
        }
    }

    // -- Transport (all seeks flow through here so the PassTracker sees them)

    fun togglePlay() {
        if (engine.isPlaying) engine.pause() else engine.play()
    }

    /** A user seek (scrub, transport, Needs-work jump): feed the tracker. */
    fun seekTo(positionMs: Long) {
        engine.seekTo(positionMs)
        passTracker.onSeek(positionMs)
    }

    fun setPlaybackRate(rate: Float) {
        engine.playbackRate = rate
    }

    fun setMedia(mediaPath: String) {
        engine.setMedia(mediaPath)
    }

    // -- Cue stepping (transport buttons AND lock-screen / headset buttons) --

    override fun nextCue() {
        if (abLoop.state.status == AbLoopController.Status.DRILLING) {
            moveDrill(+1)
            return
        }
        val next = CueMath.nextCueIndex(cues, engine.currentPositionMs) ?: return
        seekTo(cues[next].startTimeMs)
    }

    override fun previousCue() {
        if (abLoop.state.status == AbLoopController.Status.DRILLING) {
            moveDrill(-1)
            return
        }
        val previous = CueMath.previousCueIndex(cues, engine.currentPositionMs) ?: return
        seekTo(cues[previous].startTimeMs)
    }

    // -- Manual A–B ----------------------------------------------------------

    fun abSetAPoint(atMs: Long): AbLoopController.SetPointResult {
        val result = abLoop.setAPoint(atMs)
        return result
    }

    fun abSetBPoint(atMs: Long): AbLoopController.SetPointResult {
        return abLoop.setBPoint(atMs)
    }

    /** Begin looping the armed span (jumps back to A). */
    fun abStartLoop() {
        applyAbEvents(abLoop.startLoop())
    }

    /** Stop looping but keep the span armed. */
    fun abStopLoop() {
        abLoop.stopLoop()
    }

    fun abClearLoop() {
        abLoop.clearLoop()
    }

    // -- Drill mode (Step 4) --------------------------------------------------

    /** Auto-lock the loop to [cueIndex] and jump to its start. */
    fun enterDrillMode(cueIndex: Int) {
        applyAbEvents(abLoop.enterDrillMode(cueIndex))
    }

    /** Leave Drill mode; emits the leaving line via [Listener.onDrillLeft]. */
    fun exitDrillMode() {
        applyAbEvents(abLoop.exitDrillMode())
    }

    private fun moveDrill(delta: Int) {
        applyAbEvents(abLoop.moveDrill(delta))
    }

    /** Clips can end mid-loop too: the loop de-arms on end. */
    fun onPlaybackEndedByEngine() {
        abLoop.onPlaybackEnded()
    }

    // -- internals ------------------------------------------------------------

    private fun applyAbEvents(events: List<AbLoopController.Event>) {
        events.forEach(::applyAbEvent)
    }

    private fun applyAbEvent(event: AbLoopController.Event) {
        when (event) {
            is AbLoopController.Event.JumpTo -> {
                engine.seekTo(event.positionMs)
                // Loop wraps behave like the desktop: a real `seeked` event
                // reaching the tracker (backward jumps never taint; a loop
                // anchored at the very start opens a fresh play-through).
                passTracker.onSeek(event.positionMs)
            }
            is AbLoopController.Event.LoopWrapped -> listener.onLoopWrapped(event.cueIndex)
            is AbLoopController.Event.LeftCue -> listener.onDrillLeft(event.cueIndex)
        }
    }

    companion object {
        /** The ~50 ms cadence while playing (task contract). */
        const val POLL_PLAYING_MS = 50L

        /** Idle heartbeat: keeps ends / state visible without battery cost. */
        const val POLL_IDLE_MS = 500L
    }
}
