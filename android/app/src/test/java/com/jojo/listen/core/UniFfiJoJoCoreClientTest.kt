package com.jojo.listen.core

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The UniFFI adapter is pure mapping — these tests pin the mapping so T5's
 * only job is a thin bridge over the generated bindings. A scripted bridge
 * stands in for `uniffi.jojo_uniffi.JoJoCore`.
 */
class UniFfiJoJoCoreClientTest {

    private class ScriptedBridge : UniFfiJoJoCoreClient.UniffiBridge {
        val settingsWrites = mutableListOf<Pair<String, String>>()
        val passCountWrites = mutableListOf<Int>()
        val passTargetWrites = mutableListOf<Int>()
        var nextPass = 7
        var outcome = UniFfiJoJoCoreClient.UniffiSyncOutcome(2, 3, 1)
        var track: UniFfiJoJoCoreClient.UniffiSubtitleTrack? = null
        val requestedRoles = mutableListOf<String>()
        val stepWrites = mutableListOf<Pair<Long, Int>>()

        private val clip = UniFfiJoJoCoreClient.UniffiClipSummary(
            id = 11, title = "Café Encounter", current_step = 4, pass_count = 7,
            pass_target = 100, needs_work_count = 2, progress_percent = 42,
            last_position_ms = 63_000, last_watched_at = null,
            local_media_path = "/mirror/cafe.mp4", content_hash = "hash-11",
        )

        override fun listClips() = listOf(clip)

        override fun getSubtitles(clipId: Long, role: String): UniFfiJoJoCoreClient.UniffiSubtitleTrack? {
            requestedRoles += role
            return track?.takeIf { role == "target" } // the scripted bridge knows one target track
        }

        override fun getLineProgress(clipId: Long) =
            listOf(UniFfiJoJoCoreClient.UniffiLineProgress(3, 5, true))

        override fun setClipStep(clipId: Long, step: Int) {
            stepWrites += clipId to step
        }

        override fun incrementPass(clipId: Long): Int = nextPass

        override fun setPassCount(clipId: Long, passCount: Int) {
            passCountWrites += passCount
        }

        override fun setPassTarget(clipId: Long, passTarget: Int) {
            passTargetWrites += passTarget
        }

        override fun incrementDrill(clipId: Long, cueIndex: Int): Int = 6

        override fun setNeedsWork(clipId: Long, cueIndex: Int, needsWork: Boolean) = Unit

        override fun getAbLoops(clipId: Long) = listOf(
            UniFfiJoJoCoreClient.UniffiAbLoop(1, clipId, 0, 9_500, "loop"),
        )

        override fun saveAbLoop(clipId: Long, startTimeMs: Long, endTimeMs: Long, label: String?): Long = 2

        override fun deleteAbLoop(loopId: Long) = Unit

        override fun saveProgress(clipId: Long, positionMs: Long, playbackRate: Float) = Unit

        override fun getProgress(clipId: Long) =
            UniFfiJoJoCoreClient.UniffiPlaybackPosition(12_345, 1.25f)

        override fun analyzeSentence(
            sentence: String,
            context: List<String>,
            config: UniFfiJoJoCoreClient.UniffiLlmConfig,
        ) = UniFfiJoJoCoreClient.UniffiLlmResponse(
            translation = "你好",
            usage_context = listOf(
                UniFfiJoJoCoreClient.UniffiUsageContext("你好，世界", "greeting"),
            ),
            grammar_notes = listOf(
                UniFfiJoJoCoreClient.UniffiGrammarNote("SVO", "subject first"),
            ),
            vocabulary = listOf(
                UniFfiJoJoCoreClient.UniffiVocabularyItem("hello", "greeting", "/həˈloʊ/"),
            ),
        )

        override fun translateCueToNative(cueText: String, context: List<String>, config: UniFfiJoJoCoreClient.UniffiLlmConfig) =
            "你好"

        override fun getSetting(key: String): String? = if (key == "llm_model") "gpt-4o-mini" else null

