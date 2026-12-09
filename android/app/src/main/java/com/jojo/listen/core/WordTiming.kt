package com.jojo.listen.core

/**
 * Distributes word tokens across a cue's time range (mirrors the desktop
 * `calculateWordTiming`): words are spaced evenly over the line, punctuation
 * inherits the boundary of the preceding word, and the token under the
 * playhead is "the word you are hearing right now" — the single Iris moment
 * the Night-Glass system reserves (DESIGN.md, One Live Moment Rule).
 */
object WordTiming {

    data class TimedToken(
        val token: WordToken,
        val startMs: Long,
        /** Exclusive end (a zero-length word sits at its start). */
        val endMs: Long,
    )

    fun distribute(tokens: List<WordToken>, cue: SubtitleCue): List<TimedToken> {
        val wordCount = tokens.count { !it.isPunctuation }
        if (wordCount == 0) {
            return tokens.map { TimedToken(it, cue.startTimeMs, cue.endTimeMs) }
        }
        val wordDuration = (cue.endTimeMs - cue.startTimeMs) / wordCount
        var wordIndex = 0
        return tokens.map { token ->
            if (token.isPunctuation) {
                val boundary = cue.startTimeMs + wordIndex * wordDuration
                TimedToken(token, boundary, boundary)
            } else {
                val start = cue.startTimeMs + wordIndex * wordDuration
                wordIndex++
                TimedToken(token, start, start + wordDuration)
            }
        }
    }

    /** The index of the timed word containing [positionMs], or null. */
    fun activeWordIndex(tokens: List<TimedToken>, positionMs: Long): Int? =
        tokens.indexOfFirst { !it.token.isPunctuation && positionMs >= it.startMs && positionMs < it.endMs }
            .takeIf { it != -1 }
}
