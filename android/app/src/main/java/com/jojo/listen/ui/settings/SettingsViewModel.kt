package com.jojo.listen.ui.settings

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.jojo.listen.core.JoJoCoreClient
import com.jojo.listen.core.SettingsKeys
import com.jojo.listen.security.SecretStore
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/**
 * The Settings sheet's state. The API key is deliberately NOT part of
 * [SettingsUiState.settingsKeysToPersist] — it travels only through the
 * [SecretStore] (Android Keystore on device) and never through the settings
 * table, SQLite, or plain prefs.
 */
data class SettingsUiState(
    val baseUrl: String = "https://api.openai.com/v1",
    val model: String = "gpt-4o-mini",
    val nativeLanguage: String = "Chinese",
    val targetLanguage: String = "English",
    /** Masked presence indicator: the key itself never renders. */
    val hasApiKey: Boolean = false,
    val apiKeyField: String = "",
    val hapticsEnabled: Boolean = true,
    val loading: Boolean = true,
    val saving: Boolean = false,
    /** Quiet one-shot "Saved" for the sheet to consume. */
    val saved: Boolean = false,
)

class SettingsViewModel(
    private val client: JoJoCoreClient,
    private val secrets: SecretStore,
) : ViewModel() {

    private val _state = MutableStateFlow(SettingsUiState())
    val state: StateFlow<SettingsUiState> = _state.asStateFlow()

    init {
        load()
    }

    private fun load() {
        viewModelScope.launch {
            try {
                val baseUrl = client.getSetting(SettingsKeys.LLM_API_URL) ?: "https://api.openai.com/v1"
                val model = client.getSetting(SettingsKeys.LLM_MODEL) ?: "gpt-4o-mini"
                val native = client.getSetting(SettingsKeys.NATIVE_LANGUAGE) ?: "Chinese"
                val target = client.getSetting(SettingsKeys.TARGET_LANGUAGE) ?: "English"
                val haptics = client.getSetting(SettingsKeys.HAPTICS_ENABLED) != "false"
                _state.update {
                    it.copy(
                        baseUrl = baseUrl,
                        model = model,
                        nativeLanguage = native,
                        targetLanguage = target,
                        hapticsEnabled = haptics,
                        hasApiKey = !secrets.readApiKey().isNullOrBlank(),
                        loading = false,
                    )
                }
            } catch (error: Exception) {
                _state.update { it.copy(loading = false) }
            }
        }
    }

    fun updateBaseUrl(value: String) = _state.update { it.copy(baseUrl = value) }
    fun updateModel(value: String) = _state.update { it.copy(model = value) }
    fun updateNativeLanguage(value: String) = _state.update { it.copy(nativeLanguage = value) }
    fun updateTargetLanguage(value: String) = _state.update { it.copy(targetLanguage = value) }

    /** Typing into the key field; stored only on save (and only in Keystore). */
    fun updateApiKeyField(value: String) =
        _state.update { it.copy(apiKeyField = value, hasApiKey = value.isNotBlank()) }

    fun toggleHaptics() = _state.update { it.copy(hapticsEnabled = !it.hapticsEnabled) }

    fun save() {
        if (_state.value.saving) return
        viewModelScope.launch {
            _state.update { it.copy(saving = true) }
            try {
                client.setSetting(SettingsKeys.LLM_API_URL, _state.value.baseUrl.trim())
                client.setSetting(SettingsKeys.LLM_MODEL, _state.value.model.trim())
                client.setSetting(SettingsKeys.NATIVE_LANGUAGE, _state.value.nativeLanguage.trim())
                client.setSetting(SettingsKeys.TARGET_LANGUAGE, _state.value.targetLanguage.trim())
                client.setSetting(
                    SettingsKeys.HAPTICS_ENABLED,
                    if (_state.value.hapticsEnabled) "true" else "false",
                )
                // Keystore only — pass null when the field was cleared.
                secrets.writeApiKey(_state.value.apiKeyField.ifBlank { null })
                _state.update {
                    it.copy(
                        saving = false,
                        saved = true,
                        hasApiKey = _state.value.apiKeyField.isNotBlank(),
                        apiKeyField = "",
                    )
                }
            } catch (error: Exception) {
                _state.update { it.copy(saving = false) }
            }
        }
    }

    fun consumeSaved() = _state.update { it.copy(saved = false) }
}

/** In-memory SecretStore for previews and tests. */
class InMemorySecretStore(initialKey: String? = null) : SecretStore {
    private var key: String? = initialKey
    override fun readApiKey(): String? = key
    override fun writeApiKey(value: String?) {
        key = value
    }
}
