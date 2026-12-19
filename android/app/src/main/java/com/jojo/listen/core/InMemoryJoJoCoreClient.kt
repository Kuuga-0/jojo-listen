package com.jojo.listen.core

/**
 * A complete, working in-memory [JoJoCoreClient] — the stand-in for the Rust
 * core until the UniFFI bindings land (T5). It backs every pure-JVM unit
 * test and every Compose preview, so the whole Companion UI is exercisable
 * with zero Android framework.
 *
 * Seeds a small demo library ("Café Encounter", "Subway Small Talk",
 * "Morning News Brief") with Target (English) and Native (Chinese) tracks,
 * per-line Drill / Needs-work state, and canned — but deterministic — LLM
 * responses. Seeded values are deliberately documented constants so tests
 * can assert against them (see the companion object).
 */
class InMemoryJoJoCoreClient(seedDemoData: Boolean = true) : JoJoCoreClient {

    // -- Mutable state ------------------------------------------------------

    private val clips = LinkedHashMap<Long, ClipSummary>()
    private val targetTracks = HashMap<Long, SubtitleTrack>()
    private val nativeTracks = HashMap<Long, SubtitleTrack>()
    private val lineProgress = HashMap<Long, MutableMap<Int, LineProgress>>()
    private val abLoops = HashMap<Long, MutableList<AbLoop>>()
    private val progress = HashMap<Long, PlaybackPosition>()
    private val settings = HashMap<String, String>()
    private var nextClipId = 1L
    private var nextTrackId = 1L
    private var nextLoopId = 1L

    /**
     * Test seam: what `syncNow` reports (or throws). Default is a quiet,
     * successful round against one desktop peer.
     */
    var syncOutcome: suspend () -> SyncRoundOutcome = {
        SyncRoundOutcome(peersFound = 1, clipsMerged = 2, clipsMirrored = 0)
    }

    /** Test seam: how long `syncNow` appears to take. */
    var syncDelayMs: Long = 0L

    init {
        if (seedDemoData) seedDemoLibrary()
    }

    private fun seedDemoLibrary() {
        seedClip(
            title = CAFE_TITLE,
            step = StudyStep.STEP2,
            passCount = 0,
            needsWorkCount = 2,
            progressPercent = 42,
            lastPositionMs = 63_000,
            cues = cafeCues(),
            lines = mapOf(
                2 to LineProgress(2, drillCount = 3, needsWork = true),
                4 to LineProgress(4, drillCount = 0, needsWork = true),
            ),
        )
        seedClip(
            title = SUBWAY_TITLE,
            step = StudyStep.STEP5,
            passCount = 34,
            needsWorkCount = 1,
            progressPercent = 81,
            lastPositionMs = 0,
            cues = subwayCues(),
            lines = mapOf(3 to LineProgress(3, drillCount = 1, needsWork = true)),
        )
        seedClip(
            title = NEWS_TITLE,
            step = StudyStep.STEP4,
            passCount = 0,
            needsWorkCount = 0,
            progressPercent = 12,
            lastPositionMs = 18_500,
            cues = newsCues(),
            lines = mapOf(
                0 to LineProgress(0, drillCount = 5, needsWork = false),
                1 to LineProgress(1, drillCount = 2, needsWork = false),
            ),
        )
        settings[SettingsKeys.LLM_API_URL] = "https://api.openai.com/v1"
        settings[SettingsKeys.LLM_MODEL] = "gpt-4o-mini"
        settings[SettingsKeys.NATIVE_LANGUAGE] = "Chinese"
        settings[SettingsKeys.TARGET_LANGUAGE] = "English"
    }

    /** One seeded cue: symmetric Target (English) + Native (Chinese) text. */
    data class CueSeed(
        val startMs: Long,
        val endMs: Long,
        val target: String,
        val native: String,
    )

