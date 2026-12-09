package com.jojo.listen.core

import dev.jojo.listen.core.LlmGrammarNote
import dev.jojo.listen.core.LlmResponse
import dev.jojo.listen.core.LlmUsageContext
import dev.jojo.listen.core.LlmVocabularyItem
import kotlin.math.abs
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The UniFFI adapter is pure mapping — these tests pin the mapping against
 * the REAL generated record shapes (`dev.jojo.listen.core`, aliased as the
 * `Uniffi*` wire types) so [RealUniffiBridge] stays a dumb per-method
 * delegation. A scripted bridge stands in for the native core.
 */
class UniFfiJoJoCoreClientTest {

    private class ScriptedBridge : UniFfiJoJoCoreClient.UniffiBridge {
        val stepWrites = mutableListOf<Pair<Long, Int>>()
        val passCountWrites = mutableListOf<Int>()
        val passTargetWrites = mutableListOf<Int>()
        val abLoopWrites = mutableListOf<Triple<Double, Double, String?>>()
        val progressWrites = mutableListOf<Triple<Double, Double, Long>>()
        val settingsWrites = mutableListOf<Pair<String, String>>()
        val llmCalls = mutableListOf<Triple<String, List<String>, String>>()
        val nativeLines = mutableListOf<Pair<List<String>, String>>()
        val timeouts = mutableListOf<ULong>()
        var listenerStarts = 0
        var listenerStops = 0
        var nextPass = 7
        var nextDrill = 6
        var nextLoopId = 2L

        var clip = UniffiClipSummary(
            id = 11, filePath = "/mirror/cafe.mp4", fileName = "Café Encounter",
            contentHash = "hash-11", duration = 150.0, currentStep = 4,
            passCount = 7, passTarget = 100, lastPositionSeconds = 63.0,
            subtitleCount = 8, needsWorkCount = 2, createdAt = "2025-01-01T00:00:00Z",
            lastWatchedAt = null,
        )

        var tracks: List<UniffiSubtitleTrack> = emptyList()

        var wordTokens = listOf(
            UniffiWordToken("Don't", false, 0u, 5u),
            UniffiWordToken(",", true, 5u, 6u),
        )

        var llmResponse = LlmResponse(
            translation = "你好",
            usageContext = listOf(LlmUsageContext("你好，世界", "greeting")),
            grammarNotes = listOf(LlmGrammarNote("SVO", "subject first")),
            vocabulary = listOf(LlmVocabularyItem("hello", "greeting", "/həˈloʊ/")),
        )

        var nativeTranslations = listOf("你好")

        var llmFailure: dev.jojo.listen.core.CoreException? = null

        private fun track(
            id: Long, role: UniffiSubtitleRole?, generated: Boolean,
            text: String = "Hello.",
        ) = UniffiSubtitleTrack(
            id = id, videoId = 11, format = "srt", language = "en", role = role,
            isGenerated = generated,
            cues = listOf(UniffiSubtitleCue("c0", 0.5, 9.5, text, text)),
        )

        fun seedTracks() {
            tracks = listOf(
                track(1, UniffiSubtitleRole.NATIVE, generated = true, text = "你好。"),
                track(2, UniffiSubtitleRole.NATIVE, generated = false),
                track(3, UniffiSubtitleRole.TARGET, generated = false),
            )
        }

        override fun listClips(): List<UniffiClipSummary> = listOf(clip)

        override fun getSubtitleTracks(videoId: Long): List<UniffiSubtitleTrack> =
            if (videoId == 11L) tracks else emptyList()

        override fun segmentWords(text: String): List<UniffiWordToken> = wordTokens

        override fun getLineProgress(videoId: Long) = listOf(
            UniffiLineProgress(id = 1, videoId = videoId, cueIndex = 3, drillCount = 5, needsWork = true, updatedAt = "t"),
        )

        override fun setClipStep(videoId: Long, step: Int) {
            stepWrites += videoId to step
        }

        override fun incrementPass(videoId: Long): Int = nextPass

        override fun setPassCount(videoId: Long, passCount: Int) {
            passCountWrites += passCount
        }

        override fun setPassTarget(videoId: Long, passTarget: Int) {
            passTargetWrites += passTarget
        }

        override fun incrementDrill(videoId: Long, cueIndex: Int): Int = nextDrill

        override fun setNeedsWork(videoId: Long, cueIndex: Int, needsWork: Boolean) = Unit

        override fun getAbLoops(videoId: Long) = listOf(
            UniffiAbLoop(id = 1, videoId = videoId, startTime = 0.0, endTime = 9.5, label = "loop", createdAt = "t"),
        )

        override fun insertAbLoop(videoId: Long, startTimeSecs: Double, endTimeSecs: Double, label: String?): Long {
            abLoopWrites += Triple(startTimeSecs, endTimeSecs, label)
            return nextLoopId
        }

        override fun deleteAbLoop(loopId: Long) = Unit

