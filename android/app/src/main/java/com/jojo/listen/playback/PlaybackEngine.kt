package com.jojo.listen.playback

import android.content.ComponentName
import android.content.Context
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import kotlinx.coroutines.suspendCancellableCoroutine
import java.util.concurrent.Executor

/**
 * The narrow player seam [PlayerEngineController] is written against — the
 * subset of Media3's `Player` the engine actually needs. `Media3PlaybackEngine`
 * adapts a real Player (the `MediaController` bound to [JoJoPlaybackService]);
 * tests and previews use a fake/no-op engine. This is what keeps the whole
 * engine-controller state machine pure JVM.
 */
interface PlaybackEngine {
    val currentPositionMs: Long
    val durationMs: Long
    val isPlaying: Boolean
    val isEnded: Boolean
    var playbackRate: Float

    /** Engine lifecycle notifications (playing state, ends). */
    var eventListener: ((PlaybackEvent) -> Unit)?

    fun setMedia(mediaPath: String)
    fun play()
    fun pause()
    fun seekTo(positionMs: Long)
    fun release()
}

sealed class PlaybackEvent {
    data class IsPlayingChanged(val isPlaying: Boolean) : PlaybackEvent()
    data object Ended : PlaybackEvent()
}

/** Adapts a Media3 [Player] (a `MediaController` in production) to the seam. */
class Media3PlaybackEngine(private val player: Player) : PlaybackEngine {

    override var eventListener: ((PlaybackEvent) -> Unit)? = null

    private val listener = object : Player.Listener {
        override fun onIsPlayingChanged(isPlaying: Boolean) {
            eventListener?.invoke(PlaybackEvent.IsPlayingChanged(isPlaying))
        }

        override fun onPlaybackStateChanged(playbackState: Int) {
            if (playbackState == Player.STATE_ENDED) {
                eventListener?.invoke(PlaybackEvent.Ended)
            }
        }
    }.also { player.addListener(it) }

    override val currentPositionMs: Long
        get() = player.currentPosition

    override val durationMs: Long
        get() = if (player.duration == C.TIME_UNSET) 0L else player.duration

    override val isPlaying: Boolean
        get() = player.isPlaying

    override val isEnded: Boolean
        get() = player.playbackState == Player.STATE_ENDED

    override var playbackRate: Float
        get() = player.playbackParameters.speed
        set(value) {
            player.playbackParameters = PlaybackParameters(value)
        }

    override fun setMedia(mediaPath: String) {
        player.setMediaItem(MediaItem.fromUri("file://$mediaPath"))
        player.prepare()
    }

    override fun play() = player.play()

    override fun pause() = player.pause()

    override fun seekTo(positionMs: Long) = player.seekTo(positionMs)

    override fun release() {
        player.removeListener(listener)
        player.release()
    }
}

/**
 * A no-op engine for Compose previews: satisfies the seam without touching
 * the media framework. Positions stay at zero and nothing ever plays.
 */
class NoopPlaybackEngine : PlaybackEngine {
    override val currentPositionMs: Long get() = 0L
    override val durationMs: Long get() = 0L
    override val isPlaying: Boolean get() = false
    override val isEnded: Boolean get() = false
    override var playbackRate: Float
        get() = 1f
        set(_) = Unit
    override var eventListener: ((PlaybackEvent) -> Unit)?
        get() = null
        set(_) = Unit

    override fun setMedia(mediaPath: String) = Unit
    override fun play() = Unit
    override fun pause() = Unit
    override fun seekTo(positionMs: Long) = Unit
    override fun release() = Unit
}

/**
 * Connects a [MediaController] to the playback service's session and
 * hands it back suspending. The caller owns the returned controller and
 * must [MediaController.release] it (see `PlayerScreen`'s DisposableEffect).
 */
object PlayerConnection {
    suspend fun connect(context: Context): MediaController {
        val token = SessionToken(
            context,
            ComponentName(context, JoJoPlaybackService::class.java),
        )
        val future = MediaController.Builder(context, token).buildAsync()
        return suspendCancellableCoroutine { continuation ->
            val direct: Executor = Executor { it.run() }
            future.addListener(
                {
                    if (future.isCancelled) {
                        continuation.cancel()
                    } else {
                        continuation.resumeWith(Result.success(future.get()))
                    }
                },
                direct,
            )
        }
    }
}
