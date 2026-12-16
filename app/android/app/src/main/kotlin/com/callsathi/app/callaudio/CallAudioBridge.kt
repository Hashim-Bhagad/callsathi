package com.callsathi.app.callaudio

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.FileDescriptor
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
    private const val POLL_MS = 250
    private const val STALLED_AFTER = 40 // polls: 10 s without a sample

    // One capture at a time for the whole app: the next one waits here until
    // the last one has let go of the call.
    private val worker = Executors.newSingleThreadExecutor { Thread(it, "GuardCallAudio") }

    // Asking a helper for its state can block, so never on the main thread.
    private val asking = Executors.newSingleThreadExecutor { Thread(it, "CallAudioState") }
    private val captures = mutableMapOf<BinaryMessenger, Capture>()

    @Volatile private var adb: ICallAudio? = null

    /** State and access, for the Guard and the screens. */
    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, METHODS).setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> asking.execute {
                    val status = status(app)
                    main.post { result.success(status) }
                }
                // Answers once the helper has let go of the call.
                "stop" -> {
                    captures[messenger]?.onCancel(null)
                    worker.execute { main.post { result.success(null) } }
                }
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
        capture.onCancel(null)
    }

    /** A newer helper from adb replaces the older one. */
    @Synchronized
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
        @Volatile private var active: EventChannel.EventSink? = null

        override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
            active = events // Ends an older one too.
            worker.execute { capture(events) }
        }

        /** The worker sees this within [POLL_MS], closes the pipe and stops the helper. */
        override fun onCancel(arguments: Any?) {
            active = null
        }

        private fun capture(sink: EventChannel.EventSink) {
            if (active !== sink) return
            var service: ICallAudio? = null
            try {
                // The helper records as the shell user, so Android does not check this for it.
                check(app.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                    "CallSathi may not record"
                }
                val found = liveAdb() ?: CallAudioShizuku.connect(app)
                service = found
                check(found.version() == CallAudioService.VERSION) { "The helper is from another version" }
                if (active !== sink) return
                found.start().use { pipe ->
                    while (active === sink) {
                        val bytes = ByteArray(FRAME)
                        if (!fill(pipe, sink, bytes)) return fail(sink, "ended", "Call audio ended.")
                        main.post { if (active === sink) sink.success(bytes) }
                    }
                }
            } catch (e: Exception) {
                fail(sink, "open", "Call audio failed: ${e.javaClass.simpleName}")
            } finally {
                // The pipe is closed by now, so the helper ends even without
                // this. Stopping waits until it has let go of the call.
                runCatching { service?.stop() }
            }
        }

        /** False at the end of the stream, after a cancel, or when no sound comes for 10 s. */
        private fun fill(pipe: ParcelFileDescriptor, sink: EventChannel.EventSink, bytes: ByteArray): Boolean {
            val fd: FileDescriptor = pipe.fileDescriptor
            val ready = arrayOf(StructPollfd().also { it.fd = fd; it.events = OsConstants.POLLIN.toShort() })
            var at = 0
            var empty = 0
            while (at < bytes.size) {
                if (active !== sink || empty == STALLED_AFTER) return false
                if (Os.poll(ready, POLL_MS) == 0) {
                    empty++
                    continue
                }
                empty = 0
                val count = Os.read(fd, bytes, at, bytes.size - at)
                if (count <= 0) return false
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
