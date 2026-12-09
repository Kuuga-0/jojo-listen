package com.jojo.listen.ui.player

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.jojo.listen.core.AbLoopController
import com.jojo.listen.core.ClipSummary
import com.jojo.listen.core.CueMath
import com.jojo.listen.core.JoJoCoreClient
import com.jojo.listen.core.LlmConfig
import com.jojo.listen.core.LlmResponse
import com.jojo.listen.core.LineProgress
import com.jojo.listen.core.PassTracker
import com.jojo.listen.core.SettingsKeys
import com.jojo.listen.core.StudyStep
import com.jojo.listen.core.SubtitleCue
import com.jojo.listen.core.SubtitleMode
import com.jojo.listen.core.SubtitleRole
import com.jojo.listen.playback.PlaybackEngine
import com.jojo.listen.playback.PlaybackEvent
import com.jojo.listen.playback.PlayerEngineController
import com.jojo.listen.platform.HapticFeedback
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/**
 * One open Clip's full 100LS state: the advisory Step, the whole-clip Pass
 * counter (ADR-0001), per-line Drill / Needs-work, the A–B / Drill loop, and
 * the word-click → LLM analysis sheet.
 *
 * Pure JVM: the media framework sits behind [PlaybackEngine], keys come from
 * an injected provider (the Keystore-backed store in production), and the
 * engine controller is attached once a real surface is live — so every rule
 * here is unit-tested without Android.
 */
data class AnalysisUiState(
    val word: String,
    val sentence: String,
    val loading: Boolean,
    val error: String? = null,
    val response: LlmResponse? = null,
)

data class PlayerUiState(
    val clip: ClipSummary? = null,
    val loading: Boolean = true,
    val loadError: String? = null,
    // -- 100LS study state -------------------------------------------------
    val step: StudyStep = StudyStep.STEP1,
    /** The advisory default for [step] — always overridable by hand. */
    val subtitleMode: SubtitleMode = SubtitleMode.TARGET,
    val passCount: Int = 0,
    val passTarget: Int = 100,
    val lines: Map<Int, LineProgress> = emptyMap(),
    val drillEnabled: Boolean = false,
    // -- Playback ------------------------------------------------------------
    val targetCues: List<SubtitleCue> = emptyList(),
    val nativeCues: List<SubtitleCue> = emptyList(),
    val positionMs: Long = 0,
    val durationMs: Long = 0,
    val isPlaying: Boolean = false,
    val playbackRate: Float = 1f,
    val activeCueIndex: Int = -1,
    /** Video (offline Mirror view) vs audio-only pocket view. */
    val videoVisible: Boolean = true,
    // -- A–B loop --------------------------------------------------------------
    val abStatus: AbLoopController.Status = AbLoopController.Status.IDLE,
    /** Quiet one-shot A–B message (auto-cleared by the UI). */
    val abMessage: String? = null,
    // -- Sheets ----------------------------------------------------------------
    val analysis: AnalysisUiState? = null,
    val showNeedsWorkSheet: Boolean = false,
    /** Quiet one-shot notice ("Pass recorded · 35 / 100"). */
    val toast: String? = null,
    /** LLM-generated Native text per cue index (ADR-0002), Target-only Clips. */
    val generatedNative: Map<Int, String> = emptyMap(),
)

