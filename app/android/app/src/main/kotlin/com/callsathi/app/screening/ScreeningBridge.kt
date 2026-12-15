package com.callsathi.app.screening

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

/**
 * Hands screened-call events to every Flutter engine that listens (the Guard
 * engine in the foreground service, and the app engine when it is open).
 *
 * Everything runs on the main looper, so no locks are needed. If no engine is
 * listening yet (the Guard engine is still starting), the newest event is kept
 * for [PENDING_TTL_MS] and replayed to the first listener.
 */
object ScreeningBridge {
    const val EVENTS_CHANNEL = "callsathi/screening_events"
    const val METHODS_CHANNEL = "callsathi/screening"

    private const val PENDING_TTL_MS = 10_000L

    private val main = Handler(Looper.getMainLooper())
    private val sinks = LinkedHashMap<BinaryMessenger, EventChannel.EventSink>()
    private val channels = HashMap<BinaryMessenger, EventChannel>()
    private var pending: Map<String, Any>? = null
    private var pendingAt = 0L

    fun attach(messenger: BinaryMessenger) {
        main.post {
            if (channels.containsKey(messenger)) return@post
            val channel = EventChannel(messenger, EVENTS_CHANNEL)
            channel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    sinks[messenger] = events
                    val p = pending
                    if (p != null && SystemClock.elapsedRealtime() - pendingAt < PENDING_TTL_MS) {
                        events.success(p)
                    }
                    pending = null
                }

                override fun onCancel(arguments: Any?) {
                    sinks.remove(messenger)
                }
            })
            channels[messenger] = channel
        }
    }

    fun detach(messenger: BinaryMessenger) {
        main.post {
            channels.remove(messenger)?.setStreamHandler(null)
            sinks.remove(messenger)
        }
    }

    /** Called from the screening service after it has already allowed the call. */
    fun publish(event: Map<String, Any>) {
        main.post {
            if (sinks.isEmpty()) {
                pending = event
                pendingAt = SystemClock.elapsedRealtime()
                return@post
            }
            for (sink in sinks.values.toList()) {
                try {
                    sink.success(event)
                } catch (_: RuntimeException) {
                    // A dying engine must never affect the others.
                }
            }
        }
    }
}
