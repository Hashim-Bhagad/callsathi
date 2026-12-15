package com.callsathi.app.voiceguard

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.os.SystemClock
import android.system.Os
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.FloatBuffer
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * VoiceGuard on the NPU: ONNX Runtime's QNN execution provider on the HTP
 * (Hexagon) backend, through the ORT Java API (FINAL_PLAN 8, NPU plan path B).
 * The Flutter plugin's own "QNN" option passes no options, so it cannot pick
 * the HTP backend.
 *
 * The model is Qualcomm AI Hub's precompiled_qnn_onnx export: model.onnx is
 * one EPContext node that names ./model.bin, the QNN context binary, so the
 * session is created from the model.onnx path, never from bytes.
 *
 * Setup the DSP needs (microsoft/onnxruntime#31353, which matches Qualcomm's
 * own qualcomm/ai-hub-apps Android samples):
 * - the manifest declares libcdsprpc.so with <uses-native-library>;
 * - the APK keeps native libraries extracted (jniLibs.useLegacyPackaging), so
 *   libQnnHtpV85Skel.so is a real file in nativeLibraryDir;
 * - ADSP_LIBRARY_PATH starts with nativeLibraryDir. [setDspPath] sets it once
 *   in Application.onCreate, on the main thread, before any other thread
 *   or ORT call can read the environment.
 *
 * One session for the whole process: the app engine (model check) and the
 * Guard engine (calls) share one worker thread and one session. While one
 * engine holds the session, or while any job runs, a load or window answers
 * "busy" at once (never queued), so the 645 MB context binary is never in
 * memory twice and no call waits behind a hung DSP. When the Dart side gives
 * up on a slow job, it sends "abandon", and the job closes its session when
 * it finally ends.
 *
 * `probe` reports facts only (chip, Android version, providers, build); the
 * Dart side decides whether the phone is supported, so that rule has tests.
 *
 * Every call answers on the main thread; every failure is an error result
 * or a channel error, never a crash of the Guard or a call.
 */
object VoiceGuardNpu {
    const val CHANNEL = "callsathi/voiceguard_npu"
    private const val TAG = "VoiceGuardNpu"
    private const val WINDOW_SAMPLES = 64600

    /**
     * HTP clock vote. A window comes every 2 s (10 s once the voice has
     * settled) and AI Hub measured 60 ms a window at its default vote, so
     * the NPU idles over 95% of the time even when slower. A power saver
     * vote lets DCVS keep clocks low and the DSP sleep between windows, for
     * battery and heat (the hackathon tracker scores both), at some cost in
     * latency that the 2 s stride absorbs. "burst" pins the clocks high and
     * keeps the DSP awake: right for a benchmark, wrong for a 10-minute call.
     * The Dart side switches to the CPU if a window takes over 4 s.
     * [verify on device: ms per window]
     */
    private const val PERFORMANCE_MODE = "power_saver"

    private const val VENDOR_DSP_PATHS =
        "/odm/lib/rfsa/adsp;/vendor/lib/rfsa/adsp;/system/lib/rfsa/adsp;/system/vendor/lib/rfsa/adsp;/dsp"

    /** Loads and windows. One thread, so a hung DSP call blocks only this. */
    private val worker: ExecutorService = Executors.newSingleThreadExecutor { r ->
        Thread(r, "VoiceGuardNpu").apply { isDaemon = true }
    }

    /** Probe and free space, so they still answer while [worker] is busy. */
    private val quick: ExecutorService = Executors.newSingleThreadExecutor { r ->
        Thread(r, "VoiceGuardNpuProbe").apply { isDaemon = true }
    }

    private val main = Handler(Looper.getMainLooper())

    // Read and written on [worker] only.
    private var session: OrtSession? = null
    private var inputName: String? = null

    /** The engine that holds [session]. Written on [worker], read on main too. */
    @Volatile
    private var owner: BinaryMessenger? = null

    /**
     * A load, window or close on [worker]. [abandoned]: the Dart side gave up
     * waiting (a time limit), so when it does finish, its session is closed
     * at once instead of staying loaded with nobody to use it.
     */
    private class Job(val messenger: BinaryMessenger) {
        @Volatile
        var abandoned = false
    }

    /** The job on [worker] now. Main thread only. */
    private var running: Job? = null

