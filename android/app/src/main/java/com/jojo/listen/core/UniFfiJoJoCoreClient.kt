package com.jojo.listen.core

/**
 * The real [JoJoCoreClient] for the Companion: an adapter over the Rust core
 * exposed through UniFFI (T1 builds the core + `jojo_uniffi` bindings; T5
 * copies the generated Kotlin + `.so` libs in).
 *
 * ## Why a bridge seam
 *
 * The generated bindings (`uniffi.jojo_uniffi.JoJoCore`) do not exist yet, so
 * this file compiles against [UniffiBridge] — a narrow interface whose method
 * shapes deliberately mirror what UniFFI generates for the Rust core's
 * command surface (camelCase methods, snake_case record fields, nullable
 * records as nullable Kotlin types, `Long` for `i64`). All **mapping** —
 * bridge records ⇄ domain classes, clamps, error wrapping — lives here, in
 * pure Kotlin, so it is fully unit-tested today (see
 * `UniFfiJoJoCoreClientTest`) and T5 only has to drop in one class:
 *
 * ```kotlin
 * class UniffiBridgeImpl(private val core: uniffi.jojo_uniffi.JoJoCore) : UniffiBridge {
 *     override fun listClips() = core.listClips().map { it.toDomain() } // ... etc.
 * }
 * ```
 *
 * Until then [UniffiBridgeNotWired] is the placeholder bridge: it compiles,
 * it is instantiable, and it fails loudly with a clear message if the UI is
 * ever wired to it before T5. The app therefore ships with
 * [InMemoryJoJoCoreClient] in previews/tests and switches by construction:
 *
 * ```kotlin
 * val client: JoJoCoreClient = when (BuildConfig.UNIFFI_READY) { ... }
 * ```
 */
class UniFfiJoJoCoreClient(private val bridge: UniffiBridge) : JoJoCoreClient {

    // ---- Bridge records: the wire shapes UniFFI will generate -------------

    /** Mirrors the Rust `ClipSummaryRecord` (snake_case, as UniFFI emits). */
    data class UniffiClipSummary(
        val id: Long,
        val title: String,
        val current_step: Int,
        val pass_count: Int,
        val pass_target: Int,
        val needs_work_count: Int,
        val progress_percent: Int,
        val last_position_ms: Long,
        val last_watched_at: String?,
        val local_media_path: String?,
        val content_hash: String?,
    )

    data class UniffiSubtitleCue(
        val id: String,
        val start_time_ms: Long,
        val end_time_ms: Long,
        val text: String,
    )

    data class UniffiSubtitleTrack(
        val id: Long,
        val clip_id: Long,
        val format: String,
        val language: String?,
        val role: String?, // "native" | "target"
        val is_generated: Boolean,
        val cues: List<UniffiSubtitleCue>,
    )

    data class UniffiLineProgress(val cue_index: Int, val drill_count: Int, val needs_work: Boolean)

    data class UniffiAbLoop(
        val id: Long,
        val clip_id: Long,
        val start_time_ms: Long,
        val end_time_ms: Long,
        val label: String?,
    )

    data class UniffiPlaybackPosition(val position_ms: Long, val playback_rate: Float)

    data class UniffiLlmConfig(
        val base_url: String,
        val model: String,
        val api_key: String?,
        val native_language: String,
        val target_language: String,
    )

    data class UniffiUsageContext(val example: String, val explanation: String)
    data class UniffiGrammarNote(val point: String, val explanation: String)
    data class UniffiVocabularyItem(val word: String, val definition: String, val pronunciation: String)

    data class UniffiLlmResponse(
        val translation: String,
        val usage_context: List<UniffiUsageContext>,
        val grammar_notes: List<UniffiGrammarNote>,
        val vocabulary: List<UniffiVocabularyItem>,
    )

    data class UniffiSyncOutcome(val peers_found: Int, val clips_merged: Int, val clips_mirrored: Int)

    // ---- The seam T5 implements against the generated bindings ------------

