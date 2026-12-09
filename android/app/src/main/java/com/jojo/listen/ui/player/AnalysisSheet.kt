package com.jojo.listen.ui.player

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.jojo.listen.ui.components.HairlineDivider
import com.jojo.listen.ui.components.NightSpinner
import com.jojo.listen.ui.theme.JoJoColors
import com.jojo.listen.ui.theme.JoJoRadius
import com.jojo.listen.ui.theme.JoJoType

/**
 * The Analysis sheet: what a word tap opens. Translation first, then usage
 * contexts, grammar notes, vocabulary — quiet ledger sections divided by
 * hairlines, never cards.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AnalysisSheet(
    state: AnalysisUiState,
    onClose: () -> Unit,
) {
    ModalBottomSheet(
        onDismissRequest = onClose,
        containerColor = JoJoColors.NightRaised,
        shape = RoundedCornerShape(topStart = JoJoRadius.LG.dp, topEnd = JoJoRadius.LG.dp),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                Text(state.word, style = JoJoType.headline)
                Spacer(Modifier.weight(1f))
                if (state.loading) NightSpinner()
            }
            Text(state.sentence, style = JoJoType.body.copy(color = JoJoColors.InkMuted))

            when {
                state.error != null -> {
                    Text(
                        text = state.error,
                        style = JoJoType.body.copy(color = JoJoColors.Error),
                    )
                }
                state.response != null -> {
                    val response = state.response
                    HairlineDivider()
                    SectionLabel("Translation")
                    Text(response.translation, style = JoJoType.headline)

                    if (response.usageContext.isNotEmpty()) {
                        SectionLabel("Usage")
                        response.usageContext.forEach { context ->
                            Column {
                                Text(context.example, style = JoJoType.body.copy(color = JoJoColors.Ink))
                                Text(context.explanation, style = JoJoType.caption)
                            }
                        }
                    }

                    if (response.grammarNotes.isNotEmpty()) {
                        SectionLabel("Grammar")
                        response.grammarNotes.forEach { note ->
                            Column {
                                Text(note.point, style = JoJoType.body.copy(color = JoJoColors.Ink))
                                Text(note.explanation, style = JoJoType.caption)
                            }
                        }
                    }

                    if (response.vocabulary.isNotEmpty()) {
                        SectionLabel("Vocabulary")
                        response.vocabulary.forEach { item ->
                            Column {
                                Row {
                                    Text(item.word, style = JoJoType.body.copy(color = JoJoColors.Ink))
                                    Spacer(Modifier.width(8.dp))
                                    Text(item.pronunciation, style = JoJoType.mono)
                                }
                                Text(item.definition, style = JoJoType.caption)
                            }
                        }
                    }
                }
                else -> {
                    // Loading, nothing to show yet — a quiet hint, no spinner spam.
                    Text("Analyzing…", style = JoJoType.caption)
                }
            }
        }
    }
}

@Composable
private fun SectionLabel(text: String) {
    Text(
        text = text.uppercase(),
        style = JoJoType.label,
        modifier = Modifier.padding(top = 6.dp),
    )
}
