import SwiftUI
import JoJoKit

/// Screen 1 — the synced library ledger: clip rows with Step, Pass
/// progress, Needs-work, and last position; **Sync now** for the LAN
/// mirror; Settings. A quiet ledger, not a grid of cards
/// (`PRODUCT.md` anti-references).
public struct CompanionLibraryView: View {

    private let coordinator: CompanionCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(coordinator: CompanionCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().overlay(JoJoPalette.hairline.color)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(JoJoPalette.nightBase.color)
        .preferredColorScheme(.dark)
        .task {
            await coordinator.reloadLibrary()
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: JoJoSpacing.s3) {
            JoJoTypeStyle.title.apply(to: Text("JoJo Listen"))
                .foregroundStyle(JoJoPalette.ink.color)
            Spacer()
            Button {
                Task { await coordinator.syncNow() }
            } label: {
                HStack(spacing: JoJoSpacing.s2) {
                    if coordinator.isSyncing {
                        // The subtle spinner while the round runs.
                        ProgressView()
                            .controlSize(.small)
                            .tint(JoJoPalette.inkMuted.color)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(JoJoPalette.inkMuted.color)
                            .accessibilityHidden(true)
                    }
                    Text("Sync now")
                }
            }
            .buttonStyle(HairlineButtonStyle())
            .disabled(coordinator.isSyncing)
            .animation(JoJoMotion.crossfade(reduceMotion: reduceMotion), value: coordinator.isSyncing)

            IconActionButton(
                systemImage: "gearshape",
                accessibilityLabel: "Settings"
            ) {
                coordinator.setSettingsPresented(true)
            }
        }
        .padding(.horizontal, JoJoSpacing.s4)
        .padding(.vertical, JoJoSpacing.s3)
    }

    // MARK: - Ledger

    @ViewBuilder
    private var content: some View {
        if coordinator.library.clips.isEmpty && !coordinator.library.isLoading {
            emptyState
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(coordinator.library.clips) { clip in
                        clipRow(clip)
                    }
                }
            }
        }
    }

    /// The quiet empty state that teaches the next step: connect to the
    /// desktop over the same WiFi and mirror the library (ADR-0003).
    private var emptyState: some View {
        VStack(spacing: JoJoSpacing.s4) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(JoJoPalette.inkFaint.color)
                .accessibilityHidden(true)
            JoJoTypeStyle.body.apply(to: Text("No clips on this phone yet."))
                .foregroundStyle(JoJoPalette.ink.color)
            JoJoTypeStyle.caption.apply(
                to: Text(
                    "Connect to the same WiFi as your desktop JoJo, then tap Sync now to mirror your library."
                )
            )
            .multilineTextAlignment(.center)
            .foregroundStyle(JoJoPalette.inkMuted.color)
            .padding(.horizontal, JoJoSpacing.s6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(JoJoSpacing.s6)
    }

    private func clipRow(_ clip: ClipSummary) -> some View {
        Button {
            Task { await coordinator.openClip(clip) }
        } label: {
            HStack(spacing: JoJoSpacing.s3) {
                VStack(alignment: .leading, spacing: JoJoSpacing.s1) {
                    JoJoTypeStyle.body.apply(to: Text(clip.fileName))
                        .foregroundStyle(JoJoPalette.ink.color)
                        .lineLimit(1)
                    JoJoTypeStyle.caption.apply(to: Text(metaLine(clip)))
                        .foregroundStyle(JoJoPalette.inkMuted.color)
                        .lineLimit(1)
                }
                Spacer()
                // Mono-for-Numbers Rule: the Pass counter never reflows.
                JoJoTypeStyle.mono.apply(to: Text("\(clip.passCount)/\(clip.passTarget)"))
                    .foregroundStyle(JoJoPalette.inkMuted.color)
                    .monospacedDigit()
                if clip.needsWorkCount > 0 {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(JoJoPalette.warning.color)
                        .accessibilityLabel(Text("Needs work \(clip.needsWorkCount)"))
                }
            }
            .padding(.horizontal, JoJoSpacing.s4)
            .padding(.vertical, JoJoSpacing.s3)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(JoJoPalette.hairline.color)
                .frame(height: 1)
        }
    }

    private func metaLine(_ clip: ClipSummary) -> String {
        var parts = ["Step \(clip.currentStep.rawValue) · \(clip.currentStep.shortLabel)"]
        if let position = clip.lastPosition, position > 0 {
            parts.append("last \(Self.timecode(position))")
        }
        if clip.needsWorkCount > 0 {
            parts.append("待加强 \(clip.needsWorkCount)")
        }
        return parts.joined(separator: " · ")
    }

    static func timecode(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
