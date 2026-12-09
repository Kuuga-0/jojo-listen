package com.jojo.listen.ui.player

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.jojo.listen.core.LineProgress
import com.jojo.listen.core.SubtitleCue
import com.jojo.listen.ui.components.HairlineDivider
import com.jojo.listen.ui.components.formatMonoTime
import com.jojo.listen.ui.theme.JoJoColors
import com.jojo.listen.ui.theme.JoJoRadius
import com.jojo.listen.ui.theme.JoJoType

/**
 * The Needs-work (待加强) list sheet: every marked line, tap to jump straight
 * to it. A quiet ledger — the marks are the learner's own drill queue, not
 * a gamified checklist.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NeedsWorkSheet(
    lines: Map<Int, LineProgress>,
    cues: List<SubtitleCue>,
    onSeekToCue: (cueIndex: Int) -> Unit,
    onClose: () -> Unit,
) {
    val marked = lines.values
        .filter { it.needsWork }
        .sortedBy { it.cueIndex }

    ModalBottomSheet(
        onDismissRequest = onClose,
        containerColor = JoJoColors.NightRaised,
        shape = RoundedCornerShape(topStart = JoJoRadius.LG.dp, topEnd = JoJoRadius.LG.dp),
    ) {
        Column(modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
            Text("待加强 · ${marked.size}", style = JoJoType.title)
            HairlineDivider(Modifier.padding(vertical = 8.dp))
            if (marked.isEmpty()) {
                Text(
                    "Nothing marked. Toggle the Needs-work button on a line you want to drill later.",
                    style = JoJoType.caption,
                    modifier = Modifier.padding(bottom = 24.dp),
                )
            } else {
                LazyColumn(modifier = Modifier.height((marked.size * 44 + 24).coerceAtMost(320).dp)) {
                    items(marked, key = { it.cueIndex }) { line ->
                        val cue = cues.getOrNull(line.cueIndex) ?: return@items
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(44.dp)
                                .clickable { onSeekToCue(line.cueIndex) },
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = cue.text,
                                style = JoJoType.body,
                                maxLines = 1,
                                modifier = Modifier.weight(1f),
                            )
                            Spacer(Modifier.width(8.dp))
                            Text(
                                text = formatMonoTime(cue.startTimeMs),
                                style = JoJoType.mono,
                            )
                        }
                        HairlineDivider()
                    }
                }
            }
        }
    }
}
