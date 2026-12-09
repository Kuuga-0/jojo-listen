package com.jojo.listen.core

/**
 * Domain vocabulary for JoJo Listen (see CONTEXT.md — the domain words are the
 * contract: Clip, Step, Pass, Drill count, Drill mode, Needs-work, Mirror,
 * Merge). All times are **milliseconds** (Long).
 *
 * These types mirror the Rust core (`src-tauri/src/db/models.rs`, sync wire
 * records) one-for-one so the UniFFI adapter (T5) is a pure mapping exercise.
 */

// ---------------------------------------------------------------------------
// 100LS study state
// ---------------------------------------------------------------------------

/**
 * One of the five canonical 100LS stages
 * (1 blind-watch → 2 native-subtitle → 3 target-subtitle + lookup →
 * 4 line-by-line shadowing → 5 subtitle-off ×100).
 *
 * The Clip's current Step is **advisory**: the app uses it only as the default
 * subtitle mode below (and, per ADR-0001, as the gate on Pass counting) and
 * never locks or hides any tool. The learner advances it by hand.
 */
enum class StudyStep(val value: Int, val defaultSubtitleMode: SubtitleMode) {
    STEP1(1, SubtitleMode.OFF),
    STEP2(2, SubtitleMode.NATIVE),
    STEP3(3, SubtitleMode.TARGET),
    STEP4(4, SubtitleMode.TARGET),
    STEP5(5, SubtitleMode.OFF),
    ;

    companion object {
        fun fromInt(value: Int): StudyStep =
            entries.firstOrNull { it.value == value } ?: STEP1
    }
}

/**
 * Which subtitle track is shown: **Off** (blind), **Native** (learner's
 * language), **Target** (language being learned), or **Dual** (both).
 */
enum class SubtitleMode {
    OFF, NATIVE, TARGET, DUAL;

    /** The cycler order: Off → Native → Target → Dual → Off. */
    fun next(): SubtitleMode = entries[(ordinal + 1) % entries.size]
}

/** The role a subtitle track plays in the 100LS flow. */
enum class SubtitleRole { NATIVE, TARGET }

// ---------------------------------------------------------------------------
// Material
// ---------------------------------------------------------------------------

/** A single timed subtitle line, in milliseconds. */
data class SubtitleCue(
    /** Stable identifier (SRT sequence number / ASS ID). */
    val id: String,
    val startTimeMs: Long,
    val endTimeMs: Long,
    /** Cleaned text (formatting tags stripped). */
    val text: String,
) {
    init {
        require(endTimeMs >= startTimeMs) { "cue end before start: $id" }
    }
}

/**
 * One word of a Target cue after segmentation. Punctuation tokens are kept
 * (rendered muted, not clickable) so the line reassembles exactly.
 */
data class WordToken(
    val word: String,
    val isPunctuation: Boolean,
    val startIndex: Int,
    val endIndex: Int,
)

/**
 * A subtitle track attached to a Clip. The Native track may be
 * [isGenerated] (LLM-generated per line, ADR-0002) when only a Target file
 * was imported on the desktop.
 */
data class SubtitleTrack(
    val id: Long,
    val clipId: Long,
    val format: String,
    val language: String?,
    val role: SubtitleRole?,
    val isGenerated: Boolean,
    val cues: List<SubtitleCue>,
)

/**
 * The unit of study material — one imported video. "Clip" is the domain word
 * for the thing a learner runs the 100LS method on; in code this summary is
 * the row the Library ledger renders.
 */
data class ClipSummary(
    val id: Long,
    /** Display title (desktop file name). */
    val title: String,
    /** 100LS current Step (1..5), advisory. */
    val currentStep: StudyStep,
    /** Step-5 whole-clip Passes accrued. */
    val passCount: Int,
    /** The Pass goal — the "100". */
    val passTarget: Int,
    /** Count of lines marked Needs-work for this Clip. */
    val needsWorkCount: Int,
    /** Whole-clip watch progress, 0..100. */
    val progressPercent: Int,
    /** Where the learner last stopped (restored on open). */
    val lastPositionMs: Long,
    val lastWatchedAt: String?,
    /** Local Mirror of the Clip file (ADR-0003: offline, fully usable). */
    val localMediaPath: String?,
    /** Cross-device Clip identity used by Merge/Mirror. */
    val contentHash: String?,
)

/** Per-line 100LS state, keyed by 0-based cue index within the Target track. */
data class LineProgress(
    val cueIndex: Int,
    /** Step-4 per-line shadowing tally — no fixed target ("until fluent"). */
    val drillCount: Int,
    /** A learner-set mark flagging the line for extra drilling / review. */
    val needsWork: Boolean,
)

/** A saved A–B loop on a Clip. */
data class AbLoop(
    val id: Long,
    val clipId: Long,
    val startTimeMs: Long,
    val endTimeMs: Long,
    val label: String?,
)

/** Restored playback position for a Clip. */
data class PlaybackPosition(
    val positionMs: Long,
    val playbackRate: Float,
)

// ---------------------------------------------------------------------------
// LLM (ADR-0002: analysis + generated Native view)
// ---------------------------------------------------------------------------

/**
 * An LLM call configuration. The [apiKey] comes from the OS-protected secret
 * store (Android Keystore on the Companion) and lives only in memory — never
 * in SQLite, plain SharedPreferences, or a config file.
 */
data class LlmConfig(
    val baseUrl: String,
    val model: String,
    val apiKey: String?,
    val nativeLanguage: String = "Chinese",
    val targetLanguage: String = "English",
)

/** One "this word in use" example returned by the analysis. */
data class LlmUsageContext(val example: String, val explanation: String)

/** One grammar point from a sentence analysis. */
data class LlmGrammarNote(val point: String, val explanation: String)

/** One vocabulary item from a sentence analysis. */
data class LlmVocabularyItem(val word: String, val definition: String, val pronunciation: String)

/** The analysis of one clicked Target cue (mirrors `LLMResponse` in the core). */
data class LlmResponse(
    val translation: String,
    val usageContext: List<LlmUsageContext>,
    val grammarNotes: List<LlmGrammarNote>,
    val vocabulary: List<LlmVocabularyItem>,
)

// ---------------------------------------------------------------------------
// Sync (ADR-0003: Companion — Mirror + field-level Merge over LAN)
// ---------------------------------------------------------------------------

/**
 * What one sync round reconciled — the quiet summary the Library toast shows
 * (peers found, Clips field-merged, whole Clips Mirrored in).
 */
data class SyncRoundOutcome(
    val peersFound: Int,
    val clipsMerged: Int,
    val clipsMirrored: Int,
)

/** Well-known setting keys shared with the desktop's settings table. */
object SettingsKeys {
    const val LLM_API_URL = "llm_api_url"
    const val LLM_MODEL = "llm_model"
    const val NATIVE_LANGUAGE = "native_language"
    const val TARGET_LANGUAGE = "target_language"
    const val HAPTICS_ENABLED = "haptics_enabled"
}
