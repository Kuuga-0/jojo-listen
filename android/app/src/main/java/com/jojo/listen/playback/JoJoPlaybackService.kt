package com.jojo.listen.playback

import android.content.Intent
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService

/**
 * The Companion's media backbone: a Media3 [MediaSessionService] owning the
 * one [ExoPlayer]. Playback survives the activity (lock screen, pocket,
 * commute) and the OS media controls stand in for the not-yet-built hardware
 * Remote (CONTEXT.md): Bluetooth headset play/pause works out of the box,
 * and next/prev are steered onto JoJo's own semantics — **step to the next /
 * previous subtitle line, or the next / previous Drill cue in Step 4** — via
 * the [SteeringPlayer] below and the [PlaybackCommandRouter].
 *
 * The player is configured with speech-over-media audio attributes
 * (`USAGE_MEDIA` + `CONTENT_TYPE_SPEECH`) and pauses itself when headphones
 * disconnect (`handleAudioBecomingNoisy`) — you do not want a language clip
 * suddenly blasting from a pocket.
 */
class JoJoPlaybackService : MediaSessionService() {

    private var mediaSession: MediaSession? = null

    override fun onCreate() {
        super.onCreate()
        val player = ExoPlayer.Builder(this)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_SPEECH)
                    .build(),
                /* handleAudioFocus = */ true,
            )
            .setHandleAudioBecomingNoisy(true)
            .build()
        mediaSession = MediaSession.Builder(this, SteeringPlayer(player)).build()
    }

    /**
     * The lock-screen / headset session face. JoJo plays a single Clip, so
     * the stock "next/previous media item" commands would be dead chrome —
     * instead they are made available and redirected into the app's own
     * cue-stepping (or Drill-line stepping) via the router. Falls back to
     * the player's default behavior when no surface is live.
     */
    private class SteeringPlayer(private val player: ExoPlayer) :
        androidx.media3.common.ForwardingPlayer(player) {

        override fun getAvailableCommands(): Player.Commands =
            super.getAvailableCommands().buildUpon()
                .add(Player.COMMAND_SEEK_TO_NEXT)
                .add(Player.COMMAND_SEEK_TO_PREVIOUS)
                .build()

        override fun isCommandAvailable(command: Int): Boolean =
            command == Player.COMMAND_SEEK_TO_NEXT ||
                command == Player.COMMAND_SEEK_TO_PREVIOUS ||
                super.isCommandAvailable(command)

        override fun seekToNext() {
            if (!PlaybackCommandRouter.next()) player.seekToNext()
        }

        override fun seekToPrevious() {
            if (!PlaybackCommandRouter.previous()) player.seekToPrevious()
        }
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? =
        mediaSession

    override fun onTaskRemoved(rootIntent: Intent?) {
        val player = mediaSession?.player
        if (player == null || !player.playWhenReady || player.mediaItemCount == 0) {
            stopSelf()
        }
    }

    override fun onDestroy() {
        mediaSession?.run {
            player.release()
            release()
        }
        mediaSession = null
        super.onDestroy()
    }
}
