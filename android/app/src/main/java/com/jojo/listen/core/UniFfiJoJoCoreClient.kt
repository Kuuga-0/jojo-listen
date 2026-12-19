@file:Suppress("ktlint:standard:filename") // typealiases + adapter in one file on purpose

package com.jojo.listen.core

import kotlin.math.roundToLong
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

// The UniFFI wire types: the real records the bindgen emits into
// dev.jojo.listen.core, aliased so the seam reads clearly against the
// domain types in this package (both are named ClipSummary, LineProgress, …).
typealias UniffiClipSummary = dev.jojo.listen.core.ClipSummary
typealias UniffiSubtitleCue = dev.jojo.listen.core.SubtitleCue
typealias UniffiSubtitleTrack = dev.jojo.listen.core.SubtitleTrack
typealias UniffiSubtitleRole = dev.jojo.listen.core.SubtitleRole
typealias UniffiWordToken = dev.jojo.listen.core.WordToken
typealias UniffiLineProgress = dev.jojo.listen.core.LineProgress
typealias UniffiAbLoop = dev.jojo.listen.core.AbLoop
typealias UniffiWatchProgress = dev.jojo.listen.core.WatchProgress
typealias UniffiLlmResponse = dev.jojo.listen.core.LlmResponse
typealias UniffiSyncRoundOutcome = dev.jojo.listen.core.SyncRoundOutcome
typealias UniffiCoreException = dev.jojo.listen.core.CoreException

/**
 * The real [JoJoCoreClient] for the Companion: an adapter over the Rust core
 * (`jojo-uniffi`), whose Kotlin bindings `scripts/build-android-libs.sh`
 * generates into `dev/jojo.listen.core` (package `dev.jojo.listen.core`).
 *
 * The seam is [UniffiBridge] — a narrow interface whose method shapes mirror
 * the generated UniFFI API exactly (camelCase methods, generated record
 * types via the `Uniffi*` typealiases, seconds as `Double`, `i64` as `Long`,
 * `u64` timeouts as `ULong`). [RealUniffiBridge] is therefore a dumb,
 * per-method delegation to `dev.jojo.listen.core.JoJoCore`, while ALL
 * mapping — wire records ⇄ domain classes, seconds ⇄ milliseconds, clamps,
 * API-key-per-call, and error translation — lives here, in pure Kotlin, so
 * it is fully unit-tested (see `UniFfiJoJoCoreClientTest`) against the real
 * generated record shapes.
 *
 * Every method hops to [Dispatchers.IO]: the bridge crosses an FFI/SQLite/
 * network seam, and the main thread must never block. The API key for LLM
 * calls travels per request (from [com.jojo.listen.security.SecretStore] /
 * the Android Keystore) and is never stored in the core or SQLite.
 */
class UniFfiJoJoCoreClient(private val bridge: UniffiBridge) : JoJoCoreClient {

    /**
     * The UniFFI wire contract. Method-for-method the slice of the generated
     * `dev.jojo.listen.core.JoJoCore` API (+ the `segmentWords` free
     * function) that [JoJoCoreClient] consumes. Throws
     * [UniffiCoreException] on core failure; the adapter translates it.
     */
    interface UniffiBridge {
        fun listClips(): List<UniffiClipSummary>
        fun getSubtitleTracks(videoId: Long): List<UniffiSubtitleTrack>
        fun segmentWords(text: String): List<UniffiWordToken>
        fun getLineProgress(videoId: Long): List<UniffiLineProgress>
        fun setClipStep(videoId: Long, step: Int)
        fun incrementPass(videoId: Long): Int
        fun setPassCount(videoId: Long, passCount: Int)
        fun setPassTarget(videoId: Long, passTarget: Int)
        fun incrementDrill(videoId: Long, cueIndex: Int): Int
        fun setNeedsWork(videoId: Long, cueIndex: Int, needsWork: Boolean)
        fun getAbLoops(videoId: Long): List<UniffiAbLoop>
        fun insertAbLoop(videoId: Long, startTimeSecs: Double, endTimeSecs: Double, label: String?): Long
        fun deleteAbLoop(loopId: Long)
        fun saveProgress(videoId: Long, positionSecs: Double, playbackRate: Double, lastPositionMs: Long)
        fun getProgress(videoId: Long): UniffiWatchProgress?
        fun analyzeSentence(sentence: String, context: List<String>, apiKey: String): UniffiLlmResponse
        fun analyzeWord(word: String, context: List<String>, apiKey: String): UniffiLlmResponse
        fun translateNativeLines(lines: List<String>, apiKey: String): List<String>
        fun getSetting(key: String): String?
        fun setSetting(key: String, value: String)
        fun syncNow(timeoutSecs: ULong): UniffiSyncRoundOutcome
        fun startSyncListener()
        fun stopSyncListener()
    }

    // ---- Mapping helpers (pure, tested) -----------------------------------

