import SwiftUI
import JoJoKit

/// The Settings sheet: JoJoKit's `SettingsView` — LLM base URL, model,
/// Native / Target languages, the Keychain-backed API key, and LAN sync —
/// plus the iOS pocket haptics preference. API keys are captured into a
/// local draft only and committed straight to the `SecretStore` (the OS
/// Keychain); nothing key-shaped is ever persisted elsewhere.
public struct CompanionSettingsSheet: View {

    private let coordinator: CompanionCoordinator
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(coordinator: CompanionCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        @Bindable var settings = coordinator.settings
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: JoJoSpacing.s4) {
                    header
                    SettingsView(
                        apiBaseUrl: $settings.apiBaseUrl,
                        model: $settings.model,
                        nativeLanguage: $settings.nativeLanguage,
                        targetLanguage: $settings.targetLanguage,
                        onCommitSettings: {
                            Task { await settings.save() }
                        },
                        // Display-only bindings: SettingsView never writes
                        // through them — writes flow via the callbacks.
                        hasAPIKey: Binding(
                            get: { settings.hasAPIKey },
                            set: { _ in }
                        ),
                        onCommitAPIKey: { key in
                            Task { await settings.saveAPIKey(key) }
                        },
                        onClearAPIKey: {
                            Task { await settings.clearAPIKey() }
                        },
                        syncStatus: settings.syncStatus,
                        isSyncing: Binding(
                            get: { settings.isSyncing },
                            set: { _ in }
                        ),
                        onSyncNow: {
                            Task { await settings.syncNow() }
                        },
                        errorMessage: settings.errorMessage
                    )
                    hapticsSection
                }
                .padding(JoJoSpacing.s4)
            }
            .background(JoJoPalette.nightBase.color)
        }
        .preferredColorScheme(.dark)
        .task {
            await settings.load()
        }
    }

    private var header: some View {
        HStack {
            JoJoTypeStyle.title.apply(to: Text("Settings"))
                .foregroundStyle(JoJoPalette.ink.color)
            Spacer()
            IconActionButton(
                systemImage: "xmark",
                accessibilityLabel: "Close settings"
            ) {
                dismiss()
            }
        }
    }

    /// The iOS pocket haptics preference — light pulse per line, double
    /// pulse for Needs-work (`CONTEXT.md` "Remote"). Persisted through the
    /// core's settings store; the engine reads it on session start.
    private var hapticsSection: some View {
        VStack(alignment: .leading, spacing: JoJoSpacing.s3) {
            SectionLabel("Pocket haptics")
            Toggle(isOn: hapticsBinding) {
                VStack(alignment: .leading, spacing: JoJoSpacing.s1) {
                    JoJoTypeStyle.body.apply(to: Text("Haptic line cues"))
                        .foregroundStyle(JoJoPalette.ink.color)
                    JoJoTypeStyle.caption.apply(
                        to: Text(
                            "A light pulse as each line starts; a double pulse for Needs-work lines."
                        )
                    )
                    .foregroundStyle(JoJoPalette.inkMuted.color)
                }
            }
            .tint(JoJoPalette.iris.color)
        }
        .padding(.bottom, JoJoSpacing.s3)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(JoJoPalette.hairline.color)
                .frame(height: 1)
                .offset(y: JoJoSpacing.s1)
        }
    }

    private var hapticsBinding: Binding<Bool> {
        Binding(
            get: { coordinator.container.haptics.hapticsEnabled },
            set: { newValue in
                coordinator.container.haptics.hapticsEnabled = newValue
                Task {
                    try? await coordinator.container.core.setSetting(
                        key: CompanionHaptics.settingKey,
                        value: newValue ? "true" : "false"
                    )
                }
            }
        )
    }
}
