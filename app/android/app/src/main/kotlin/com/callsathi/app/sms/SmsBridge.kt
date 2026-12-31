package com.callsathi.app.sms

import android.Manifest
import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Telephony
import android.telephony.SmsManager
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * Incoming SMS for the OTP shield and outgoing Emergency-contact SMS, wired
 * straight into the Guard engine.
 *
 * Replaces another_telephony for both directions:
 * - Incoming: that plugin sent each SMS to whichever Flutter engine attached
 *   last, missing the Guard while the app was on screen. Here the receiver is
 *   registered only while an engine listens and each message goes to every
 *   listener. The body goes to Dart only to be classified there; it is never
 *   stored or logged.
 * - Outgoing: that plugin (and permission_handler's SMS group) requires
 *   READ_SMS and RECEIVE_SMS alongside SEND_SMS, so a User who skipped Read
 *   SMS could never send an Emergency alert. Sending directly through
 *   SmsManager needs only SEND_SMS and reports the real radio result code.
 *
 * Everything runs on the main looper, so no locks are needed.
 */
object SmsBridge {
    const val EVENTS_CHANNEL = "callsathi/sms_events"
    const val SEND_CHANNEL = "callsathi/sms_send"

    private val main = Handler(Looper.getMainLooper())
    private val sinks = LinkedHashMap<BinaryMessenger, EventChannel.EventSink>()
    private val channels = HashMap<BinaryMessenger, EventChannel>()
    private val sendChannels = HashMap<BinaryMessenger, MethodChannel>()
    private val activeSends = HashMap<BinaryMessenger, MutableList<PendingSend>>()
    private var receiver: BroadcastReceiver? = null
    private var registeredWith: Context? = null
    private var nextSendId = 1
    private var nextRequestCode = 1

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

            val sendChannel = MethodChannel(messenger, SEND_CHANNEL)
            sendChannel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "canSend" -> result.success(canSend(app))
                    "send" -> send(
                        app = app,
                        messenger = messenger,
                        to = call.argument<String>("to").orEmpty(),
                        body = call.argument<String>("body").orEmpty(),
                        timeoutMs = call.argument<Number>("timeoutMs")?.toLong() ?: DEFAULT_SEND_TIMEOUT_MS,
                        result = result,
                    )
                    else -> result.notImplemented()
                }
            }
            sendChannels[messenger] = sendChannel
        }
    }

    fun detach(messenger: BinaryMessenger) {
        main.post {
            channels.remove(messenger)?.setStreamHandler(null)
            sinks.remove(messenger)
            if (sinks.isEmpty()) unregister()
            sendChannels.remove(messenger)?.setMethodCallHandler(null)
            activeSends.remove(messenger)?.toList()?.forEach { it.cancel() }
        }
    }

    private fun canSend(context: Context): Boolean =
        context.checkSelfPermission(Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED

    private fun smsManager(context: Context): SmsManager? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            context.getSystemService(SmsManager::class.java)
        } else {
            @Suppress("DEPRECATION")
            SmsManager.getDefault()
        }

    private fun send(
        app: Context,
        messenger: BinaryMessenger,
        to: String,
        body: String,
        timeoutMs: Long,
        result: MethodChannel.Result,
    ) {
        if (!canSend(app)) {
            result.error("PERMISSION", "SEND_SMS is not granted", null)
            return
        }
        if (to.isBlank() || body.isEmpty()) {
            result.error("INVALID_ARGS", "Recipient and body are required", null)
            return
        }
        val sms = smsManager(app)
        if (sms == null) {
            result.error("UNAVAILABLE", "SmsManager unavailable", null)
            return
        }
        val parts = runCatching { sms.divideMessage(body) }.getOrNull()
        if (parts == null || parts.isEmpty()) {
            result.error("SEND_FAILED", "EmptyMessage", null)
            return
        }

        val action = "${app.packageName}.SMS_SENT.${nextSendId++}"
        val pending = PendingSend(app, messenger, action, parts.size, result) { m, p ->
            activeSends[m]?.let { list ->
                list.remove(p)
                if (list.isEmpty()) activeSends.remove(m)
            }
        }
        if (!pending.start(timeoutMs)) return
        activeSends.getOrPut(messenger) { mutableListOf() }.add(pending)

        val piFlags = PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE
        try {
            if (parts.size == 1) {
                val intent = Intent(action).setPackage(app.packageName)
                val sentPi = PendingIntent.getBroadcast(app, nextRequestCode++, intent, piFlags)
                sms.sendTextMessage(to, null, parts[0], sentPi, null)
            } else {
                val sentIntents = ArrayList<PendingIntent>(parts.size)
                repeat(parts.size) {
                    val intent = Intent(action).setPackage(app.packageName)
                    sentIntents.add(PendingIntent.getBroadcast(app, nextRequestCode++, intent, piFlags))
                }
                sms.sendMultipartTextMessage(to, null, parts, sentIntents, null)
            }
        } catch (e: Exception) {
            pending.failSync(e)
        }
    }

    private class PendingSend(
        private val app: Context,
        private val messenger: BinaryMessenger,
        private val action: String,
        private var remaining: Int,
        private val result: MethodChannel.Result,
        private val onDone: (BinaryMessenger, PendingSend) -> Unit,
    ) : BroadcastReceiver() {
        private var done = false
        private var ok = 0
        private var failed = 0
        private val timeoutTask = Runnable { finish("unknown") }

        fun start(timeoutMs: Long): Boolean {
            val filter = IntentFilter(action)
            try {
                ContextCompat.registerReceiver(app, this, filter, null, main, ContextCompat.RECEIVER_NOT_EXPORTED)
            } catch (e: RuntimeException) {
                // The type only: a message could carry the recipient or text.
                result.error("SEND_FAILED", e.javaClass.simpleName, null)
                return false
            }
            main.postDelayed(timeoutTask, timeoutMs.coerceAtLeast(1L))
            return true
        }

        override fun onReceive(context: Context, intent: Intent) {
            if (done) return
            if (resultCode == Activity.RESULT_OK) ok++ else failed++
            remaining--
            if (remaining <= 0) {
                val outcome = when {
                    failed == 0 -> "sent"
                    ok == 0 -> "failed"
                    else -> "unknown"
                }
                finish(outcome)
            }
        }

        fun failSync(e: Exception) {
            if (done) return
            done = true
            cleanup()
            // The type only: a message could carry the recipient or text.
            runCatching { result.error("SEND_FAILED", e.javaClass.simpleName, null) }
        }

        fun cancel() {
            if (done) return
            done = true
            cleanup()
        }

        private fun finish(outcome: String) {
            if (done) return
            done = true
            cleanup()
            runCatching { result.success(outcome) }
        }

        private fun cleanup() {
            main.removeCallbacks(timeoutTask)
            runCatching { app.unregisterReceiver(this) }
            onDone(messenger, this)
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
    private const val DEFAULT_SEND_TIMEOUT_MS = 30_000L
}
