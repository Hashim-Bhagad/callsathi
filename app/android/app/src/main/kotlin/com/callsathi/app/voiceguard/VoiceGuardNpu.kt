package com.callsathi.app.voiceguard

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtProvider
import ai.onnxruntime.OrtSession
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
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
 * - ADSP_LIBRARY_PATH starts with nativeLibraryDir, set before the first
 *   session, so the DSP loader finds the skel there.
 *
 * Every call answers on the main thread; every failure is an error result,
 * never a crash of the Guard or a call. Inference runs on one background
 * thread per Flutter engine.
 */
class VoiceGuardNpu private constructor(private val context: Context) {

    private val worker: ExecutorService = Executors.newSingleThreadExecutor { r ->
        Thread(r, "VoiceGuardNpu").apply { isDaemon = true }
    }
    private val main = Handler(Looper.getMainLooper())
    private var session: OrtSession? = null
    private var inputName: String? = null

    private fun handle(method: String, args: Map<*, *>?, result: MethodChannel.Result) {
        when (method) {
            "probe" -> run(result) { probe(args?.get("anySnapdragon") == true) }
            "load" -> {
                val path = args?.get("path") as? String
                if (path == null) {
                    result.success(mapOf("ok" to false, "error" to "no path"))
                    return
                }
                run(result) { load(path) }
            }
            "infer" -> {
                val window = args?.get("window") as? FloatArray
                if (window == null || window.size != WINDOW_SAMPLES) {
                    result.error("bad_window", "window must be $WINDOW_SAMPLES floats", null)
                    return
                }
                runOrError(result) { infer(window) }
            }
            "unload" -> run(result) {
                close()
                null
            }
            else -> result.notImplemented()
        }
    }

    /** Runs [block] on the worker; a throw becomes `{ok: false, error}`. */
    private fun run(result: MethodChannel.Result, block: () -> Any?) {
        submit(result) {
            try {
                val v = block()
                main.post { result.success(v) }
            } catch (t: Throwable) {
                main.post { result.success(mapOf("ok" to false, "supported" to false, "error" to describe(t), "reason" to describe(t))) }
            }
        }
    }

    /** Runs [block] on the worker; a throw becomes a channel error. */
    private fun runOrError(result: MethodChannel.Result, block: () -> Any?) {
        submit(result) {
            try {
                val v = block()
                main.post { result.success(v) }
            } catch (t: Throwable) {
                main.post { result.error("npu_failed", describe(t), null) }
            }
        }
    }

    private fun submit(result: MethodChannel.Result, task: () -> Unit) {
        try {
            worker.execute(task)
        } catch (t: Throwable) {
            result.error("npu_busy", describe(t), null)
        }
    }

    private fun probe(anySnapdragon: Boolean): Map<String, Any?> {
        val maker = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.SOC_MANUFACTURER else null
        val soc = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.SOC_MODEL else null
        val providers = try {
            OrtEnvironment.getAvailableProviders().map { it.name }
        } catch (t: Throwable) {
            emptyList()
        }
        val reason = when {
            Build.VERSION.SDK_INT < Build.VERSION_CODES.S -> "Android is older than 12"
            maker != "QTI" -> "the chip is not a Snapdragon ($maker)"
            !anySnapdragon && soc != TARGET_SOC -> "the NPU model is built for $TARGET_SOC, this chip is $soc"
            OrtProvider.QNN.name !in providers -> "this build has no QNN runtime"
            else -> null
        }
        return mapOf(
            "supported" to (reason == null),
            "reason" to (reason ?: "ok"),
            "socManufacturer" to maker,
            "socModel" to soc,
            "providers" to providers,
        )
    }

