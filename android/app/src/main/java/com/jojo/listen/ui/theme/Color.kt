package com.jojo.listen.ui.theme

import androidx.compose.ui.graphics.Color

/**
 * The Night-Glass palette (DESIGN.md) — a nocturnal, near-monochrome system
 * with exactly one accent, Iris, reserved for the live moment.
 *
 * Named rules encoded here:
 *  - **The One Live Moment Rule** — Iris marks one thing at a time (the
 *    active subtitle word, or the action about to be taken).
 *  - **The Ink Floor Rule** — readable text is Ink or InkMuted. InkFaint is
 *    disabled / decoration only.
 *  - Semantic colors are status-only, never accents or fills.
 */
object JoJoColors {
    // -- The one accent ------------------------------------------------------

    /** Iris `#6c63ff` — the live moment only: the active word, play intent. */
    val Iris = Color(0xFF6C63FF)

    /** A single step brighter, for accent hover/press only. */
    val IrisHover = Color(0xFF7B73FF)

    /** 30% Iris — the passthrough tell; also the active scrub fill. */
    val IrisSoft = Color(0x4D6C63FF)

    // -- Night surfaces (translucency rises with elevation) -------------------

    /** The furthest-back, most see-through layer (~85% opaque). */
    val NightBase = Color(0xD914141E)

    /** Raised panels (~90% opaque) — legible over busy backgrounds. */
    val NightRaised = Color(0xE61E1E2D)

    /** The most-forward, near-solid layer (~95% opaque). */
    val NightPanel = Color(0xF2282837)

    /** Solid tones behind the translucent surfaces (window / icon). */
    val NightBaseSolid = Color(0xFF14141E)
    val NightRaisedSolid = Color(0xFF1E1E2D)

    // -- Ink ramp -------------------------------------------------------------

    /** Primary text — titles, the subtitle line, active labels. */
    val Ink = Color(0xFFE8E8F0)

    /** Secondary text — row names at rest, meta, helper copy (≥4.5:1). */
    val InkMuted = Color(0xFFA0A0B0)

    /** Disabled / decoration ONLY — below AA; never readable copy. */
    val InkFaint = Color(0xFF666666)

    // -- Structure & glass ------------------------------------------------------

    /** Every border, divider, and notch stroke — 10% white. */
    val Hairline = Color(0x1AFFFFFF)

    /** The faint 5%-white fill of inputs and the primary button. */
    val GlassFill = Color(0x0DFFFFFF)

    /** The dimming layer behind the subtitle so text floats over video. */
    val Scrim = Color(0x80000000)

    // -- Semantic (status only) -------------------------------------------------

    val Error = Color(0xFFF87171)
    val Success = Color(0xFF4ADE80)
    val Warning = Color(0xFFFBBF24)
}
