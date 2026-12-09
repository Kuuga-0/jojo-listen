import SwiftUI

/// The LLM analysis card: translation, usage contexts, grammar notes, and
/// vocabulary with pronunciation — over a scrim so text floats clear of
/// video. Loading shows a quiet iris spinner with skeleton rows; errors
/// offer a hairline Retry. Nothing gamified, nothing loud.
public struct AnalysisCardView: View {

    private let response: LlmResponse?
    private let isLoading: Bool
    private let errorMessage: String?
    private let analyzedWord: String?
    private let onClose: () -> Void
    private let onRetry: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        response: LlmResponse?,
        isLoading: Bool,
        errorMessage: String?,
        analyzedWord: String? = nil,
        onClose: @escaping () -> Void,
        onRetry: (() -> Void)? = nil
    ) {
        self.response = response
        self.isLoading = isLoading
        self.errorMessage = errorMessage
        self.analyzedWord = analyzedWord
        self.onClose = onClose
        self.onRetry = onRetry
    }

    public var body: some View {
        ZStack {
            // The dimming layer so the card floats clear of the video.
            Rectangle()
                .fill(JoJoPalette.scrim.color)
                .onTapGesture(perform: onClose)
                .accessibilityLabel(Text("Close analysis"))

            NightGlassSurface(
                elevation: .panel,
                cornerRadius: JoJoRadius.lg,
                frosted: true,
                shadow: .card
            ) {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    Divider().overlay(JoJoPalette.hairline.color)
                    content
                }
                .padding(JoJoSpacing.s6)
                .frame(maxWidth: 480)
            }
        }
        .opacity(isLoading || response != nil || errorMessage != nil ? 1 : 0)
        .animation(JoJoMotion.crossfade(reduceMotion: reduceMotion), value: isLoading)
    }

    public var isEmpty: Bool {
        response == nil && !isLoading && errorMessage == nil
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: JoJoSpacing.s2) {
            VStack(alignment: .leading, spacing: 2) {
                JoJoTypeStyle.title.apply(to: Text("Analysis"))
                if let analyzedWord {
                    JoJoTypeStyle.mono.apply(to: Text(analyzedWord))
                        .foregroundStyle(JoJoPalette.inkMuted.color)
                }
            }
            Spacer(minLength: JoJoSpacing.s2)
            IconActionButton(
                systemImage: "xmark",
                accessibilityLabel: "Close analysis",
                action: onClose
            )
        }
        .padding(.bottom, JoJoSpacing.s3)
    }

    // MARK: - Body

    @ViewBuilder
    private var content: some View {
        if isLoading {
            loadingState
        } else if let errorMessage {
            errorState(errorMessage)
        } else if let response {
            ScrollView {
                VStack(alignment: .leading, spacing: JoJoSpacing.s5) {
                    translationSection(response)
                    if !response.usageContext.isEmpty {
                        listSection("Usage context", items: response.usageContext) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                JoJoTypeStyle.body.apply(to: Text(item.example))
                                    .italic()
                                    .foregroundStyle(JoJoPalette.ink.color)
                                JoJoTypeStyle.caption.apply(to: Text(item.explanation))
                                    .foregroundStyle(JoJoPalette.inkMuted.color)
                            }
                        }
                    }
                    if !response.grammarNotes.isEmpty {
                        listSection("Grammar notes", items: response.grammarNotes) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                JoJoTypeStyle.body.apply(to: Text(item.point))
                                    .foregroundStyle(JoJoPalette.ink.color)
                                JoJoTypeStyle.caption.apply(to: Text(item.explanation))
                                    .foregroundStyle(JoJoPalette.inkMuted.color)
                            }
                        }
                    }
                    if !response.vocabulary.isEmpty {
                        listSection("Vocabulary", items: response.vocabulary) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(alignment: .firstTextBaseline, spacing: JoJoSpacing.s2) {
                                    JoJoTypeStyle.title.apply(to: Text(item.word))
                                        .foregroundStyle(JoJoPalette.ink.color)
                                    JoJoTypeStyle.mono.apply(to: Text("[\(item.pronunciation)]"))
                                        .foregroundStyle(JoJoPalette.inkMuted.color)
                                }
                                JoJoTypeStyle.caption.apply(to: Text(item.definition))
                                    .foregroundStyle(JoJoPalette.inkMuted.color)
                            }
                        }
                    }
                }
                .padding(.top, JoJoSpacing.s4)
            }
        }
    }

    // MARK: - States

    private var loadingState: some View {
        VStack(spacing: JoJoSpacing.s4) {
            ProgressView()
                .tint(JoJoPalette.iris.color)
            VStack(spacing: JoJoSpacing.s2) {
                skeleton(width: 120)
                skeleton(width: 220)
                skeleton(width: 180)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, JoJoSpacing.s8)
    }

    private func skeleton(width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: JoJoRadius.xs, style: .continuous)
            .fill(JoJoPalette.hairline.color)
            .frame(width: width, height: 10)
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: JoJoSpacing.s4) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(JoJoPalette.warning.color)
                .accessibilityHidden(true)
            JoJoTypeStyle.body.apply(to: Text(message))
                .multilineTextAlignment(.center)
                .foregroundStyle(JoJoPalette.ink.color)
            if let onRetry {
                Button {
                    onRetry()
                } label: {
                    Text("Retry")
                }
                .buttonStyle(HairlineButtonStyle(prominent: false))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, JoJoSpacing.s8)
    }

    // MARK: - Sections

    private func translationSection(_ response: LlmResponse) -> some View {
        VStack(alignment: .leading, spacing: JoJoSpacing.s2) {
            SectionLabel("Translation")
            JoJoTypeStyle.headline.apply(to: Text(response.translation))
                .foregroundStyle(JoJoPalette.ink.color)
        }
    }

    private func listSection<Item: Identifiable>(
        _ title: String,
        items: [Item],
        @ViewBuilder row: @escaping (Item) -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: JoJoSpacing.s2) {
            SectionLabel(title)
            VStack(alignment: .leading, spacing: JoJoSpacing.s2) {
                ForEach(items) { item in
                    row(item)
                        .padding(JoJoSpacing.s3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: JoJoRadius.sm, style: .continuous)
                                .fill(JoJoPalette.glassFill.color)
                        )
                }
            }
        }
    }
}
