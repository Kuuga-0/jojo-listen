package com.jojo.listen.core

/**
 * Cue timeline helpers shared by the pass tracker, the loop controller, and
 * the engine controller. All pure functions over a sorted cue list.
 */
object CueMath {

    /** The cue containing [positionMs], or null in a gap / empty track. */
    fun activeCueIndex(cues: List<SubtitleCue>, positionMs: Long): Int? {
        // Binary search on start times; cues are sorted and non-overlapping.
        var lo = 0
        var hi = cues.size - 1
        while (lo <= hi) {
            val mid = (lo + hi) / 2
            val cue = cues[mid]
            when {
                positionMs < cue.startTimeMs -> hi = mid - 1
                positionMs > cue.endTimeMs -> lo = mid + 1
                else -> return mid
            }
        }
        return null
    }

    /** Index of the next cue whose start is after [positionMs], or null. */
    fun nextCueIndex(cues: List<SubtitleCue>, positionMs: Long): Int? {
        val i = cues.indexOfFirst { it.startTimeMs > positionMs }
        return if (i == -1) null else i
    }

    /**
     * Index of the cue to jump to when "previous" is pressed from
     * [positionMs]: if the playhead is inside cue i, go to cue i−1's start
     * (repeating a line); if it sits exactly at a cue start, restart from
     * the cue before that.
     */
    fun previousCueIndex(cues: List<SubtitleCue>, positionMs: Long): Int? {
        if (cues.isEmpty()) return null
        val i = cues.indexOfLast { it.startTimeMs < positionMs }
        return if (i == -1) null else i
    }

    /** Nearest cue start to [timeMs] (the A point snaps to a line start). */
    fun snapToStartTime(cues: List<SubtitleCue>, timeMs: Long): Long {
        if (cues.isEmpty()) return timeMs
        return cues.minByOrNull { kotlin.math.abs(it.startTimeMs - timeMs) }!!.startTimeMs
    }

    /** Nearest cue end to [timeMs] (the B point snaps to a line end). */
    fun snapToEndTime(cues: List<SubtitleCue>, timeMs: Long): Long {
        if (cues.isEmpty()) return timeMs
        return cues.minByOrNull { kotlin.math.abs(it.endTimeMs - timeMs) }!!.endTimeMs
    }
}
