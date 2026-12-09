import Foundation
import Observation

/// The Settings surface: LLM endpoint, languages, the Keychain-backed API
/// key, and LAN sync status. Settings persist through the core; the API
/// key persists **only** through `SecretStore` (the OS Keychain) — it
/// never flows into the settings store, SQLite, or logs.
@MainActor
@Observable
public final class SettingsViewModel {

    public static let apiBaseUrlKey = "api_base_url"
    public static let modelKey = "model"
    public static let nativeLanguageKey = "native_language"
    public static let targetLanguageKey = "target_language"

    public var apiBaseUrl = ""
    public var model = ""
    public var nativeLanguage = ""
    public var targetLanguage = ""

    public private(set) var hasAPIKey = false
    public private(set) var isSaving = false
    public private(set) var isSyncing = false
    public private(set) var lastSyncOutcome: SyncRoundOutcome?
    public private(set) var toast: ToastMessage?
    public private(set) var errorMessage: String?

    private let core: any JoJoCoreClient
    private let secrets: any SecretStore

    public init(core: any JoJoCoreClient, secrets: any SecretStore) {
        self.core = core
        self.secrets = secrets
    }

    // MARK: - Load / save

    public func load() async {
        do {
            apiBaseUrl = try await core.getSetting(key: Self.apiBaseUrlKey) ?? Self.defaultBaseURL
            model = try await core.getSetting(key: Self.modelKey) ?? Self.defaultModel
            nativeLanguage = try await core.getSetting(key: Self.nativeLanguageKey) ?? ""
            targetLanguage = try await core.getSetting(key: Self.targetLanguageKey) ?? ""
        } catch {
            errorMessage = "Couldn't load settings."
        }
        hasAPIKey = hasStoredAPIKey()
    }

    public static let defaultBaseURL = "https://api.openai.com/v1"
    public static let defaultModel = "gpt-4o-mini"

    /// Persists the endpoint configuration (never the API key).
    public func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            try await core.setSetting(key: Self.apiBaseUrlKey, value: apiBaseUrl)
            try await core.setSetting(key: Self.modelKey, value: model)
            try await core.setSetting(key: Self.nativeLanguageKey, value: nativeLanguage)
            try await core.setSetting(key: Self.targetLanguageKey, value: targetLanguage)
            errorMessage = nil
        } catch {
            errorMessage = "Couldn't save settings."
        }
    }

    // MARK: - API key (Keychain only)

    /// Saves the API key into the OS Keychain — the one and only home for
    /// key material. Trimming an empty value clears the stored key.
    public func saveAPIKey(_ rawKey: String) async {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if key.isEmpty {
                try secrets.deleteAPIKey()
                hasAPIKey = false
            } else {
                try secrets.saveAPIKey(key)
                hasAPIKey = true
            }
            errorMessage = nil
        } catch {
            errorMessage = "Couldn't reach the Keychain."
        }
    }

    public func clearAPIKey() async {
        do {
            try secrets.deleteAPIKey()
            hasAPIKey = false
        } catch {
            errorMessage = "Couldn't reach the Keychain."
        }
    }

    private func hasStoredAPIKey() -> Bool {
        guard let key = try? secrets.loadAPIKey() else { return false }
        return !key.isEmpty
    }

    /// The transient `LlmConfig` for one request. The key is read from the
    /// Keychain and never persisted anywhere by this call.
    public func currentConfig() -> LlmConfig {
        let storedKey = try? secrets.loadAPIKey()
        return LlmConfig(
            apiBaseUrl: apiBaseUrl.isEmpty ? Self.defaultBaseURL : apiBaseUrl,
            model: model.isEmpty ? Self.defaultModel : model,
            apiKey: storedKey ?? "",
            nativeLanguage: nativeLanguage,
            targetLanguage: targetLanguage
        )
    }

    // MARK: - LAN sync

    /// Quiet status line for the sync row.
    public var syncStatus: String {
        if isSyncing { return "Syncing…" }
        if let outcome = lastSyncOutcome { return outcome.summary }
        return "Not synced yet."
    }

    public func syncNow() async {
        isSyncing = true
        defer { isSyncing = false }
        do {
            let outcome = try await core.syncNow()
            lastSyncOutcome = outcome
            toast = ToastMessage(
                kind: outcome.hadError ? .error : .info,
                message: outcome.summary
            )
        } catch {
            toast = ToastMessage(kind: .error, message: "Sync failed.")
        }
    }

    public func dismissToast() {
        toast = nil
    }
}
