package com.callsathi.app.callaudio

import android.content.Context
import android.media.AudioRecord
import android.os.Binder
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.Process
import android.util.Log
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.system.exitProcess

/**
 * Records both voices of a call from a shell process (uid 2000), which
 * Android lets do it with the speaker off. Started by Shizuku
 * ([CallAudioShizuku]) or by adb ([CallAudioMain]).
 *
 * It only answers the app, streams into a pipe, writes nothing to disk and
 * logs no call data. Capture ends on [stop] or when the pipe breaks, which
 * Android does by itself when the app dies.
 */
class CallAudioService(private val appUid: Int) : ICallAudio.Stub() {
    /** Shizuku loads the class by name and passes the app's own Context. */
    constructor(context: Context) : this(context.applicationInfo.uid)

    private val shell = if (Build.VERSION.SDK_INT >= 31) ShellContext.create() else null

    @Volatile private var capture: Capture? = null

    override fun version(): Int {
        checkCaller()
        return VERSION
    }

    @Synchronized
    override fun start(): ParcelFileDescriptor {
        checkCaller()
        val shell = checkNotNull(shell) { "Call audio needs Android 12 or later" }
        capture?.let {
            it.end()
            it.join(CLOSE_TIMEOUT_MS)
        }
        val (read, write) = ParcelFileDescriptor.createPipe()
        val next = Capture(shell, write)
        capture = next
        next.start()
        val problem = next.awaitOpen() ?: return read // Returning it over Binder closes this copy.
        next.end()
        read.close()
        throw IllegalStateException(problem)
    }

    /** Returns once the recorder is released, so the mic can open next. */
    @Synchronized
    override fun stop() {
        checkCaller()
        capture?.let {
            it.end()
            it.join(CLOSE_TIMEOUT_MS)
        }
        capture = null
    }

    /** Also called by Shizuku itself, when the app is gone or was updated. */
    override fun destroy() {
        val uid = Binder.getCallingUid()
        if (uid != Process.SHELL_UID && uid != Process.ROOT_UID) checkCaller()
        exitProcess(0)
    }

    private fun checkCaller() {
        if (Binder.getCallingUid() != appUid) throw SecurityException("Only CallSathi may use this")
    }

    private class Capture(private val shell: ShellContext, private val pipe: ParcelFileDescriptor) :
        Thread("CallAudio") {
        private val opened = CountDownLatch(1)

        // Not the thread itself: join() waits on that.
        private val lock = Any()
        @Volatile private var problem: String? = null
        @Volatile private var ended = false
        private var recording: AudioRecord? = null

        /** Null once the recorder runs, else what went wrong. */
        fun awaitOpen(): String? =
            if (opened.await(OPEN_TIMEOUT_MS, TimeUnit.MILLISECONDS)) problem else "Call audio took too long to open"

        fun end() {
            ended = true
            // Wakes a blocking read. Only the thread itself releases the recorder.
            synchronized(lock) { runCatching { recording?.stop() } }
        }

        override fun run() {
            var record: AudioRecord? = null
            try {
                // On this thread, not the Binder one: there Android would see the app as the caller.
                val mic = CallAudioRecord.open(shell)
                record = mic
                synchronized(lock) { recording = mic }
                opened.countDown()
                ParcelFileDescriptor.AutoCloseOutputStream(pipe).use { out ->
                    // 1 at 16 kHz, 3 at 48 kHz (open() allows no other): that many samples become one.
                    val group = mic.sampleRate / RATE
                    val samples = ShortArray(FRAMES * 2 * group)
                    val bytes = ByteArray(FRAMES * 4)
                    while (!ended) {
                        val count = mic.read(samples, 0, samples.size, AudioRecord.READ_BLOCKING)
                        if (count < 0) {
                            Log.w(TAG, "Call audio read failed ($count)")
                            break
                        }
                        out.write(bytes, 0, reduce(samples, count, group, bytes))
                    }
                }
            } catch (_: IOException) {
                // The app closed the pipe or died.
            } catch (e: Exception) {
                if (opened.count == 0L) logFailure("Call audio stopped", e)
                problem = e.message ?: e.javaClass.simpleName
            } finally {
                synchronized(lock) { recording = null }
                record?.release()
                runCatching { pipe.close() }
                opened.countDown()
                Log.i(TAG, "Call audio closed")
            }
        }

        /** Averages each [group] of stereo frames into one, as PCM16 LE. Returns the bytes used. */
        private fun reduce(samples: ShortArray, count: Int, group: Int, bytes: ByteArray): Int {
            var at = 0
            for (frame in 0 until count / (2 * group)) {
                for (side in 0..1) {
                    var sum = 0
                    for (i in 0 until group) sum += samples[(frame * group + i) * 2 + side]
                    val value = sum / group
                    bytes[at++] = value.toByte()
                    bytes[at++] = (value shr 8).toByte()
                }
            }
            return at
        }
    }

    companion object {
        const val TAG = "CallAudio"

        /** Raise when this code changes, so Shizuku starts the new one. */
        const val VERSION = 2
        const val RATE = 16_000
        private const val FRAMES = RATE / 50 // 20 ms
        private const val OPEN_TIMEOUT_MS = 4_000L
        private const val CLOSE_TIMEOUT_MS = 1_000L
    }
}

/** Names the first cause. Its message and stack only show up at debug level. */
internal fun logFailure(what: String, e: Throwable) {
    val cause = generateSequence(e) { it.cause }.last()
    Log.w(CallAudioService.TAG, "$what: ${cause.javaClass.simpleName}")
    Log.d(CallAudioService.TAG, what, e)
}
