import SwiftUI

/// The first-launch banner: quiet, concise, non-gamified. It teaches where
/// the tool lives and how the method counts — then gets out of the way
/// forever. No confetti, no mascot, no reward loop (`PRODUCT.md`).
public struct OnboardingBannerView: View {

    public static let standardHints = [
        "Import a clip, pick a Step — the marker is yours to move.",
        "Step 5 counts every full, uninterrupted run as one Pass.",
        "The window is optional: tray and shortcuts keep working when it's hidden.",
    ]

    private let hints: [String]
    private let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        hints: [String] = OnboardingBannerView.standardHints,
        onDismiss: @escaping () -> Void
    ) {
        self.hints = hints
        self.onDismiss = onDismiss
    }

    public var body: some View {
        NightGlassSurface(
            elevation: .panel,
            cornerRadius: 0,
            frosted: false
        ) {
            VStack(alignment: .leading, spacing: JoJoSpacing.s2) {
                JoJoTypeStyle.title.apply(to: Text("JoJo Listen"))
                    .foregroundStyle(JoJoPalette.ink.color)
                VStack(alignment: .leading, spacing: JoJoSpacing.s1) {
                    ForEach(hints, id: \.self) { hint in
                        HStack(alignment: .firstTextBaseline, spacing: JoJoSpacing.s2) {
                            Circle()
                                .fill(JoJoPalette.irisSoft.color)
                                .frame(width: 4, height: 4)
                                .accessibilityHidden(true)
                            JoJoTypeStyle.caption.apply(to: Text(hint))
                                .foregroundStyle(JoJoPalette.inkMuted.color)
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button(action: onDismiss) {
                        Text("Got it")
                    }
                    .buttonStyle(PillButtonStyle())
                }
            }
            .padding(JoJoSpacing.s3)
        }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
        .animation(JoJoMotion.crossfade(reduceMotion: reduceMotion), value: true)
    }
}
