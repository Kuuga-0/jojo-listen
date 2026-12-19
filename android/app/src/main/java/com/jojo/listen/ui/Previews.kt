package com.jojo.listen.ui

import androidx.compose.runtime.Composable
import androidx.compose.ui.tooling.preview.Preview
import com.jojo.listen.core.InMemoryJoJoCoreClient
import com.jojo.listen.platform.HapticFeedback
import com.jojo.listen.ui.library.LibraryScreen
import com.jojo.listen.ui.player.PlayerScreen
import com.jojo.listen.ui.settings.InMemorySecretStore
import com.jojo.listen.ui.theme.JoJoTheme

/**
 * Compose previews over [InMemoryJoJoCoreClient] — the whole Companion UI
 * renders from the seeded demo library with zero Android framework and zero
 * Rust core (see `core/InMemoryJoJoCoreClient.kt`).
 */
private val previewClient = InMemoryJoJoCoreClient()
private val previewHaptics = object : HapticFeedback {
    override fun lightTick() = Unit
    override fun needsWorkPulse() = Unit
}

@Preview(showBackground = true, backgroundColor = 0xFF14141EL)
@Composable
private fun LibraryPreview() {
    JoJoTheme {
        LibraryScreen(
            client = previewClient,
            onOpenClip = {},
        )
    }
}

@Preview(showBackground = true, backgroundColor = 0xFF14141EL)
@Composable
private fun PlayerPreview() {
    JoJoTheme {
        PlayerScreen(
            client = previewClient,
            clipId = previewClient.cafeClipId,
            haptics = previewHaptics,
            onBack = {},
            apiKeyProvider = { null },
        )
    }
}

@Preview(showBackground = true, backgroundColor = 0xFF14141EL)
@Composable
private fun AppPreview() {
    JoJoTheme {
        JoJoApp(
            client = previewClient,
            haptics = previewHaptics,
            secrets = InMemorySecretStore("sk-preview"),
        )
    }
}
