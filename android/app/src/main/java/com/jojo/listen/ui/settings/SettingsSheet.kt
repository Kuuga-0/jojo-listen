package com.jojo.listen.ui.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import com.jojo.listen.core.JoJoCoreClient
import com.jojo.listen.remote.RemoteController
import com.jojo.listen.remote.RemoteProtocol.RemoteConnectionState
import com.jojo.listen.ui.components.NightGlassButton
import com.jojo.listen.ui.components.NightSpinner
import com.jojo.listen.ui.theme.JoJoColors
import com.jojo.listen.ui.theme.JoJoRadius
import com.jojo.listen.ui.theme.JoJoType
import kotlinx.coroutines.delay

/**
 * The Settings sheet (reachable from the Library header): LLM base URL,
 * model, languages, the API key — stored ONLY via the Keystore-backed
 * SecretStore — haptics toggle, and the LAN sync status line.
 *
 * Night-Glass inputs: 5%-white glass fill, hairline border, quiet.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsSheet(
    client: JoJoCoreClient,
    remote: RemoteController? = null,
    secrets: com.jojo.listen.security.SecretStore = com.jojo.listen.ui.settings.InMemorySecretStore(),
    onDismiss: () -> Unit,
) {
    val viewModel: SettingsViewModel = viewModel(
        factory = viewModelFactory { initializer { SettingsViewModel(client, secrets) } },
    )
    val state by viewModel.state.collectAsStateWithLifecycle()

    LaunchedEffect(state.saved) {
        if (state.saved) {
            delay(1200)
            viewModel.consumeSaved()
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        containerColor = JoJoColors.NightRaised,
        shape = androidx.compose.foundation.shape.RoundedCornerShape(
            topStart = JoJoRadius.LG.dp,
            topEnd = JoJoRadius.LG.dp,
        ),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text("Settings", style = JoJoType.title)

            NightInput(
                label = "LLM base URL",
                value = state.baseUrl,
                onValueChange = viewModel::updateBaseUrl,
            )
            NightInput(
                label = "Model",
                value = state.model,
                onValueChange = viewModel::updateModel,
            )
            NightInput(
                label = "Native language (yours)",
                value = state.nativeLanguage,
                onValueChange = viewModel::updateNativeLanguage,
            )
            NightInput(
                label = "Target language (learning)",
                value = state.targetLanguage,
                onValueChange = viewModel::updateTargetLanguage,
            )
            NightInput(
                label = if (state.hasApiKey) "API key — stored in Android Keystore only" else "API key",
                value = state.apiKeyField,
                onValueChange = viewModel::updateApiKeyField,
                secret = true,
                hint = if (state.hasApiKey) "A key is saved. Type to replace it." else null,
            )

            // Haptics: the pocket feedback (light tick / Needs-work pulse).
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text("Haptic feedback", style = JoJoType.body)
                    Text(
                        "A tick on line change · two pulses on Needs-work lines",
                        style = JoJoType.caption,
                    )
                }
                Switch(
                    checked = state.hapticsEnabled,
                    onCheckedChange = { viewModel.toggleHaptics() },
                    colors = SwitchDefaults.colors(
                        checkedTrackColor = JoJoColors.IrisSoft,
                        checkedThumbColor = JoJoColors.Ink,
                        uncheckedTrackColor = JoJoColors.GlassFill,
                        uncheckedThumbColor = JoJoColors.InkMuted,
                    ),
                )
            }

            // BLE Remote (the DinMeter): status + the one Connect tap that
            // asks for permissions. Quiet Night-Glass row, no settings beyond it.
            if (remote != null) {
                RemoteSection(remote = remote)
            }

            // LAN sync status — quiet, informational, no settings to touch.
            Text(
                text = "LAN sync · same WiFi as your desktop JoJo. Sync runs from the Library's Sync now.",
                style = JoJoType.caption,
                color = JoJoColors.InkMuted,
            )

            Spacer(Modifier.height(4.dp))
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                NightGlassButton(
                    text = if (state.saved) "Saved" else "Save",
                    onClick = viewModel::save,
                    enabled = !state.saving,
                )
                if (state.saving) NightSpinner()
                Spacer(Modifier.weight(1f))
                NightGlassButton(text = "Done", onClick = onDismiss)
            }
        }
    }
}

@Composable
private fun NightInput(
    label: String,
    value: String,
    onValueChange: (String) -> Unit,
    secret: Boolean = false,
    hint: String? = null,
) {
    Column {
        Text(label, style = JoJoType.label)
        OutlinedTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = true,
            visualTransformation = if (secret) PasswordVisualTransformation() else androidx.compose.ui.text.input.VisualTransformation.None,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
            textStyle = JoJoType.caption.copy(color = JoJoColors.Ink),
            colors = OutlinedTextFieldDefaults.colors(
                focusedTextColor = JoJoColors.Ink,
                unfocusedTextColor = JoJoColors.Ink,
                focusedBorderColor = JoJoColors.Iris,
                unfocusedBorderColor = JoJoColors.Hairline,
                focusedContainerColor = JoJoColors.GlassFill,
                unfocusedContainerColor = JoJoColors.GlassFill,
                cursorColor = JoJoColors.Iris,
            ),
            shape = androidx.compose.foundation.shape.RoundedCornerShape(JoJoRadius.SM.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(top = 4.dp),
        )
        if (hint != null) {
            Text(hint, style = JoJoType.caption, color = JoJoColors.InkMuted)
        }
    }
}

/**
 * The Remote row: what the pocket link is doing, plus the single **Connect**
 * tap that asks for the BLE runtime permissions (never on launch). When the
 * DinMeter is live it reads its battery so a dying Remote is visible before
 * the commute ends.
 */
@Composable
private fun RemoteSection(remote: RemoteController) {
    val connection by remote.connectionState.collectAsStateWithLifecycle()
    val connected = connection as? RemoteConnectionState.Connected

    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text("Remote", style = JoJoType.body)
            Text(
                text = when (val state = connection) {
                    is RemoteConnectionState.Scanning -> "Scanning for JoJo Remote…"
                    is RemoteConnectionState.Connecting -> "Connecting…"
                    is RemoteConnectionState.Connected ->
                        if (state.batteryPercent != null) {
                            "${state.name} · battery ${state.batteryPercent}%"
                        } else {
                            "${state.name} · connected"
                        }
                    else -> "JoJo Remote · not connected"
                },
                style = JoJoType.caption,
                color = JoJoColors.InkMuted,
            )
        }
        if (connected != null) {
            NightGlassButton(text = "Disconnect", onClick = remote::disconnect)
        } else {
            NightGlassButton(
                text = "Connect Remote",
                onClick = remote::connect,
                enabled = connection !is RemoteConnectionState.Scanning,
            )
        }
    }
}
