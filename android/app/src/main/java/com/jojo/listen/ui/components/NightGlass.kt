package com.jojo.listen.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import com.jojo.listen.ui.theme.JoJoColors
import com.jojo.listen.ui.theme.JoJoRadius
import com.jojo.listen.ui.theme.JoJoType

/**
 * The weightless Night-Glass control set (DESIGN.md §5): hairline 1dp
 * borders, transparent or 5%-white fills, state shown through quiet
 * background shifts — never saturated fills. Nothing here is a "card".
 */

/** A 1dp hairline — every divider and notch stroke in the system. */
@Composable
fun HairlineDivider(modifier: Modifier = Modifier) {
    Box(
        modifier = modifier
            .fillMaxWidth()
            .height(1.dp)
            .background(JoJoColors.Hairline),
    )
}

/**
 * The primary button ("Sync now"): 5%-white glass fill, 1dp hairline border,
 * Ink text — a faint raised pane, never a saturated CTA.
 */
@Composable
fun NightGlassButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    leading: (@Composable () -> Unit)? = null,
) {
    Button(
        onClick = onClick,
        enabled = enabled,
        modifier = modifier.height(32.dp),
        shape = androidx.compose.foundation.shape.RoundedCornerShape(JoJoRadius.SM.dp),
        colors = ButtonDefaults.buttonColors(
            containerColor = JoJoColors.GlassFill,
            contentColor = JoJoColors.Ink,
            disabledContainerColor = Color.Transparent,
            disabledContentColor = JoJoColors.InkFaint,
        ),
        border = BorderStroke(1.dp, JoJoColors.Hairline),
        contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 12.dp),
    ) {
        leading?.invoke()
        if (leading != null) androidx.compose.foundation.layout.Spacer(Modifier.width(6.dp))
        Text(text = text, style = JoJoType.body.copy(color = JoJoColors.Ink))
    }
}

/**
 * Icon buttons: 28×28, fully transparent at rest, hairline press tint. Used
 * for back, settings, transport, the surface toggles.
 */
@Composable
fun NightIconButton(
    icon: ImageVector,
    contentDescription: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    tint: Color = JoJoColors.Ink,
    enabled: Boolean = true,
) {
    IconButton(
        onClick = onClick,
        enabled = enabled,
        modifier = modifier.size(28.dp),
    ) {
        Icon(
            imageVector = icon,
            contentDescription = contentDescription,
            tint = if (enabled) tint else JoJoColors.InkFaint,
        )
    }
}

/**
 * The secondary pill ("surface launchers", cockpit toggles): transparent,
 * hairline border, fully rounded; active state brightens the border toward
 * Iris (a ring, not a fill — the active word keeps "the" accent).
 */
@Composable
fun NightPill(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    active: Boolean = false,
    enabled: Boolean = true,
    mono: Boolean = false,
) {
    OutlinedButton(
        onClick = onClick,
        enabled = enabled,
        modifier = modifier.height(28.dp),
        shape = androidx.compose.foundation.shape.RoundedCornerShape(JoJoRadius.PILL.dp),
        colors = ButtonDefaults.outlinedButtonColors(
            contentColor = if (enabled) JoJoColors.Ink else JoJoColors.InkFaint,
        ),
        border = BorderStroke(
            width = 1.dp,
            color = when {
                !enabled -> JoJoColors.Hairline
                active -> JoJoColors.IrisSoft
                else -> JoJoColors.Hairline
            },
        ),
        contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 12.dp),
    ) {
        Text(
            text = text,
            style = if (mono) JoJoType.mono else JoJoType.caption,
        )
    }
}

/** The quiet 14dp working spinner (Sync now in flight). */
@Composable
fun NightSpinner(modifier: Modifier = Modifier) {
    CircularProgressIndicator(
        modifier = modifier.size(14.dp),
        strokeWidth = 1.dp,
        color = JoJoColors.InkMuted,
        trackColor = Color.Transparent,
    )
}

/** Formats a position as `mm:ss` (mono's stable-width numbers). */
fun formatMonoTime(positionMs: Long): String {
    val totalSeconds = positionMs / 1000
    val minutes = totalSeconds / 60
    val seconds = totalSeconds % 60
    return "%02d:%02d".format(minutes, seconds)
}

/** Formats a playback rate as `1.0×` (mono). */
fun formatMonoRate(rate: Float): String = "%.1f×".format(rate)
