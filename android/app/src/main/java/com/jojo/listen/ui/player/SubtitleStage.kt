package com.jojo.listen.ui.player

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.jojo.listen.core.EnglishWordSegmenter
import com.jojo.listen.core.SubtitleCue
import com.jojo.listen.core.SubtitleMode
import com.jojo.listen.core.WordTiming
import com.jojo.listen.ui.theme.JoJoColors
import com.jojo.listen.ui.theme.JoJoRadius
import com.jojo.listen.ui.theme.JoJoType

/**
 * The Subtitle stage — the brightest, largest element on the Player surface
 * by design (DESIGN.md: chrome recedes, content leads).
 *
 *  - **Off** — nothing (blind listening, Step 1 / 5).
 *  - **Native** — the learner's-language line (file or LLM-generated, ADR-0002).
 *  - **Target** — the line, word-segmented; each word clickable (pause +
 *    analysis); the word being heard carries the single Iris fill — the One
 *    Live Moment.
 *  - **Dual** — Target tokens with the Native line beneath.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SubtitleStage(
    mode: SubtitleMode,
    positionMs: Long,
    activeCueIndex: Int,
    targetCues: List<SubtitleCue>,
    nativeCues: List<SubtitleCue>,
    generatedNative: Map<Int, String>,
    onWordTap: (word: String, cue: SubtitleCue) -> Unit,
    modifier: Modifier = Modifier,
) {
    val activeCue = targetCues.getOrNull(activeCueIndex)

    Box(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp),
        contentAlignment = Alignment.Center,
    ) {
        when (mode) {
            SubtitleMode.OFF -> Unit

            SubtitleMode.NATIVE -> {
                val native = nativeCues.getOrNull(activeCueIndex)?.text
                    ?: generatedNative[activeCueIndex]
                NativeLine(text = native)
            }

            SubtitleMode.TARGET -> {
                TargetLine(
                    cue = activeCue,
                    positionMs = positionMs,
                    showNative = false,
                    nativeText = null,
                    onWordTap = onWordTap,
                )
            }

            SubtitleMode.DUAL -> {
                val native = nativeCues.getOrNull(activeCueIndex)?.text
                    ?: generatedNative[activeCueIndex]
                TargetLine(
                    cue = activeCue,
                    positionMs = positionMs,
                    showNative = true,
                    nativeText = native,
                    onWordTap = onWordTap,
                )
            }
        }
    }
}

@Composable
private fun NativeLine(text: String?) {
    if (text == null) return
    Text(
        text = text,
        style = JoJoType.headline,
        textAlign = TextAlign.Center,
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 20.dp),
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TargetLine(
    cue: SubtitleCue?,
    positionMs: Long,
    showNative: Boolean,
    nativeText: String?,
    onWordTap: (word: String, cue: SubtitleCue) -> Unit,
) {
    if (cue == null) return
    val timed = remember(cue) {
        WordTiming.distribute(EnglishWordSegmenter.segment(cue.text), cue)
    }
    val activeWord = remember(timed, positionMs) {
        WordTiming.activeWordIndex(timed, positionMs) ?: -1
    }

    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier.fillMaxWidth(),
    ) {
        // The scrim card: text floats clear over whatever is behind it —
        // functional glass (a legibility floor, not decoration).
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            modifier = Modifier
                .background(JoJoColors.Scrim, RoundedCornerShape(JoJoRadius.SM.dp))
                .padding(horizontal = 12.dp, vertical = 10.dp),
        ) {
            timed.forEachIndexed { index, token ->
                val isActive = index == activeWord
                if (token.token.isPunctuation) {
                    Text(
                        text = token.token.word,
                        style = JoJoType.display.copy(color = JoJoColors.InkMuted),
                    )
                } else {
                    androidx.compose.foundation.text.ClickableText(
                        text = androidx.compose.ui.text.AnnotatedString(token.token.word),
                        style = JoJoType.display.copy(
                            color = if (isActive) JoJoColors.Ink else JoJoColors.Ink,
                            background = if (isActive) JoJoColors.Iris else androidx.compose.ui.graphics.Color.Transparent,
                        ),
                        onClick = { onWordTap(token.token.word, cue) },
                    )
                }
            }
        }
        if (showNative && nativeText != null) {
            Text(
                text = nativeText,
                style = JoJoType.body.copy(color = JoJoColors.InkMuted),
                textAlign = TextAlign.Center,
                modifier = Modifier
                    .padding(top = 8.dp)
                    .height(21.dp),
            )
        }
    }
}
