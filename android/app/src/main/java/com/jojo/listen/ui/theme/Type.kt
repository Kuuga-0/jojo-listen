package com.jojo.listen.ui.theme

import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

/**
 * The fixed Night-Glass type scale (DESIGN.md §3) — small, fixed sp sizes;
 * this is a utility, not a page. Two rules encoded:
 *
 *  - **The Mono-for-Numbers Rule** — every ticking value (timestamps, rates,
 *    counts) is mono so widths stay stable as digits tick.
 *  - **The Fixed-Scale Rule** — no fluid scaling anywhere.
 *
 * The active subtitle line is deliberately the largest, brightest element on
 * screen; chrome recedes around it.
 */
object JoJoType {
    /** Display (500, 24sp): the active subtitle word — the star of the app. */
    val display = TextStyle(
        fontWeight = FontWeight.Medium,
        fontSize = 24.sp,
        lineHeight = 33.sp,
        color = JoJoColors.Ink,
    )

    /** Headline (500, 20sp): the plain subtitle line / sheet headlines. */
    val headline = TextStyle(
        fontWeight = FontWeight.Medium,
        fontSize = 20.sp,
        lineHeight = 26.sp,
        color = JoJoColors.Ink,
    )

    /** Title (600, 14sp): surface titles — "JoJo Listen", the Clip name. */
    val title = TextStyle(
        fontWeight = FontWeight.SemiBold,
        fontSize = 14.sp,
        lineHeight = 18.sp,
        color = JoJoColors.Ink,
    )

    /** Body (400, 14sp): row names, button labels, working text. */
    val body = TextStyle(
        fontWeight = FontWeight.Normal,
        fontSize = 14.sp,
        lineHeight = 21.sp,
        color = JoJoColors.InkMuted,
    )

    /** Label (600, 12sp, tracked uppercase): quiet section markers only. */
    val label = TextStyle(
        fontWeight = FontWeight.SemiBold,
        fontSize = 12.sp,
        lineHeight = 15.sp,
        letterSpacing = 0.48.sp, // 0.04em at 12sp
        color = JoJoColors.InkMuted,
    )

    /** Caption (400, 12sp): pills, hints, helper copy. */
    val caption = TextStyle(
        fontWeight = FontWeight.Normal,
        fontSize = 12.sp,
        lineHeight = 15.sp,
        color = JoJoColors.InkMuted,
    )

    /** Mono (400, 12sp): playback rate, progress, timestamps — numbers only. */
    val mono = TextStyle(
        fontWeight = FontWeight.Normal,
        fontSize = 12.sp,
        lineHeight = 15.sp,
        fontFamily = FontFamily.Monospace,
        color = JoJoColors.InkMuted,
    )

    /** Mono in Ink — the play/pause moment, elapsed time. */
    val monoInk = mono.copy(color = JoJoColors.Ink)
}

/** Corner radii (DESIGN.md rounded tokens, dp). */
object JoJoRadius {
    const val XS = 4
    const val SM = 8
    const val MD = 12
    const val LG = 16
    const val PILL = 999
}
