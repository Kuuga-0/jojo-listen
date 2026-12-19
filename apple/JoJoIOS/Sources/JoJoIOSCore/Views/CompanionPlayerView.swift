import AVKit
import SwiftUI
import JoJoKit

/// Screen 2 — the pocket 100LS cockpit: the prominent subtitle stage
/// (Off / Native / Target / Dual — tapping any Target word pauses and
/// opens the analysis card), the scrub + transport row (Prev / Play-Pause
/// with the Iris ring when live / Next), JoJoKit's full
/// `LearningControlsView`, and the **Video / Audio** stage toggle
/// (offline video playback vs the clean audio-only pocket surface).
public struct CompanionPlayerView: View {

    private let coordinator: CompanionCoordinator
    private let session: CompanionPlayerSession

    @State private var scrubPosition: Double?
    @State private var isNeedsWorkListPresented = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        coordinator: CompanionCoordinator,
        session: CompanionPlayerSession
    ) {
        self.coordinator = coordinator
        self.session = session
    }

    private var viewModel: PlayerViewModel { session.viewModel }

    public var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().overlay(JoJoPalette.hairline.color)
            stage
            Divider().overlay(JoJoPalette.hairline.color)
            cockpit
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(JoJoPalette.nightBase.color)
        .overlay {
            analysisOverlay
        }
        .sheet(isPresented: $isNeedsWorkListPresented) {
            NeedsWorkListSheet(session: session)
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: JoJoSpacing.s3) {
            IconActionButton(
                systemImage: "chevron.left",
                accessibilityLabel: "Back to library"
            ) {
                coordinator.dismissPlayer()
            }
            JoJoTypeStyle.title.apply(to: Text(viewModel.clip?.fileName ?? ""))
                .foregroundStyle(JoJoPalette.ink.color)
                .lineLimit(1)
            Spacer(minLength: JoJoSpacing.s2)
            remoteStatusPill
            surfaceToggle
            Button {
                isNeedsWorkListPresented = true
            } label: {
                JoJoTypeStyle.caption.apply(
                    to: Text("待加强 · \(viewModel.needsWorkEntries.count)")
                )
            }
            .buttonStyle(PillButtonStyle())
            .disabled(viewModel.needsWorkEntries.isEmpty)
        }
        .padding(.horizontal, JoJoSpacing.s4)
        .padding(.vertical, JoJoSpacing.s3)
    }

    /// The Video / Audio toggle: offline video playback vs the clean
    /// audio-only pocket surface. Active side wears a hairline Iris ring —
    /// never a fill (One Live Moment Rule).
    private var surfaceToggle: some View {
        HStack(spacing: JoJoSpacing.s1) {
            ForEach(CompanionCoordinator.PlayerSurface.allCases, id: \.self) { surface in
                Button {
                    coordinator.setPlayerSurface(surface)
                } label: {
                    Text(surface == .audio ? "Audio" : "Video")
                }
                .buttonStyle(PillButtonStyle(isActive: coordinator.playerSurface == surface))
            }
        }
    }

    /// The JoJo Remote's quiet presence tell: an Iris dot plus battery
    /// percent, ONLY while the BLE link is live — nothing at all while
    /// it isn't (DESIGN.md — quiet by default, Iris for the live moment).
    @ViewBuilder
    private var remoteStatusPill: some View {
        let remote = coordinator.remote
        if remote.isConnected {
            HStack(spacing: JoJoSpacing.s1) {
                Circle()
                    .fill(JoJoPalette.iris.color)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                if let battery = remote.batteryPercent {
                    // Mono-for-Numbers Rule.
                    JoJoTypeStyle.caption.apply(to: Text("\(battery)%"))
                        .monospacedDigit()
                        .foregroundStyle(JoJoPalette.inkMuted.color)
                }
            }
            .padding(.horizontal, JoJoSpacing.s2)
            .padding(.vertical, JoJoSpacing.s1)
            .overlay(
                Capsule().stroke(JoJoPalette.hairline.color, lineWidth: 1)
            )
            .accessibilityLabel(Text("JoJo Remote connected"))
        }
    }

    // MARK: - Stage

    private var stage: some View {
        VStack(spacing: 0) {
            if coordinator.playerSurface == .video {
                // Offline video playback — the Mirror keeps every Clip
                // fully usable with no signal (CONTEXT.md "Mirror").
                VideoPlayer(player: viewModel.playback.player)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(JoJoPalette.scrim.color)
                    .accessibilityLabel(Text("Clip video"))
            } else {
                // The clean audio-only pocket surface: nothing but night
                // glass and the mono clock — audio keeps playing, the
                // subtitle below is the star.
                HStack(spacing: JoJoSpacing.s2) {
                    Image(systemName: "waveform")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(JoJoPalette.inkFaint.color)
                        .accessibilityHidden(true)
                    JoJoTypeStyle.mono.apply(
                        to: Text(
                            "\(CompanionLibraryView.timecode(session.elapsed)) / "
                                + "\(CompanionLibraryView.timecode(session.duration))"
                        )
                    )
                    .foregroundStyle(JoJoPalette.inkMuted.color)
                    .monospacedDigit()
                }
                .padding(.vertical, JoJoSpacing.s4)
            }
            subtitleStage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(
            JoJoMotion.crossfade(reduceMotion: reduceMotion),
            value: coordinator.playerSurface
        )
    }

    /// The prominent subtitle stage — the literal star of the product.
    @ViewBuilder
    private var subtitleStage: some View {
        if viewModel.subtitleMode != .off, session.activeCueIndex != nil {
            SubtitleOverlayView(
                targetCues: viewModel.targetTrack?.cues ?? [],
                nativeCues: viewModel.nativeTrack?.cues ?? [],
                mode: viewModel.subtitleMode,
                activeCueIndex: session.activeCueIndex,
                currentTime: session.elapsed,
                tokens: session.activeCueTokens,
                selectedWord: viewModel.selectedWord,
                needsWork: viewModel.activeLineNeedsWork,
                onWordTap: { token, cue in
                    Task {
                        await viewModel.analyzeWord(token, in: cue)
                    }
                }
            )
            .padding(JoJoSpacing.s4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

    // MARK: - Analysis overlay

    /// Tapping any Target word paused playback in the view model; the
    /// analysis card floats over a scrim so text reads clear.
    @ViewBuilder
    private var analysisOverlay: some View {
        if viewModel.analysis != nil || viewModel.isAnalyzing || viewModel.analysisError != nil {
            AnalysisCardView(
                response: viewModel.analysis,
                isLoading: viewModel.isAnalyzing,
                errorMessage: viewModel.analysisError,
                analyzedWord: viewModel.selectedWord,
                onClose: {
                    viewModel.closeAnalysis()
                },
                onRetry: {
                    Task { await viewModel.retryAnalysis() }
                }
            )
        }
    }

    // MARK: - Cockpit

    private var cockpit: some View {
        VStack(alignment: .leading, spacing: JoJoSpacing.s4) {
            scrubRow
            transportRow
            Divider().overlay(JoJoPalette.hairline.color)
            LearningControlsView(
                step: LearningControlsView.StepInput(
                    step: viewModel.step
                ) { newStep in
                    Task { await viewModel.setStep(newStep) }
                },
                pass: LearningControlsView.PassInput(
                    count: viewModel.passCount,
                    target: viewModel.passTarget
                ) { delta in
                    Task { await viewModel.adjustPass(by: delta) }
                },
                drill: LearningControlsView.DrillInput(
                    isOn: viewModel.isDrillMode,
                    lineDrillCount: viewModel.currentLineDrillCount,
                    onToggle: { on in
                        _ = viewModel.setDrillMode(on)
                    },
                    onAdvance: { session.stepToNextCue() },
                    onRetreat: { session.stepToPreviousCue() }
                ),
                needsWork: LearningControlsView.NeedsWorkInput(
                    isCurrentLineMarked: viewModel.activeLineNeedsWork,
                    entries: viewModel.needsWorkEntries.map { entry in
                        LearningControlsView.NeedsWorkEntry(
                            cueIndex: entry.cueIndex,
                            text: session.cueText(at: entry.cueIndex),
                            drillCount: entry.line.drillCount
                        )
                    },
                    onToggleCurrent: {
                        Task { await viewModel.toggleNeedsWork() }
                    },
                    onSelectEntry: { index in
                        viewModel.seekToCue(index: index)
                    }
                ),
                abLoop: LearningControlsView.AbLoopInput(
                    status: viewModel.playback.abLoop.status,
                    aTime: viewModel.playback.abLoop.aTime,
                    bTime: viewModel.playback.abLoop.bTime,
                    savedLoops: viewModel.abLoops,
                    onSetA: { viewModel.setAPoint() },
                    onSetB: { viewModel.setBPoint() },
                    onToggle: { viewModel.toggleLooping() },
                    onClear: { viewModel.clearLoop() },
                    onSaveCurrent: {
                        Task { await viewModel.saveCurrentLoop(label: nil) }
                    },
                    onRecall: { loop in
                        viewModel.recall(loop: loop)
                    },
                    onDelete: { id in
                        Task { await viewModel.deleteLoop(id: id) }
                    }
                ),
                cyclers: LearningControlsView.CyclerInput(
                    subtitleMode: viewModel.subtitleMode,
                    onCycleSubtitleMode: { viewModel.cycleSubtitleMode() },
                    rate: viewModel.playback.rate,
                    onCycleRate: { viewModel.cycleRate() }
                )
            )
        }
        .padding(JoJoSpacing.s4)
        .background(
            // Night Panel — the most-forward near-solid layer for dense
            // controls (DESIGN.md §4).
            JoJoPalette.nightPanel.color
        )
    }

    // MARK: Scrub

    private var scrubRow: some View {
        VStack(spacing: JoJoSpacing.s2) {
            Slider(
                value: Binding(
                    get: { scrubPosition ?? session.elapsed },
                    set: { scrubPosition = $0 }
                ),
                in: 0...max(session.duration, 0.1),
                onEditingChanged: { editing in
                    if !editing, let target = scrubPosition {
                        session.seek(to: target)
                        scrubPosition = nil
                    }
                }
            )
            .tint(JoJoPalette.irisSoft.color)
            .frame(height: 44)
            .contentShape(Rectangle())
            .accessibilityLabel(Text("Seek position"))

            HStack {
                // Numbers that tick — mono so widths stay stable.
                JoJoTypeStyle.mono.apply(to: Text(CompanionLibraryView.timecode(session.elapsed)))
                    .monospacedDigit()
                Spacer()
                JoJoTypeStyle.mono.apply(to: Text(CompanionLibraryView.timecode(session.duration)))
                    .monospacedDigit()
            }
            .foregroundStyle(JoJoPalette.inkMuted.color)
        }
    }

    // MARK: Transport

    private var transportRow: some View {
        HStack(spacing: JoJoSpacing.s6) {
            transportButton(
                systemImage: "backward.end.fill",
                label: "Previous cue"
            ) {
                session.stepToPreviousCue()
            }

            Button {
                session.togglePlayPause()
            } label: {
                Image(systemName: session.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(JoJoPalette.ink.color)
                    .frame(width: 48, height: 48)
                    .background(
                        Circle().fill(
                            session.isPlaying
                                ? JoJoPalette.irisSoft.color
                                : JoJoPalette.glassFill.color
                        )
                    )
                    .overlay(
                        // The Iris accent when live — a ring, never a
                        // fill, so it never competes with the live
                        // subtitle word (One Live Moment Rule).
                        Circle().stroke(
                            session.isPlaying
                                ? JoJoPalette.iris.color
                                : JoJoPalette.hairline.color,
                            lineWidth: 1
                        )
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(session.isPlaying ? "Pause" : "Play"))

            transportButton(
                systemImage: "forward.end.fill",
                label: "Next cue"
            ) {
                session.stepToNextCue()
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func transportButton(
        systemImage: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(JoJoPalette.ink.color)
                .frame(width: 44, height: 44)
                .background(Circle().fill(JoJoPalette.glassFill.color))
                .overlay(Circle().stroke(JoJoPalette.hairline.color, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }
}

// MARK: - Needs-work sheet

/// The Needs-work (待加强) review sheet — tap a line to jump straight to it.
private struct NeedsWorkListSheet: View {

    let session: CompanionPlayerSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NightGlassSurface(elevation: .panel, cornerRadius: 0, frosted: false) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    SectionLabel("Needs work")
                    Spacer()
                    IconActionButton(
                        systemImage: "xmark",
                        accessibilityLabel: "Close"
                    ) {
                        dismiss()
                    }
                }
                .padding(.horizontal, JoJoSpacing.s4)
                .padding(.vertical, JoJoSpacing.s3)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(session.needsWorkEntries, id: \.cueIndex) { entry in
                            Button {
                                session.seekToCue(index: entry.cueIndex)
                                dismiss()
                            } label: {
                                HStack {
                                    JoJoTypeStyle.body.apply(
                                        to: Text(session.cueText(at: entry.cueIndex))
                                    )
                                    .lineLimit(1)
                                    .foregroundStyle(JoJoPalette.inkMuted.color)
                                    Spacer()
                                    // Mono-for-Numbers Rule.
                                    JoJoTypeStyle.mono.apply(
                                        to: Text("×\(entry.line.drillCount)")
                                    )
                                    .foregroundStyle(JoJoPalette.inkFaint.color)
                                    .monospacedDigit()
                                }
                                .padding(.horizontal, JoJoSpacing.s4)
                                .padding(.vertical, JoJoSpacing.s3)
                                .frame(minHeight: 44)
                                .overlay(alignment: .top) {
                                    Rectangle()
                                        .fill(JoJoPalette.hairline.color)
                                        .frame(height: 1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
