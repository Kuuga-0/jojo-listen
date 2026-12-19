import Testing
@testable import JoJoKit

/// Night-Glass tokens, straight from `DESIGN.md`: colors, the type scale,
/// radii & spacing, and the reduced-motion paths.
@Suite
struct DesignTokensTests {

    // MARK: - Colors

    @Test
    func paletteHexesMatchDesignMd() {
        #expect(JoJoPalette.iris.hex == 0x6c63ff)
        #expect(JoJoPalette.irisHover.hex == 0x7b73ff)
        #expect(JoJoPalette.irisSoft.hex == 0x6c63ff4d)
        #expect(JoJoPalette.nightBase.hex == 0x14141ed9)
        #expect(JoJoPalette.nightRaised.hex == 0x1e1e2de6)
        #expect(JoJoPalette.nightPanel.hex == 0x282837f2)
        #expect(JoJoPalette.ink.hex == 0xe8e8f0)
        #expect(JoJoPalette.inkMuted.hex == 0xa0a0b0)
        #expect(JoJoPalette.inkFaint.hex == 0x666666)
        #expect(JoJoPalette.scrim.hex == 0x00000080)
        #expect(JoJoPalette.hairline.hex == 0xffffff1a)
        #expect(JoJoPalette.glassFill.hex == 0xffffff0d)
        #expect(JoJoPalette.error.hex == 0xf87171)
        #expect(JoJoPalette.success.hex == 0x4ade80)
        #expect(JoJoPalette.warning.hex == 0xfbbf24)
    }

    @Test
    func everyNamedTokenExists() {
        let expected: Set<String> = [
            "iris", "irisHover", "irisSoft", "nightBase", "nightRaised", "nightPanel",
            "ink", "inkMuted", "inkFaint", "scrim", "hairline", "glassFill",
            "error", "success", "warning",
        ]
        #expect(Set(JoJoPalette.allCases.map(\.rawValue)) == expected)
    }

    @Test
    func nightRampDarkensAndSolidifiesForward() {
        // Darkness and opacity increase together as a surface comes forward.
        #expect(JoJoPalette.nightBase.hex >> 24 < JoJoPalette.nightRaised.hex >> 24)
        #expect(JoJoPalette.nightRaised.hex >> 24 < JoJoPalette.nightPanel.hex >> 24)
        let baseAlpha = Double(JoJoPalette.nightBase.hex & 0xff) / 255
        let raisedAlpha = Double(JoJoPalette.nightRaised.hex & 0xff) / 255
        let panelAlpha = Double(JoJoPalette.nightPanel.hex & 0xff) / 255
        #expect(baseAlpha < raisedAlpha)
        #expect(raisedAlpha < panelAlpha)
        #expect(baseAlpha > 0.8)
        #expect(panelAlpha > 0.9)
    }

    @Test
    func inkFloorRule() {
        // Readable text is ink / inkMuted only — inkFaint is below AA.
        #expect(JoJoPalette.ink.isReadableText)
        #expect(JoJoPalette.inkMuted.isReadableText)
        #expect(!JoJoPalette.inkFaint.isReadableText)
        #expect(!JoJoPalette.iris.isReadableText)
    }

    // MARK: - Typography

    @Test
    func typeScaleMatchesDesignMd() {
        #expect(JoJoTypeStyle.display.size == 24)
        #expect(JoJoTypeStyle.display.weight == .medium)
        #expect(JoJoTypeStyle.display.lineHeight == 1.4)

        #expect(JoJoTypeStyle.headline.size == 20)
        #expect(JoJoTypeStyle.headline.lineHeight == 1.3)

        #expect(JoJoTypeStyle.title.size == 14)
        #expect(JoJoTypeStyle.title.weight == .semibold)

        #expect(JoJoTypeStyle.body.size == 14)
        #expect(JoJoTypeStyle.body.weight == .regular)
        #expect(JoJoTypeStyle.body.lineHeight == 1.5)

        #expect(JoJoTypeStyle.label.size == 12)
        #expect(JoJoTypeStyle.label.weight == .semibold)
        #expect(abs(JoJoTypeStyle.label.letterSpacing! - 0.48) < 0.0001, "0.04 em at 12 pt")

        #expect(JoJoTypeStyle.caption.size == 12)
        #expect(JoJoTypeStyle.caption.weight == .regular)
        #expect(JoJoTypeStyle.caption.letterSpacing == nil, "only label is tracked")

        #expect(JoJoTypeStyle.mono.size == 12)
        #expect(JoJoTypeStyle.mono.isMonospaced)
        #expect(!JoJoTypeStyle.body.isMonospaced)
    }

    @Test
    func everyNamedTypeStyleExists() {
        #expect(JoJoTypeStyle.allCases.count == 7)
    }

    // MARK: - Radii & spacing

    @Test
    func radiiMatchDesignMd() {
        #expect(JoJoRadius.xs == 4)
        #expect(JoJoRadius.sm == 8)
        #expect(JoJoRadius.md == 12)
        #expect(JoJoRadius.lg == 16)
        #expect(JoJoRadius.pill == 999)
    }

    @Test
    func spacingMatchesDesignMd() {
        #expect(JoJoSpacing.s1 == 4)
        #expect(JoJoSpacing.s2 == 8)
        #expect(JoJoSpacing.s3 == 12)
        #expect(JoJoSpacing.s4 == 16)
        #expect(JoJoSpacing.s5 == 20)
        #expect(JoJoSpacing.s6 == 24)
        #expect(JoJoSpacing.s8 == 32)
    }

    // MARK: - Reduced motion

    @Test
    func motionDurations() {
        #expect(JoJoMotion.fast == 0.12)
        #expect(JoJoMotion.base == 0.2)
        #expect(JoJoMotion.slow == 0.32)
    }

    @Test
    func reducedMotionAnimationsCollapseToInstant() {
        // Every animation gets a reduce path: nil = no animation in SwiftUI.
        #expect(JoJoMotion.standard(reduceMotion: true) == nil)
        #expect(JoJoMotion.hover(reduceMotion: true) == nil)
        #expect(JoJoMotion.crossfade(reduceMotion: true) == nil)

        #expect(JoJoMotion.standard(reduceMotion: false) != nil)
        #expect(JoJoMotion.hover(reduceMotion: false) != nil)
        #expect(JoJoMotion.crossfade(reduceMotion: false) != nil)

        // The popover spring becomes the 120 ms linear fade — never a scale.
        #expect(JoJoMotion.popover(reduceMotion: true) != nil)
        #expect(JoJoMotion.popover(reduceMotion: false) != nil)
    }
}
