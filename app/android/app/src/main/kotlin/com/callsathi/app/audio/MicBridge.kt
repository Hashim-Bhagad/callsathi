package com.callsathi.app.audio

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors

/** Guard-only fallback. Leave effects, audio focus and the call's routing alone. */
object MicBridge {
    private const val CHANNEL = "callsathi/mic_pcm"
    private const val RATE = 16000
    private const val FRAME = RATE / 20 // 50 ms of mono samples
    private val main = Handler(Looper.getMainLooper())
    private val handlers = mutableMapOf<BinaryMessenger, Capture>()

    fun attach(context: Context, messenger: BinaryMessenger) {
        val capture = handlers.getOrPut(messenger) { Capture(context.applicationContext) }
        EventChannel(messenger, CHANNEL).setStreamHandler(capture)
    }

    fun detach(messenger: BinaryMessenger) {
        EventChannel(messenger, CHANNEL).setStreamHandler(null)
        handlers.remove(messenger)?.close()
    }

    private class Capture(private val app: Context) : EventChannel.StreamHandler {
        // A new listen waits for the previous recorder's release, off the main thread.
        private val worker = Executors.newSingleThreadExecutor { Thread(it, "GuardMic") }
        @Volatile private var active: EventChannel.EventSink? = null
        private var reading: AudioRecord? = null

        override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
            onCancel(null)
            active = events
            worker.execute { capture(events) }
        }

        @Synchronized
        override fun onCancel(arguments: Any?) {
            active = null
            // Wake a blocking read. Only the worker releases the recorder.
            runCatching { reading?.stop() }
            reading = null
        }

        fun close() {
            onCancel(null)
            worker.shutdown()
        }

        private fun capture(sink: EventChannel.EventSink) {
            if (active !== sink) return
            var recorder: AudioRecord? = null
            try {
                if (app.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                    return fail(sink, "permission", "Microphone access is off.")
                }
                val mono = AudioFormat.CHANNEL_IN_MONO
                val pcm = AudioFormat.ENCODING_PCM_16BIT
                val min = AudioRecord.getMinBufferSize(RATE, mono, pcm)
                if (min <= 0) return fail(sink, "init", "Mic format is not supported.")
                val mic = AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, RATE, mono, pcm, maxOf(min, FRAME * 4))
                recorder = mic
                if (mic.state != AudioRecord.STATE_INITIALIZED) return fail(sink, "init", "Could not open the mic.")
                if (active !== sink) return
                mic.startRecording()
                if (mic.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                    return fail(sink, "start", "Could not start the mic.")
                }
                synchronized(this) {
                    if (active !== sink) return
                    reading = mic
                }
                val samples = ShortArray(FRAME)
                while (active === sink) {
                    val count = mic.read(samples, 0, FRAME, AudioRecord.READ_BLOCKING)
                    if (count < 0) return fail(sink, "read", "Mic read failed ($count).")
                    if (count == 0) continue
                    val bytes = ByteArray(count * 2)
                    ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().put(samples, 0, count)
                    main.post { if (active === sink) sink.success(bytes) }
                }
            } catch (_: SecurityException) {
                fail(sink, "permission", "Microphone access is off.")
            } catch (_: RuntimeException) {
                fail(sink, "mic", "Mic capture failed.")
            } finally {
                synchronized(this) { reading = null }
                runCatching { recorder?.release() }
            }
        }

        private fun fail(sink: EventChannel.EventSink, code: String, message: String) {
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
