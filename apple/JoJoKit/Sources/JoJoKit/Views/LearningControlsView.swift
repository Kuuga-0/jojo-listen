import SwiftUI

/// The 100LS cockpit: the Step 1–5 selector, the Pass `n / 100` counter
/// with manual ±, the Drill toggle with its per-line tally, the
/// Needs-work mark and review list, the A–B loop controls with saved
/// loops, and the rate / subtitle-mode cyclers.
///
/// Quiet rows, hairline-divided, never boxed — a control ledger, not a
/// dashboard (`PRODUCT.md` anti-references).
public struct LearningControlsView: View {

    // MARK: - Inputs

    public struct StepInput {
        public let step: StudyStep
        public let onChoose: (StudyStep) -> Void
        public init(step: StudyStep, onChoose: @escaping (StudyStep) -> Void) {
            self.step = step
            self.onChoose = onChoose
        }
    }

    public struct PassInput {
        public let count: Int
        public let target: Int
        /// Manual ± correction (negative decrements).
        public let onAdjust: (Int) -> Void
        public init(count: Int, target: Int, onAdjust: @escaping (Int) -> Void) {
            self.count = count
            self.target = target
            self.onAdjust = onAdjust
        }
    }

    public struct DrillInput {
        public let isOn: Bool
        /// The per-line tally of the locked drill line (0 when off).
        public let lineDrillCount: Int
        public let onToggle: (Bool) -> Void
        public let onAdvance: () -> Void
        public let onRetreat: () -> Void
        public init(
            isOn: Bool,
            lineDrillCount: Int,
            onToggle: @escaping (Bool) -> Void,
            onAdvance: @escaping () -> Void,
            onRetreat: @escaping () -> Void
        ) {
            self.isOn = isOn
            self.lineDrillCount = lineDrillCount
            self.onToggle = onToggle
            self.onAdvance = onAdvance
            self.onRetreat = onRetreat
        }
    }

    public struct NeedsWorkEntry: Identifiable, Equatable, Sendable {
        public let cueIndex: Int
        public let text: String
        public let drillCount: Int
        public var id: Int { cueIndex }
        public init(cueIndex: Int, text: String, drillCount: Int) {
            self.cueIndex = cueIndex
            self.text = text
            self.drillCount = drillCount
        }
    }

    public struct NeedsWorkInput {
        public let isCurrentLineMarked: Bool
        public let entries: [NeedsWorkEntry]
        public let onToggleCurrent: () -> Void
        public let onSelectEntry: (Int) -> Void
        public init(
            isCurrentLineMarked: Bool,
            entries: [NeedsWorkEntry],
            onToggleCurrent: @escaping () -> Void,
            onSelectEntry: @escaping (Int) -> Void
        ) {
            self.isCurrentLineMarked = isCurrentLineMarked
            self.entries = entries
            self.onToggleCurrent = onToggleCurrent
            self.onSelectEntry = onSelectEntry
        }
    }

    public struct AbLoopInput {
        public let status: AbLoopStatus
        public let aTime: Double?
        public let bTime: Double?
        public let savedLoops: [AbLoop]
        public let onSetA: () -> Void
        public let onSetB: () -> Void
        public let onToggle: () -> Void
        public let onClear: () -> Void
        public let onSaveCurrent: () -> Void
        public let onRecall: (AbLoop) -> Void
        public let onDelete: (Int) -> Void
        public init(
            status: AbLoopStatus,
            aTime: Double?,
            bTime: Double?,
            savedLoops: [AbLoop],
            onSetA: @escaping () -> Void,
            onSetB: @escaping () -> Void,
            onToggle: @escaping () -> Void,
            onClear: @escaping () -> Void,
            onSaveCurrent: @escaping () -> Void,
            onRecall: @escaping (AbLoop) -> Void,
            onDelete: @escaping (Int) -> Void
        ) {
            self.status = status
            self.aTime = aTime
            self.bTime = bTime
            self.savedLoops = savedLoops
            self.onSetA = onSetA
            self.onSetB = onSetB
            self.onToggle = onToggle
            self.onClear = onClear
            self.onSaveCurrent = onSaveCurrent
            self.onRecall = onRecall
            self.onDelete = onDelete
        }
    }

