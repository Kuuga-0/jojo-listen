package com.jojo.listen.ui.player

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.SkipPrevious
import androidx.compose.material3.Icon
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.jojo.listen.core.StudyStep
import com.jojo.listen.ui.components.NightIconButton
import com.jojo.listen.ui.components.NightPill
import com.jojo.listen.ui.components.formatMonoRate
import com.jojo.listen.ui.components.formatMonoTime
import com.jojo.listen.ui.theme.JoJoColors
import com.jojo.listen.ui.theme.JoJoType

/**
 * The 100LS Cockpit: scrub bar + mono elapsed, transport (prev line ·
 * play/pause · next line), and the controls row — Step 1–5, Pass n/100 with
 * manual ±, Drill toggle with the current line's count, A–B, Needs-work,
 * speed cycler, subtitle mode cycler.
 *
 * Weightless by design (DESIGN.md): hairlines and quiet pills; the only lit
 * element is the play state's Iris ring.
 */
@Composable
fun Cockpit(
    state: PlayerUiState,
    onPlayPause: () -> Unit,
    onPreviousCue: () -> Unit,
    onNextCue: () -> Unit,
    onSeekTo: (Long) -> Unit,
    onSetStep: (StudyStep) -> Unit,
    onAdjustPass: (Int) -> Unit,
    onToggleDrill: () -> Unit,
    onAbTap: () -> Unit,
    onToggleNeedsWork: () -> Unit,
    onCycleSpeed: () -> Unit,
    onCycleSubtitleMode: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        ScrubRow(
            positionMs = state.positionMs,
            durationMs = state.durationMs,
            onSeekTo = onSeekTo,
        )

        TransportRow(
            isPlaying = state.isPlaying,
            onPlayPause = onPlayPause,
            onPreviousCue = onPreviousCue,
            onNextCue = onNextCue,
        )

        StepRow(step = state.step, onSetStep = onSetStep)

        PassRow(
            passCount = state.passCount,
            passTarget = state.passTarget,
            onAdjustPass = onAdjustPass,
        )

        ControlsRow(
            state = state,
            onToggleDrill = onToggleDrill,
            onAbTap = onAbTap,
            onToggleNeedsWork = onToggleNeedsWork,
            onCycleSpeed = onCycleSpeed,
            onCycleSubtitleMode = onCycleSubtitleMode,
        )
    }
}

@Composable
private fun ScrubRow(positionMs: Long, durationMs: Long, onSeekTo: (Long) -> Unit) {
    Column {
        Row(modifier = Modifier.fillMaxWidth()) {
            Text(formatMonoTime(positionMs), style = JoJoType.monoInk)
            Spacer(Modifier.weight(1f))
            Text(
                text = if (durationMs > 0) formatMonoTime(durationMs) else "--:--",
                style = JoJoType.mono,
            )
        }
        Slider(
            value = positionMs.toFloat(),
            onValueChange = { fraction ->
                if (durationMs > 0) onSeekTo((fraction * durationMs).toLong())
            },
            valueRange = 0f..(if (durationMs > 0) durationMs.toFloat() else 1f),
            colors = SliderDefaults.colors(
                thumbColor = JoJoColors.Ink,
                activeTrackColor = JoJoColors.IrisSoft,
                inactiveTrackColor = JoJoColors.Hairline,
            ),
            modifier = Modifier.fillMaxWidth().height(28.dp),
        )
    }
}

@Composable
private fun TransportRow(
    isPlaying: Boolean,
    onPlayPause: () -> Unit,
    onPreviousCue: () -> Unit,
    onNextCue: () -> Unit,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        NightIconButton(
            icon = Icons.Filled.SkipPrevious,
            contentDescription = "Previous line",
            onClick = onPreviousCue,
        )
        Spacer(Modifier.width(20.dp))
        // The play/pause button carries the one Iris accent while playing —
        // "the action you are about to take".
        androidx.compose.material3.FilledIconButton(
            onClick = onPlayPause,
            modifier = Modifier.size(48.dp),
            shape = androidx.compose.foundation.shape.CircleShape,
            colors = androidx.compose.material3.IconButtonDefaults.filledIconButtonColors(
                containerColor = if (isPlaying) JoJoColors.Iris else JoJoColors.GlassFill,
                contentColor = JoJoColors.Ink,
            ),
        ) {
            Icon(
                imageVector = if (isPlaying) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                contentDescription = if (isPlaying) "Pause" else "Play",
                tint = JoJoColors.Ink,
            )
        }
        Spacer(Modifier.width(20.dp))
        NightIconButton(
            icon = Icons.Filled.SkipNext,
            contentDescription = "Next line",
            onClick = onNextCue,
        )
    }
}

