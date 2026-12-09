import Foundation

/// Pure window-layout math for the single reshaping window.
///
/// `WindowAnchorCalculator` is deliberately AppKit-free so the anchoring
/// and clamping rules are unit-testable (`WindowAnchorCalculatorTests`);
/// `WindowSurfaceController` feeds it the live `NSScreen.visibleFrame`
/// and the status item's on-screen frame.
///
/// Coordinate convention: AppKit screen coordinates — origin at the
/// bottom-left of the primary display, y grows upward. The menubar /
/// status items sit at the **top** of the visible frame.
public enum WindowAnchorCalculator {

    /// The breathing room between the menubar status item and the popover
    /// (matches the legacy `MACOS_POPOVER_GAP`).
    public static let popoverGap: CGFloat = 4

    /// The resting margin for the mini player and the subtitle bar.
    public static let surfaceMargin: CGFloat = 16

    // MARK: - Popover anchoring

    /// The popover's frame, centered beneath the status item button and
    /// clamped fully inside the screen's `visibleFrame`.
    ///
    /// - `statusItemFrame`: the status item button in screen coordinates
    ///   (from `NSStatusBar`).
    /// - `visibleFrame`: the screen's usable rect (menu bar + Dock excluded).
    public static func popoverFrame(
        statusItemFrame: CGRect,
        visibleFrame: CGRect,
        popoverSize: CGSize = MacSurface.popover.size,
        gap: CGFloat = WindowAnchorCalculator.popoverGap
    ) -> CGRect {
        let x = statusItemFrame.midX - popoverSize.width / 2
        // Drop below the menubar: top edge of the popover sits `gap`
        // beneath the status item's bottom edge.
        let y = statusItemFrame.minY - gap - popoverSize.height
        let raw = CGRect(x: x, y: y, width: popoverSize.width, height: popoverSize.height)
        return clamp(raw, to: visibleFrame)
    }

    // MARK: - Default resting frames

    /// The mini player's first resting spot: top-right of the screen,
    /// inside the visible frame.
    public static func miniDefaultFrame(
        visibleFrame: CGRect,
        size: CGSize = MacSurface.mini.size,
        margin: CGFloat = WindowAnchorCalculator.surfaceMargin
    ) -> CGRect {
        let x = visibleFrame.maxX - margin - size.width
        let y = visibleFrame.maxY - margin - size.height
        let raw = CGRect(origin: CGPoint(x: x, y: y), size: size)
        return clamp(raw, to: visibleFrame)
    }

    /// The subtitle bar's first resting spot: bottom-center — over the
    /// user's work, like subtitles in a film.
    public static func subtitleBarDefaultFrame(
        visibleFrame: CGRect,
        size: CGSize = MacSurface.subtitleBar.size,
        margin: CGFloat = WindowAnchorCalculator.surfaceMargin
    ) -> CGRect {
        let x = visibleFrame.midX - size.width / 2
        let y = visibleFrame.minY + margin
        let raw = CGRect(origin: CGPoint(x: x, y: y), size: size)
        return clamp(raw, to: visibleFrame)
    }

    /// Fallback anchor for the popover when the status item's frame cannot
    /// be resolved (e.g. headless): top-center of the visible frame, the
    /// legacy `anchor_popover_under_tray` behaviour.
    public static func popoverFallbackFrame(
        visibleFrame: CGRect,
        popoverSize: CGSize = MacSurface.popover.size
    ) -> CGRect {
        let x = visibleFrame.midX - popoverSize.width / 2
        let y = visibleFrame.maxY - popoverGap - popoverSize.height
        let raw = CGRect(origin: CGPoint(x: x, y: y), size: popoverSize)
        return clamp(raw, to: visibleFrame)
    }

    // MARK: - Clamping

    /// Clamps a frame fully inside `visibleFrame` — the left, right,
    /// bottom, and top edges. A frame wider/taller than the visible frame
    /// left/bottom-aligns rather than oscillating between edges.
    public static func clamp(_ frame: CGRect, to visibleFrame: CGRect) -> CGRect {
        let x: CGFloat
        if frame.width >= visibleFrame.width {
            x = visibleFrame.minX
        } else {
            x = min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - frame.width)
        }

        let y: CGFloat
        if frame.height >= visibleFrame.height {
            y = visibleFrame.minY
        } else {
            // Clamp to the top edge first, then floor at the bottom — a
            // frame squeezed between the two never sinks below the Dock.
            y = max(
                min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - frame.height),
                visibleFrame.minY
            )
        }

        return CGRect(x: x, y: y, width: frame.width, height: frame.height)
    }
}
