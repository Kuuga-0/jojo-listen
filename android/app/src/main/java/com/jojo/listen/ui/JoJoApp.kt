package com.jojo.listen.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import com.jojo.listen.core.JoJoCoreClient
import com.jojo.listen.platform.HapticFeedback
import com.jojo.listen.remote.NO_PERMISSIONS
import com.jojo.listen.remote.BleRemoteTransport
import com.jojo.listen.remote.NoopBleRemoteTransport
import com.jojo.listen.remote.PermissionRequester
import com.jojo.listen.remote.RemoteController
import com.jojo.listen.security.SecretStore
import com.jojo.listen.ui.library.LibraryScreen
import com.jojo.listen.ui.player.PlayerScreen
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob

/**
 * The two-screen Companion (ADR-0003): the Library ledger and the Player
 * study surface. One NavHost, one theme, no dashboards.
 *
 * [client] is the core seam — the real Rust core via
 * `UniFfiJoJoCoreClient(RealUniffiBridge.open(context))` from
 * `MainActivity`, or `InMemoryJoJoCoreClient` in Compose previews.
 *
 * [remoteTransport] is the BLE Remote seam (ADR on the DinMeter): the real
 * Central from `MainActivity`, or the [NoopBleRemoteTransport] in previews.
 * The [RemoteController] bridging it to the study surface lives here, tied
 * to this composition; the transport outlives it.
 */
@Composable
fun JoJoApp(
    client: JoJoCoreClient,
    haptics: HapticFeedback,
    secrets: SecretStore,
    remoteTransport: BleRemoteTransport = remember { NoopBleRemoteTransport() },
    requestRemotePermissions: PermissionRequester = remember { NO_PERMISSIONS },
) {
    val navController = rememberNavController()
    val remoteController = remember(remoteTransport, requestRemotePermissions) {
        RemoteController(
            transport = remoteTransport,
            scope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
            permissionRequester = requestRemotePermissions,
        )
    }
    DisposableEffect(remoteController) {
        onDispose { remoteController.dispose() }
    }

    NavHost(
        navController = navController,
        startDestination = "library",
    ) {
        composable("library") {
            LibraryScreen(
                client = client,
                remote = remoteController,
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
                remote = remoteController,
                onBack = { navController.popBackStack() },
                apiKeyProvider = { secrets.readApiKey() },
            )
        }
    }
}
