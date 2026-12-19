package com.jojo.listen.ui.library

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import com.jojo.listen.core.ClipSummary
import com.jojo.listen.core.JoJoCoreClient
import com.jojo.listen.core.SyncRoundOutcome
import com.jojo.listen.remote.RemoteController
import com.jojo.listen.ui.components.HairlineDivider
import com.jojo.listen.ui.components.NightGlassButton
import com.jojo.listen.ui.components.NightIconButton
import com.jojo.listen.ui.components.NightSpinner
import com.jojo.listen.ui.components.formatMonoTime
import com.jojo.listen.ui.settings.SettingsSheet
import com.jojo.listen.ui.settings.SettingsViewModel
import com.jojo.listen.ui.theme.JoJoColors
import com.jojo.listen.ui.theme.JoJoType
import kotlinx.coroutines.delay

/**
 * Screen 1 — the Companion's home (ADR-0003). A quiet ledger of synced Clips:
 * header (title · Sync now · settings), rows divided by hairlines — never
 * cards. The empty state teaches the next step instead of saying "nothing
 * here": connect to the same WiFi as the desktop JoJo and tap Sync now.
 *
 * [remote] is the BLE Remote controller — `null` in previews/tests.
 */
@Composable
fun LibraryScreen(
    client: JoJoCoreClient,
    remote: RemoteController? = null,
    onOpenClip: (clipId: Long) -> Unit,
) {
    val viewModel: LibraryViewModel = viewModel(
        factory = viewModelFactory { initializer { LibraryViewModel(client) } },
    )
    val state by viewModel.state.collectAsStateWithLifecycle()
    var showSettings by remember { mutableStateOf(false) }

    Column(modifier = Modifier.fillMaxSize().background(JoJoColors.NightBaseSolid)) {
        LibraryHeader(
            syncing = state.syncing,
            onSyncNow = viewModel::syncNow,
            onOpenSettings = { showSettings = true },
        )
        HairlineDivider()

        SyncToast(
            outcome = state.lastOutcome,
            error = state.syncError,
            onShown = {
                viewModel.consumeOutcome()
                viewModel.consumeError()
            },
        )

        if (state.clips.isEmpty() && !state.loading) {
            EmptyLibrary()
        } else {
            ClipLedger(clips = state.clips, onOpenClip = onOpenClip)
        }
    }

    if (showSettings) {
        SettingsSheet(
            client = client,
            remote = remote,
            onDismiss = { showSettings = false },
        )
    }
}

@Composable
private fun LibraryHeader(
    syncing: Boolean,
    onSyncNow: () -> Unit,
    onOpenSettings: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(text = "JoJo Listen", style = JoJoType.title)
        Spacer(Modifier.weight(1f))
        NightGlassButton(
            text = "Sync now",
            onClick = onSyncNow,
            enabled = !syncing,
            leading = {
                if (syncing) {
                    NightSpinner()
                } else {
                    androidx.compose.material3.Icon(
                        imageVector = Icons.Filled.Sync,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                        tint = JoJoColors.Ink,
                    )
                }
            },
        )
        NightIconButton(
            icon = Icons.Filled.Settings,
            contentDescription = "Settings",
            onClick = onOpenSettings,
        )
    }
}

/** The one quiet toast: peers / merged / mirrored, then it leaves. */
@Composable
private fun SyncToast(
    outcome: SyncRoundOutcome?,
    error: String?,
    onShown: () -> Unit,
) {
    val message = remember(outcome, error) { syncToastMessage(outcome, error) }
    if (message != null) {
        LaunchedEffect(message) {
            delay(4000)
            onShown()
        }
        Text(
            text = message,
            style = JoJoType.caption,
            color = if (error != null) JoJoColors.Error else JoJoColors.InkMuted,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 6.dp),
        )
    }
}

private fun syncToastMessage(outcome: SyncRoundOutcome?, error: String?): String? {
    if (error != null) return error
    if (outcome == null) return null
    if (outcome.peersFound == 0) return "No desktop found on this WiFi."
    val peers = if (outcome.peersFound == 1) "1 peer" else "${outcome.peersFound} peers"
    val merged = if (outcome.clipsMerged > 0) " · ${outcome.clipsMerged} merged" else ""
    val mirrored = if (outcome.clipsMirrored > 0) " · ${outcome.clipsMirrored} mirrored" else ""
    return "Synced with $peers$merged$mirrored"
}

/**
 * The ledger: full-width transparent rows, hairline-divided — a quiet list,
 * not a grid of cards (anti-reference: the SaaS dashboard).
 */
@Composable
private fun ClipLedger(clips: List<ClipSummary>, onOpenClip: (clipId: Long) -> Unit) {
    LazyColumn(modifier = Modifier.fillMaxSize()) {
        items(clips, key = { it.id }) { clip ->
            ClipRow(clip = clip, onClick = { onOpenClip(clip.id) })
            HairlineDivider()
        }
    }
}

@Composable
private fun ClipRow(clip: ClipSummary, onClick: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(44.dp)
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(
                text = clip.title,
                style = JoJoType.body.copy(color = JoJoColors.InkMuted),
                maxLines = 1,
            )
            Text(
                text = "Step ${clip.currentStep.value} · Pass ${clip.passCount} / ${clip.passTarget}" +
                    if (clip.needsWorkCount > 0) " · 待加强 ${clip.needsWorkCount}" else "",
                style = JoJoType.mono,
                maxLines = 1,
            )
        }
        Spacer(Modifier.width(8.dp))
        if (clip.lastPositionMs > 0) {
            Box(
                modifier = Modifier
                    .size(width = 44.dp, height = 15.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = formatMonoTime(clip.lastPositionMs),
                    style = JoJoType.mono,
                )
            }
        }
    }
}

@Composable
private fun EmptyLibrary() {
    Box(
        modifier = Modifier
            .fillMaxSize()
            .padding(horizontal = 32.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = "No Clips yet.\nConnect to the same WiFi as your desktop JoJo and tap Sync now.",
            style = JoJoType.body.copy(color = JoJoColors.InkFaint),
            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
        )
    }
}
