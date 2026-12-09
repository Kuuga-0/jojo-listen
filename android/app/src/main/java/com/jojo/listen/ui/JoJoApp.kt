package com.jojo.listen.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import com.jojo.listen.core.InMemoryJoJoCoreClient
import com.jojo.listen.core.JoJoCoreClient
import com.jojo.listen.core.UniFfiJoJoCoreClient
import com.jojo.listen.platform.HapticFeedback
import com.jojo.listen.security.SecretStore
import com.jojo.listen.ui.library.LibraryScreen
import com.jojo.listen.ui.player.PlayerScreen

/**
 * The two-screen Companion (ADR-0003): the Library ledger and the Player
 * study surface. One NavHost, one theme, no dashboards.
 */
@Composable
fun JoJoApp(
    haptics: HapticFeedback,
    secrets: SecretStore,
) {
    // ── The core seam ──────────────────────────────────────────────────────
    // T5 will swap this for the real core:
    //   UniFfiJoJoCoreClient(UniffiBridgeImpl(uniffi.jojo_uniffi.JoJoCore()))
    // kept in one remember() so the swap is a one-line change.
    val client: JoJoCoreClient = remember {
        @Suppress("UNUSED_EXPRESSION")
        UniFfiJoJoCoreClient.UniffiBridgeNotWired // documented shape of T5's bridge
        InMemoryJoJoCoreClient()
    }

    val navController = rememberNavController()
    NavHost(
        navController = navController,
        startDestination = "library",
    ) {
        composable("library") {
            LibraryScreen(
                client = client,
                onOpenClip = { clipId -> navController.navigate("player/$clipId") },
            )
        }
        composable(
            route = "player/{clipId}",
            arguments = listOf(navArgument("clipId") { type = NavType.LongType }),
        ) { entry ->
            val clipId = entry.arguments?.getLong("clipId") ?: return@composable
            PlayerScreen(
                client = client,
                clipId = clipId,
                haptics = haptics,
                onBack = { navController.popBackStack() },
                apiKeyProvider = { secrets.readApiKey() },
            )
        }
    }
}