    interface UniffiBridge {
        fun listClips(): List<UniffiClipSummary>
        fun getSubtitles(clipId: Long, role: String): UniffiSubtitleTrack?
        fun getLineProgress(clipId: Long): List<UniffiLineProgress>
        fun setClipStep(clipId: Long, step: Int)
        fun incrementPass(clipId: Long): Int
        fun setPassCount(clipId: Long, passCount: Int)
        fun setPassTarget(clipId: Long, passTarget: Int)
        fun incrementDrill(clipId: Long, cueIndex: Int): Int
        fun setNeedsWork(clipId: Long, cueIndex: Int, needsWork: Boolean)
        fun getAbLoops(clipId: Long): List<UniffiAbLoop>
        fun saveAbLoop(clipId: Long, startTimeMs: Long, endTimeMs: Long, label: String?): Long
        fun deleteAbLoop(loopId: Long)
        fun saveProgress(clipId: Long, positionMs: Long, playbackRate: Float)
        fun getProgress(clipId: Long): UniffiPlaybackPosition?
        fun analyzeSentence(sentence: String, context: List<String>, config: UniffiLlmConfig): UniffiLlmResponse
        fun translateCueToNative(cueText: String, context: List<String>, config: UniffiLlmConfig): String
        fun getSetting(key: String): String?
        fun setSetting(key: String, value: String)
        fun syncNow(): UniffiSyncOutcome
    }

    /**
     * Placeholder bridge until T5 copies the generated Kotlin + `.so` in.
     * Fails loudly rather than silently pretending the core is there.
     */
    object UniffiBridgeNotWired : UniffiBridge {
        private fun notWired(): Nothing =
            throw JoJoCoreException(
                "UniFFI bindings are not wired yet (T5). Build the Rust core " +
                    "(T1), copy the generated `uniffi/jojo_uniffi` Kotlin + " +
                    "libjojo_uniffi.so into this project, and implement " +
                    "UniffiBridgeImpl over uniffi.jojo_uniffi.JoJoCore.",
            )

        override fun listClips(): List<UniffiClipSummary> = notWired()
        override fun getSubtitles(clipId: Long, role: String): UniffiSubtitleTrack? = notWired()
        override fun getLineProgress(clipId: Long): List<UniffiLineProgress> = notWired()
        override fun setClipStep(clipId: Long, step: Int) = notWired()
        override fun incrementPass(clipId: Long): Int = notWired()
        override fun setPassCount(clipId: Long, passCount: Int) = notWired()
        override fun setPassTarget(clipId: Long, passTarget: Int) = notWired()
        override fun incrementDrill(clipId: Long, cueIndex: Int): Int = notWired()
        override fun setNeedsWork(clipId: Long, cueIndex: Int, needsWork: Boolean) = notWired()
        override fun getAbLoops(clipId: Long): List<UniffiAbLoop> = notWired()
        override fun saveAbLoop(clipId: Long, startTimeMs: Long, endTimeMs: Long, label: String?): Long = notWired()
        override fun deleteAbLoop(loopId: Long) = notWired()
        override fun saveProgress(clipId: Long, positionMs: Long, playbackRate: Float) = notWired()
        override fun getProgress(clipId: Long): UniffiPlaybackPosition? = notWired()
        override fun analyzeSentence(
            sentence: String,
            context: List<String>,
            config: UniffiLlmConfig,
        ): UniffiLlmResponse = notWired()

        override fun translateCueToNative(cueText: String, context: List<String>, config: UniffiLlmConfig): String =
            notWired()

        override fun getSetting(key: String): String? = notWired()
        override fun setSetting(key: String, value: String) = notWired()
        override fun syncNow(): UniffiSyncOutcome = notWired()
    }

    // ---- Mapping helpers (pure, tested) -----------------------------------

    internal fun UniffiClipSummary.toDomain(): ClipSummary = ClipSummary(
        id = id,
        title = title,
        currentStep = StudyStep.fromInt(current_step),
        passCount = pass_count,
        passTarget = pass_target,
        needsWorkCount = needs_work_count,
        progressPercent = progress_percent,
        lastPositionMs = last_position_ms,
        lastWatchedAt = last_watched_at,
        localMediaPath = local_media_path,
        contentHash = content_hash,
    )

