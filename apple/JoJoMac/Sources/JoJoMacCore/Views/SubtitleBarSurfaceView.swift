import SwiftUI
import JoJoKit

/// **The Subtitle-bar surface** (~680×110): the minimal sub-only
/// always-on-top overlay floating over other work apps
/// (`DESIGN.md`'s "night-glass teleprompter"). True click-through when
/// engaged (the panel passes mouse events through); when interactive,
/// the words are tappable and the hairline drag strip repositions the
/// bar.
///
/// The click-through tell: the border swaps to `iris-soft` when
/// passthrough is on — visible state, no text label.
public struct SubtitleBarSurfaceView: View {

    private let model: MacShellModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: MacShellModel) {
        self.model = model
    }

    private var player: PlayerViewModel { model.player }

    public var body: some View {
        VStack(spacing: 0) {
            if model.isAnalysisPresented {
                // The single window grows to host the analysis card; the
                // bar itself stays exactly where it was.
                AnalysisCardView(
                    response: player.analysis,
                    isLoading: player.isAnalyzing,
                    errorMessage: player.analysisError,
                    analyzedWord: player.selectedWord,
                    onClose: { model.closeAnalysis() },
                    onRetry: { Task { await model.retryAnalysis() } }
                )
                .padding(JoJoSpacing.s3)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
            Spacer(minLength: 0)
            barBody
        }
        .animation(JoJoMotion.crossfade(reduceMotion: reduceMotion), value: model.isAnalysisPresented)
    }

    private var barBody: some View {
        NightGlassSurface(
            elevation: .raised,
            cornerRadius: MacSurface.subtitleBar.cornerRadius,
            frosted: false,
            shadow: .card
        ) {
            VStack(spacing: 0) {
                // The subtle hairline drag strip: reposition the bar while
                // interactive (a hairline tick, not a chunky title bar).
                WindowDragRegion()
                    .frame(height: 12)

                HStack(spacing: JoJoSpacing.s3) {
                    transportCluster
                    subtitleLine
                        .frame(maxWidth: .infinity)
                    controlCluster
                }
                .padding(.horizontal, JoJoSpacing.s3)
                .padding(.bottom, JoJoSpacing.s2)
            }
        }
        // The click-through tell: passthrough wears the iris-soft tint.
        .overlay(
            RoundedRectangle(cornerRadius: MacSurface.subtitleBar.cornerRadius, style: .continuous)
                .stroke(
                    model.isClickThrough ? JoJoPalette.irisSoft.color : .clear,
                    lineWidth: 1
                )
        )
    }

    // MARK: - Clusters

    private var transportCluster: some View {
        HStack(spacing: 2) {
            IconActionButton(
                systemImage: model.isPlayingNow ? "pause.fill" : "play.fill",
                accessibilityLabel: model.isPlayingNow ? "Pause" : "Play"
            ) {
                model.togglePlayPause()
            }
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

    @ViewBuilder
    private var subtitleLine: some View {
        let cues = player.targetTrack?.cues ?? []
        if let cueIndex = model.activeCueIndex, cues.indices.contains(cueIndex) {
            // The headline type: the subtitle line is the star of this
            // surface. Words stay tappable while interactive.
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
            .frame(minHeight: 40)
        } else {
            JoJoTypeStyle.headline.apply(to: Text("　"))
                .foregroundStyle(JoJoPalette.inkFaint.color)
                .frame(minHeight: 40)
                .accessibilityHidden(true)
        }
    }

    private var controlCluster: some View {
        HStack(spacing: 2) {
            // Cycle subtitle mode (Off / Native / Target / Dual).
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

            Button {
                model.cycleRate()
            } label: {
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

            // The passthrough toggle — the tell is the border tint.
            Button {
                model.toggleClickThrough()
            } label: {
                Image(systemName: model.isClickThrough ? "hand.point.up.left.fill" : "hand.point.up.left")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 26, height: 24)
                    .foregroundStyle(JoJoPalette.ink.color)
                    .overlay(
                        RoundedRectangle(cornerRadius: JoJoRadius.xs, style: .continuous)
                            .stroke(
                                model.isClickThrough ? JoJoPalette.iris.color : JoJoPalette.hairline.color,
                                lineWidth: 1
                            )
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Toggle click-through"))
            .accessibilityAddTraits(model.isClickThrough ? .isSelected : [])

            IconActionButton(
                systemImage: "rectangle.grid.1x2",
                accessibilityLabel: "Back to popover"
            ) {
                model.showSurface(.popover)
            }
        }
    }
}