        override fun setSetting(key: String, value: String) {
            settingsWrites += key to value
        }

        override fun syncNow(): UniFfiJoJoCoreClient.UniffiSyncOutcome = outcome
    }

    private val bridge = ScriptedBridge()
    private val client = UniFfiJoJoCoreClient(bridge)

    @Test
    fun `clip summaries map snake_case records onto the domain`() = runBlocking {
        val clip = client.listClips().single()
        assertEquals(11L, clip.id)
        assertEquals("Café Encounter", clip.title)
        assertEquals(StudyStep.STEP4, clip.currentStep)
        assertEquals(7, clip.passCount)
        assertEquals(100, clip.passTarget)
        assertEquals(2, clip.needsWorkCount)
        assertEquals(63_000L, clip.lastPositionMs)
        assertEquals("/mirror/cafe.mp4", clip.localMediaPath)
        assertEquals("hash-11", clip.contentHash)
    }

    @Test
    fun `subtitle roles cross the seam as lowercase names`() = runBlocking {
        bridge.track = UniFfiJoJoCoreClient.UniffiSubtitleTrack(
            id = 1, clip_id = 11, format = "srt", language = "en",
            role = "target", is_generated = false,
            cues = listOf(
                UniFfiJoJoCoreClient.UniffiSubtitleCue("c0", 0, 9_500, "Hello."),
            ),
        )
        val native = client.getSubtitles(11, SubtitleRole.NATIVE)
        val target = client.getSubtitles(11, SubtitleRole.TARGET)
        // Roles cross the seam as lowercase names, as UniFFI would emit them.
        assertEquals(listOf("native", "target"), bridge.requestedRoles)
        assertNull(native) // the bridge only knows the target track
        val track = target!!
        assertEquals(SubtitleRole.TARGET, track.role)
        assertEquals("Hello.", track.cues.single().text)
    }

    @Test
    fun `line progress and loops map field by field`() = runBlocking {
        val line = client.getLineProgress(11).single()
        assertEquals(3, line.cueIndex)
        assertEquals(5, line.drillCount)
        assertEquals(true, line.needsWork)

        val loop = client.getAbLoops(11).single()
        assertEquals(0L, loop.startTimeMs)
        assertEquals(9_500L, loop.endTimeMs)
        assertEquals("loop", loop.label)
    }

    @Test
    fun `steps cross as their integer values`() = runBlocking {
        client.setClipStep(11, StudyStep.STEP5)
        assertEquals(11L to 5, bridge.stepWrites.single())
    }

    @Test
    fun `pass counts clamp before crossing the seam`() = runBlocking {
        assertEquals(7, client.incrementPass(11))
        client.setPassCount(11, -3) // clamped to 0, never negative
        client.setPassTarget(11, 0) // clamped to 1
        assertEquals(listOf(0), bridge.passCountWrites)
        assertEquals(listOf(1), bridge.passTargetWrites)
    }

    @Test
    fun `llm config and response map in both directions`() = runBlocking {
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

        val native = client.translateCueToNative("Hello.", emptyList(), config)
        assertEquals("你好", native)
    }

    @Test
    fun `progress, settings, and sync outcomes map`() = runBlocking {
        val progress = client.getProgress(11)!!
        assertEquals(12_345L, progress.positionMs)
        assertEquals(1.25f, progress.playbackRate)

        assertEquals("gpt-4o-mini", client.getSetting("llm_model"))
        assertNull(client.getSetting("missing"))
        client.setSetting("haptics_enabled", "false")
        assertEquals("haptics_enabled" to "false", bridge.settingsWrites.single())

        val outcome = client.syncNow()
        assertEquals(SyncRoundOutcome(2, 3, 1), outcome)
    }

    @Test
    fun `segmentation runs locally without crossing the seam`() = runBlocking {
        val tokens = client.segmentText("Don't stop")
        assertEquals(listOf("Don't", "stop"), tokens.map { it.word })
    }
}
