package com.jojo.listen.ui.player

import android.view.ViewGroup
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Flag
import androidx.compose.material.icons.filled.Headphones
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import com.jojo.listen.core.JoJoCoreClient
import com.jojo.listen.platform.HapticFeedback
import com.jojo.listen.playback.Media3PlaybackEngine
import com.jojo.listen.playback.NoopPlaybackEngine
import com.jojo.listen.playback.PlayerConnection
import com.jojo.listen.remote.RemoteController
import com.jojo.listen.remote.RemoteProtocol.RemoteConnectionState
import com.jojo.listen.ui.components.HairlineDivider
import com.jojo.listen.ui.components.NightIconButton
import com.jojo.listen.ui.theme.JoJoColors
import com.jojo.listen.ui.theme.JoJoType

/**
 * Screen 2 — the study surface for one Clip (ADR-0003): top bar (back ·
 * title · video/audio toggle · Needs-work list), the video (Media3
 * `PlayerView` with `useController = false` — JoJo's own chrome owns the
 * controls), the Subtitle stage, and the 100LS Cockpit.
 *
 * The player lives in [JoJoPlaybackService]'s MediaSession; this screen
 * binds a `MediaController` to it, so playback (and lock-screen control)
 * survives leaving the screen — audio-only pocket listening is a deliberate
 * state, not an accident.
 *
 * [remote], when present, bridges this study surface to the BLE Remote:
 * rotary / button commands land on it and its pocket feedback mirrors what
 * just happened on screen. An Iris dot + battery pill in the top bar says
 * the link is live — nothing shows when it isn't.
 */
@Composable
fun PlayerScreen(
    client: JoJoCoreClient,
    clipId: Long,
    haptics: HapticFeedback,
    remote: RemoteController? = null,
    onBack: () -> Unit,
    apiKeyProvider: suspend () -> String?,
) {
    val viewModel: PlayerViewModel = viewModel(
        key = "player-$clipId",
        factory = viewModelFactory {
            initializer { PlayerViewModel(client, clipId, haptics, apiKeyProvider) }
        },
    )
    val state by viewModel.state.collectAsStateWithLifecycle()
    val context = LocalContext.current

    // Bind the engine to the service's session while this screen is live.
    var boundController by remember { androidx.compose.runtime.mutableStateOf<Player?>(null) }
    LaunchedEffect(Unit) {
        try {
            val controller = PlayerConnection.connect(context)
            boundController = controller
            viewModel.attachEngine(Media3PlaybackEngine(controller))
        } catch (_: Exception) {
            // No session (previews, odd OEM states): keep the UI alive with a
            // no-op engine rather than crash the study surface.
            viewModel.attachEngine(NoopPlaybackEngine())
        }
    }
    DisposableEffect(Unit) {
        onDispose {
            viewModel.detachEngine()
            boundController?.release()
        }
    }

    // This study surface is what the BLE Remote drives while it's on screen.
    val remoteController = remote
    LaunchedEffect(remoteController, viewModel) {
        remoteController?.attachPlayer(viewModel)
    }
    DisposableEffect(remoteController, viewModel) {
        onDispose {
            remoteController?.detachPlayer(viewModel)
        }
    }

    // A–B messages are one-shots: show, then clear quietly.
    val abMessage = state.abMessage
    LaunchedEffect(abMessage) {
        if (abMessage != null) {
            kotlinx.coroutines.delay(2000)
            viewModel.consumeAbMessage()
        }
    }
    val toast = state.toast
    LaunchedEffect(toast) {
        if (toast != null) {
            kotlinx.coroutines.delay(3000)
            viewModel.consumeToast()
        }
    }

    BackHandler(onBack = onBack)

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(JoJoColors.NightBaseSolid)
            .verticalScroll(rememberScrollState()),
    ) {
        PlayerTopBar(
            title = state.clip?.title ?: "…",
            videoVisible = state.videoVisible,
            needsWorkCount = state.lines.values.count { it.needsWork },
            remote = remoteController,
            onBack = onBack,
            onToggleVideo = viewModel::toggleVideo,
            onOpenNeedsWork = viewModel::openNeedsWorkSheet,
        )
        HairlineDivider()

        VideoStage(
            videoVisible = state.videoVisible,
            player = boundController,
            title = state.clip?.title ?: "",
        )

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .padding(vertical = 12.dp),
            contentAlignment = Alignment.Center,
        ) {
            if (abMessage != null) {
                androidx.compose.material3.Text(
                    text = abMessage,
                    style = JoJoType.mono,
                    color = JoJoColors.InkMuted,
                )
            } else if (toast != null) {
                androidx.compose.material3.Text(
                    text = toast,
                    style = JoJoType.mono,
                    color = JoJoColors.InkMuted,
                )
            }
        }

        SubtitleStage(
            mode = state.subtitleMode,
            positionMs = state.positionMs,
            activeCueIndex = state.activeCueIndex,
            targetCues = state.targetCues,
            nativeCues = state.nativeCues,
            generatedNative = state.generatedNative,
            onWordTap = viewModel::onWordTap,
            modifier = Modifier.height(140.dp),
        )

        HairlineDivider(Modifier.padding(top = 8.dp))

        Cockpit(
            state = state,
            onPlayPause = viewModel::playPause,
            onPreviousCue = viewModel::previousCue,
            onNextCue = viewModel::nextCue,
            onSeekTo = viewModel::seekTo,
            onSetStep = viewModel::setStep,
            onAdjustPass = viewModel::adjustPass,
            onToggleDrill = viewModel::toggleDrill,
            onAbTap = viewModel::abTap,
            onToggleNeedsWork = viewModel::toggleNeedsWork,
            onCycleSpeed = viewModel::cycleSpeed,
            onCycleSubtitleMode = viewModel::cycleSubtitleMode,
            modifier = Modifier.padding(vertical = 14.dp),
        )
    }

    state.analysis?.let { analysis ->
        AnalysisSheet(state = analysis, onClose = viewModel::closeAnalysis)
    }
    if (state.showNeedsWorkSheet) {
        NeedsWorkSheet(
            lines = state.lines,
            cues = state.targetCues,
            onSeekToCue = viewModel::seekToCue,
            onClose = viewModel::closeNeedsWorkSheet,
        )
    }
}