        override fun saveProgress(videoId: Long, positionSecs: Double, playbackRate: Double, lastPositionMs: Long) {
            progressWrites += Triple(positionSecs, playbackRate, lastPositionMs)
        }

        override fun getProgress(videoId: Long) =
            UniffiWatchProgress(id = 1, videoId = videoId, positionSeconds = 12.345, playbackRate = 1.25, lastPosition = 0)

        override fun analyzeSentence(sentence: String, context: List<String>, apiKey: String): LlmResponse {
            llmFailure?.let { throw it }
            llmCalls += Triple(sentence, context, apiKey)
            return llmResponse
        }

        override fun analyzeWord(word: String, context: List<String>, apiKey: String): LlmResponse {
            llmFailure?.let { throw it }
            llmCalls += Triple(word, context, apiKey)
            return llmResponse
        }

        override fun translateNativeLines(lines: List<String>, apiKey: String): List<String> {
            nativeLines += lines to apiKey
            return nativeTranslations
        }

        override fun getSetting(key: String): String? = if (key == "llm_model") "gpt-4o-mini" else null

        override fun setSetting(key: String, value: String) {
            settingsWrites += key to value
        }

        override fun syncNow(timeoutSecs: ULong): UniffiSyncRoundOutcome {
            timeouts += timeoutSecs
            return UniffiSyncRoundOutcome(
                peersFound = 2u, clipsMerged = 3u, clipsMirroredIn = 1u, clipsMirroredOut = 0u,
                errors = emptyList(), status = "ok",
            )
        }

        override fun startSyncListener() {
            listenerStarts++
        }

        override fun stopSyncListener() {
            listenerStops++
        }
    }

    private val bridge = ScriptedBridge()
    private val client = UniFfiJoJoCoreClient(bridge)

    @Test
    fun `clip summaries map the generated record onto the domain`() = runBlocking {
        val clip = client.listClips().single()
        assertEquals(11L, clip.id)
        assertEquals("Café Encounter", clip.title) // file_name → title
        assertEquals(StudyStep.STEP4, clip.currentStep)
        assertEquals(7, clip.passCount)
        assertEquals(100, clip.passTarget)
        assertEquals(2, clip.needsWorkCount)
        assertEquals(42, clip.progressPercent) // 63s of a 150s clip
        assertEquals(63_000L, clip.lastPositionMs) // seconds → ms
        assertEquals("/mirror/cafe.mp4", clip.localMediaPath) // file_path
        assertEquals("hash-11", clip.contentHash)
        assertNull(clip.lastWatchedAt)
    }

    @Test
    fun `clip progress percent is zero without a known position or duration`() = runBlocking {
        bridge.clip = bridge.clip.copy(lastPositionSeconds = null, duration = null)
        assertEquals(0, client.listClips().single().progressPercent)
    }

    @Test
    fun `subtitle tracks pick by role, preferring attached files over generated`() = runBlocking {
        bridge.seedTracks()
        val native = client.getSubtitles(11, SubtitleRole.NATIVE)
        val target = client.getSubtitles(11, SubtitleRole.TARGET)
        assertNotNull(native)
        assertNotNull(target)
        assertEquals(SubtitleRole.NATIVE, native!!.role)
        assertEquals(false, native.isGenerated) // the file track beats the LLM-generated one
        assertEquals(SubtitleRole.TARGET, target!!.role)
        assertEquals(500L, target.cues.single().startTimeMs) // 0.5s → 500ms
        assertEquals(9_500L, target.cues.single().endTimeMs) // 9.5s → 9500ms
        assertEquals("Hello.", target.cues.single().text)
        assertNull(client.getSubtitles(99, SubtitleRole.NATIVE)) // unknown clip → null
    }

    @Test
    fun `segmentation crosses the seam with UTF-16 indices`() = runBlocking {
        val tokens = client.segmentText("Don't,")
        assertEquals(listOf("Don't", ","), tokens.map { it.word })
        assertEquals(listOf(false, true), tokens.map { it.isPunctuation })
        assertEquals(listOf(0, 5), tokens.map { it.startIndex })
        assertEquals(listOf(5, 6), tokens.map { it.endIndex })
    }

    @Test
    fun `line progress and loops map seconds and drop wire-only fields`() = runBlocking {
        val line = client.getLineProgress(11).single()
        assertEquals(3, line.cueIndex)
        assertEquals(5, line.drillCount)
        assertEquals(true, line.needsWork)

        val loop = client.getAbLoops(11).single()
        assertEquals(1L, loop.id)
        assertEquals(11L, loop.clipId)
        assertEquals(0L, loop.startTimeMs)
        assertEquals(9_500L, loop.endTimeMs)
        assertEquals("loop", loop.label)

        val savedId = client.saveAbLoop(11, 1_000, 10_500, "morning")
        assertEquals(2L, savedId)
        assertEquals(Triple(1.0, 10.5, "morning"), bridge.abLoopWrites.single()) // ms → seconds
    }

    @Test
    fun `steps cross as their integer values`() = runBlocking {
        client.setClipStep(11, StudyStep.STEP5)
        assertEquals(listOf(11L to 5), bridge.stepWrites)
    }