    private fun load(path: String): Map<String, Any?> {
        close()
        val file = File(path)
        if (!file.isFile) return mapOf("ok" to false, "error" to "model.onnx is missing")
        if (!File(file.parentFile, "model.bin").isFile) return mapOf("ok" to false, "error" to "model.bin is missing")
        setDspPath()
        val start = SystemClock.elapsedRealtime()
        val env = OrtEnvironment.getEnvironment()
        try {
            // ORT 1.29's Android AAR sends usage telemetry by default.
            env.setTelemetry(false)
        } catch (t: Throwable) {
            Log.w(TAG, "could not turn off ORT telemetry: ${t.javaClass.simpleName}")
        }
        val opts = OrtSession.SessionOptions()
        try {
            opts.addQnn(
                mapOf(
                    "backend_path" to "libQnnHtp.so",
                    "htp_performance_mode" to PERFORMANCE_MODE,
                ),
            )
            // A graph the NPU does not take fails here instead of running on the CPU.
            opts.addConfigEntry("session.disable_cpu_ep_fallback", "1")
            val s = env.createSession(path, opts)
            session = s
            inputName = s.inputNames.first()
        } finally {
            opts.close()
        }
        val ms = SystemClock.elapsedRealtime() - start
        Log.i(TAG, "loaded on QNN HTP ($PERFORMANCE_MODE) in $ms ms")
        return mapOf("ok" to true, "loadMs" to ms)
    }

    private fun infer(window: FloatArray): Map<String, Any?> {
        val s = session ?: throw IllegalStateException("not loaded")
        val env = OrtEnvironment.getEnvironment()
        val start = SystemClock.elapsedRealtime()
        OnnxTensor.createTensor(env, FloatBuffer.wrap(window), longArrayOf(1, WINDOW_SAMPLES.toLong())).use { input ->
            s.run(mapOf(inputName!! to input)).use { out ->
                // The first output, whatever it is named (output_0 or spoof_logit).
                val tensor = out.get(0) as? OnnxTensor ?: throw IllegalStateException("output is not a tensor")
                val logit = tensor.floatBuffer.get(0)
                return mapOf("logit" to logit.toDouble(), "ms" to (SystemClock.elapsedRealtime() - start))
            }
        }
    }

    private fun close() {
        val s = session
        session = null
        inputName = null
        try {
            s?.close()
        } catch (t: Throwable) {
            Log.w(TAG, "close failed: ${t.javaClass.simpleName}")
        }
    }

    /**
     * The DSP's loader searches ADSP_LIBRARY_PATH for the skel. Ours goes
     * first, then the vendor defaults, once per process.
     */
    private fun setDspPath() {
        if (dspPathSet) return
        val dir = context.applicationInfo.nativeLibraryDir
        Os.setenv("ADSP_LIBRARY_PATH", "$dir;$VENDOR_DSP_PATHS", true)
        dspPathSet = true
    }

    private fun describe(t: Throwable): String = "${t.javaClass.simpleName}: ${t.message ?: ""}".take(300)

    companion object {
        const val CHANNEL = "callsathi/voiceguard_npu"
        private const val TAG = "VoiceGuardNpu"
        private const val WINDOW_SAMPLES = 64600
        private const val TARGET_SOC = "SM8975"

        /**
         * HTP clock vote. A window comes every 2 s (10 s once the voice has
         * settled) and AI Hub measured 60 ms a window at its default vote,
         * so the NPU idles over 95% of the time even when slower. A power
         * saver vote lets DCVS keep clocks low and the DSP sleep between
         * windows, for battery and heat (the hackathon tracker scores both),
         * at some cost in latency that the 2 s stride absorbs. "burst" pins
         * the clocks high and keeps the DSP awake: right for a benchmark,
         * wrong for a 10-minute call. [verify on device: ms per window]
         */
        private const val PERFORMANCE_MODE = "power_saver"

        private const val VENDOR_DSP_PATHS =
            "/odm/lib/rfsa/adsp;/vendor/lib/rfsa/adsp;/system/lib/rfsa/adsp;/system/vendor/lib/rfsa/adsp;/dsp"

        @Volatile
        private var dspPathSet = false

        private val hosts = HashMap<BinaryMessenger, VoiceGuardNpu>()

        fun attach(context: Context, messenger: BinaryMessenger) {
            val host = VoiceGuardNpu(context.applicationContext)
            synchronized(hosts) { hosts.put(messenger, host) }?.shutdown()
            MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
                host.handle(call.method, call.arguments as? Map<*, *>, result)
            }
        }

        fun detach(messenger: BinaryMessenger) {
            MethodChannel(messenger, CHANNEL).setMethodCallHandler(null)
            synchronized(hosts) { hosts.remove(messenger) }?.shutdown()
        }
    }

    private fun shutdown() {
        worker.execute { close() }
        worker.shutdown()
    }
}
