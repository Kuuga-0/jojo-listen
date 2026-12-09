import SwiftUI

// MARK: - Colors

/// The Night-Glass palette, straight from `DESIGN.md`. Every color is the
/// literal token value (RGBA8888), so the tokens are verifiable in tests.
///
/// Named rules encoded here:
/// - **One Live Moment Rule** — Iris marks exactly one thing at a time.
/// - **Ink Floor Rule** — readable text is `ink`/`inkMuted`; `inkFaint`
///   is decoration/disabled only (below 4.5:1).
public enum JoJoPalette: String, CaseIterable, Sendable {
    case iris
    case irisHover
    case irisSoft
    case nightBase
    case nightRaised
    case nightPanel
    case ink
    case inkMuted
    case inkFaint
    case scrim
    case hairline
    case glassFill
    case error
    case success
    case warning

    /// The literal token value from DESIGN.md (0xRRGGBBAA).
    public var hex: UInt32 {
        switch self {
        case .iris: return 0x6c63ff
        case .irisHover: return 0x7b73ff
        case .irisSoft: return 0x6c63ff4d
        case .nightBase: return 0x14141ed9
        case .nightRaised: return 0x1e1e2de6
        case .nightPanel: return 0x282837f2
        case .ink: return 0xe8e8f0
        case .inkMuted: return 0xa0a0b0
        case .inkFaint: return 0x666666
        case .scrim: return 0x00000080
        case .hairline: return 0xffffff1a
        case .glassFill: return 0xffffff0d
        case .error: return 0xf87171
        case .success: return 0x4ade80
        case .warning: return 0xfbbf24
        }
    }

    /// The palette entry as a SwiftUI color (sRGB, straight alpha).
    public var color: Color {
        let r = Double((hex >> 24) & 0xff) / 255
        let g = Double((hex >> 16) & 0xff) / 255
        let b = Double((hex >> 8) & 0xff) / 255
        let a = Double(hex & 0xff) / 255
        return Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    /// The Ink Floor Rule: only `ink` and `inkMuted` are readable text.
    public var isReadableText: Bool {
        self == .ink || self == .inkMuted
    }

    /// Iris is the one accent; nothing else may fill large areas.
    public var isAccent: Bool {
        self == .iris || self == .irisHover || self == .irisSoft
    }
}

// MARK: - Typography

/// The fixed Night-Glass type scale (10–24 pt, never fluid). Sizes are
/// fixed pt so a heading never shrinks in the mini surface.
public enum JoJoTypeStyle: String, CaseIterable, Sendable {
    /// The active subtitle word — the largest, brightest type on screen.
    case display
    /// The subtitle line in the subtitle-bar overlay surface.
    case headline
    /// Surface titles — "JoJo Listen", settings headers.
    case title
    /// Library row names, button labels, working text.
    case body
    /// Section markers ("LIBRARY") — the only uppercase-tracked type.
    case label
    /// Pills, hints, secondary helper copy.
    case caption
    /// Numbers that tick (rate, %, timestamps) — Mono-for-Numbers Rule.
    case mono

    public var size: CGFloat {
        switch self {
        case .display: return 24
        case .headline: return 20
        case .title: return 14
        case .body: return 14
        case .label: return 12
        case .caption: return 12
        case .mono: return 12
        }
    }

    public var weight: Font.Weight {
        switch self {
        case .display: return .medium
        case .headline: return .medium
        case .title: return .semibold
        case .body: return .regular
        case .label: return .semibold
        case .caption: return .regular
        case .mono: return .regular
        }
    }

    public var lineHeight: CGFloat {
        switch self {
        case .display: return 1.4
        case .headline: return 1.3
        case .title: return 1.3
        case .body: return 1.5
        case .label: return 1.3
        case .caption: return 1.3
        case .mono: return 1.3
        }
    }

    /// Tracking in points (`.label` is the only tracked style: 0.04 em at
    /// 12 pt = 0.48).
    public var letterSpacing: CGFloat? {
        self == .label ? 0.48 : nil
    }

    public var isMonospaced: Bool { self == .mono }

    /// The style's SwiftUI font.
    public var font: Font {
        if isMonospaced {
            return .system(size: size, weight: weight, design: .monospaced)
        }
        return .system(size: size, weight: weight)
    }

    /// Applies the type style to any view (font + tracking).
    @ViewBuilder
    public func apply(to view: some View) -> some View {
        let base = view.font(font)
        if let letterSpacing {
            base.tracking(letterSpacing)
        } else {
            base
        }
    }
}

// MARK: - Radii & Spacing

public enum JoJoRadius {
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 12
    public static let lg: CGFloat = 16
    public static let pill: CGFloat = 999
}

public enum JoJoSpacing {
    public static let s1: CGFloat = 4
    public static let s2: CGFloat = 8
    public static let s3: CGFloat = 12
    public static let s4: CGFloat = 16
    public static let s5: CGFloat = 20
    public static let s6: CGFloat = 24
    public static let s8: CGFloat = 32
}

// MARK: - Motion

/// Motion durations and the reduced-motion paths.
///
/// Reduced motion is a priority, not a nicety: this is an always-on-top
/// overlay that can sit in a motion-sensitive user's peripheral vision, so
/// every animation here has an `accessibilityReduceMotion` branch —
/// crossfade or instant (`nil` Animation in SwiftUI).
public enum JoJoMotion {
    public static let fast: TimeInterval = 0.12
    public static let base: TimeInterval = 0.2
    public static let slow: TimeInterval = 0.32

    /// Standard state-change transition (200 ms ease-out; instant when
    /// reduced motion is on).
    public static func standard(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: base)
    }

    /// Hover / control-state shift (120 ms).
    public static func hover(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: fast)
    }

    /// Crossfade between library and settings sub-screens.
    public static func crossfade(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: base)
    }

    /// The popover spring (web spring stiffness 380 / damping 32 ≈
    /// response 0.32, dampingFraction 0.8). Reduced motion collapses it
    /// to the 120 ms linear opacity fade from DESIGN.md — no scale.
    public static func popover(reduceMotion: Bool) -> Animation? {
        reduceMotion
            ? .linear(duration: fast)
            : .spring(response: 0.32, dampingFraction: 0.8)
    }
}

// MARK: - Elevation

/// The frosted-glass elevation vocabulary (DESIGN.md §4): depth via
/// translucency + blur + one soft ambient shadow + the rim-light, never
/// stacked drop-shadows.
public enum JoJoElevation {
    case card
    case popoverLift

    var shadowRadius: CGFloat {
        switch self {
        case .card: return 32
        case .popoverLift: return 60
        }
    }

    var shadowY: CGFloat {
        switch self {
        case .card: return 8
        case .popoverLift: return 18
        }
    }

    var shadowOpacity: Double {
        switch self {
        case .card: return 0.3
        case .popoverLift: return 0.42
        }
    }
}
