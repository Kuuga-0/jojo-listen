package com.jojo.listen.playback

/** Pure-JVM player double: position/flags set by hand, seeks recorded. */
class FakePlaybackEngine : PlaybackEngine {
    var position: Long = 0L
    var playing: Boolean = false
    var ended: Boolean = false
    var duration: Long = 100_000L
    var rate: Float = 1f
    var mediaPath: String? = null
    val seeks = mutableListOf<Long>()

    override val currentPositionMs: Long get() = position
    override val durationMs: Long get() = duration
    override val isPlaying: Boolean get() = playing
    override val isEnded: Boolean get() = ended
    override var playbackRate: Float
        get() = rate
        set(value) {
            rate = value
        }
    override var eventListener: ((PlaybackEvent) -> Unit)? = null

    override fun setMedia(mediaPath: String) {
        this.mediaPath = mediaPath
    }

    override fun play() {
        playing = true
    }

    override fun pause() {
        playing = false
    }

    override fun seekTo(positionMs: Long) {
        position = positionMs
        seeks += positionMs
    }

    override fun release() = Unit
}