    /** Add a clip with symmetric Target/Native tracks (test/preview helper). */
    fun seedClip(
        title: String,
        step: StudyStep,
        passCount: Int,
        needsWorkCount: Int,
        progressPercent: Int,
        lastPositionMs: Long,
        cues: List<CueSeed>,
        lines: Map<Int, LineProgress> = emptyMap(),
    ): Long {
        val clipId = nextClipId++
        val targetCues = cues.mapIndexed { i, c -> cue(i, c.startMs, c.endMs, c.target) }
        val nativeCues = cues.mapIndexed { i, c -> cue(i, c.startMs, c.endMs, c.native) }
        targetTracks[clipId] = SubtitleTrack(
            id = nextTrackId++, clipId = clipId, format = "srt",
            language = "en", role = SubtitleRole.TARGET, isGenerated = false, cues = targetCues,
        )
        nativeTracks[clipId] = SubtitleTrack(
            id = nextTrackId++, clipId = clipId, format = "srt",
            language = "zh", role = SubtitleRole.NATIVE, isGenerated = false, cues = nativeCues,
        )
        lineProgress[clipId] = lines.toMutableMap()
        clips[clipId] = ClipSummary(
            id = clipId,
            title = title,
            currentStep = step,
            passCount = passCount,
            passTarget = 100,
            needsWorkCount = needsWorkCount,
            progressPercent = progressPercent,
            lastPositionMs = lastPositionMs,
            lastWatchedAt = null,
            localMediaPath = "/data/jojo/mirror/clip-$clipId.mp4",
            contentHash = "demo-hash-$clipId",
        )
        return clipId
    }

    private fun cue(index: Int, startMs: Long, endMs: Long, text: String) =
        SubtitleCue(id = "cue-$index", startTimeMs = startMs, endTimeMs = endMs, text = text)

    // -- JoJoCoreClient -----------------------------------------------------

    override suspend fun listClips(): List<ClipSummary> = clips.values.toList()

    override suspend fun getSubtitles(clipId: Long, role: SubtitleRole): SubtitleTrack? =
        when (role) {
            SubtitleRole.TARGET -> targetTracks[clipId]
            SubtitleRole.NATIVE -> nativeTracks[clipId]
        }

    override suspend fun segmentText(text: String): List<WordToken> =
        EnglishWordSegmenter.segment(text)

    override suspend fun getLineProgress(clipId: Long): List<LineProgress> =
        lineProgress[clipId]?.values?.toList() ?: emptyList()

    override suspend fun setClipStep(clipId: Long, step: StudyStep) {
        mutate(clipId) { it.copy(currentStep = step) }
    }

    override suspend fun incrementPass(clipId: Long): Int {
        var next = 0
        mutate(clipId) { next = it.passCount + 1; it.copy(passCount = next) }
        return next
    }

    override suspend fun setPassCount(clipId: Long, passCount: Int) {
        mutate(clipId) { it.copy(passCount = passCount.coerceAtLeast(0)) }
    }

    override suspend fun setPassTarget(clipId: Long, passTarget: Int) {
        mutate(clipId) { it.copy(passTarget = passTarget.coerceAtLeast(1)) }
    }

    override suspend fun incrementDrill(clipId: Long, cueIndex: Int): Int {
        val lines = lineProgress.getOrPut(clipId) { mutableMapOf() }
        val current = lines.getOrPut(cueIndex) { LineProgress(cueIndex, 0, false) }
        val next = current.copy(drillCount = current.drillCount + 1)
        lines[cueIndex] = next
        return next.drillCount
    }

    override suspend fun setNeedsWork(clipId: Long, cueIndex: Int, needsWork: Boolean) {
        val lines = lineProgress.getOrPut(clipId) { mutableMapOf() }
        val current = lines.getOrPut(cueIndex) { LineProgress(cueIndex, 0, false) }
        lines[cueIndex] = current.copy(needsWork = needsWork)
        // Keep the summary's count in step with the marks.
        mutate(clipId) { clip ->
            clip.copy(needsWorkCount = lines.values.count { it.needsWork })
        }
    }

    override suspend fun getAbLoops(clipId: Long): List<AbLoop> =
        abLoops[clipId]?.toList() ?: emptyList()

