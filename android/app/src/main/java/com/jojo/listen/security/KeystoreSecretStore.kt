package com.jojo.listen.security

import android.content.Context
import android.content.SharedPreferences
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey

/**
 * The ONLY home for the LLM API key on Android (the Keychain rule): an
 * [EncryptedSharedPreferences] store whose keys are held by the **Android
 * Keystore** under AES256-GCM. Never SQLite, never plain SharedPreferences,
 * never a config file.
 *
 * [SecretStore] is the seam the ViewModels depend on, so they stay pure-JVM
 * testable (tests inject an in-memory store).
 */
interface SecretStore {
    /** The stored API key, or null when none has been saved. */
    fun readApiKey(): String?

    /** Store the key; pass null to remove it. */
    fun writeApiKey(value: String?)
}

class KeystoreSecretStore(context: Context) : SecretStore {

    private val prefs: SharedPreferences by lazy {
        val masterKey = MasterKey.Builder(context.applicationContext)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build()
        EncryptedSharedPreferences.create(
            context.applicationContext,
            PREFS_FILE,
            masterKey,
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
        )
    }

    override fun readApiKey(): String? = prefs.getString(KEY_API, null)

    override fun writeApiKey(value: String?) {
        prefs.edit().apply {
            if (value.isNullOrBlank()) remove(KEY_API) else putString(KEY_API, value)
        }.apply()
    }

    companion object {
        private const val PREFS_FILE = "jojo_secrets"
        private const val KEY_API = "llm_api_key"
    }
}
