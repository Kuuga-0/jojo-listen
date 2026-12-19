import SwiftUI

/// The Settings surface: LLM endpoint, model, languages, the
/// Keychain-backed API key, and LAN sync. A quiet ledger — hairline
/// sections, no settings-panel sprawl (`PRODUCT.md` anti-references).
///
/// The API key is captured into a local draft only, then committed
/// straight to the `SecretStore` (the OS Keychain). It is never routed
/// through the settings persistence, and nothing key-shaped is ever
/// rendered.
public struct SettingsView: View {

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // LLM endpoint (persisted through the core)
    @Binding private var apiBaseUrl: String
    @Binding private var model: String
    @Binding private var nativeLanguage: String
    @Binding private var targetLanguage: String
    private let onCommitSettings: () -> Void

    // API key (Keychain only)
    @State private var apiKeyDraft = ""
    @Binding private var hasAPIKey: Bool
    private let onCommitAPIKey: (String) -> Void
    private let onClearAPIKey: () -> Void

    // LAN sync
    private let syncStatus: String
    @Binding private var isSyncing: Bool
    private let onSyncNow: () -> Void

    // Errors
    private let errorMessage: String?

    public init(
        apiBaseUrl: Binding<String>,
        model: Binding<String>,
        nativeLanguage: Binding<String>,
        targetLanguage: Binding<String>,
        onCommitSettings: @escaping () -> Void,
        hasAPIKey: Binding<Bool>,
        onCommitAPIKey: @escaping (String) -> Void,
        onClearAPIKey: @escaping () -> Void,
        syncStatus: String,
        isSyncing: Binding<Bool>,
        onSyncNow: @escaping () -> Void,
        errorMessage: String? = nil
    ) {
        self._apiBaseUrl = apiBaseUrl
        self._model = model
        self._nativeLanguage = nativeLanguage
        self._targetLanguage = targetLanguage
        self.onCommitSettings = onCommitSettings
        self._hasAPIKey = hasAPIKey
        self.onCommitAPIKey = onCommitAPIKey
        self.onClearAPIKey = onClearAPIKey
        self.syncStatus = syncStatus
        self._isSyncing = isSyncing
        self.onSyncNow = onSyncNow
        self.errorMessage = errorMessage
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: JoJoSpacing.s4) {
                llmSection
                apiKeySection
                syncSection
                if let errorMessage {
                    JoJoTypeStyle.caption.apply(to: Text(errorMessage))
                        .foregroundStyle(JoJoPalette.error.color)
                }
                saveRow
            }
            .padding(JoJoSpacing.s4)
        }
    }

    // MARK: - LLM

    private var llmSection: some View {
        VStack(alignment: .leading, spacing: JoJoSpacing.s3) {
            SectionLabel("LLM")
            fieldRow(title: "Base URL", hint: "e.g. https://api.openai.com/v1") {
                TextField("Base URL", text: $apiBaseUrl)
                    .glassField()
            }
            fieldRow(title: "Model", hint: nil) {
                TextField("Model", text: $model)
                    .glassField()
            }
            fieldRow(title: "Native language", hint: "Your language — Step 2") {
                TextField("Native language", text: $nativeLanguage)
                    .glassField()
            }
            fieldRow(title: "Target language", hint: "The language you're learning") {
                TextField("Target language", text: $targetLanguage)
                    .glassField()
            }
        }
        .sectionStyle()
    }

    // MARK: - API key (Keychain only)

    private var apiKeySection: some View {
        VStack(alignment: .leading, spacing: JoJoSpacing.s3) {
            SectionLabel("API key")
            SecureField("Paste key", text: $apiKeyDraft)
                .glassField()
            HStack(spacing: JoJoSpacing.s2) {
                Button {
                    onCommitAPIKey(apiKeyDraft)
                    apiKeyDraft = ""
                } label: {
                    Text("Save to Keychain")
                }
                .buttonStyle(HairlineButtonStyle())
                .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if hasAPIKey {
                    Button(action: onClearAPIKey) {
                        Text("Clear")
                    }
                    .buttonStyle(HairlineButtonStyle(prominent: false))
                }
            }
            HStack(spacing: JoJoSpacing.s1) {
                Image(systemName: "lock")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(JoJoPalette.success.color)
                    .accessibilityHidden(true)
                JoJoTypeStyle.caption.apply(
                    to: Text(
                        hasAPIKey
                            ? "Saved in your Keychain — nowhere else."
                            : "Lives in your OS Keychain, never in the database."
                    )
                )
                .foregroundStyle(JoJoPalette.inkMuted.color)
            }
        }
        .sectionStyle()
    }

    // MARK: - LAN sync

    private var syncSection: some View {
        VStack(alignment: .leading, spacing: JoJoSpacing.s3) {
            SectionLabel("LAN sync")
            HStack {
                JoJoTypeStyle.caption.apply(to: Text(syncStatus))
                    .foregroundStyle(JoJoPalette.inkMuted.color)
                Spacer()
                Button(action: onSyncNow) {
                    if isSyncing {
                        HStack(spacing: JoJoSpacing.s1) {
                            ProgressView()
                                .tint(JoJoPalette.inkMuted.color)
                            Text("Syncing…")
                        }
                    } else {
                        Text("Sync now")
                    }
                }
                .buttonStyle(HairlineButtonStyle())
                .disabled(isSyncing)
                .animation(JoJoMotion.crossfade(reduceMotion: reduceMotion), value: isSyncing)
            }
            JoJoTypeStyle.caption.apply(
                to: Text("Peers over the same WiFi — local-first, no server, no account.")
            )
            .foregroundStyle(JoJoPalette.inkFaint.color)
        }
        .sectionStyle()
    }

    private var saveRow: some View {
        HStack {
            Spacer()
            Button(action: onCommitSettings) {
                Text("Save")
            }
            .buttonStyle(HairlineButtonStyle())
        }
    }

    // MARK: - Helpers

    private func fieldRow<Content: View>(
        title: String,
        hint: String?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: JoJoSpacing.s1) {
            JoJoTypeStyle.caption.apply(to: Text(title))
                .foregroundStyle(JoJoPalette.inkMuted.color)
            content()
            if let hint {
                JoJoTypeStyle.caption.apply(to: Text(hint))
                    .foregroundStyle(JoJoPalette.inkFaint.color)
            }
        }
    }
}

// MARK: - Section styling

private extension View {
    /// A hairline-divided section — quiet ledger rhythm, no card boxing.
    func sectionStyle() -> some View {
        self
            .padding(.bottom, JoJoSpacing.s3)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(JoJoPalette.hairline.color)
                    .frame(height: 1)
                    .offset(y: JoJoSpacing.s1)
            }
    }
}
