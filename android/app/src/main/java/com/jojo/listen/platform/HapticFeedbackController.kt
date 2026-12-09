package com.jojo.listen.platform

import android.content.Context
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager

/**
 * The Remote-role feedback channel (CONTEXT.md): what the learner *feels*
 * from a pocket on the commute. Implemented over `VibratorManager` (API 31+)
 * falling back to `Vibrator` (API 26–30), always via [VibrationEffect].
 *
 *  - a subtle light tick on a normal subtitle line change;
 *  - a distinct double pulse when the line entering is marked **Needs-work**,
 *    so the learner knows to pay attention without looking.
 *
 * The interface ([HapticFeedback]) keeps the engine controller JVM-testable.
 */
interface HapticFeedback {
    /** A 12 ms whisper — "the line changed." */
    fun lightTick()

    /** Two short pulses — "this line is on your Needs-work list." */
    fun needsWorkPulse()
}

class HapticFeedbackController(private val context: Context) : HapticFeedback {

    /** The Settings toggle ("haptics_enabled"); checked before every pulse. */
    @Volatile
    var enabled: Boolean = true

    override fun lightTick() {
        if (!enabled) return
        val vibrator = vibrator() ?: return
        val effect = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            VibrationEffect.createPredefined(VibrationEffect.EFFECT_TICK)
        } else {
            // API 26–28 have no predefined effects; a 12 ms pulse reads the same.
            VibrationEffect.createOneShot(TICK_MS, VibrationEffect.DEFAULT_AMPLITUDE)
        }
        vibrator.vibrate(effect)
    }

    override fun needsWorkPulse() {
        if (!enabled) return
        val vibrator = vibrator() ?: return
        // 24 ms pulse · 80 ms gap · 24 ms pulse — unmistakably "two", not "one".
        vibrator.vibrate(VibrationEffect.createWaveform(doublePulseTimings, -1))
    }

    private fun vibrator(): Vibrator? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            context.getSystemService(VibratorManager::class.java)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Vibrator::class.java)
        }

    companion object {
        private const val TICK_MS = 12L
        private val doublePulseTimings = longArrayOf(0, 24, 80, 24)
    }
}