class PlayerViewModel(
    private val client: JoJoCoreClient,
    val clipId: Long,
    private val haptics: HapticFeedback,
    private val apiKeyProvider: suspend () -> String? = { null },
) : ViewModel(), PlayerEngineController.Listener {

    private val _state = MutableStateFlow(PlayerUiState())
    val state: StateFlow<PlayerUiState> = _state.asStateFlow()

    /** Set when a real surface is live (pure JVM tests set it directly). */
    internal var engineController: PlayerEngineController? = null
    private var engine: PlaybackEngine? = null

    private var lastSavedPositionMs = 0L
    private var llmConfig: LlmConfig? = null

    init {
        load()
    }

    // -- Clip load -----------------------------------------------------------

    private fun load() {
        viewModelScope.launch {
            try {
                val clip = client.listClips().firstOrNull { it.id == clipId }
                    ?: throw NoSuchElementException("Clip $clipId not found")
                val target = client.getSubtitles(clipId, SubtitleRole.TARGET)
                val native = client.getSubtitles(clipId, SubtitleRole.NATIVE)
                val lines = client.getLineProgress(clipId).associateBy { it.cueIndex }
                val restored = client.getProgress(clipId)?.positionMs ?: clip.lastPositionMs

                // LLM config from Settings; the key itself stays Keystore-only.
                llmConfig = LlmConfig(
                    baseUrl = client.getSetting(SettingsKeys.LLM_API_URL) ?: "https://api.openai.com/v1",
                    model = client.getSetting(SettingsKeys.LLM_MODEL) ?: "gpt-4o-mini",
                    apiKey = apiKeyProvider(),
                    nativeLanguage = client.getSetting(SettingsKeys.NATIVE_LANGUAGE) ?: "Chinese",
                    targetLanguage = client.getSetting(SettingsKeys.TARGET_LANGUAGE) ?: "English",
                )
                val hapticsEnabled = client.getSetting(SettingsKeys.HAPTICS_ENABLED) != "false"

                _state.update {
                    PlayerUiState(
                        clip = clip,
                        step = clip.currentStep,
                        // The advisory default (CONTEXT.md): Step 1 → Off,
                        // 2 → Native, 3/4 → Target, 5 → Off. Overridable by hand.
                        subtitleMode = clip.currentStep.defaultSubtitleMode,
                        passCount = clip.passCount,
                        passTarget = clip.passTarget,
                        lines = lines,
                        targetCues = target?.cues ?: emptyList(),
                        nativeCues = native?.cues ?: emptyList(),
                        positionMs = restored,
                        loading = false,
                    )
                }

                val controller = engineController
                if (controller != null) {
                    controller.onClipLoaded(_state.value.targetCues, restored)
                    controller.lineProgress = lines
                    controller.hapticsEnabled = hapticsEnabled
                    controller.passTrackingEnabled = PassTracker.passCountsForStep(clip.currentStep)
                    clip.localMediaPath?.let(controller::setMedia)
                }
                lastSavedPositionMs = restored
            } catch (error: Exception) {
                _state.update {
                    it.copy(loading = false, loadError = error.message ?: "Could not open this Clip.")
                }
            }
        }
    }

    /** The player surface went live: bind the engine and start the poll. */
    fun attachEngine(engine: PlaybackEngine) {
        detachEngineInternal()
        this.engine = engine
        val controller = PlayerEngineController(
            engine = engine,
            haptics = haptics,
            listener = this,
            scope = viewModelScope,
        )
        engineController = controller
        engine.eventListener = ::onEngineEvent

        val s = _state.value
        if (!s.loading && s.clip != null) {
            controller.onClipLoaded(s.targetCues, s.positionMs)
            controller.lineProgress = s.lines
            controller.passTrackingEnabled = PassTracker.passCountsForStep(s.step)
            s.clip.localMediaPath?.let(controller::setMedia)
        }
        controller.start()
    }

    fun detachEngine() {
        detachEngineInternal()
    }

    private fun detachEngineInternal() {
        engineController?.stop()
        engineController = null
        engine?.eventListener = null
        engine = null
    }

    private fun onEngineEvent(event: PlaybackEvent) {
        when (event) {
            is PlaybackEvent.IsPlayingChanged -> {
                _state.update { it.copy(isPlaying = event.isPlaying) }
                // Pause = a good moment to persist where the learner stopped.
                if (!event.isPlaying) saveProgressNow()
            }
            is PlaybackEvent.Ended -> Unit // detected by the engine controller's poll
        }
    }

    // -- PlayerEngineController.Listener --------------------------------------

    override fun onPositionTick(positionMs: Long, isPlaying: Boolean, durationMs: Long) {
        _state.update {
            it.copy(positionMs = positionMs, isPlaying = isPlaying, durationMs = durationMs)
        }
        // Debounced progress persistence (desktop saves every 5 s).
        if (positionMs - lastSavedPositionMs >= PROGRESS_SAVE_INTERVAL_MS) {
            saveProgressNow()
        }
    }

    override fun onCueChanged(cueIndex: Int) {
        _state.update { it.copy(activeCueIndex = cueIndex) }
        maybeGenerateNativeText(cueIndex)
    }

    override fun onLoopWrapped(cueIndex: Int?) {
        // Drill mode only (desktop semantics): each completed wrap of the
        // auto-locked line records one Drill count for it.
        val state = _state.value
        if (state.drillEnabled && cueIndex != null) {
            viewModelScope.launch {
                try {
                    val next = client.incrementDrill(clipId, cueIndex)
                    _state.update {
                        val line = it.lines[cueIndex] ?: LineProgress(cueIndex, 0, false)
                        it.copy(lines = it.lines + (cueIndex to line.copy(drillCount = next)))
                    }
                } catch (_: Exception) {
                    // Counting is best-effort; never break playback over it.
                }
            }
        }
    }

    override fun onDrillLeft(cueIndex: Int) {
        // "Leaving a line records its Drill count" (CONTEXT.md) — the tally
        // was incremented per wrap; leaving re-reads the committed state so
        // the sheet + cockpit reflect the final count.
        viewModelScope.launch {
            try {
                val lines = client.getLineProgress(clipId).associateBy { it.cueIndex }
                _state.update { it.copy(lines = it.lines + lines) }
            } catch (_: Exception) {
            }
        }
    }

    override fun onClipEnded() {
        saveProgressNow()
    }

    override fun onPassEarned() {
        // ADR-0001: hands-off, never a prompt. The counter just moves.
        viewModelScope.launch {
            try {
                val next = client.incrementPass(clipId)
                _state.update {
                    it.copy(
                        passCount = next,
                        toast = "Pass recorded · $next / ${it.passTarget}",
                    )
                }
            } catch (_: Exception) {
            }
        }
    }

    // -- Transport -------------------------------------------------------------

    fun playPause() {
        engineController?.togglePlay()
    }

    fun seekTo(positionMs: Long) {
        engineController?.seekTo(positionMs)
    }

    fun nextCue() {
        engineController?.nextCue()
    }

    fun previousCue() {
        engineController?.previousCue()
    }

    /** Speed cycler: 0.5x … 2.0x (mono, widths stable). */
    fun cycleSpeed() = cycleSpeed(+1)

    /**
     * The Remote's rotary `CycleSpeed(±1)`: step forward or back through
     * the speed stops (the in-app button is just [cycleSpeed] `+1`).
     */
    fun cycleSpeed(delta: Int) {
        val current = _state.value.playbackRate
        val index = PLAYBACK_RATES.indexOf(current).takeIf { it >= 0 }
            ?: PLAYBACK_RATES.indexOf(DEFAULT_PLAYBACK_RATE)
        val next = PLAYBACK_RATES[(index + delta).mod(PLAYBACK_RATES.size)]
        engineController?.setPlaybackRate(next)
        _state.update { it.copy(playbackRate = next) }
    }

    /** Subtitle mode cycler: Off → Native → Target → Dual → Off. */
    fun cycleSubtitleMode() {
        _state.update { it.copy(subtitleMode = it.subtitleMode.next()) }
        maybeGenerateNativeText(_state.value.activeCueIndex)
    }

    /** Video (offline Mirror) vs audio-only pocket view. */
    fun toggleVideo() {
        _state.update { it.copy(videoVisible = !it.videoVisible) }
    }

    // -- 100LS controls -----------------------------------------------------------

    /** Set the Clip's advisory Step; its default subtitle mode follows. */
    fun setStep(step: StudyStep) {
        viewModelScope.launch {
            try {
                client.setClipStep(clipId, step)
            } catch (_: Exception) {
            }
            engineController?.passTrackingEnabled = PassTracker.passCountsForStep(step)
            _state.update { it.copy(step = step, subtitleMode = step.defaultSubtitleMode) }
        }
    }

    /** Manual +/− correction of the whole-clip Pass count. */
    fun adjustPass(delta: Int) {
        val next = (_state.value.passCount + delta).coerceAtLeast(0)
        _state.update { it.copy(passCount = next) }
        viewModelScope.launch {
            try {
                client.setPassCount(clipId, next)
            } catch (_: Exception) {
            }
        }
    }

    /** Step-4 Drill toggle: auto-lock the loop to the line under the playhead. */
    fun toggleDrill() {
        val state = _state.value
        if (!state.drillEnabled) {
            val cueIndex = state.activeCueIndex.takeIf { it >= 0 }
                ?: CueMath.nextCueIndex(state.targetCues, state.positionMs)
                ?: 0
            engineController?.enterDrillMode(cueIndex)
            _state.update {
                it.copy(
                    drillEnabled = true,
                    abStatus = AbLoopController.Status.DRILLING,
                    abMessage = "Drill · line ${cueIndex + 1}",
                )
            }
        } else {
            engineController?.exitDrillMode()
            _state.update {
                it.copy(
                    drillEnabled = false,
                    abStatus = AbLoopController.Status.IDLE,
                    abMessage = "Drill off",
                )
            }
        }
    }

    /**
     * The A–B button, one tap at a time: set A → set B → loop → clear.
     * A snaps to the nearest line start, B to the nearest line end.
     */
    fun abTap() {
        val state = _state.value
        val controller = engineController
        if (controller == null || state.targetCues.isEmpty()) return
        when (state.abStatus) {
            AbLoopController.Status.DRILLING -> {
                _state.update { it.copy(abMessage = "Drill mode owns the loop") }
                return
            }
            AbLoopController.Status.IDLE -> {
                val result = controller.abSetAPoint(state.positionMs)
                _state.update {
                    it.copy(
                        abStatus = controller.abLoop.state.status,
                        abMessage = abMessageFor(result, "A · ${formatSeconds(controller.abLoop.state.aMs ?: 0)}"),
                    )
                }
            }
            AbLoopController.Status.A_SET -> {
                val result = controller.abSetBPoint(state.positionMs)
                _state.update {
                    it.copy(
                        abStatus = controller.abLoop.state.status,
                        abMessage = abMessageFor(result, "A–B"),
                    )
                }
            }
            AbLoopController.Status.AB_SET -> {
                controller.abStartLoop()
                val a = controller.abLoop.state.aMs ?: 0
                val b = controller.abLoop.state.bMs ?: 0
                val label = state.targetCues.firstOrNull {
                    it.startTimeMs >= a && it.endTimeMs <= b + 1
                }?.text
                viewModelScope.launch {
                    try {
                        client.saveAbLoop(clipId, a, b, label)
                    } catch (_: Exception) {
                    }
                }
                _state.update { it.copy(abStatus = AbLoopController.Status.LOOPING, abMessage = "Looping") }
            }
            AbLoopController.Status.LOOPING -> {
                controller.abClearLoop()
                _state.update { it.copy(abStatus = AbLoopController.Status.IDLE, abMessage = "Loop cleared") }
            }
        }
    }

    private fun abMessageFor(result: AbLoopController.SetPointResult, success: String): String =
        when (result) {
            is AbLoopController.SetPointResult.Set -> success
            is AbLoopController.SetPointResult.Rejected -> "A–B: ${result.reason}"
        }

    fun consumeAbMessage() {
        _state.update { it.copy(abMessage = null) }
    }

    /** Needs-work (待加强) toggle on the line under the playhead. */
    fun toggleNeedsWork() {
        val state = _state.value
        val cueIndex = state.activeCueIndex
        if (cueIndex < 0) {
            _state.update { it.copy(toast = "No line under the playhead") }
            return
        }
        val current = state.lines[cueIndex] ?: LineProgress(cueIndex, 0, false)
        val next = current.copy(needsWork = !current.needsWork)
        _state.update {
            it.copy(lines = it.lines + (cueIndex to next))
        }
        viewModelScope.launch {
            try {
                client.setNeedsWork(clipId, cueIndex, next.needsWork)
            } catch (_: Exception) {
            }
        }
    }

    // -- Word click → analysis -------------------------------------------------------

    /** Tap a Target word: pause, open the sheet, analyze the whole line. */
    fun onWordTap(word: String, cue: SubtitleCue) {
        engineController?.let { if (_state.value.isPlaying) it.togglePlay() }
        _state.update {
            it.copy(analysis = AnalysisUiState(word = word, sentence = cue.text, loading = true))
        }
        val cues = _state.value.targetCues
        val context = cues
            .filter { c -> kotlin.math.abs(c.startTimeMs - cue.startTimeMs) <= CONTEXT_WINDOW_MS }
            .map { c -> c.text }
        viewModelScope.launch {
            val config = llmConfig ?: LlmConfig(
                baseUrl = "https://api.openai.com/v1",
                model = "gpt-4o-mini",
                apiKey = apiKeyProvider(),
            )
            if (config.apiKey.isNullOrBlank()) {
                // Quiet and honest: no key, no analysis — say so once.
                _state.update {
                    it.copy(
                        analysis = (it.analysis ?: AnalysisUiState(word, cue.text, false))
                            .copy(loading = false, error = "Add your API key in Settings to analyze lines."),
                    )
                }
                return@launch
            }
            try {
                val response = client.analyzeSentence(cue.text, context, config)
                _state.update {
                    it.copy(analysis = it.analysis?.copy(loading = false, response = response, error = null))
                }
            } catch (error: Exception) {
                _state.update {
                    it.copy(analysis = it.analysis?.copy(loading = false, error = error.message))
                }
            }
        }
    }

    fun closeAnalysis() {
        _state.update { it.copy(analysis = null) }
    }

    // -- Needs-work sheet ----------------------------------------------------------------

    fun openNeedsWorkSheet() {
        _state.update { it.copy(showNeedsWorkSheet = true) }
    }

    fun closeNeedsWorkSheet() {
        _state.update { it.copy(showNeedsWorkSheet = false) }
    }

    fun seekToCue(cueIndex: Int) {
        val cue = _state.value.targetCues.getOrNull(cueIndex) ?: return
        engineController?.seekTo(cue.startTimeMs)
        closeNeedsWorkSheet()
    }

    // -- one-shots -----------------------------------------------------------------------

    fun consumeToast() {
        _state.update { it.copy(toast = null) }
    }

    private fun saveProgressNow() {
        val state = _state.value
        if (state.clip == null) return
        lastSavedPositionMs = state.positionMs
        viewModelScope.launch {
            try {
                client.saveProgress(clipId, state.positionMs, state.playbackRate)
            } catch (_: Exception) {
            }
        }
    }

    /**
     * ADR-0002: a Clip with only a Target track still gets a Native view —
     * generated per line and cached in state for the session.
     */
    private fun maybeGenerateNativeText(cueIndex: Int) {
        if (cueIndex < 0) return
        val state = _state.value
        if (state.nativeCues.isNotEmpty()) return
        if (state.subtitleMode != SubtitleMode.NATIVE && state.subtitleMode != SubtitleMode.DUAL) return
        if (state.generatedNative.containsKey(cueIndex)) return
        val config = llmConfig ?: return
        if (config.apiKey.isNullOrBlank()) return
        val cue = state.targetCues.getOrNull(cueIndex) ?: return
        val context = state.targetCues
            .filter { kotlin.math.abs(it.startTimeMs - cue.startTimeMs) <= CONTEXT_WINDOW_MS }
            .map { it.text }
        viewModelScope.launch {
            try {
                val translation = client.translateCueToNative(cue.text, context, config)
                _state.update {
                    it.copy(generatedNative = it.generatedNative + (cueIndex to translation))
                }
            } catch (_: Exception) {
                // The Native view is a nicety; a failure stays quiet.
            }
        }
    }

    private fun formatSeconds(ms: Long): String = "%.1fs".format(ms / 1000.0)

    companion object {
        /** The desktop's debounced save cadence. */
        const val PROGRESS_SAVE_INTERVAL_MS = 5_000L

        /** Cue context window sent with each analysis (± around the line). */
        const val CONTEXT_WINDOW_MS = 20_000L

        /** Speed cycler stops, mono-rendered: 0.5x … 2.0x. */
        val PLAYBACK_RATES = listOf(0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f)

        /** The fallback stop when the stored rate is off the ladder. */
        const val DEFAULT_PLAYBACK_RATE = 1.0f
    }
}