    @Test
    fun `pass counts clamp before crossing the seam`() = runBlocking {
        assertEquals(7, client.incrementPass(11))
        client.setPassCount(11, -3) // clamped to 0, never negative
        client.setPassTarget(11, 0) // clamped to 1
        assertEquals(listOf(0), bridge.passCountWrites)
        assertEquals(listOf(1), bridge.passTargetWrites)
        assertEquals(6, client.incrementDrill(11, 3))
    }

    @Test
    fun `progress maps in both directions with a fresh epoch stamp`() = runBlocking {
        val before = System.currentTimeMillis()
        client.saveProgress(11, 12_345, 1.25f)
        val after = System.currentTimeMillis()

        val (positionSecs, rate, stamped) = bridge.progressWrites.single()
        assertTrue(abs(positionSecs - 12.345) < 1e-9) // ms → seconds
        assertEquals(1.25, rate, 1e-9)
        assertTrue(stamped in before..after) // last_position = "when", epoch ms

        val restored = client.getProgress(11)!!
        assertEquals(12_345L, restored.positionMs)
        assertEquals(1.25f, restored.playbackRate)
    }

    @Test
    fun `llm calls carry the keystore api key per call`() = runBlocking {
        val config = LlmConfig(
            baseUrl = "https://api.example.com/v1",
            model = "gpt-4o-mini",
            apiKey = "sk-secret",
            nativeLanguage = "Chinese",
            targetLanguage = "English",
        )
        val response = client.analyzeSentence("Hello.", listOf("context"), config)
        assertEquals("你好", response.translation)
        assertEquals("greeting", response.usageContext.single().explanation)
        assertEquals("SVO", response.grammarNotes.single().point)
        assertEquals("hello", response.vocabulary.single().word)
        assertEquals(listOf(Triple("Hello.", listOf("context"), "sk-secret")), bridge.llmCalls)

        client.analyzeWord("hello", listOf("Hello."), config)
        assertEquals(listOf("hello"), bridge.llmCalls.drop(1).map { it.first })
    }

    @Test
    fun `a missing api key fails before crossing the seam`() = runBlocking {
        val keyless = LlmConfig(baseUrl = "https://api.example.com/v1", model = "gpt-4o-mini", apiKey = null)
        val error = assertThrows(JoJoCoreException::class.java) {
            runBlocking { client.analyzeSentence("Hello.", emptyList(), keyless) }
        }
        assertEquals("API key is not set — add it in Settings.", error.message)
        assertTrue(bridge.llmCalls.isEmpty()) // never reached the core
    }

    @Test
    fun `core errors surface as readable domain exceptions`() = runBlocking {
        bridge.llmFailure = dev.jojo.listen.core.CoreException.Llm()
        val error = assertThrows(JoJoCoreException::class.java) {
            runBlocking { client.analyzeSentence("Hello.", emptyList(), testConfig()) }
        }
        assertEquals("llm error — the request failed", error.message)

        bridge.llmFailure = dev.jojo.listen.core.CoreException.InvalidInput()
        val invalid = assertThrows(JoJoCoreException::class.java) {
            runBlocking { client.analyzeWord("hello", emptyList(), testConfig()) }
        }
        assertEquals("invalid input — is the API key set?", invalid.message)
    }

    @Test
    fun `cue translation rides the batch call and demands exactly one line back`() = runBlocking {
        val native = client.translateCueToNative("Hello.", listOf("context"), testConfig())
        assertEquals("你好", native)
        assertEquals(listOf(listOf("Hello.") to "sk-secret"), bridge.nativeLines)

        bridge.nativeTranslations = emptyList()
        val error = assertThrows(JoJoCoreException::class.java) {
            runBlocking { client.translateCueToNative("Hello.", emptyList(), testConfig()) }
        }
        assertEquals("no native translation returned for the cue", error.message)
    }

    @Test
    fun `settings map one to one`() = runBlocking {
        assertEquals("gpt-4o-mini", client.getSetting("llm_model"))
        assertNull(client.getSetting("missing"))
        client.setSetting("haptics_enabled", "false")
        assertEquals("haptics_enabled" to "false", bridge.settingsWrites.single())
    }

    @Test
    fun `sync outcomes map with the mDNS browse timeout`() = runBlocking {
        val outcome = client.syncNow()
        assertEquals(SyncRoundOutcome(2, 3, 1), outcome) // mirrored = mirrored-in
        assertEquals(listOf(UniFfiJoJoCoreClient.SYNC_BROWSE_TIMEOUT_SECS), bridge.timeouts)

        client.startSyncListener()
        client.stopSyncListener()
        assertEquals(1, bridge.listenerStarts)
        assertEquals(1, bridge.listenerStops)
    }

    private fun testConfig() = LlmConfig(
        baseUrl = "https://api.example.com/v1",
        model = "gpt-4o-mini",
        apiKey = "sk-secret",
    )
}
