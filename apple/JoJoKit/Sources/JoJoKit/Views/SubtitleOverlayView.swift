import SwiftUI

/// The subtitle renderer — the literal star of the product.
///
/// Renders the four `SubtitleMode`s: Off (nothing — blind listening),
/// Native (learner's language), Target (word-segmented, clickable tokens),
/// Dual (Target line over a quiet Native gloss).
///
/// In the Target track each word token is individually tappable for LLM
/// analysis; the word currently being spoken gets the Iris fill (the One
/// Live Moment Rule's single lit accent) and a selected word wears a
/// hairline Iris ring so the two never compete. A needs-work line carries
/// a tiny warning dot — quiet, never a badge.
public struct SubtitleOverlayView: View {

    private let targetCues: [SubtitleCue]
    private let nativeCues: [SubtitleCue]
    private let mode: SubtitleMode
    private let activeCueIndex: Int?
    private let currentTime: Double
    private let tokens: [WordToken]
    private let selectedWord: String?
    private let needsWork: Bool
    private let onWordTap: ((WordToken, SubtitleCue) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        targetCues: [SubtitleCue],
        nativeCues: [SubtitleCue] = [],
        mode: SubtitleMode,
        activeCueIndex: Int?,
        currentTime: Double,
        tokens: [WordToken] = [],
        selectedWord: String? = nil,
        needsWork: Bool = false,
        onWordTap: ((WordToken, SubtitleCue) -> Void)? = nil
    ) {
        self.targetCues = targetCues
        self.nativeCues = nativeCues
        self.mode = mode
        self.activeCueIndex = activeCueIndex
        self.currentTime = currentTime
        self.tokens = tokens
        self.selectedWord = selectedWord
        self.needsWork = needsWork
        self.onWordTap = onWordTap
    }

    private var activeTargetCue: SubtitleCue? {
        guard let index = activeCueIndex, targetCues.indices.contains(index) else { return nil }
        return targetCues[index]
    }

    private var activeNativeCue: SubtitleCue? {
        guard let index = activeCueIndex, nativeCues.indices.contains(index) else { return nil }
        return nativeCues[index]
    }

    public var body: some View {
        Group {
            switch mode {
            case .off:
                EmptyView()
            case .native:
                if let cue = activeNativeCue {
                    nativeLine(cue.text)
                }
            case .target:
                targetLine
            case .dual:
                VStack(spacing: JoJoSpacing.s1) {
                    targetLine
                    if let cue = activeNativeCue {
                        nativeLine(cue.text)
                    }
                }
            }
        }
        .animation(JoJoMotion.crossfade(reduceMotion: reduceMotion), value: activeCueIndex)
    }

    // MARK: - Lines

    @ViewBuilder
    private var targetLine: some View {
        if let cue = activeTargetCue {
            let activeWordIndex = cue.activeWordIndex(for: tokens, at: currentTime)
            FlowLayout(spacing: 3) {
                ForEach(Array(tokens.enumerated()), id: \.element.id) { offset, token in
                    tokenView(token, isActive: offset == activeWordIndex)
                }
            }
            .overlay(alignment: .topLeading) {
                if needsWork {
                    Circle()
                        .fill(JoJoPalette.warning.color.opacity(0.75))
                        .frame(width: 4, height: 4)
                        .offset(x: -9, y: 2)
                        .accessibilityLabel(Text("Needs work"))
                }
            }
        }
    }

    private func nativeLine(_ text: String) -> some View {
        JoJoTypeStyle.body.apply(to: Text(text))
            .foregroundStyle(JoJoPalette.inkMuted.color)
            .multilineTextAlignment(.center)
    }

    // MARK: - Tokens

    @ViewBuilder
    private func tokenView(_ token: WordToken, isActive: Bool) -> some View {
        let isSelected = token.isWord && selectedWord == token.text && !isActive
        if token.isWord {
            Button {
                if let cue = activeTargetCue {
                    onWordTap?(token, cue)
                }
            } label: {
                Text(token.text)
                    .font(tokenFont(weight: isActive ? .semibold : nil))
                    .foregroundStyle(JoJoPalette.ink.color)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: JoJoRadius.xs, style: .continuous)
                            .fill(isActive ? JoJoPalette.iris.color : .clear)
                    )
                    .overlay(
                        // A selected word wears a hairline Iris ring — never
                        // a second fill (One Live Moment Rule).
                        RoundedRectangle(cornerRadius: JoJoRadius.xs, style: .continuous)
                            .stroke(
                                isSelected ? JoJoPalette.iris.color : .clear,
                                lineWidth: 1
                            )
                    )
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isButton)
        } else {
            Text(token.text)
                .font(tokenFont())
                .foregroundStyle(JoJoPalette.ink.color)
        }
    }

    private func tokenFont(weight: Font.Weight? = nil) -> Font {
        .system(
            size: JoJoTypeStyle.display.size,
            weight: weight ?? JoJoTypeStyle.display.weight
        )
    }
}
