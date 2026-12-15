package com.callsathi.app.calllog

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.provider.CallLog
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Reads CallLog.Calls with READ_CALL_LOG alone.
 *
 * The call_log plugin (6.0.1) refuses every query unless WRITE_CALL_LOG is
 * granted too. CallSathi only reads the call log, so the manifest removes
 * WRITE_CALL_LOG, and every plugin query failed: missed calls never reached
 * Memory and no call got its call-log talk time. Seen on the emulator as a
 * "Guard effect unavailable" after each call.
 *
 * Channel `callsathi/call_log`, method `since` {fromMs} -> rows newer than
 * fromMs, oldest first: {number, type, date, duration, name}. Attached to the
 * app engine (MainActivity) and the Guard engine (CallSathiApplication).
 */
object CallLogReader {
    const val CHANNEL = "callsathi/call_log"
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    private val projection = arrayOf(
        CallLog.Calls.NUMBER,
        CallLog.Calls.TYPE,
        CallLog.Calls.DATE,
        CallLog.Calls.DURATION,
        CallLog.Calls.CACHED_NAME,
    )

    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            if (call.method != "since") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (app.checkSelfPermission(Manifest.permission.READ_CALL_LOG) != PackageManager.PERMISSION_GRANTED) {
                result.error("PERMISSION", "READ_CALL_LOG is not granted", null)
                return@setMethodCallHandler
            }
            val fromMs = call.argument<Number>("fromMs")?.toLong() ?: 0L
            worker.execute {
                try {
                    val rows = query(app, fromMs)
                    main.post { result.success(rows) }
                } catch (e: Exception) {
                    // The type only: a message could carry a number.
                    main.post { result.error("QUERY", e.javaClass.simpleName, null) }
                }
            }
        }
    }

    fun detach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler(null)
    }

    private fun query(context: Context, fromMs: Long): List<Map<String, Any?>> {
        val out = ArrayList<Map<String, Any?>>()
        context.contentResolver.query(
            CallLog.Calls.CONTENT_URI,
            projection,
            "${CallLog.Calls.DATE} > ?",
            arrayOf(fromMs.toString()),
            "${CallLog.Calls.DATE} ASC",
        )?.use { c ->
            val number = c.getColumnIndexOrThrow(CallLog.Calls.NUMBER)
            val type = c.getColumnIndexOrThrow(CallLog.Calls.TYPE)
            val date = c.getColumnIndexOrThrow(CallLog.Calls.DATE)
            val duration = c.getColumnIndexOrThrow(CallLog.Calls.DURATION)
            val name = c.getColumnIndexOrThrow(CallLog.Calls.CACHED_NAME)
            while (c.moveToNext()) {
                out.add(
                    mapOf(
                        "number" to c.getString(number),
                        "type" to c.getInt(type),
                        "date" to c.getLong(date),
                        "duration" to c.getLong(duration),
                        "name" to c.getString(name),
                    ),
                )
            }
        }
        return out
    }
}