    override suspend fun saveAbLoop(clipId: Long, startTimeMs: Long, endTimeMs: Long, label: String?): Long {
        val id = nextLoopId++
        abLoops.getOrPut(clipId) { mutableListOf() } += AbLoop(id, clipId, startTimeMs, endTimeMs, label)
        return id
    }

    override suspend fun deleteAbLoop(loopId: Long) {
        abLoops.values.forEach { it.removeAll { loop -> loop.id == loopId } }
    }

    override suspend fun saveProgress(clipId: Long, positionMs: Long, playbackRate: Float) {
        progress[clipId] = PlaybackPosition(positionMs, playbackRate)
        mutate(clipId) { clip ->
            val duration = (targetTracks[clipId]?.cues?.lastOrNull()?.endTimeMs ?: 1L).coerceAtLeast(1L)
            clip.copy(
                lastPositionMs = positionMs,
                progressPercent = ((positionMs * 100) / duration).toInt().coerceIn(0, 100),
            )
        }
    }

    override suspend fun getProgress(clipId: Long): PlaybackPosition? = progress[clipId]

    override suspend fun analyzeSentence(
        sentence: String,
        context: List<String>,
        config: LlmConfig,
    ): LlmResponse {
        if (config.apiKey.isNullOrBlank()) {
            throw JoJoCoreException("API key is not set — add it in Settings.")
        }
        val firstWord = EnglishWordSegmenter.segment(sentence)
            .firstOrNull { !it.isPunctuation }?.word ?: sentence
        return LlmResponse(
            translation = "(demo) $sentence — 翻译示例。",
            usageContext = listOf(
                LlmUsageContext(
                    example = "(demo) $firstWord, as heard on the commute.",
                    explanation = "(demo) A typical usage of “$firstWord” in daily speech.",
                ),
            ),
            grammarNotes = listOf(
                LlmGrammarNote(
                    point = "(demo) sentence structure",
                    explanation = "(demo) “$sentence” follows the Subject–Verb–Object pattern.",
                ),
            ),
            vocabulary = listOf(
                LlmVocabularyItem(
                    word = firstWord,
                    definition = "(demo) the keyword of this line",
                    pronunciation = "/$firstWord/",
                ),
            ),
        )
    }

    override suspend fun analyzeWord(word: String, context: List<String>, config: LlmConfig): LlmResponse {
        if (config.apiKey.isNullOrBlank()) {
            throw JoJoCoreException("API key is not set — add it in Settings.")
        }
        return LlmResponse(
            translation = "(demo) $word — 释义示例。",
            usageContext = listOf(
                LlmUsageContext(
                    example = "(demo) $word, as heard in the clip.",
                    explanation = "(demo) how \"$word\" sounds in daily use.",
                ),
            ),
            grammarNotes = listOf(
                LlmGrammarNote(
                    point = "(demo) word usage",
                    explanation = "(demo) \"$word\" fits the line's grammar.",
                ),
            ),
            vocabulary = listOf(
                LlmVocabularyItem(word, "(demo) the clicked word", "/$word/"),
            ),
        )
    }

    override suspend fun translateCueToNative(
        cueText: String,
        context: List<String>,
        config: LlmConfig,
    ): String {
        if (config.apiKey.isNullOrBlank()) {
            throw JoJoCoreException("API key is not set — add it in Settings.")
        }
        return "(demo) $cueText 的中文翻译"
    }

    override suspend fun getSetting(key: String): String? = settings[key]

    override suspend fun setSetting(key: String, value: String) {
        settings[key] = value
    }

    override suspend fun syncNow(): SyncRoundOutcome {
        if (syncDelayMs > 0) kotlinx.coroutines.delay(syncDelayMs)
        return syncOutcome()
    }

    // The demo fake has no LAN — the listener lifecycle is a quiet no-op.
    override suspend fun startSyncListener() = Unit

    override suspend fun stopSyncListener() = Unit

    private inline fun mutate(clipId: Long, block: (ClipSummary) -> ClipSummary) {
        clips[clipId]?.let { clips[clipId] = block(it) }
    }

    // -- Seeded data --------------------------------------------------------