    public struct CyclerInput {
        public let subtitleMode: SubtitleMode
        public let onCycleSubtitleMode: () -> Void
        public let rate: Double
        public let onCycleRate: () -> Void
        public init(
            subtitleMode: SubtitleMode,
            onCycleSubtitleMode: @escaping () -> Void,
            rate: Double,
            onCycleRate: @escaping () -> Void
        ) {
            self.subtitleMode = subtitleMode
            self.onCycleSubtitleMode = onCycleSubtitleMode
            self.rate = rate
            self.onCycleRate = onCycleRate
        }
    }

    // MARK: - State

    private let stepInput: StepInput
    private let passInput: PassInput
    private let drillInput: DrillInput
    private let needsWorkInput: NeedsWorkInput
    private let abLoopInput: AbLoopInput
    private let cyclerInput: CyclerInput

    @State private var isNeedsWorkListPresented = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        step: StepInput,
        pass: PassInput,
        drill: DrillInput,
        needsWork: NeedsWorkInput,
        abLoop: AbLoopInput,
        cyclers: CyclerInput
    ) {
        self.stepInput = step
        self.passInput = pass
        self.drillInput = drill
        self.needsWorkInput = needsWork
        self.abLoopInput = abLoop
        self.cyclerInput = cyclers
    }

    // MARK: - Body

    public var body: some View {
        VStack(alignment: .leading, spacing: JoJoSpacing.s3) {
            stepRow
            passRow
            cyclerRow
            drillRow
            needsWorkRow
            abLoopRow
            if !abLoopInput.savedLoops.isEmpty {
                savedLoopsRow
            }
        }
        .animation(JoJoMotion.crossfade(reduceMotion: reduceMotion), value: drillInput.isOn)
    }

    // MARK: - Step selector (1…5, advisory)

    private var stepRow: some View {
        VStack(alignment: .leading, spacing: JoJoSpacing.s2) {
            HStack(spacing: JoJoSpacing.s2) {
                SectionLabel("100LS")
                JoJoTypeStyle.caption.apply(to: Text("· \(stepInput.step.shortLabel)"))
                    .foregroundStyle(JoJoPalette.inkMuted.color)
            }
            HStack(spacing: JoJoSpacing.s2) {
                ForEach(StudyStep.allCases, id: \.rawValue) { candidate in
                    stepDot(candidate)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("100LS step"))
    }

    private func stepDot(_ candidate: StudyStep) -> some View {
        let isActive = candidate == stepInput.step
        return Button {
            stepInput.onChoose(candidate)
        } label: {
            JoJoTypeStyle.mono.apply(to: Text("\(candidate.rawValue)"))
                .frame(maxWidth: .infinity)
                .frame(minHeight: 28)
                .foregroundStyle(isActive ? JoJoPalette.ink.color : JoJoPalette.inkMuted.color)
                .background(
                    RoundedRectangle(cornerRadius: JoJoRadius.xs, style: .continuous)
                        .fill(.clear)
                )
                .overlay(
                    // The active Step wears a hairline Iris ring — never a
                    // fill, so it never competes with the live subtitle word.
                    RoundedRectangle(cornerRadius: JoJoRadius.xs, style: .continuous)
                        .stroke(
                            isActive ? JoJoPalette.iris.color : JoJoPalette.hairline.color,
                            lineWidth: 1
                        )
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Step \(candidate.rawValue): \(candidate.shortLabel)"))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    // MARK: - Pass n / 100

    private var passRow: some View {
        VStack(alignment: .leading, spacing: JoJoSpacing.s2) {
            HStack {
                JoJoTypeStyle.caption.apply(to: Text("Pass"))
                    .foregroundStyle(JoJoPalette.inkMuted.color)
                Spacer()
                HStack(spacing: JoJoSpacing.s2) {
                    passButton("minus", label: "Decrease pass count") {
                        passInput.onAdjust(-1)
                    }
                    // Mono-for-Numbers Rule: the counter never reflows.
                    JoJoTypeStyle.mono.apply(to: Text("\(passInput.count) / \(passInput.target)"))
                        .foregroundStyle(JoJoPalette.ink.color)
                        .monospacedDigit()
                        .frame(minWidth: 64)
                    passButton("plus", label: "Increase pass count") {
                        passInput.onAdjust(1)
                    }
                }
            }
            // The 1 px data-texture progress underlay — not a bar, not a card.
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle().fill(JoJoPalette.hairline.color)
                    Rectangle()
                        .fill(JoJoPalette.irisSoft.color)
                        .frame(width: proxy.size.width * passFraction)
                }
            }
            .frame(height: 1)
            .accessibilityHidden(true)
        }
    }

    private var passFraction: CGFloat {
        let target = max(1, passInput.target)
        return min(1, max(0, CGFloat(passInput.count) / CGFloat(target)))
    }

    private func passButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(JoJoPalette.ink.color)
                .frame(width: 20, height: 20)
                .overlay(
                    RoundedRectangle(cornerRadius: JoJoRadius.xs, style: .continuous)
                        .stroke(JoJoPalette.hairline.color, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .disabled(icon == "minus" && passInput.count <= 0)
        .accessibilityLabel(Text(label))
    }

    // MARK: - Cyclers (subtitle mode & rate)

    private var cyclerRow: some View {
        HStack(spacing: JoJoSpacing.s2) {
            Button {
                cyclerInput.onCycleSubtitleMode()
            } label: {
                Text("Subs · \(cyclerInput.subtitleMode.label)")
            }
            .buttonStyle(PillButtonStyle())

            Button {
                cyclerInput.onCycleRate()
            } label: {
                JoJoTypeStyle.mono.apply(to: Text(String(format: "%.2g×", cyclerInput.rate)))
            }
            .buttonStyle(PillButtonStyle())
        }
    }

    // MARK: - Drill (Step-4 shadowing)

    private var drillRow: some View {
        HStack(spacing: JoJoSpacing.s2) {
            Button {
                drillInput.onToggle(!drillInput.isOn)
            } label: {
                Text("Drill")
            }
            .buttonStyle(PillButtonStyle(isActive: drillInput.isOn))

            if drillInput.isOn {
                JoJoTypeStyle.mono.apply(to: Text("×\(drillInput.lineDrillCount)"))
                    .foregroundStyle(JoJoPalette.inkMuted.color)
                    .monospacedDigit()

                Spacer()

                Button {
                    drillInput.onRetreat()
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(PillButtonStyle())
                .accessibilityLabel(Text("Previous drill line"))

                Button {
                    drillInput.onAdvance()
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(PillButtonStyle())
                .accessibilityLabel(Text("Next drill line"))
            } else {
                Spacer()
                JoJoTypeStyle.caption.apply(to: Text("Loops the active line."))
                    .foregroundStyle(JoJoPalette.inkFaint.color)
            }
        }
    }

    // MARK: - Needs-work (待加强)

    private var needsWorkRow: some View {
        HStack(spacing: JoJoSpacing.s2) {
            Button {
                needsWorkInput.onToggleCurrent()
            } label: {
                Label(
                    needsWorkInput.isCurrentLineMarked ? "Marked" : "Mark line",
                    systemImage: needsWorkInput.isCurrentLineMarked ? "bookmark.fill" : "bookmark"
                )
            }
            .buttonStyle(PillButtonStyle(isActive: needsWorkInput.isCurrentLineMarked))

            Spacer()

            if !needsWorkInput.entries.isEmpty {
                Button {
                    isNeedsWorkListPresented.toggle()
                } label: {
                    // 待加强 — the learner-set review list.
                    JoJoTypeStyle.caption.apply(to: Text("待加强 · \(needsWorkInput.entries.count)"))
                }
                .buttonStyle(PillButtonStyle())
            }
        }
        .floatingPanel(isPresented: $isNeedsWorkListPresented) {
            needsWorkList
        }
    }

    private var needsWorkList: some View {
        NightGlassSurface(elevation: .panel, cornerRadius: JoJoRadius.md, frosted: true, shadow: .card) {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel("Needs work")
                    .padding(.bottom, JoJoSpacing.s2)
                Divider().overlay(JoJoPalette.hairline.color)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(needsWorkInput.entries) { entry in
                            Button {
                                needsWorkInput.onSelectEntry(entry.cueIndex)
                            } label: {
                                HStack {
                                    JoJoTypeStyle.body.apply(to: Text(entry.text))
                                        .lineLimit(1)
                                        .foregroundStyle(JoJoPalette.inkMuted.color)
                                    Spacer()
                                    JoJoTypeStyle.mono.apply(to: Text("×\(entry.drillCount)"))
                                        .foregroundStyle(JoJoPalette.inkFaint.color)
                                        .monospacedDigit()
                                }
                                .padding(.vertical, JoJoSpacing.s2)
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
                .frame(maxHeight: 240)
            }
            .padding(JoJoSpacing.s3)
            .frame(minWidth: 260)
        }
    }

    // MARK: - A–B loop

    private var abLoopRow: some View {
        VStack(alignment: .leading, spacing: JoJoSpacing.s2) {
            HStack(spacing: JoJoSpacing.s2) {
                Button(action: abLoopInput.onSetA) {
                    Text("A")
                        .monospaced()
                }
                .buttonStyle(PillButtonStyle())

                Button(action: abLoopInput.onSetB) {
                    Text("B")
                        .monospaced()
                }
                .buttonStyle(PillButtonStyle())

                Button(action: abLoopInput.onToggle) {
                    Text(abLoopInput.status == .looping ? "Looping" : "Loop")
                }
                .buttonStyle(PillButtonStyle(isActive: abLoopInput.status == .looping))
                .disabled(abLoopInput.status == .idle)

                Button(action: abLoopInput.onClear) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(PillButtonStyle())
                .accessibilityLabel(Text("Clear loop"))

                Spacer()

                if abLoopInput.status != .idle, abLoopInput.aTime != nil, abLoopInput.bTime != nil {
                    Button(action: abLoopInput.onSaveCurrent) {
                        Text("Save")
                    }
                    .buttonStyle(PillButtonStyle())
                }
            }
            if let a = abLoopInput.aTime {
                // A–B timestamps are numbers that may change — mono.
                JoJoTypeStyle.mono.apply(
                    to: Text("\(timecode(a)) – \(abLoopInput.bTime.map(timecode) ?? "…")")
                )
                .foregroundStyle(JoJoPalette.inkFaint.color)
            }
        }
    }

    private var savedLoopsRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel("Saved loops")
                .padding(.bottom, JoJoSpacing.s1)
            ForEach(abLoopInput.savedLoops) { loop in
                HStack(spacing: JoJoSpacing.s2) {
                    Button {
                        abLoopInput.onRecall(loop)
                    } label: {
                        JoJoTypeStyle.mono.apply(
                            to: Text("\(timecode(loop.startTime)) – \(timecode(loop.endTime))")
                        )
                        .foregroundStyle(JoJoPalette.inkMuted.color)
                    }
                    .buttonStyle(.plain)
                    if let label = loop.label {
                        JoJoTypeStyle.caption.apply(to: Text(label))
                            .foregroundStyle(JoJoPalette.inkMuted.color)
                    }
                    Spacer()
                    IconActionButton(
                        systemImage: "trash",
                        accessibilityLabel: "Delete loop",
                        action: { abLoopInput.onDelete(loop.id) }
                    )
                }
                .padding(.vertical, JoJoSpacing.s1)
                .overlay(alignment: .top) {
                    Rectangle().fill(JoJoPalette.hairline.color).frame(height: 1)
                }
            }
        }
    }

    // MARK: - Helpers

    private func timecode(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

// MARK: - Cross-platform floating panel

extension View {
    /// Popover on macOS, sheet on iOS — the same quiet review list in the
    /// posture each platform expects.
    @ViewBuilder
    public func floatingPanel<Content: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        #if os(macOS)
        self.popover(isPresented: isPresented, arrowEdge: .bottom) {
            content()
        }
        #else
        self.sheet(isPresented: isPresented) {
            content()
        }
        #endif
    }
}
