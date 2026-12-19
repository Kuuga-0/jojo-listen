import SwiftUI

// MARK: - NightGlassSurface

/// A frosted night-glass surface — the material every JoJo panel is made
/// of. Structure is drawn in a 1 px hairline border with the rim-light top
/// highlight; depth comes from translucency + one soft shadow.
///
/// Per the Functional-Glass Rule, `frosted` (backdrop blur) is for
/// surfaces that actually float over other content — pass `false` for
/// inline panels.
public struct NightGlassSurface<Content: View>: View {
    public enum Elevation {
        /// `nightBase` — popover surface, furthest-back glass (~85%).
        case base
        /// `nightRaised` — the subtitle-bar overlay, ~90%.
        case raised
        /// `nightPanel` — dense controls, near-solid ~95%.
        case panel
    }

    private let elevation: Elevation
    private let cornerRadius: CGFloat
    private let frosted: Bool
    private let shadow: JoJoElevation?
    private let content: Content

    public init(
        elevation: Elevation = .base,
        cornerRadius: CGFloat = JoJoRadius.lg,
        frosted: Bool = true,
        shadow: JoJoElevation? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.elevation = elevation
        self.cornerRadius = cornerRadius
        self.frosted = frosted
        self.shadow = shadow
        self.content = content()
    }

    private var elevationColor: Color {
        switch elevation {
        case .base: return JoJoPalette.nightBase.color
        case .raised: return JoJoPalette.nightRaised.color
        case .panel: return JoJoPalette.nightPanel.color
        }
    }

    public var body: some View {
        content
            .background(background)
            .overlay(
                // The Rim-Light Rule: forward glass carries a 1 px inset top
                // highlight — the detail that separates a designed frosted
                // panel from a blurred rectangle.
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(JoJoPalette.hairline.color, lineWidth: 1)
            )
            .overlay(alignment: .top) {
                LinearGradient(
                    colors: [Color.white.opacity(0.04), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 1)
                .padding(.horizontal, 1)
                .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .modifier(NightGlassShadow(elevation: shadow))
    }

    @ViewBuilder
    private var background: some View {
        if frosted {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Rectangle().fill(elevationColor)
            }
        } else {
            Rectangle().fill(elevationColor)
        }
    }
}

private struct NightGlassShadow: ViewModifier {
    let elevation: JoJoElevation?

    func body(content: Content) -> some View {
        if let elevation {
            content.shadow(
                color: .black.opacity(elevation.shadowOpacity),
                radius: elevation.shadowRadius,
                x: 0,
                y: elevation.shadowY
            )
        } else {
            content
        }
    }
}

// MARK: - Button styles

/// The primary control ("Import video"): a whisper of a surface — 5% white
/// glass fill, 1 px hairline, ink text. Never a saturated CTA.
public struct HairlineButtonStyle: ButtonStyle {
    private let prominent: Bool

    /// `prominent` gives the 5%-white glass fill; otherwise the control is
    /// fully transparent at rest.
    public init(prominent: Bool = true) {
        self.prominent = prominent
    }

    public func makeBody(configuration: Configuration) -> some View {
        HairlineButtonBody(configuration: configuration, prominent: prominent)
    }
}

private struct HairlineButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .font(JoJoTypeStyle.body.font)
            .foregroundStyle(
                isEnabled ? JoJoPalette.ink.color : JoJoPalette.inkFaint.color
            )
            .padding(.horizontal, JoJoSpacing.s3)
            .frame(minHeight: 32)
            .background(
                RoundedRectangle(cornerRadius: JoJoRadius.sm, style: .continuous)
                    .fill(
                        configuration.isPressed
                            ? JoJoPalette.nightRaised.color
                            : (prominent ? JoJoPalette.glassFill.color : .clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: JoJoRadius.sm, style: .continuous)
                    .stroke(JoJoPalette.hairline.color, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// The weightless pill ("Mini" / "Subtitle bar" launchers): transparent,
/// hairline-bordered, fully rounded. `isActive` lights a hairline Iris
/// ring for toggled-on states — a ring, never a fill, so it never competes
/// with the live subtitle word for the one accent.
public struct PillButtonStyle: ButtonStyle {
    private let isActive: Bool

    public init(isActive: Bool = false) {
        self.isActive = isActive
    }

    public func makeBody(configuration: Configuration) -> some View {
        PillButtonBody(configuration: configuration, isActive: isActive)
    }
}

private struct PillButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isActive: Bool

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .font(JoJoTypeStyle.caption.font)
            .foregroundStyle(
                isEnabled ? JoJoPalette.ink.color : JoJoPalette.inkFaint.color
            )
            .padding(.horizontal, JoJoSpacing.s3)
            .frame(minHeight: 28)
            .background(
                Capsule().fill(
                    configuration.isPressed
                        ? JoJoPalette.glassFill.color
                        : .clear
                )
            )
            .overlay(
                Capsule().stroke(
                    isActive ? JoJoPalette.iris.color : JoJoPalette.hairline.color,
                    lineWidth: 1
                )
            )
            .opacity(isEnabled ? 1 : 0.6)
    }
}

// MARK: - IconActionButton

/// A 28×28 weightless icon control — fully transparent at rest, a faint
/// glass fill on hover, 4 px radius.
public struct IconActionButton: View {
    private let systemImage: String
    private let accessibilityLabel: String
    private let action: () -> Void

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        systemImage: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.accessibilityLabel = accessibilityLabel
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(JoJoPalette.ink.color)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: JoJoRadius.xs, style: .continuous)
                        .fill(isHovering ? JoJoPalette.glassFill.color : .clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(JoJoMotion.hover(reduceMotion: reduceMotion)) {
                isHovering = hovering
            }
        }
        .accessibilityLabel(Text(accessibilityLabel))
    }
}

// MARK: - Fields

/// The input-field style: 5% white glass fill, hairline border, 8 px
/// radius, `caption` type (DESIGN.md §5 Inputs / Fields).
public struct GlassFieldModifier: ViewModifier {
    public init() {}

    public func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(JoJoTypeStyle.caption.font)
            .foregroundStyle(JoJoPalette.ink.color)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: JoJoRadius.sm, style: .continuous)
                    .fill(JoJoPalette.glassFill.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: JoJoRadius.sm, style: .continuous)
                    .stroke(JoJoPalette.hairline.color, lineWidth: 1)
            )
    }
}

extension View {
    /// Styles a `TextField` / `SecureField` as a Night-Glass input.
    public func glassField() -> some View {
        modifier(GlassFieldModifier())
    }
}

// MARK: - SectionLabel

/// The one uppercase-tracked type — a quiet divider, never above every
/// block ("LIBRARY", "LLM").
public struct SectionLabel: View {
    private let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        JoJoTypeStyle.label.apply(to: Text(text.uppercased()))
            .foregroundStyle(JoJoPalette.inkMuted.color)
    }
}

// MARK: - FlowLayout

/// A minimal line-wrapping layout for the word-segmented subtitle line.
/// (macOS 13+ / iOS 16+ `Layout`.)
public struct FlowLayout: Layout {
    var spacing: CGFloat = JoJoSpacing.s1

    public init(spacing: CGFloat = JoJoSpacing.s1) {
        self.spacing = spacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        let height = y + lineHeight
        return CGSize(width: proposal.width ?? 0, height: height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.minX + bounds.width {
                x = bounds.minX
                y += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                proposal: ProposedViewSize(width: size.width, height: size.height)
            )
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
