import SwiftUI
import JoJoKit

/// **The Mini surface** (~400×280): the compact floating always-on-top
/// player — native `AVPlayerLayer` video, the subtitle overlay on a
/// scrim, and the compact 100LS study bar. Native drag via the window
/// background + the top strip; pill launchers hop to the other surfaces.
public struct MiniSurfaceView: View {

    private let model: MacShellModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: MacShellModel) {
        self.model = model
    }

    private var player: PlayerViewModel { model.player }

    public var body: some View {
        NightGlassSurface(
            elevation: .base,
            cornerRadius: MacSurface.mini.cornerRadius,
            frosted: false,
            shadow: .card
        ) {
            VStack(spacing: 0) {
                // Drag strip + surface switcher (the top 24 px, like the
                // legacy `data-tauri-drag-region`).
                ZStack {
                    WindowDragRegion()
                        .frame(height: 24)
                    HStack(spacing: JoJoSpacing.s2) {
                        IconActionButton(
                            systemImage: "rectangle.grid.1x2",
                            accessibilityLabel: "Back to popover"
                        ) {
                            model.showSurface(.popover)
                        }
                        Spacer()
                        Button("Subtitle bar") {
                            model.showSurface(.subtitleBar)
                        }
                        .buttonStyle(PillButtonStyle())
                    }
                    .padding(.horizontal, JoJoSpacing.s3)
                }

                // Video: the platform player layer, hidden in Audio-only.
                ZStack {
                    Rectangle().fill(JoJoPalette.scrim.color.opacity(0.35))
                    if model.isAudioOnlyActive {
                        VStack(spacing: JoJoSpacing.s2) {
                            Image(systemName: "waveform")
                                .font(.system(size: 28, weight: .medium))
                                .foregroundStyle(JoJoPalette.inkMuted.color)
                            JoJoTypeStyle.caption.apply(to: Text("Audio-only (ghost)"))
                                .foregroundStyle(JoJoPalette.inkMuted.color)
                        }
                    } else {
                        MacVideoLayerView(
                            player: player.playback.player,
                            hidesInAudioOnly: model.isAudioOnlyActive
                        )
                    }

                    // The subtitle line: the brightest element on screen.
                    VStack {
                        Spacer()
                        subtitleLine
                            .padding(.vertical, JoJoSpacing.s2)
                            .padding(.horizontal, JoJoSpacing.s3)
                            .background(
                                RoundedRectangle(cornerRadius: JoJoRadius.sm, style: .continuous)
                                    .fill(JoJoPalette.scrim.color)
                            )
                            .padding(.bottom, JoJoSpacing.s2)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: JoJoRadius.sm, style: .continuous))

                // The compact 100LS bar: Step, Pass, Drill, A–B, Speed,
                // Subtitle mode.
                CompactStudyBar(model: model)
                    .padding(.horizontal, JoJoSpacing.s3)
                    .padding(.vertical, JoJoSpacing.s2)
            }
        }
        .overlay {
            if model.isAnalysisPresented {
                AnalysisCardView(
                    response: player.analysis,
                    isLoading: player.isAnalyzing,
                    errorMessage: player.analysisError,
                    analyzedWord: player.selectedWord,
                    onClose: { model.closeAnalysis() },
                    onRetry: { Task { await model.retryAnalysis() } }
                )
                .padding(JoJoSpacing.s3)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(JoJoMotion.crossfade(reduceMotion: reduceMotion), value: model.isAnalysisPresented)
    }

    @ViewBuilder
    private var subtitleLine: some View {
        let cues = player.targetTrack?.cues ?? []
        if let cueIndex = model.activeCueIndex, cues.indices.contains(cueIndex) {
            SubtitleOverlayView(
                targetCues: cues,
                nativeCues: player.nativeTrack?.cues ?? [],
                mode: player.subtitleMode,
                activeCueIndex: cueIndex,
                currentTime: model.playbackTime,
                tokens: player.tokens(for: cues[cueIndex]),
                selectedWord: player.selectedWord,
                needsWork: player.activeLineNeedsWork,
                onWordTap: { token, cue in model.analyzeWord(token, in: cue) }
            )
            .frame(minHeight: 32)
        }
    }
}

// MARK: - CompactStudyBar

/// The mini player's compact 100LS cockpit — the dense exact controls
/// where the work happens, weightless per `DESIGN.md`. Two hairline
/// rows, every control 28 pt.
struct CompactStudyBar: View {
    let model: MacShellModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var player: PlayerViewModel { model.player }

    var body: some View {
        VStack(spacing: JoJoSpacing.s2) {
            HStack(spacing: JoJoSpacing.s2) {
                IconActionButton(
                    systemImage: model.isPlayingNow ? "pause.fill" : "play.fill",
                    accessibilityLabel: model.isPlayingNow ? "Pause" : "Play"
                ) {
                    model.togglePlayPause()
                }
                stepSelector
                passReadout
                Spacer(minLength: 0)
                drillCluster
                lineSteppers
            }
            HStack(spacing: JoJoSpacing.s2) {
                abLoopCluster
                ratePill
                Spacer(minLength: 0)
                modePill
            }
        }
    }

    // MARK: Step 1–5 (advisory, by hand)

    private var stepSelector: some View {
        HStack(spacing: 3) {
            ForEach(StudyStep.allCases, id: \.rawValue) { candidate in
                let isActive = candidate == player.step
                Button {
                    Task { await player.setStep(candidate) }
                } label: {
                    JoJoTypeStyle.mono.apply(to: Text("\(candidate.rawValue)"))
                        .frame(width: 22, height: 24)
                        .foregroundStyle(isActive ? JoJoPalette.ink.color : JoJoPalette.inkMuted.color)
                        .overlay(
                            RoundedRectangle(cornerRadius: JoJoRadius.xs, style: .continuous)
                                .stroke(isActive ? JoJoPalette.iris.color : JoJoPalette.hairline.color, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Step \(candidate.rawValue): \(candidate.shortLabel)"))
                .accessibilityAddTraits(isActive ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("100LS step"))
    }

    // MARK: Pass n/100 (mono, ±)

    private var passReadout: some View {
        HStack(spacing: 2) {
            Button {
                Task { await player.adjustPass(by: -1) }
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 22, height: 24)
                    .foregroundStyle(JoJoPalette.inkMuted.color)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Decrease pass count"))

            JoJoTypeStyle.mono.apply(to: Text("\(player.passCount)/\(player.passTarget)"))
                .foregroundStyle(JoJoPalette.ink.color)
                .monospacedDigit()
                .frame(minWidth: 52)

            Button {
                Task { await player.adjustPass(by: 1) }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 22, height: 24)
                    .foregroundStyle(JoJoPalette.inkMuted.color)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Increase pass count"))
        }
    }

    // MARK: Drill (Step 4)

    private var drillCluster: some View {
        HStack(spacing: 2) {
            Button {
                _ = player.setDrillMode(!player.isDrillMode)
            } label: {
                Text("Drill")
                    .font(JoJoTypeStyle.caption.font)
                    .frame(height: 24)
                    .padding(.horizontal, 8)
                    .foregroundStyle(JoJoPalette.ink.color)
                    .overlay(
                        RoundedRectangle(cornerRadius: JoJoRadius.xs, style: .continuous)
                            .stroke(
                                player.isDrillMode ? JoJoPalette.iris.color : JoJoPalette.hairline.color,
                                lineWidth: 1
                            )
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Toggle drill mode"))
            .accessibilityAddTraits(player.isDrillMode ? .isSelected : [])

            if player.isDrillMode {
                // Mono-for-Numbers: the live per-line tally.
                JoJoTypeStyle.mono.apply(to: Text("\(player.currentLineDrillCount)"))
                    .foregroundStyle(JoJoPalette.inkMuted.color)
                    .monospacedDigit()
                    .frame(minWidth: 20)
            }
        }
    }

    // MARK: Line steppers (prev / next subtitle line)

    private var lineSteppers: some View {
        HStack(spacing: 2) {
            IconActionButton(
                systemImage: "backward.end.fill",
                accessibilityLabel: "Previous subtitle line"
            ) {
                player.stepToPreviousCue()
            }
            IconActionButton(
                systemImage: "forward.end.fill",
                accessibilityLabel: "Next subtitle line"
            ) {
                player.stepToNextCue()
            }
        }
    }

    // MARK: A–B loop

    private var abLoopCluster: some View {
        let status = player.playback.abLoop.status
        return HStack(spacing: 2) {
            abButton("A", label: "Set A point", isLit: player.playback.abLoop.aTime != nil) {
                player.setAPoint()
            }
            abButton("B", label: "Set B point", isLit: player.playback.abLoop.bTime != nil) {
                player.setBPoint()
            }
            abButton(
                status == .looping ? "∞" : "↻",
                label: status == .looping ? "Stop A–B loop" : "Start A–B loop",
                isLit: status == .looping
            ) {
                player.toggleLooping()
            }
            if status != .idle {
                abButton("✕", label: "Clear A–B loop", isLit: false) {
                    player.clearLoop()
                }
            }
        }
    }

    private func abButton(
        _ glyph: String,
        label: String,
        isLit: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(glyph)
                .font(JoJoTypeStyle.mono.font)
                .frame(width: 24, height: 24)
                .foregroundStyle(JoJoPalette.ink.color)
                .overlay(
                    RoundedRectangle(cornerRadius: JoJoRadius.xs, style: .continuous)
                        .stroke(isLit ? JoJoPalette.iris.color : JoJoPalette.hairline.color, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    // MARK: Rate

    private var ratePill: some View {
        Button {
            model.cycleRate()
        } label: {
            // Mono-for-Numbers: the ticking rate never reflows.
            JoJoTypeStyle.mono.apply(to: Text(String(format: "%.2g×", model.playbackRate)))
                .monospacedDigit()
                .frame(height: 24)
                .padding(.horizontal, 10)
                .foregroundStyle(JoJoPalette.ink.color)
                .overlay(
                    Capsule().stroke(JoJoPalette.hairline.color, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Cycle playback speed"))
    }

    // MARK: Subtitle mode

    private var modePill: some View {
        Button {
            withAnimation(JoJoMotion.hover(reduceMotion: reduceMotion)) {
                player.cycleSubtitleMode()
            }
        } label: {
            Text(player.subtitleMode.label)
                .font(JoJoTypeStyle.caption.font)
                .frame(height: 24)
                .padding(.horizontal, 10)
                .foregroundStyle(JoJoPalette.ink.color)
                .overlay(
                    Capsule().stroke(JoJoPalette.hairline.color, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Cycle subtitle mode"))
    }
}
