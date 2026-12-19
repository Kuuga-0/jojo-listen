package com.jojo.listen.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable

/**
 * The dark-only Material3 theme. JoJo is the night-glass teleprompter: there
 * is no light mode, and the [isSystemInDarkTheme] check exists only to make
 * that explicit — the dark scheme is applied unconditionally.
 *
 * Material colors map onto Night-Glass tokens so every M3 surface (sheets,
 * sliders, switches) already sits on the right night layer; bespoke chrome
 * (buttons, pills, rows) draws its own hairlines from [JoJoColors].
 */
private val NightGlassScheme = darkColorScheme(
    primary = JoJoColors.Iris,
    onPrimary = JoJoColors.Ink,
    primaryContainer = JoJoColors.NightRaised,
    onPrimaryContainer = JoJoColors.Ink,
    secondary = JoJoColors.InkMuted,
    onSecondary = JoJoColors.NightBaseSolid,
    background = JoJoColors.NightBaseSolid,
    onBackground = JoJoColors.Ink,
    surface = JoJoColors.NightRaisedSolid,
    onSurface = JoJoColors.Ink,
    surfaceVariant = JoJoColors.NightRaisedSolid,
    onSurfaceVariant = JoJoColors.InkMuted,
    error = JoJoColors.Error,
    onError = JoJoColors.NightBaseSolid,
    outline = JoJoColors.Hairline,
    outlineVariant = JoJoColors.Hairline,
    scrim = JoJoColors.Scrim,
)

@Composable
fun JoJoTheme(content: @Composable () -> Unit) {
    // Dark-only: the check documents intent (DESIGN.md) — the system's light
    // mode is deliberately ignored.
    @Suppress("UNUSED_EXPRESSION")
    isSystemInDarkTheme()
    MaterialTheme(
        colorScheme = NightGlassScheme,
        typography = MaterialTypography,
        content = content,
    )
}

/** The fixed Night-Glass scale wired into Material3. */
private val MaterialTypography = androidx.compose.material3.Typography(
    displayLarge = JoJoType.display,
    displayMedium = JoJoType.display,
    displaySmall = JoJoType.display,
    headlineLarge = JoJoType.headline,
    headlineMedium = JoJoType.headline,
    headlineSmall = JoJoType.headline,
    titleLarge = JoJoType.title,
    titleMedium = JoJoType.title,
    titleSmall = JoJoType.title,
    bodyLarge = JoJoType.body,
    bodyMedium = JoJoType.body,
    bodySmall = JoJoType.caption,
    labelLarge = JoJoType.label,
    labelMedium = JoJoType.label,
    labelSmall = JoJoType.label,
)
