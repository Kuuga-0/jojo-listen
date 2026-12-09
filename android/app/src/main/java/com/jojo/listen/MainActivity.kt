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
import com.jojo.listen.platform.HapticFeedbackController
import com.jojo.listen.security.KeystoreSecretStore
import com.jojo.listen.ui.JoJoApp
import com.jojo.listen.ui.theme.JoJoTheme

/**
 * The single Activity of the Companion (Compose-only, no fragments). It
 * wires the Android-platform pieces (Keystore-backed secrets, haptics) and
 * hands the pure [com.jojo.listen.core.JoJoCoreClient] seam down to the UI.
 *
 * Android 13+ asks once, quietly, for POST_NOTIFICATIONS so the media
 * session's lock-screen notification can show; playback itself never
 * depends on the answer.
 */
class MainActivity : ComponentActivity() {

    private lateinit var haptics: HapticFeedbackController
    private lateinit var secrets: KeystoreSecretStore

    private val notificationPermissionLauncher =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        haptics = HapticFeedbackController(this)
        secrets = KeystoreSecretStore(this)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
        }

        setContent {
            JoJoTheme {
                JoJoApp(
                    haptics = haptics,
                    secrets = secrets,
                )
            }
        }
    }
}
