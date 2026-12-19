import SwiftUI
import JoJoKit

/// **The Popover surface** (~360×520) — the identity of the app
/// (`DESIGN.md` "Signature: The Popover"): the quiet hairline ledger of
/// Clips, the onboarding banner on first launch, import / sync / now
/// playing, and the settings sub-screen. Anchored beneath the tray icon
/// by `WindowSurfaceController`; dismissed by any outside click.
public struct PopoverSurfaceView: View {

    private let model: MacShellModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: MacShellModel) {
        self.model = model
    }

    public var body: some View {
        NightGlassSurface(
            elevation: .base,
            cornerRadius: MacSurface.popover.cornerRadius,
            frosted: false, // the panel's NSVisualEffectView supplies the real blur
            shadow: .popoverLift
        ) {
            VStack(spacing: 0) {
                if model.showsSettings {
                    settingsScreen
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .trailing)))
                } else {
                    libraryScreen
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .leading)))
                }
            }
        }
        .animation(JoJoMotion.crossfade(reduceMotion: reduceMotion), value: model.showsSettings)
        .padding(.top, Self.notchHeight)
        .overlay(alignment: .top) {
            // The triangular notch ties the popover to the menubar icon.
            PopoverNotchShape()
                .fill(JoJoPalette.nightBase.color)
                .frame(width: 20, height: Self.notchHeight)
                .overlay(
                    PopoverNotchShape()
                        .stroke(JoJoPalette.hairline.color, lineWidth: 1)
                        .frame(width: 20, height: Self.notchHeight)
                )
        }
    }

    /// The notch height — the popover's tie to the menubar icon.
    static let notchHeight: CGFloat = 8

    // MARK: - Library screen

    private var libraryScreen: some View {
        VStack(spacing: 0) {
            HStack(spacing: JoJoSpacing.s2) {
                JoJoTypeStyle.title.apply(to: Text("JoJo Listen"))
                    .foregroundStyle(JoJoPalette.ink.color)
                Spacer()
                Button {
                    withAnimation(JoJoMotion.crossfade(reduceMotion: reduceMotion)) {
                        model.showsSettings = true
                    }
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(JoJoPalette.inkMuted.color)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: JoJoRadius.xs, style: .continuous)
                                .fill(JoJoPalette.glassFill.color)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Settings"))
                IconActionButton(systemImage: "xmark", accessibilityLabel: "Hide popover", action: {
                    model.hideWindow()
                })
            }
            .padding(.horizontal, JoJoSpacing.s4)
            .padding(.top, JoJoSpacing.s3)
            .padding(.bottom, JoJoSpacing.s2)

            if model.isFirstLaunch {
                OnboardingBannerView {
                    Task { await model.markOnboardingShown() }
                }
                .padding(.horizontal, JoJoSpacing.s3)
                .padding(.bottom, JoJoSpacing.s3)
            }

            VStack(alignment: .leading, spacing: JoJoSpacing.s2) {
                SectionLabel("Library")
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if model.library.clips.isEmpty {
                            emptyLibrary
                        } else {
                            ForEach(model.library.clips) { clip in
                                LibraryRow(model: model, clip: clip)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, JoJoSpacing.s3)
            .padding(.bottom, JoJoSpacing.s2)

            VStack(spacing: JoJoSpacing.s2) {
                if model.player.clip != nil {
                    NowPlayingStrip(model: model)
                }
                HStack(spacing: JoJoSpacing.s2) {
                    Button {
                        Task { await model.importClip() }
                    } label: {
                        HStack(spacing: JoJoSpacing.s2) {
                            Image(systemName: "square.and.arrow.down.on.square")
                                .font(.system(size: 14, weight: .medium))
                            Text("Import Clip")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(HairlineButtonStyle(prominent: true))

                    Button {
                        Task { await model.syncNow() }
                    } label: {
                        Text("Sync now")
                    }
                    .buttonStyle(PillButtonStyle())
                    .disabled(model.library.isLoading)
                }
            }
            .padding(.horizontal, JoJoSpacing.s3)
            .padding(.bottom, JoJoSpacing.s3)
        }
    }

    private var emptyLibrary: some View {
        VStack(spacing: JoJoSpacing.s2) {
            JoJoTypeStyle.body.apply(to: Text("No clips yet."))
                .foregroundStyle(JoJoPalette.inkFaint.color)
            JoJoTypeStyle.caption.apply(to: Text("Import to start."))
                .foregroundStyle(JoJoPalette.inkFaint.color)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, JoJoSpacing.s8)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Settings screen

    @ViewBuilder
    private var settingsScreen: some View {
        let settings = model.settings
        ScrollView {
            VStack(spacing: JoJoSpacing.s3) {
                HStack(spacing: JoJoSpacing.s2) {
                    Button {
                        withAnimation(JoJoMotion.crossfade(reduceMotion: reduceMotion)) {
                            model.showsSettings = false
                        }
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(PillButtonStyle())
                    .accessibilityLabel(Text("Back to library"))

                    JoJoTypeStyle.title.apply(to: Text("Settings"))
                        .foregroundStyle(JoJoPalette.ink.color)
                    Spacer()
                }

                SettingsView(
                    apiBaseUrl: Binding(
                        get: { settings.apiBaseUrl },
                        set: { settings.apiBaseUrl = $0 }
                    ),
                    model: Binding(
                        get: { settings.model },
                        set: { settings.model = $0 }
                    ),
                    nativeLanguage: Binding(
                        get: { settings.nativeLanguage },
                        set: { settings.nativeLanguage = $0 }
                    ),
                    targetLanguage: Binding(
                        get: { settings.targetLanguage },
                        set: { settings.targetLanguage = $0 }
                    ),
                    onCommitSettings: { Task { await settings.save() } },
                    hasAPIKey: Binding(
                        get: { settings.hasAPIKey },
                        set: { _ in }
                    ),
                    onCommitAPIKey: { key in Task { await settings.saveAPIKey(key) } },
                    onClearAPIKey: { Task { await settings.clearAPIKey() } },
                    syncStatus: settings.syncStatus,
                    isSyncing: Binding(
                        get: { settings.isSyncing },
                        set: { _ in }
                    ),
                    onSyncNow: { Task { await model.syncNow() } },
                    errorMessage: settings.errorMessage
                )
            }
            .padding(JoJoSpacing.s3)
        }
    }
}

// MARK: - Notch

/// The top-center triangular notch filled `night-base`, hairline-stroked —
/// the popover's tie to the menubar icon (`DESIGN.md`).
struct PopoverNotchShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

// MARK: - LibraryRow

/// One row of the quiet ledger: name at left (`ink-muted` → `ink` on
/// hover), mono meta right-aligned (Step · Pass · needs-work). No card
/// boxing — a 1 px hairline divides rows.
private struct LibraryRow: View {
    let model: MacShellModel
    let clip: ClipSummary
    @State private var isHovering = false

    private var meta: String {
        "S\(clip.currentStep.rawValue) · \(clip.passCount)/\(clip.passTarget)"
    }

    var body: some View {
        Button {
            Task { await model.openClip(clip) }
        } label: {
            HStack(spacing: JoJoSpacing.s3) {
                VStack(alignment: .leading, spacing: 2) {
                    JoJoTypeStyle.body.apply(to: Text(clip.fileName))
                        .foregroundStyle(isHovering ? JoJoPalette.ink.color : JoJoPalette.inkMuted.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: JoJoSpacing.s2)
                // Mono-for-Numbers Rule: the ticking counters never reflow.
                JoJoTypeStyle.mono.apply(to: Text(meta))
                    .foregroundStyle(JoJoPalette.inkMuted.color)
                    .monospacedDigit()
                if clip.needsWorkCount > 0 {
                    HStack(spacing: 2) {
                        Circle()
                            .fill(JoJoPalette.warning.color.opacity(0.75))
                            .frame(width: 4, height: 4)
                        JoJoTypeStyle.mono.apply(to: Text("\(clip.needsWorkCount)"))
                            .foregroundStyle(JoJoPalette.inkMuted.color)
                            .monospacedDigit()
                    }
                    .accessibilityLabel(Text("\(clip.needsWorkCount) lines need work"))
                }
            }
            .frame(minHeight: 36)
            .padding(.horizontal, JoJoSpacing.s3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(JoJoPalette.hairline.color)
                .frame(height: 1)
        }
        .onHover { hovering in
            withAnimation(JoJoMotion.hover(reduceMotion: true)) {
                isHovering = hovering
            }
        }
        .accessibilityLabel(Text("Open clip \(clip.fileName)"))
    }
}

// MARK: - NowPlayingStrip

/// The compact strip when a Clip is active: transport + the two overlay
/// surface launchers + attach-subtitle when no Target track exists.
private struct NowPlayingStrip: View {
    let model: MacShellModel

    private var isPlaying: Bool { model.isPlayingNow }

    var body: some View {
        NightGlassSurface(
            elevation: .panel,
            cornerRadius: JoJoRadius.md,
            frosted: false
        ) {
            VStack(spacing: JoJoSpacing.s2) {
                HStack(spacing: JoJoSpacing.s2) {
                    IconActionButton(
                        systemImage: isPlaying ? "pause.fill" : "play.fill",
                        accessibilityLabel: isPlaying ? "Pause" : "Play"
                    ) {
                        model.togglePlayPause()
                    }
                    JoJoTypeStyle.caption.apply(to: Text(model.player.clip?.fileName ?? ""))
                        .foregroundStyle(JoJoPalette.inkMuted.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                HStack(spacing: JoJoSpacing.s2) {
                    Button("Mini") { model.showSurface(.mini) }
                        .buttonStyle(PillButtonStyle())
                    Button("Subtitle bar") { model.showSurface(.subtitleBar) }
                        .buttonStyle(PillButtonStyle())
                    if model.player.targetTrack == nil {
                        Button("Attach subtitle…") {
                            Task { await model.attachSubtitleForActiveClip() }
                        }
                        .buttonStyle(PillButtonStyle())
                    }
                }
            }
            .padding(.horizontal, JoJoSpacing.s3)
            .padding(.vertical, JoJoSpacing.s2)
        }
    }
}