@Composable
private fun PlayerTopBar(
    title: String,
    videoVisible: Boolean,
    needsWorkCount: Int,
    remote: RemoteController?,
    onBack: () -> Unit,
    onToggleVideo: () -> Unit,
    onOpenNeedsWork: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        NightIconButton(
            icon = Icons.AutoMirrored.Filled.ArrowBack,
            contentDescription = "Back to Library",
            onClick = onBack,
        )
        Spacer(Modifier.width(8.dp))
        androidx.compose.material3.Text(
            text = title,
            style = JoJoType.title,
            maxLines = 1,
            modifier = Modifier.weight(1f),
        )
        // The pocket link's quiet tell: an Iris dot + battery, only while
        // the Remote is connected — nothing at all otherwise.
        val connection =
            if (remote != null) remote.connectionState.collectAsStateWithLifecycle().value else null
        val connected = connection as? RemoteConnectionState.Connected
        if (connected != null) {
            RemotePill(batteryPercent = connected.batteryPercent)
            Spacer(Modifier.width(4.dp))
        }
        NightIconButton(
            icon = if (videoVisible) Icons.Filled.Headphones else Icons.Filled.Videocam,
            contentDescription = if (videoVisible) "Audio-only view" else "Video view",
            onClick = onToggleVideo,
        )
        Spacer(Modifier.width(4.dp))
        NightIconButton(
            icon = Icons.Filled.Flag,
            contentDescription = "Needs-work list ($needsWorkCount)",
            onClick = onOpenNeedsWork,
        )
    }
}

/**
 * The Iris status pill (DESIGN.md "the one live moment"): a 6dp Iris dot +
 * the Remote's battery in mono — hairline-glass, never a saturated fill.
 */
@Composable
private fun RemotePill(batteryPercent: Int?) {
    Row(
        modifier = Modifier
            .height(28.dp)
            .background(JoJoColors.GlassFill, CircleShape)
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = androidx.compose.foundation.layout.Arrangement.spacedBy(6.dp),
    ) {
        Box(
            modifier = Modifier
                .size(6.dp)
                .background(JoJoColors.Iris, CircleShape),
        )
        androidx.compose.material3.Text(
            text = if (batteryPercent != null) "$batteryPercent%" else "remote",
            style = JoJoType.mono,
            color = JoJoColors.InkMuted,
        )
    }
}

/**
 * The video surface: Media3 `PlayerView` with `useController = false` —
 * JoJo's own night-glass cockpit owns every control. In audio-only mode the
 * surface vanishes cleanly (a hairline placeholder) while audio keeps
 * playing — the pocket view of the same study.
 */
@Composable
private fun VideoStage(videoVisible: Boolean, player: Player?, title: String) {
    if (videoVisible) {
        if (player != null) {
            AndroidView(
                factory = { context ->
                    PlayerView(context).apply {
                        useController = false
                        resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                        layoutParams = ViewGroup.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.WRAP_CONTENT,
                        )
                    }
                },
                update = { view -> view.player = player },
                modifier = Modifier
                    .fillMaxWidth()
                    .aspectRatio(16f / 9f),
            )
        } else {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .aspectRatio(16f / 9f),
                contentAlignment = Alignment.Center,
            ) { }
        }
    } else {
        // Audio-only: quiet ink-faint placeholder; playback itself continues.
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(48.dp),
            contentAlignment = Alignment.Center,
        ) {
            androidx.compose.material3.Text(
                text = "Audio-only · $title",
                style = JoJoType.caption,
                color = JoJoColors.InkFaint,
            )
        }
    }
}