    /** Generated record → the domain Clip the Library ledger renders. */
    internal fun UniffiClipSummary.toDomain(): ClipSummary = ClipSummary(
        id = id,
        title = fileName,
        currentStep = StudyStep.fromInt(currentStep),
        passCount = passCount,
        passTarget = passTarget,
        needsWorkCount = needsWorkCount.toInt(),
        progressPercent = progressPercent(lastPositionSeconds, duration),
        lastPositionMs = lastPositionSeconds?.secsToMs() ?: 0L,
        lastWatchedAt = lastWatchedAt,
        localMediaPath = filePath,
        contentHash = contentHash,
    )

    /** Whole-clip watch progress, 0..100, from the core's raw seconds. */
    private fun progressPercent(positionSecs: Double?, durationSecs: Double?): Int {
        if (positionSecs == null || durationSecs == null || durationSecs <= 0.0) return 0
        return (positionSecs / durationSecs * 100).toInt().coerceIn(0, 100)
    }

    internal fun UniffiSubtitleTrack.toDomain(): SubtitleTrack = SubtitleTrack(
        id = id,
        clipId = videoId,
        format = format,
        language = language,
        role = role?.toDomain(),
        isGenerated = isGenerated,
        cues = cues.map { it.toDomain() },
    )

    /** The core speaks seconds; the domain speaks milliseconds. */
    internal fun UniffiSubtitleCue.toDomain(): SubtitleCue = SubtitleCue(
        id = id,
        startTimeMs = startTime.secsToMs(),
        endTimeMs = endTime.secsToMs(),
        text = text,
    )

    internal fun UniffiWordToken.toDomain(): WordToken = WordToken(
        word = word,
        isPunctuation = isPunctuation,
        startIndex = startIndex.toInt(),
        endIndex = endIndex.toInt(),
    )

    internal fun UniffiLineProgress.toDomain(): LineProgress =
        LineProgress(cueIndex, drillCount, needsWork)

    internal fun UniffiAbLoop.toDomain(): AbLoop = AbLoop(
        id = id,
        clipId = videoId,
        startTimeMs = startTime.secsToMs(),
        endTimeMs = endTime.secsToMs(),
        label = label,
    )

    internal fun UniffiWatchProgress.toDomain(): PlaybackPosition =
        PlaybackPosition(positionSecsToMs(), playbackRate.toFloat())

    internal fun UniffiLlmResponse.toDomain(): LlmResponse = LlmResponse(
        translation = translation,
        usageContext = usageContext.map { LlmUsageContext(it.example, it.explanation) },
        grammarNotes = grammarNotes.map { LlmGrammarNote(it.point, it.explanation) },
        vocabulary = vocabulary.map { LlmVocabularyItem(it.word, it.definition, it.pronunciation) },
    )

    internal fun UniffiSyncRoundOutcome.toDomain(): SyncRoundOutcome = SyncRoundOutcome(
        peersFound = peersFound.toInt(),
        clipsMerged = clipsMerged.toInt(),
        // "Mirrored" in the Library toast is what came IN from the peer.
        clipsMirrored = clipsMirroredIn.toInt(),
    )

    internal fun SubtitleRole.toUniffi(): UniffiSubtitleRole = when (this) {
        SubtitleRole.NATIVE -> UniffiSubtitleRole.NATIVE
        SubtitleRole.TARGET -> UniffiSubtitleRole.TARGET
    }

    internal fun UniffiSubtitleRole.toDomain(): SubtitleRole = when (this) {
        UniffiSubtitleRole.NATIVE -> SubtitleRole.NATIVE
        UniffiSubtitleRole.TARGET -> SubtitleRole.TARGET
    }

    /** The core's fieldless error variants, given readable local messages. */
    internal fun UniffiCoreException.toDomain(): JoJoCoreException = JoJoCoreException(
        when (this) {
            is dev.jojo.listen.core.CoreException.Database -> "database error"
            is dev.jojo.listen.core.CoreException.Io -> "storage error"
            is dev.jojo.listen.core.CoreException.Llm -> "llm error — the request failed"
            is dev.jojo.listen.core.CoreException.Sync -> "sync error — LAN sync failed"
            is dev.jojo.listen.core.CoreException.InvalidInput -> "invalid input — is the API key set?"
            is dev.jojo.listen.core.CoreException.NotFound -> "not found"
        },
    )

    /** The Keystore-held key, per call — never persisted, never cached here. */
    internal fun LlmConfig.requireApiKey(): String =
        apiKey?.takeIf { it.isNotBlank() }
            ?: throw JoJoCoreException("API key is not set — add it in Settings.")

    private fun Double.secsToMs(): Long = (this * MILLIS_PER_SECOND).roundToLong()

    private fun Long.msToSecs(): Double = this / MILLIS_PER_SECOND

    private fun UniffiWatchProgress.positionSecsToMs(): Long =
        (positionSeconds * MILLIS_PER_SECOND).roundToLong()

