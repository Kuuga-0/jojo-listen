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
                    remoteSection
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

    // MARK: - JoJo Remote (BLE)

    /// The restrained night-glass Remote section: a quiet status dot +
    /// line, battery % while linked, Connect / Disconnect, and the
    /// persisted auto-connect toggle (`CONTEXT.md` "Remote" — the
    /// hands-free M5Stack DinMeter).
    private var remoteSection: some View {
        let remote = coordinator.remote
        return VStack(alignment: .leading, spacing: JoJoSpacing.s3) {
            SectionLabel("JoJo Remote")
            HStack(spacing: JoJoSpacing.s2) {
                Circle()
                    .fill(remoteStatusColor)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: JoJoSpacing.s1) {
                    JoJoTypeStyle.body.apply(to: Text(remoteStatusTitle))
                        .foregroundStyle(JoJoPalette.ink.color)
                    JoJoTypeStyle.caption.apply(to: Text(remoteStatusCaption))
                        .foregroundStyle(JoJoPalette.inkMuted.color)
                }
                Spacer()
                if let battery = remote.batteryPercent, remote.isConnected {
                    // Mono-for-Numbers Rule.
                    JoJoTypeStyle.mono.apply(to: Text("\(battery)%"))
                        .monospacedDigit()
                        .foregroundStyle(JoJoPalette.inkMuted.color)
                }
            }
            remoteActionButton
            Toggle(isOn: remoteAutoConnectBinding) {
                VStack(alignment: .leading, spacing: JoJoSpacing.s1) {
                    JoJoTypeStyle.body.apply(to: Text("Auto-connect"))
                        .foregroundStyle(JoJoPalette.ink.color)
                    JoJoTypeStyle.caption.apply(
                        to: Text(
                            "Reconnect to the JoJo Remote automatically — hands-free controls stay ready."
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

    /// The dot: Iris while linked (the one live accent), soft Iris while
    /// scanning / connecting, a hairline hint while away.
    private var remoteStatusColor: Color {
        switch coordinator.remote.connectionState {
        case .connected:
            return JoJoPalette.iris.color
        case .scanning, .connecting:
            return JoJoPalette.irisSoft.color
        case .disconnected:
            return JoJoPalette.hairline.color
        }
    }

    private var remoteStatusTitle: String {
        switch coordinator.remote.connectionState {
        case .disconnected:
            return "Not connected"
        case .scanning:
            return "Scanning…"
        case .connecting:
            return "Connecting…"
        case .connected(let name, _):
            return name
        }
    }

    private var remoteStatusCaption: String {
        switch coordinator.remote.connectionState {
        case .disconnected:
            return "The M5Stack DinMeter gives hands-free controls while the phone stays pocketed."
        case .scanning:
            return "Wake the JoJo Remote nearby — it appears on its own."
        case .connecting:
            return "Waking the JoJo Remote…"
        case .connected:
            return "Hands-free controls live — rotary dial and buttons work from your pocket."
        }
    }

    @ViewBuilder
    private var remoteActionButton: some View {
        switch coordinator.remote.connectionState {
        case .connected:
            Button("Disconnect") {
                coordinator.remote.disconnectNow()
            }
            .buttonStyle(PillButtonStyle())
        case .scanning, .connecting:
            Button("Stop") {
                coordinator.remote.disconnectNow()
            }
            .buttonStyle(PillButtonStyle())
        case .disconnected:
            Button("Connect") {
                coordinator.remote.connectNow()
            }
            .buttonStyle(PillButtonStyle())
        }
    }

    private var remoteAutoConnectBinding: Binding<Bool> {
        Binding(
            get: { coordinator.remote.autoConnect },
            set: { newValue in
                Task { await coordinator.remote.setAutoConnect(newValue) }
            }
        )
    }
}
