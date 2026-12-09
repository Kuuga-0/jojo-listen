package com.jojo.listen.playback

/**
 * Routes OS-level media commands (lock-screen / Bluetooth headset next &
 * prev buttons, surfaced by [JoJoPlaybackService]'s forwarding player) to
 * whichever [PlayerEngineController] currently owns playback.
 *
 * In the desktop build this role belongs to global shortcuts + tray; on the
 * commute (CONTEXT.md "Remote") it is filled by the OS media controls until
 * the hardware Remote exists. The service only asks — it never assumes a UI
 * is alive: [next]/[previous] return false when nobody is registered, so
 * the service can fall back to default player behavior.
 */
object PlaybackCommandRouter {

    /** Implemented by [PlayerEngineController] (drill-aware cue stepping). */
    interface Navigator {
        /** Step to the next subtitle line (or next Drill cue). */
        fun nextCue()

        /** Step to the previous subtitle line (or previous Drill cue). */
        fun previousCue()
    }

    @Volatile
    private var navigator: Navigator? = null

    fun register(navigator: Navigator) {
        this.navigator = navigator
    }

    fun unregister(navigator: Navigator) {
        if (this.navigator === navigator) this.navigator = null
    }

    /** @return true if a navigator handled the command. */
    fun next(): Boolean {
        val n = navigator ?: return false
        n.nextCue()
        return true
    }

    /** @return true if a navigator handled the command. */
    fun previous(): Boolean {
        val n = navigator ?: return false
        n.previousCue()
        return true
    }
}