    /** Call once from Application.onCreate, on the main thread. */
    fun setDspPath(context: Context) {
        try {
            val dir = context.applicationInfo.nativeLibraryDir
            Os.setenv("ADSP_LIBRARY_PATH", "$dir;$VENDOR_DSP_PATHS", true)
        } catch (t: Throwable) {
            Log.w(TAG, "could not set ADSP_LIBRARY_PATH: ${t.javaClass.simpleName}")
        }
    }

    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            val args = call.arguments as? Map<*, *>
            when (call.method) {
                "probe" -> onThread(quick, result) { probe(app) }
                "freeBytes" -> {
                    val path = args?.get("path") as? String ?: app.filesDir.path
                    onThread(quick, result) { StatFs(path).availableBytes }
                }
                "load" -> {
                    val path = args?.get("path") as? String
                    val busy = busyFor(messenger)
                    when {
                        path == null -> result.success(mapOf("ok" to false, "code" to "missing", "error" to "no path"))
                        // Answer at once: queued behind a busy or hung worker, a
                        // load would wait out the Dart time limit.
                        busy != null -> result.success(mapOf("ok" to false, "code" to "busy", "error" to busy))
                        else -> onWorker(messenger, result, asChannelError = false) { load(path, messenger) }
                    }
                }
                "infer" -> {
                    val window = args?.get("window") as? FloatArray
                    val busy = busyFor(messenger)
                    when {
                        window == null || window.size != WINDOW_SAMPLES ->
                            result.error("bad_window", "window must be $WINDOW_SAMPLES floats", null)
                        busy != null -> result.error("npu_busy", busy, null)
                        else -> onWorker(messenger, result, asChannelError = true) { infer(window, messenger) }
                    }
                }
                "unload" -> {
                    val job = running
                    when {
                        // Our own call is still running: close when it ends.
                        job != null && job.messenger === messenger -> {
                            job.abandoned = true
                            result.success(null)
                        }
                        // The other engine's job: this engine holds no session.
                        job != null -> result.success(null)
                        else -> onWorker(messenger, result, asChannelError = false) {
                            if (owner === messenger) close()
                            null
                        }
                    }
                }
                "abandon" -> {
                    abandon(messenger)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun detach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler(null)
        abandon(messenger)
    }

    /**
     * Main thread. The engine stopped waiting: a running job of its own closes
     * its session when it ends; an idle session of its own closes now.
     */
    private fun abandon(messenger: BinaryMessenger) {
        val job = running
        if (job != null && job.messenger === messenger) {
            job.abandoned = true
            return
        }
        if (job == null && owner === messenger) {
            try {
                worker.execute { if (owner === messenger) close() }
            } catch (t: Throwable) {
                Log.w(TAG, "abandon: ${t.javaClass.simpleName}")
            }
        }
    }

    /** Main thread. Why [messenger] cannot use the NPU now, or null. */
    private fun busyFor(messenger: BinaryMessenger): String? {
        val job = running
        if (job != null) {
            return if (job.messenger === messenger && job.abandoned) {
                "the NPU is still finishing a call that took too long"
            } else {
                "the NPU is busy"
            }
        }
        val holder = owner
        if (holder != null && holder !== messenger) return "the NPU is in use by the other engine"
        return null
    }

    /**
     * Main thread. Runs [block] on [worker] as the [running] job. A throw
     * becomes a channel error ([asChannelError]: npu_busy or npu_failed) or a
     * `{ok: false, code, error}` result. A job its engine abandoned closes
     * its session when it ends.
     */
    private fun onWorker(
        messenger: BinaryMessenger,
        result: MethodChannel.Result,
        asChannelError: Boolean,
        block: () -> Any?,
    ) {
        val job = Job(messenger)
        running = job
        try {
            worker.execute {
                var reply: () -> Unit = {}
                try {
                    val v = block()
                    reply = { result.success(v) }
                } catch (e: BusyException) {
                    val why = e.message
                    if (asChannelError) {
                        reply = { result.error("npu_busy", why, null) }
                    } else {
                        reply = { result.success(mapOf("ok" to false, "code" to "busy", "error" to why)) }
                    }
                } catch (t: Throwable) {
                    val why = describe(t)
                    if (asChannelError) {
                        reply = { result.error("npu_failed", why, null) }
                    } else {
                        reply = { result.success(mapOf("ok" to false, "code" to "host", "error" to why)) }
                    }
                }
                if (job.abandoned && owner === messenger) close()
                main.post {
                    if (running === job) running = null
                    // Abandoned after the check above: close it now, before any
                    // later call from this engine (the worker runs in order).
                    if (job.abandoned && owner === messenger) {
                        try {
                            worker.execute { if (owner === messenger) close() }
                        } catch (t: Throwable) {
                            Log.w(TAG, "late close: ${t.javaClass.simpleName}")
                        }
                    }
                    reply()
                }
            }
        } catch (t: Throwable) {
            running = null
            if (asChannelError) {
                result.error("npu_busy", describe(t), null)
            } else {
                result.success(mapOf("ok" to false, "code" to "busy", "error" to describe(t)))
            }
        }
    }

    /** Runs [block] on [executor] ([quick]); a throw becomes `{ok: false, code: "host", error}`. */
    private fun onThread(executor: ExecutorService, result: MethodChannel.Result, block: () -> Any?) {
        try {
            executor.execute {
                try {
                    val v = block()
                    main.post { result.success(v) }
                } catch (t: Throwable) {
                    main.post { result.success(mapOf("ok" to false, "code" to "host", "error" to describe(t))) }
                }
            }
        } catch (t: Throwable) {
            result.error("npu_busy", describe(t), null)
        }
    }

    private class BusyException(message: String) : Exception(message)

    private fun probe(context: Context): Map<String, Any?> {
        val sdk = Build.VERSION.SDK_INT
        val maker = if (sdk >= Build.VERSION_CODES.S) Build.SOC_MANUFACTURER else null
        val soc = if (sdk >= Build.VERSION_CODES.S) Build.SOC_MODEL else null
        val providers = try {
            OrtEnvironment.getAvailableProviders().map { it.name }
        } catch (t: Throwable) {
            emptyList()
        }
        // minSdk is 29, so longVersionCode (API 28) is always there.
        val version = try {
            context.packageManager.getPackageInfo(context.packageName, 0).longVersionCode
        } catch (e: PackageManager.NameNotFoundException) {
            0L
        }
        return mapOf(
            "sdkInt" to sdk,
            "socManufacturer" to maker,
            "socModel" to soc,
            "providers" to providers,
            // A new app build or a system update gets a new try after a failure.
            "buildKey" to "${Build.FINGERPRINT}|$version",
        )
    }

    private fun load(path: String, messenger: BinaryMessenger): Map<String, Any?> {
        if (session != null && owner !== messenger) {
            return mapOf("ok" to false, "code" to "busy", "error" to "the NPU is in use by the other engine")
        }
        close()
        val file = File(path)
        if (!file.isFile) return mapOf("ok" to false, "code" to "missing", "error" to "model.onnx is missing")
        if (!File(file.parentFile, "model.bin").isFile) {
            return mapOf("ok" to false, "code" to "missing", "error" to "model.bin is missing")
        }
        val start = SystemClock.elapsedRealtime()
        try {
            val env = OrtEnvironment.getEnvironment()
            try {
                // ORT 1.29's Android AAR sends usage telemetry by default.
                env.setTelemetry(false)
            } catch (t: Throwable) {
                Log.w(TAG, "could not turn off ORT telemetry: ${t.javaClass.simpleName}")
            }
            val opts = OrtSession.SessionOptions()
            try {
                opts.addQnn(mapOf("backend_path" to "libQnnHtp.so", "htp_performance_mode" to PERFORMANCE_MODE))
                // A graph the NPU does not take fails here instead of running on the CPU.
                opts.addConfigEntry("session.disable_cpu_ep_fallback", "1")
                val s = env.createSession(path, opts)
                val name = try {
                    s.inputNames.first()
                } catch (t: Throwable) {
                    s.close()
                    throw t
                }
                session = s
                inputName = name
                owner = messenger
            } finally {
                opts.close()
            }
        } catch (t: Throwable) {
            // ORT and QNN failures (and a missing QNN library): the Dart side
            // remembers these for this model and build.
            return mapOf("ok" to false, "code" to "ort", "error" to describe(t))
        }
        val ms = SystemClock.elapsedRealtime() - start
        Log.i(TAG, "loaded on QNN HTP ($PERFORMANCE_MODE) in $ms ms")
        return mapOf("ok" to true, "loadMs" to ms)
    }

    private fun infer(window: FloatArray, messenger: BinaryMessenger): Map<String, Any?> {
        val s = session ?: throw BusyException("not loaded")
        if (owner !== messenger) throw BusyException("the NPU is in use by the other engine")
        val name = inputName ?: throw IllegalStateException("no input name")
        val env = OrtEnvironment.getEnvironment()
        val start = SystemClock.elapsedRealtime()
        OnnxTensor.createTensor(env, FloatBuffer.wrap(window), longArrayOf(1, WINDOW_SAMPLES.toLong())).use { input ->
            s.run(mapOf(name to input)).use { out ->
                // The first output, whatever it is named (output_0 or spoof_logit).
                val tensor = out.get(0) as? OnnxTensor ?: throw IllegalStateException("output is not a tensor")
                val buf = tensor.floatBuffer ?: throw IllegalStateException("output is not float32")
                if (!buf.hasRemaining()) throw IllegalStateException("output is empty")
                val logit = buf.get(0)
                if (!logit.isFinite()) throw IllegalStateException("output is not a finite number")
                return mapOf("logit" to logit.toDouble(), "ms" to (SystemClock.elapsedRealtime() - start))
            }
        }
    }

    private fun close() {
        val s = session
        session = null
        inputName = null
        owner = null
        try {
            s?.close()
        } catch (t: Throwable) {
            Log.w(TAG, "close failed: ${t.javaClass.simpleName}")
        }
    }

    private fun describe(t: Throwable): String = "${t.javaClass.simpleName}: ${t.message ?: ""}".take(300)
}
