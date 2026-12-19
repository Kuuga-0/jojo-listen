package com.jojo.listen.core

import android.content.Context
import com.jojo.listen.platform.LanSyncMulticastLock
import com.jojo.listen.platform.WifiLanSyncMulticastLock
import dev.jojo.listen.core.JoJoCore
import java.io.File

/**
 * [UniFfiJoJoCoreClient.UniffiBridge] over the **real** Rust core: a dumb,
 * per-method delegation to the generated `dev.jojo.listen.core.JoJoCore`
 * (all mapping lives in [UniFfiJoJoCoreClient]; all logic lives in Rust).
 *
 * The one Android-specific piece is the [LanSyncMulticastLock]: Android
 * silently drops multicast packets unless an app holds a
 * `WifiManager.MulticastLock`, so it is acquired around every mDNS round
 * (`syncNow`) and held for the life of a background listener session,
 * released on stop/failure. Without it the core's mDNS browser never sees
 * `_jojo-sync._tcp` peers on a real device (ADR-0003).
 *
 * Create via [open] and keep one for the process's life; [close] frees the
 * native handle when the session truly ends (UniFFI's cleaner is the
 * backstop, never the plan).
 */
class RealUniffiBridge(
    private val core: JoJoCore,
    private val multicastLock: LanSyncMulticastLock,
) : UniFfiJoJoCoreClient.UniffiBridge, AutoCloseable {

    // ---- Clips & subtitles ------------------------------------------------

    override fun listClips(): List<UniffiClipSummary> = core.listClips()

    override fun getSubtitleTracks(videoId: Long): List<UniffiSubtitleTrack> =
        core.getSubtitleTracks(videoId)

    override fun segmentWords(text: String): List<UniffiWordToken> =
        // Fully qualified: an unqualified call would resolve to this member
        // itself (members shadow imported top-level functions → recursion).
        dev.jojo.listen.core.segmentWords(text)

    // ---- 100LS learning state ----------------------------------------------

    override fun getLineProgress(videoId: Long): List<UniffiLineProgress> =
        core.getLineProgress(videoId)

    override fun setClipStep(videoId: Long, step: Int) = core.setClipStep(videoId, step)

    override fun incrementPass(videoId: Long): Int = core.incrementPass(videoId)

    override fun setPassCount(videoId: Long, passCount: Int) = core.setPassCount(videoId, passCount)

    override fun setPassTarget(videoId: Long, passTarget: Int) =
        core.setPassTarget(videoId, passTarget)

    override fun incrementDrill(videoId: Long, cueIndex: Int): Int =
        core.incrementDrill(videoId, cueIndex)

    override fun setNeedsWork(videoId: Long, cueIndex: Int, needsWork: Boolean) =
        core.setNeedsWork(videoId, cueIndex, needsWork)

    // ---- A–B loops & progress ----------------------------------------------

    override fun getAbLoops(videoId: Long): List<UniffiAbLoop> = core.getAbLoops(videoId)

    override fun insertAbLoop(videoId: Long, startTimeSecs: Double, endTimeSecs: Double, label: String?): Long =
        core.insertAbLoop(videoId, startTimeSecs, endTimeSecs, label)

    override fun deleteAbLoop(loopId: Long) = core.deleteAbLoop(loopId)

    override fun saveProgress(videoId: Long, positionSecs: Double, playbackRate: Double, lastPositionMs: Long) =
        core.saveProgress(videoId, positionSecs, playbackRate, lastPositionMs)

    override fun getProgress(videoId: Long): UniffiWatchProgress? = core.getProgress(videoId)

    // ---- LLM (API key per call — Keystore, never stored) --------------------

    override fun analyzeSentence(sentence: String, context: List<String>, apiKey: String): UniffiLlmResponse =
        core.analyzeSentence(sentence, context, apiKey)

    override fun analyzeWord(word: String, context: List<String>, apiKey: String): UniffiLlmResponse =
        core.analyzeWord(word, context, apiKey)

    override fun translateNativeLines(lines: List<String>, apiKey: String): List<String> =
        core.translateNativeLines(lines, apiKey)

    // ---- Settings -----------------------------------------------------------

    override fun getSetting(key: String): String? = core.getSetting(key)

    override fun setSetting(key: String, value: String) = core.setSetting(key, value)

    // ---- LAN sync (ADR-0003) — under the MulticastLock -----------------------

    override fun syncNow(timeoutSecs: ULong): UniffiSyncRoundOutcome =
        multicastLock.withHeld { core.syncNow(timeoutSecs) }

    override fun startSyncListener() {
        // Hold the lock for the whole listener session: mDNS advertise +
        // browse + accept keep receiving multicast while it runs.
        multicastLock.acquire()
        try {
            core.startSyncListener()
        } catch (error: Throwable) {
            multicastLock.release() // never leave the lock held on a failed start
            throw error
        }
    }

    override fun stopSyncListener() {
        try {
            core.stopSyncListener()
        } finally {
            multicastLock.release()
        }
    }

    override fun close() {
        try {
            runCatching { core.stopSyncListener() }
        } finally {
            multicastLock.release()
            core.close()
        }
    }

    companion object {
        /**
         * Open the real core against this app's private storage: SQLite at
         * `files/jojo-listen.db`, clip Mirror root at `files/media`
         * (the core creates `media/library` on demand when Mirroring).
         */
        fun open(context: Context): RealUniffiBridge {
            val files = context.applicationContext.filesDir
            val mediaDir = File(files, MEDIA_DIR_NAME)
            mediaDir.mkdirs()
            return RealUniffiBridge(
                core = JoJoCore(
                    dbPath = File(files, DB_FILE_NAME).absolutePath,
                    mediaDir = mediaDir.absolutePath,
                ),
                multicastLock = WifiLanSyncMulticastLock(context),
            )
        }

        private const val DB_FILE_NAME = "jojo-listen.db"
        private const val MEDIA_DIR_NAME = "media"
    }
}