    internal fun UniffiSubtitleTrack.toDomain(): SubtitleTrack = SubtitleTrack(
        id = id,
        clipId = clip_id,
        format = format,
        language = language,
        role = when (role) {
            "native" -> SubtitleRole.NATIVE
            "target" -> SubtitleRole.TARGET
            else -> null
        },
        isGenerated = is_generated,
        cues = cues.map { SubtitleCue(it.id, it.start_time_ms, it.end_time_ms, it.text) },
    )

    internal fun UniffiLineProgress.toDomain(): LineProgress =
        LineProgress(cue_index, drill_count, needs_work)

    internal fun UniffiAbLoop.toDomain(): AbLoop = AbLoop(id, clip_id, start_time_ms, end_time_ms, label)

    internal fun UniffiLlmResponse.toDomain(): LlmResponse = LlmResponse(
        translation = translation,
        usageContext = usage_context.map { LlmUsageContext(it.example, it.explanation) },
        grammarNotes = grammar_notes.map { LlmGrammarNote(it.point, it.explanation) },
        vocabulary = vocabulary.map { LlmVocabularyItem(it.word, it.definition, it.pronunciation) },
    )

    internal fun LlmConfig.toBridge(): UniffiLlmConfig = UniffiLlmConfig(
        base_url = baseUrl,
        model = model,
        api_key = apiKey,
        native_language = nativeLanguage,
        target_language = targetLanguage,
    )

    // ---- JoJoCoreClient (mapping only, no logic) ---------------------------

    override suspend fun listClips(): List<ClipSummary> = bridge.listClips().map { it.toDomain() }

    override suspend fun getSubtitles(clipId: Long, role: SubtitleRole): SubtitleTrack? =
        bridge.getSubtitles(clipId, role.name.lowercase())?.toDomain()

    override suspend fun segmentText(text: String): List<WordToken> =
        EnglishWordSegmenter.segment(text)

    override suspend fun getLineProgress(clipId: Long): List<LineProgress> =
        bridge.getLineProgress(clipId).map { it.toDomain() }

    override suspend fun setClipStep(clipId: Long, step: StudyStep) =
        bridge.setClipStep(clipId, step.value)

    override suspend fun incrementPass(clipId: Long): Int = bridge.incrementPass(clipId)

    override suspend fun setPassCount(clipId: Long, passCount: Int) =
        bridge.setPassCount(clipId, passCount.coerceAtLeast(0))

    override suspend fun setPassTarget(clipId: Long, passTarget: Int) =
        bridge.setPassTarget(clipId, passTarget.coerceAtLeast(1))

    override suspend fun incrementDrill(clipId: Long, cueIndex: Int): Int =
        bridge.incrementDrill(clipId, cueIndex)

    override suspend fun setNeedsWork(clipId: Long, cueIndex: Int, needsWork: Boolean) =
        bridge.setNeedsWork(clipId, cueIndex, needsWork)

    override suspend fun getAbLoops(clipId: Long): List<AbLoop> =
        bridge.getAbLoops(clipId).map { it.toDomain() }

    override suspend fun saveAbLoop(clipId: Long, startTimeMs: Long, endTimeMs: Long, label: String?): Long =
        bridge.saveAbLoop(clipId, startTimeMs, endTimeMs, label)

    override suspend fun deleteAbLoop(loopId: Long) = bridge.deleteAbLoop(loopId)

    override suspend fun saveProgress(clipId: Long, positionMs: Long, playbackRate: Float) =
        bridge.saveProgress(clipId, positionMs, playbackRate)

    override suspend fun getProgress(clipId: Long): PlaybackPosition? =
        bridge.getProgress(clipId)?.let { PlaybackPosition(it.position_ms, it.playback_rate) }

    override suspend fun analyzeSentence(sentence: String, context: List<String>, config: LlmConfig): LlmResponse =
        bridge.analyzeSentence(sentence, context, config.toBridge()).toDomain()

    override suspend fun translateCueToNative(cueText: String, context: List<String>, config: LlmConfig): String =
        bridge.translateCueToNative(cueText, context, config.toBridge())

    override suspend fun getSetting(key: String): String? = bridge.getSetting(key)

    override suspend fun setSetting(key: String, value: String) = bridge.setSetting(key, value)

    override suspend fun syncNow(): SyncRoundOutcome =
        bridge.syncNow().let { SyncRoundOutcome(it.peers_found, it.clips_merged, it.clips_mirrored) }
}
