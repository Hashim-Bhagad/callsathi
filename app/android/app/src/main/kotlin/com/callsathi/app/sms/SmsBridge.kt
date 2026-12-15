package com.callsathi.app.sms

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Telephony
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

/**
 * Incoming SMS for the OTP shield, handed straight to the Guard engine.
 *
 * Replaces another_telephony's incoming-SMS receiver. That plugin sends a
 * message to whichever Flutter engine attached last (one static channel), and
 * CallSathi runs several engines (app, Guard, overlay), so an SMS that came
 * while the app was on screen went to an engine that was not listening and
 * the shield never showed. When the app was in the background it started one
 * more Flutter engine just to read the SMS.
 *
 * Here the receiver is registered only while an engine listens (the Guard,
 * that is while call protection is on) and each message goes to every
 * listener. Everything runs on the main looper, so no locks are needed. The
 * body goes to Dart only to be classified there; it is never stored or logged.
 */
object SmsBridge {
    const val EVENTS_CHANNEL = "callsathi/sms_events"

    private val main = Handler(Looper.getMainLooper())
    private val sinks = LinkedHashMap<BinaryMessenger, EventChannel.EventSink>()
    private val channels = HashMap<BinaryMessenger, EventChannel>()
    private var receiver: BroadcastReceiver? = null
    private var registeredWith: Context? = null

    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        main.post {
            if (channels.containsKey(messenger)) return@post
            val channel = EventChannel(messenger, EVENTS_CHANNEL)
            channel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    sinks[messenger] = events
                    register(app)
                }

                override fun onCancel(arguments: Any?) {
                    sinks.remove(messenger)
                    if (sinks.isEmpty()) unregister()
                }
            })
            channels[messenger] = channel
        }
    }

    fun detach(messenger: BinaryMessenger) {
        main.post {
            channels.remove(messenger)?.setStreamHandler(null)
            sinks.remove(messenger)
            if (sinks.isEmpty()) unregister()
        }
    }

    private fun register(context: Context) {
        if (receiver != null) return
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context, intent: Intent) = publish(intent)
        }
        val filter = IntentFilter(Telephony.Sms.Intents.SMS_RECEIVED_ACTION)
        try {
            // Only the system may send this (BROADCAST_SMS); RECEIVE_SMS gates delivery to us.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.registerReceiver(r, filter, Manifest.permission.BROADCAST_SMS, main, Context.RECEIVER_EXPORTED)
            } else {
                context.registerReceiver(r, filter, Manifest.permission.BROADCAST_SMS, main)
            }
            receiver = r
            registeredWith = context
        } catch (_: RuntimeException) {
            // No telephony on this device.
        }
    }

    private fun unregister() {
        val r = receiver ?: return
        runCatching { registeredWith?.unregisterReceiver(r) }
        receiver = null
        registeredWith = null
    }

    private fun publish(intent: Intent) {
        val parts = runCatching { Telephony.Sms.Intents.getMessagesFromIntent(intent) }.getOrNull() ?: return
        val sub = intent.getIntExtra(SUBSCRIPTION_EXTRA, intent.getIntExtra("subscription", -1))
        // When it reached this phone, not the network's time stamp: the shield
        // asks whether the code came during the call.
        val at = System.currentTimeMillis()
        // A long SMS comes in parts; one message per sender.
        parts.filterNotNull().groupBy { it.originatingAddress }.values.forEach { group ->
            val body = group.joinToString("") { it.messageBody.orEmpty() }
            if (body.isEmpty()) return@forEach
            // The sender only tells two messages from the same second apart;
            // Dart keys a digest with it and drops it (M3).
            val from = group.first().originatingAddress.orEmpty()
            val event = mapOf(
                "body" to body,
                "from" to from,
                "sentAt" to group.first().timestampMillis,
                "at" to at,
                "sub" to sub,
            )
            for (sink in sinks.values.toList()) {
                try {
                    sink.success(event)
                } catch (_: RuntimeException) {
                    // A dying engine must never affect the others.
                }
            }
        }
    }

    private const val SUBSCRIPTION_EXTRA = "android.telephony.extra.SUBSCRIPTION_INDEX"
}