@Composable
private fun StepRow(step: StudyStep, onSetStep: (StudyStep) -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        StudyStep.entries.forEach { candidate ->
            val active = candidate == step
            androidx.compose.material3.OutlinedButton(
                onClick = { onSetStep(candidate) },
                modifier = Modifier.weight(1f).height(28.dp),
                shape = androidx.compose.foundation.shape.RoundedCornerShape(4.dp),
                colors = androidx.compose.material3.ButtonDefaults.outlinedButtonColors(
                    contentColor = if (active) JoJoColors.Ink else JoJoColors.InkMuted,
                ),
                border = androidx.compose.foundation.BorderStroke(
                    width = 1.dp,
                    color = if (active) JoJoColors.IrisSoft else JoJoColors.Hairline,
                ),
                contentPadding = androidx.compose.foundation.layout.PaddingValues(0.dp),
            ) {
                Text(candidate.value.toString(), style = JoJoType.monoInk)
            }
        }
    }
}

@Composable
private fun PassRow(
    passCount: Int,
    passTarget: Int,
    onAdjustPass: (Int) -> Unit,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text("Pass", style = JoJoType.body)
        Spacer(Modifier.weight(1f))
        // Manual ± — always available (ADR-0001: "always manually adjustable").
        NightPill(text = "−", onClick = { onAdjustPass(-1) }, enabled = passCount > 0)
        Text(
            text = "$passCount / $passTarget",
            style = JoJoType.monoInk,
        )
        NightPill(text = "+", onClick = { onAdjustPass(1) })
    }
}

@Composable
private fun ControlsRow(
    state: PlayerUiState,
    onToggleDrill: () -> Unit,
    onAbTap: () -> Unit,
    onToggleNeedsWork: () -> Unit,
    onCycleSpeed: () -> Unit,
    onCycleSubtitleMode: () -> Unit,
) {
    val drillCount = state.lines[state.activeCueIndex]?.drillCount ?: 0
    val abLabel = when (state.abStatus) {
        com.jojo.listen.core.AbLoopController.Status.IDLE -> "A–B"
        com.jojo.listen.core.AbLoopController.Status.A_SET -> "A ✓"
        com.jojo.listen.core.AbLoopController.Status.AB_SET -> "A–B ✓"
        com.jojo.listen.core.AbLoopController.Status.LOOPING -> "Looping"
        com.jojo.listen.core.AbLoopController.Status.DRILLING -> "Drill ${state.activeCueIndex + 1}"
    }
    val needsWorkHere = state.lines[state.activeCueIndex]?.needsWork == true

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            NightPill(
                text = if (state.drillEnabled) "Drill ×$drillCount" else "Drill",
                onClick = onToggleDrill,
                active = state.drillEnabled,
            )
            NightPill(text = abLabel, onClick = onAbTap, active = state.abLoopActive())
            NightPill(
                text = if (needsWorkHere) "待加强 ✓" else "待加强",
                onClick = onToggleNeedsWork,
                active = needsWorkHere,
            )
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            NightPill(text = formatMonoRate(state.playbackRate), onClick = onCycleSpeed, mono = true)
            NightPill(text = "Subs: ${state.subtitleMode.display()}", onClick = onCycleSubtitleMode)
        }
    }
}

private fun PlayerUiState.abLoopActive(): Boolean =
    abStatus == com.jojo.listen.core.AbLoopController.Status.LOOPING ||
        abStatus == com.jojo.listen.core.AbLoopController.Status.DRILLING

private fun com.jojo.listen.core.SubtitleMode.display(): String = when (this) {
    com.jojo.listen.core.SubtitleMode.OFF -> "Off"
    com.jojo.listen.core.SubtitleMode.NATIVE -> "Native"
    com.jojo.listen.core.SubtitleMode.TARGET -> "Target"
    com.jojo.listen.core.SubtitleMode.DUAL -> "Dual"
}
