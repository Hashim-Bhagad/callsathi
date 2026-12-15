package com.callsathi.app.buzz

import android.content.Context
import android.media.AudioAttributes
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * One vibration pattern on request, for the OTP shield and the first Likely
 * scam of a call (the OTP shield pattern in FINAL_PLAN: `[0, 400, 200, 400]`).
 *
 * Flutter's HapticFeedback gives only a short tick, which a User holding the
 * phone at their ear on a call does not notice. Alarm usage, so it still
 * goes off with the phone on silent: these are the two moments CallSathi
 * must reach the User.
 */
object Buzzer {
    const val CHANNEL = "com.callsathi.app/buzz"

    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "buzz" -> {
                    val pattern = (call.argument<List<Number>>("pattern") ?: emptyList()).map { it.toLong() }
                    result.success(buzz(app, pattern))
                }
                else -> result.notImplemented()
            }
        }
    }

    fun detach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler(null)
    }

    private fun buzz(context: Context, pattern: List<Long>): Boolean {
        if (pattern.size < 2 || pattern.any { it < 0 }) return false
        val vibrator = vibrator(context) ?: return false
        if (!vibrator.hasVibrator()) return false
        val attrs = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build()
        @Suppress("DEPRECATION")
        vibrator.vibrate(VibrationEffect.createWaveform(pattern.toLongArray(), -1), attrs)
        return true
    }

    private fun vibrator(context: Context): Vibrator? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            context.getSystemService(VibratorManager::class.java)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }
}
