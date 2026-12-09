import Foundation
import Testing
@testable import JoJoMacCore

/// Pure window-layout math: the popover anchors beneath the status item
/// and every frame clamps fully inside the screen's `visibleFrame`
/// (left / right / bottom / top edges).
@Suite
struct WindowAnchorCalculatorTests {

    /// A standard screen: 1920×1080 with a 25 pt menu bar, Dock hidden.
    private let visibleFrame = CGRect(x: 0, y: 0, width: 1920, height: 1055)

    private func statusItem(atX x: CGFloat) -> CGRect {
        // Status items live in the menu bar: above the visible frame.
        CGRect(x: x, y: 1055, width: 24, height: 24)
    }

    // MARK: - Popover anchoring

    @Test
    func popoverAnchorsCenteredBeneathTheStatusItem() {
        let item = statusItem(atX: 948) // item center at 960
        let frame = WindowAnchorCalculator.popoverFrame(
            statusItemFrame: item,
            visibleFrame: visibleFrame
        )

        #expect(frame.size == MacSurface.popover.size)
        #expect(frame.midX == item.midX, "horizontally centered under the tray icon")
        #expect(frame.maxY == item.minY - WindowAnchorCalculator.popoverGap,
                "top edge sits a 4 pt gap beneath the menu bar")
    }

    @Test
    func popoverClampsAtTheLeftScreenEdge() {
        // An item hugging the left edge (e.g. after the Apple menu).
        let item = statusItem(atX: 4)
        let frame = WindowAnchorCalculator.popoverFrame(
            statusItemFrame: item,
            visibleFrame: visibleFrame
        )

        #expect(frame.minX == visibleFrame.minX)
        #expect(frame.maxX <= visibleFrame.maxX)
    }

    @Test
    func popoverClampsAtTheRightScreenEdge() {
        // An item at the far right (next to Spotlight / Control Center).
        let item = statusItem(atX: 1890)
        let frame = WindowAnchorCalculator.popoverFrame(
            statusItemFrame: item,
            visibleFrame: visibleFrame
        )

        #expect(frame.maxX == visibleFrame.maxX)
        #expect(frame.minX >= visibleFrame.minX)
    }

    @Test
    func popoverClampsAtTheBottomEdgeOnAShortScreen() {
        // A short visible frame: the popover (520) is taller than the room
        // beneath the menu bar (400) — the clamped popover keeps its bottom
        // on the Dock edge rather than sinking beneath it. (Its top
        // necessarily overshoots the visible frame — nothing taller fits.)
        let shortVisible = CGRect(x: 0, y: 0, width: 1920, height: 400)
        let item = statusItem(atX: 948)

        let frame = WindowAnchorCalculator.popoverFrame(
            statusItemFrame: item,
            visibleFrame: shortVisible
        )

        #expect(frame.minY == shortVisible.minY, "never sinks below the Dock")
        #expect(frame.maxX <= shortVisible.maxX)
        #expect(frame.size == MacSurface.popover.size)
    }

    @Test
    func popoverClampsAtTheTopEdgeWhenAnchoredLow() {
        // A status item reported oddly low (defensive): still inside.
        let item = CGRect(x: 948, y: 100, width: 24, height: 24)
        let frame = WindowAnchorCalculator.popoverFrame(
            statusItemFrame: item,
            visibleFrame: visibleFrame
        )

        #expect(frame.maxY <= visibleFrame.maxY)
        #expect(frame.minY >= visibleFrame.minY)
    }

    // MARK: - Default resting frames

    @Test
    func miniDefaultSitsTopRightInsideTheVisibleFrame() {
        let frame = WindowAnchorCalculator.miniDefaultFrame(visibleFrame: visibleFrame)

        #expect(frame.size == MacSurface.mini.size)
        #expect(frame.maxX == visibleFrame.maxX - WindowAnchorCalculator.surfaceMargin)
        #expect(frame.maxY == visibleFrame.maxY - WindowAnchorCalculator.surfaceMargin)
    }

    @Test
    func subtitleBarDefaultSitsBottomCenter() {
        let frame = WindowAnchorCalculator.subtitleBarDefaultFrame(visibleFrame: visibleFrame)

        #expect(frame.size == MacSurface.subtitleBar.size)
        #expect(frame.midX == visibleFrame.midX)
        #expect(frame.minY == visibleFrame.minY + WindowAnchorCalculator.surfaceMargin)
    }

    @Test
    func popoverFallbackAnchorsTopCenter() {
        // Headless / unknown status item: the legacy behavior — centered
        // horizontally, dropped just under the top of the visible frame.
        let frame = WindowAnchorCalculator.popoverFallbackFrame(visibleFrame: visibleFrame)

        #expect(frame.midX == visibleFrame.midX)
        #expect(frame.maxY == visibleFrame.maxY - WindowAnchorCalculator.popoverGap)
        #expect(frame.size == MacSurface.popover.size)
    }

    // MARK: - Clamping

    @Test
    func clampPullsOverflowingFramesFullyInside() {
        let frame = CGRect(x: -400, y: 3000, width: 360, height: 520)
        let clamped = WindowAnchorCalculator.clamp(frame, to: visibleFrame)

        #expect(clamped.minX == visibleFrame.minX)
        #expect(clamped.maxY == visibleFrame.maxY)
        #expect(clamped.size == frame.size)
    }

    @Test
    func clampLeavesInscribedFramesAlone() {
        let frame = CGRect(x: 500, y: 400, width: 360, height: 520)
        #expect(WindowAnchorCalculator.clamp(frame, to: visibleFrame) == frame)
    }

    @Test
    func clampHandlesOversizedFramesWithoutOscillating() {
        // Wider than the screen: left-align, no edge flip.
        let tinyVisible = CGRect(x: 0, y: 0, width: 300, height: 200)
        let frame = CGRect(x: 40, y: 30, width: 680, height: 110)

        let clamped = WindowAnchorCalculator.clamp(frame, to: tinyVisible)
        #expect(clamped.minX == tinyVisible.minX, "oversized width left-aligns")
        #expect(clamped.minY == 30, "a height that still fits stays put")

        // Taller than the screen: bottom-align.
        let tall = WindowAnchorCalculator.clamp(
            CGRect(x: 0, y: 0, width: 360, height: 520),
            to: tinyVisible
        )
        #expect(tall.minX == tinyVisible.minX)
        #expect(tall.minY == tinyVisible.minY)
    }
}
