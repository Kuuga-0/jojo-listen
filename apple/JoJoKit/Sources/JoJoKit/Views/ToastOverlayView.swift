import SwiftUI

/// The quiet toast overlay: status and errors as hairline glass chips that
/// fade in, dismiss themselves, and never make noise. Placed top-trailing;
/// pointer-events only on the chips themselves.
public struct ToastOverlayView: View {

    private let messages: [ToastMessage]
    private let onDismiss: (UUID) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(messages: [ToastMessage], onDismiss: @escaping (UUID) -> Void) {
        self.messages = messages
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(alignment: .trailing, spacing: JoJoSpacing.s2) {
            ForEach(messages) { message in
                ToastRow(message: message, reduceMotion: reduceMotion) {
                    onDismiss(message.id)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(JoJoSpacing.s4)
        .allowsHitTesting(messages.isEmpty ? false : true)
    }
}

private struct ToastRow: View {
    let message: ToastMessage
    let reduceMotion: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: JoJoSpacing.s2) {
            Image(systemName: iconName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(message.tint.color)
                .accessibilityHidden(true)
            JoJoTypeStyle.caption.apply(to: Text(message.message))
                .foregroundStyle(message.tint.color)
            IconActionButton(
                systemImage: "xmark",
                accessibilityLabel: "Dismiss",
                action: onDismiss
            )
        }
        .padding(.leading, JoJoSpacing.s3)
        .padding(.trailing, JoJoSpacing.s1)
        .padding(.vertical, JoJoSpacing.s2)
        .background(
            RoundedRectangle(cornerRadius: JoJoRadius.md, style: .continuous)
                .fill(message.tint.color.opacity(0.15))
        )
        .overlay(
            RoundedRectangle(cornerRadius: JoJoRadius.md, style: .continuous)
                .stroke(message.tint.color.opacity(0.6), lineWidth: 1)
        )
        .frame(maxWidth: 320, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(message.message))
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .trailing)))
        // Self-dismissing: each chip keeps its own clock.
        .task(id: message.id) {
            guard message.duration > 0 else { return }
            try? await Task.sleep(for: .seconds(message.duration))
            onDismiss()
        }
    }

    private var iconName: String {
        switch message.kind {
        case .info: return "info"
        case .success: return "checkmark.circle"
        case .warning: return "exclamationmark.triangle"
        case .error: return "xmark.circle"
        }
    }
}
