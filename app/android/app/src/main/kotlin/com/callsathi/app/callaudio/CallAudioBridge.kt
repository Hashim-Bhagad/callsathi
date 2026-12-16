package com.callsathi.app.callaudio

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.InputStream
import java.util.concurrent.Executors

/**
 * Both voices of a call for the Guard, from whichever helper is alive: the one
 * adb started first, else Shizuku's. Listening opens the capture.
 */
object CallAudioBridge {
    private const val METHODS = "callsathi/call_audio"
    private const val EVENTS = "callsathi/call_pcm"
    private const val FRAME = CallAudioService.RATE / 20 * 4 // 50 ms of stereo PCM16
    private const val TAG = CallAudioService.TAG
    private val main = Handler(Looper.getMainLooper())
    private val captures = mutableMapOf<BinaryMessenger, Capture>()

    @Volatile private var adb: ICallAudio? = null

    /** State and access, for the Guard and the screens. */
    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, METHODS).setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> result.success(status(app))
                "requestAccess" -> try {
                    CallAudioShizuku.requestAccess(app)
                    result.success(null)
                } catch (e: RuntimeException) {
                    result.error("access", e.javaClass.simpleName, null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** The audio itself, for the Guard only. */
    fun attachGuard(context: Context, messenger: BinaryMessenger) {
        attach(context, messenger)
        val capture = captures.getOrPut(messenger) { Capture(context.applicationContext) }
        EventChannel(messenger, EVENTS).setStreamHandler(capture)
    }

    fun detach(messenger: BinaryMessenger) {
        MethodChannel(messenger, METHODS).setMethodCallHandler(null)
        val capture = captures.remove(messenger) ?: return
        EventChannel(messenger, EVENTS).setStreamHandler(null)
        capture.close()
    }

    /** A newer helper from adb replaces the older one. */
    fun attachAdb(service: ICallAudio) {
        val old = adb
        adb = service
        runCatching { old?.destroy() }
    }

    private fun liveAdb(): ICallAudio? = adb?.takeIf { it.asBinder().pingBinder() }

    private fun status(app: Context): Map<String, String> = when {
        Build.VERSION.SDK_INT < 31 -> mapOf("state" to "unsupported")
        liveAdb() != null -> mapOf("state" to "ready", "via" to "adb")
        else -> mapOf("state" to CallAudioShizuku.state(app), "via" to "shizuku")
    }

    private class Capture(private val app: Context) : EventChannel.StreamHandler {
        // A new listen waits for the previous capture's end, off the main thread.
        private val worker = Executors.newSingleThreadExecutor { Thread(it, "GuardCallAudio") }
        @Volatile private var active: EventChannel.EventSink? = null
        @Volatile private var helper: ICallAudio? = null

        override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
            onCancel(null)
            active = events
            worker.execute { capture(events) }
        }

        override fun onCancel(arguments: Any?) {
            active = null
            // Ends the stream, so the worker's read returns.
            runCatching { helper?.stop() }
            helper = null
        }

        fun close() {
            onCancel(null)
            worker.shutdown()
        }

        private fun capture(sink: EventChannel.EventSink) {
            if (active !== sink) return
            var service: ICallAudio? = null
            try {
                val found = liveAdb() ?: CallAudioShizuku.connect(app)
                service = found
                check(found.version() == CallAudioService.VERSION) { "The helper is from another version" }
                if (active !== sink) return
                helper = found
                ParcelFileDescriptor.AutoCloseInputStream(found.start()).use { pipe ->
                    while (active === sink) {
                        val bytes = ByteArray(FRAME)
                        if (!pipe.fill(bytes)) return fail(sink, "ended", "Call audio ended.")
                        main.post { if (active === sink) sink.success(bytes) }
                    }
                }
            } catch (e: Exception) {
                fail(sink, "open", "Call audio failed: $e")
            } finally {
                // The pipe is closed by now, so the helper ends even without this.
                runCatching { service?.stop() }
            }
        }

        private fun InputStream.fill(bytes: ByteArray): Boolean {
            var at = 0
            while (at < bytes.size) {
                val count = read(bytes, at, bytes.size - at)
                if (count < 0) return false
                at += count
            }
            return true
        }

        private fun fail(sink: EventChannel.EventSink, code: String, message: String) {
            if (active === sink) Log.w(TAG, message)
            main.post {
                if (active === sink) {
                    active = null
                    sink.error(code, message, null)
                    sink.endOfStream()
                }
            }
        }
    }
}
