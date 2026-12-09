package com.jojo.listen

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import com.jojo.listen.core.JoJoCoreClient
import com.jojo.listen.core.RealUniffiBridge
import com.jojo.listen.core.UniFfiJoJoCoreClient
import com.jojo.listen.platform.HapticFeedbackController
import com.jojo.listen.remote.AndroidBleRemoteTransport
import com.jojo.listen.remote.PermissionRequester
import com.jojo.listen.security.KeystoreSecretStore
import com.jojo.listen.ui.JoJoApp
import com.jojo.listen.ui.theme.JoJoTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * The single Activity of the Companion (Compose-only, no fragments). It
 * wires the Android-platform pieces (Keystore-backed secrets, haptics, the
 * real Rust core) and hands the pure [JoJoCoreClient] seam down to the UI.
 *
 * The core is the **real shared Rust engine** (`jojo-uniffi`): SQLite lives
 * at `files/jojo-listen.db`, the clip Mirror root at `files/media`, and the
 * generated `dev.jojo.listen.core` bindings + `libjojo_uniffi.so` come from
 * `scripts/build-android-libs.sh` (see `android/README.md`). Compose
 * previews and unit tests keep using the in-memory fake.
 *
 * Android 13+ asks once, quietly, for POST_NOTIFICATIONS so the media
 * session's lock-screen notification can show; playback itself never
 * depends on the answer.
 */
class MainActivity : ComponentActivity() {

    private lateinit var haptics: HapticFeedbackController
    private lateinit var secrets: KeystoreSecretStore
    private lateinit var bridge: RealUniffiBridge
    private lateinit var client: JoJoCoreClient

    /** The BLE Central for the M5Stack DinMeter Remote — process-lifetime. */
    private lateinit var remoteTransport: AndroidBleRemoteTransport

    /**
     * IO scope for the LAN-sync listener lifecycle: the calls block (they
     * join listener threads), and a stop started in [onStop] must be allowed
     * to finish even if the activity is destroyed right after.
     */
    private val syncScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val notificationPermissionLauncher =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { }

    /** The answer to an in-flight "Connect Remote" permission ask. */
    private var pendingBlePermissionResult: ((Boolean) -> Unit)? = null

    private val blePermissionLauncher =
        registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { grants ->
            val allGranted = grants.isNotEmpty() && grants.values.all { it }
            pendingBlePermissionResult?.invoke(allGranted)
            pendingBlePermissionResult = null
        }

    /**
     * The BLE runtime-permission ask behind the Settings "Connect Remote"
     * tap — and only that tap (never on launch). Already-granted answers
     * immediately without showing anything.
     */
    private val remotePermissionRequester = PermissionRequester { onResult ->
        val needed = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                if (!granted(Manifest.permission.BLUETOOTH_SCAN)) add(Manifest.permission.BLUETOOTH_SCAN)
                if (!granted(Manifest.permission.BLUETOOTH_CONNECT)) {
                    add(Manifest.permission.BLUETOOTH_CONNECT)
                }
            } else if (!granted(Manifest.permission.ACCESS_FINE_LOCATION)) {
                add(Manifest.permission.ACCESS_FINE_LOCATION)
            }
        }
        if (needed.isEmpty()) {
            onResult(true)
        } else {
            runOnUiThread {
                pendingBlePermissionResult = onResult
                blePermissionLauncher.launch(needed.toTypedArray())
            }
        }
    }

    private fun granted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        haptics = HapticFeedbackController(this)
        secrets = KeystoreSecretStore(this)

        // The real core: one Rust engine for the process's life, opened
        // against this app's private storage (SQLite + media Mirror root).
        bridge = RealUniffiBridge.open(this)
        client = UniFfiJoJoCoreClient(bridge)
        remoteTransport = AndroidBleRemoteTransport(this)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
        }

        setContent {
            JoJoTheme {
                JoJoApp(
                    client = client,
                    haptics = haptics,
                    secrets = secrets,
                    remoteTransport = remoteTransport,
                    requestRemotePermissions = remotePermissionRequester,
                )
            }
        }
    }

    override fun onStart() {
        super.onStart()
        // Background LAN sync session (ADR-0003): advertise over mDNS and
        // accept Merge/Mirror rounds from the desktop while the app is
        // around. Quiet — failures never surface in the UI. The real bridge
        // holds the Wi-Fi multicast lock for the session's life.
        syncScope.launch { runCatching { client.startSyncListener() } }
    }

    override fun onStop() {
        super.onStop()
        // End the listener session (safe if none is running); the dedicated
        // scope lets the blocking stop finish after the activity is gone.
        syncScope.launch { runCatching { client.stopSyncListener() } }
    }

    override fun onDestroy() {
        if (isFinishing) {
            // The session truly ends: stop the listener, release the
            // multicast lock, drop the BLE Remote link, and free the native
            // engine handle. (UniFFI's cleaner is the backstop, never the plan.)
            remoteTransport.close()
            syncScope.launch { runCatching { bridge.close() } }
        }
        super.onDestroy()
    }
}
