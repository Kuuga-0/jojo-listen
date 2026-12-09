package com.jojo.listen.core

/**
 * The clean boundary between the Compose Companion UI and the JoJo core.
 *
 * The desktop reaches this functionality through Tauri commands over SQLite;
 * the Android Companion reaches it through **UniFFI** bindings over the same
 * Rust core (T1). Until those bindings land (T5), the UI is written against
 * this interface with two implementations:
 *
 *  - [InMemoryJoJoCoreClient] — a complete working fake for unit tests and
 *    Compose previews;
 *  - [UniFfiJoJoCoreClient] — the real adapter over [UniffiBridge], whose
 *    production implementation is [RealUniffiBridge] delegating to the
 *    generated `dev.jojo.listen.core.JoJoCore`.
 *
 * Every method is a suspend function: the real core crosses an FFI/IO seam.
 */
interface JoJoCoreClient {

    /** The Library ledger: every Clip known on this device. */
    suspend fun listClips(): List<ClipSummary>

    /** The track of [role] for a Clip (Native view may be LLM-generated). */
    suspend fun getSubtitles(clipId: Long, role: SubtitleRole): SubtitleTrack?

    /** Word-segment a cue's text into clickable tokens (punctuation kept). */
    suspend fun segmentText(text: String): List<WordToken>

    /** Per-line Drill counts + Needs-work marks for a Clip. */
    suspend fun getLineProgress(clipId: Long): List<LineProgress>

    /** Set the Clip's advisory Step marker (1..5), by hand. */
    suspend fun setClipStep(clipId: Long, step: StudyStep)

    /** Auto-increment the whole-clip Pass (ADR-0001 trigger). Returns the new count. */
    suspend fun incrementPass(clipId: Long): Int

    /** Manual +/− correction of the Pass count. */
    suspend fun setPassCount(clipId: Long, passCount: Int)

    /** The Pass goal (the "100"). */
    suspend fun setPassTarget(clipId: Long, passTarget: Int)

    /** Record one Step-4 loop of a line. Returns the new Drill count. */
    suspend fun incrementDrill(clipId: Long, cueIndex: Int): Int

    /** Set / clear a Needs-work mark on one line. */
    suspend fun setNeedsWork(clipId: Long, cueIndex: Int, needsWork: Boolean)

    suspend fun getAbLoops(clipId: Long): List<AbLoop>

    suspend fun saveAbLoop(clipId: Long, startTimeMs: Long, endTimeMs: Long, label: String?): Long

    suspend fun deleteAbLoop(loopId: Long)

    /** Debounced "where I stopped" persistence. */
    suspend fun saveProgress(clipId: Long, positionMs: Long, playbackRate: Float)

    suspend fun getProgress(clipId: Long): PlaybackPosition?

    /** Analyze one clicked Target cue (translation, usage, grammar, vocab). */
    suspend fun analyzeSentence(sentence: String, context: List<String>, config: LlmConfig): LlmResponse

    /** Analyze one clicked word in its cue context (cache-first). */
    suspend fun analyzeWord(word: String, context: List<String>, config: LlmConfig): LlmResponse

    /** LLM-generated Native line (ADR-0002) for a Target-only Clip. */
    suspend fun translateCueToNative(cueText: String, context: List<String>, config: LlmConfig): String

    suspend fun getSetting(key: String): String?

    suspend fun setSetting(key: String, value: String)

    /**
     * One LAN sync round (ADR-0003): mDNS discovery, then the two-phase
     * session — field-level Merge of shared Clips, then Mirror of Clips the
     * peer lacks. Quiet summary in [SyncRoundOutcome].
     */
    suspend fun syncNow(): SyncRoundOutcome

    /**
     * Advertise + accept LAN sync in the background (ADR-0003) so the
     * desktop can Merge/Mirror with this device while the app is around.
     * The shell owns the session's lifecycle (e.g. Activity start/stop);
     * the Android side holds the Wi-Fi multicast lock for the session.
     */
    suspend fun startSyncListener()

    /** End the background listener session (quiet; safe if none is running). */
    suspend fun stopSyncListener()
}