    // ---- JoJoCoreClient (mapping only, never on the main thread) ----------

    override suspend fun listClips(): List<ClipSummary> =
        onIo { bridge.listClips().map { it.toDomain() } }

    override suspend fun getSubtitles(clipId: Long, role: SubtitleRole): SubtitleTrack? = onIo {
        // The core keeps one track per (clip, role); when both an attached
        // file and an LLM-generated track exist (ADR-0002), the file wins.
        val wanted = role.toUniffi()
        bridge.getSubtitleTracks(clipId)
            .filter { it.role == wanted }
            .let { roleTracks -> roleTracks.firstOrNull { !it.isGenerated } ?: roleTracks.firstOrNull() }
            ?.toDomain()
    }

    override suspend fun segmentText(text: String): List<WordToken> =
        onIo { bridge.segmentWords(text).map { it.toDomain() } }

    override suspend fun getLineProgress(clipId: Long): List<LineProgress> =
        onIo { bridge.getLineProgress(clipId).map { it.toDomain() } }

    override suspend fun setClipStep(clipId: Long, step: StudyStep) =
        onIo { bridge.setClipStep(clipId, step.value) }

    override suspend fun incrementPass(clipId: Long): Int = onIo { bridge.incrementPass(clipId) }

    override suspend fun setPassCount(clipId: Long, passCount: Int) =
        onIo { bridge.setPassCount(clipId, passCount.coerceAtLeast(0)) }

    override suspend fun setPassTarget(clipId: Long, passTarget: Int) =
        onIo { bridge.setPassTarget(clipId, passTarget.coerceAtLeast(1)) }

    override suspend fun incrementDrill(clipId: Long, cueIndex: Int): Int =
        onIo { bridge.incrementDrill(clipId, cueIndex) }

    override suspend fun setNeedsWork(clipId: Long, cueIndex: Int, needsWork: Boolean) =
        onIo { bridge.setNeedsWork(clipId, cueIndex, needsWork) }

    override suspend fun getAbLoops(clipId: Long): List<AbLoop> =
        onIo { bridge.getAbLoops(clipId).map { it.toDomain() } }

    override suspend fun saveAbLoop(clipId: Long, startTimeMs: Long, endTimeMs: Long, label: String?): Long =
        onIo { bridge.insertAbLoop(clipId, startTimeMs.msToSecs(), endTimeMs.msToSecs(), label) }

    override suspend fun deleteAbLoop(loopId: Long) = onIo { bridge.deleteAbLoop(loopId) }

    override suspend fun saveProgress(clipId: Long, positionMs: Long, playbackRate: Float) = onIo {
        // The core also keeps an ms epoch stamp (drives last_watched_at).
        bridge.saveProgress(
            videoId = clipId,
            positionSecs = positionMs.msToSecs(),
            playbackRate = playbackRate.toDouble(),
            lastPositionMs = System.currentTimeMillis(),
        )
    }

    override suspend fun getProgress(clipId: Long): PlaybackPosition? =
        onIo { bridge.getProgress(clipId)?.toDomain() }

    override suspend fun analyzeSentence(sentence: String, context: List<String>, config: LlmConfig): LlmResponse =
        onIo { bridge.analyzeSentence(sentence, context, config.requireApiKey()).toDomain() }

    override suspend fun analyzeWord(word: String, context: List<String>, config: LlmConfig): LlmResponse =
        onIo { bridge.analyzeWord(word, context, config.requireApiKey()).toDomain() }

    override suspend fun translateCueToNative(cueText: String, context: List<String>, config: LlmConfig): String =
        onIo {
            // The core exposes the batch form (ADR-0002); one cue in, one out.
            bridge.translateNativeLines(listOf(cueText), config.requireApiKey())
                .firstOrNull()
                ?: throw JoJoCoreException("no native translation returned for the cue")
        }

    override suspend fun getSetting(key: String): String? = onIo { bridge.getSetting(key) }

    override suspend fun setSetting(key: String, value: String) = onIo { bridge.setSetting(key, value) }

    override suspend fun syncNow(): SyncRoundOutcome =
        onIo { bridge.syncNow(SYNC_BROWSE_TIMEOUT_SECS).toDomain() }

    override suspend fun startSyncListener() = onIo { bridge.startSyncListener() }

    override suspend fun stopSyncListener() = onIo { bridge.stopSyncListener() }

    /** Blocking bridge work stays off the main thread; core errors localize. */
    private suspend fun <T> onIo(block: () -> T): T = withContext(Dispatchers.IO) {
        try {
            block()
        } catch (error: UniffiCoreException) {
            throw error.toDomain()
        }
    }

    companion object {
        private const val MILLIS_PER_SECOND = 1000.0

        /** How long one sync round browses mDNS for peers before giving up. */
        val SYNC_BROWSE_TIMEOUT_SECS = 5UL
    }
}