    /** id of the seeded "Café Encounter" clip (Step 2). */
    val cafeClipId: Long = FIRST_CLIP_ID

    /** id of the seeded "Subway Small Talk" clip (Step 5, 10 × 10s cues). */
    val subwayClipId: Long = FIRST_CLIP_ID + 1

    /** id of the seeded "Morning News Brief" clip (Step 4). */
    val newsClipId: Long = FIRST_CLIP_ID + 2

    private fun cafeCues(): List<CueSeed> = listOf(
        CueSeed(0L, 6_000L, "Morning. The usual?", "早上好。还是老样子？"),
        CueSeed(6_500L, 12_000L, "Yes, but make it strong today.", "是的，不过今天要浓一点。"),
        CueSeed(12_500L, 18_000L, "You look like you didn't sleep much.", "你看起来没怎么睡。"),
        CueSeed(18_500L, 24_000L, "I stayed up watching that show again.", "我又熬夜看那部剧了。"),
        CueSeed(24_500L, 30_000L, "The one with the café owner?", "咖啡馆老板那部？"),
        CueSeed(30_500L, 36_000L, "Don't judge me. It helps me listen better.", "别笑话我。它帮我练听力。"),
        CueSeed(36_500L, 42_000L, "Whatever works, I guess.", "管用就行，随你吧。"),
        CueSeed(42_500L, 48_000L, "See you tomorrow, same time?", "明天见，还是这个时间？"),
    )

    private fun subwayCues(): List<CueSeed> = listOf(
        CueSeed(0L, 9_500L, "Is this seat taken?", "这位子有人吗？"),
        CueSeed(10_000L, 19_500L, "No, go ahead.", "没有，请坐。"),
        CueSeed(20_000L, 29_500L, "Thanks. Do you know if this train stops at City Hall?", "谢谢。这趟车在市政厅站停吗？"),
        CueSeed(30_000L, 39_500L, "It does, but you should transfer at the next stop.", "停的，不过你最好在下一站换乘。"),
        CueSeed(40_000L, 49_500L, "Which line goes there?", "哪条线到那里？"),
        CueSeed(50_000L, 59_500L, "The blue one, two stops down.", "蓝色的线，坐两站。"),
        CueSeed(60_000L, 69_500L, "Got it. Sorry, my phone died — what time is it?", "明白了。抱歉，我手机没电了，现在几点？"),
        CueSeed(70_000L, 79_500L, "Almost nine.", "快九点了。"),
        CueSeed(80_000L, 89_500L, "Perfect, I'm not late then.", "太好了，那我没迟到。"),
        CueSeed(90_000L, 99_500L, "Not yet, anyway.", "暂时还没迟到而已。"),
    )

    private fun newsCues(): List<CueSeed> = listOf(
        CueSeed(0L, 7_500L, "Good evening. Here are tonight's headlines.", "晚上好。以下是今晚要闻。"),
        CueSeed(8_000L, 15_500L, "The city council approved the new transit plan.", "市议会通过了新的交通规划。"),
        CueSeed(16_000L, 23_500L, "Construction begins early next month.", "工程将于下月初开工。"),
        CueSeed(24_000L, 31_500L, "In other news, the riverside market reopens Friday.", "另讯，河畔集市周五重新开放。"),
        CueSeed(32_000L, 39_500L, "Vendors say they can't wait.", "摊主们说都等不及了。"),
        CueSeed(40_000L, 47_500L, "That's all for now. More after the break.", "先播到这里，广告之后继续。"),
    )

    companion object {
        const val FIRST_CLIP_ID = 1L
        const val CAFE_TITLE = "Café Encounter — Ep. 3"
        const val SUBWAY_TITLE = "Subway Small Talk"
        const val NEWS_TITLE = "Morning News Brief"

        /** Cue times of the seeded Subway clip: 10 cues, 10s apart. */
        const val SUBWAY_CUE_SPACING_MS = 10_000L
        const val SUBWAY_CUE_COUNT = 10
    }
}

/** Domain-level failure from the core (mapped from the Rust error by T5). */
class JoJoCoreException(message: String) : Exception(message)
