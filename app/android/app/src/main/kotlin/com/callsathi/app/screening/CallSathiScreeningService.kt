package com.callsathi.app.screening

import android.telecom.Call
import android.telecom.CallScreeningService
import android.util.Log

/**
 * Holds ROLE_CALL_SCREENING. It allows every call at once (the system allows
 * 5 s, our budget is 100 ms) and only then hands {number, direction, ts} to
 * the Guard. It never blocks, silences or delays a call.
 */
class CallSathiScreeningService : CallScreeningService() {

    override fun onScreenCall(callDetails: Call.Details) {
        val ts = System.currentTimeMillis()
        try {
            respondToCall(callDetails, CallResponse.Builder().build())
        } catch (e: RuntimeException) {
            Log.w(TAG, "respondToCall failed: ${e.javaClass.simpleName}")
        }
        try {
            val number = callDetails.handle?.schemeSpecificPart.orEmpty()
            val direction = when (callDetails.callDirection) {
                Call.Details.DIRECTION_INCOMING -> "in"
                Call.Details.DIRECTION_OUTGOING -> "out"
                else -> "unknown"
            }
            ScreeningBridge.publish(mapOf("number" to number, "direction" to direction, "ts" to ts))
            // Never log the number: logcat is readable over adb.
            Log.d(TAG, "screened call direction=$direction")
        } catch (e: RuntimeException) {
            // The type only: a framework message could hold the tel: handle (L6).
            Log.w(TAG, "forwarding the screened call failed: ${e.javaClass.simpleName}")
        }
    }

    private companion object {
        const val TAG = "CallSathiScreening"
    }
}
