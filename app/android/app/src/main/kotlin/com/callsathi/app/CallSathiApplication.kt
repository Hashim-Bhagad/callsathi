package com.callsathi.app

import android.app.Application
import com.callsathi.app.a11y.OverlayBridge
import com.callsathi.app.audio.MicBridge
import com.callsathi.app.buzz.Buzzer
import com.callsathi.app.calllog.CallLogReader
import com.callsathi.app.screening.ScreeningBridge
import com.callsathi.app.sms.SmsBridge
import com.callsathi.app.voiceguard.VoiceGuardNpu
import com.pravera.flutter_foreground_task.FlutterForegroundTaskLifecycleListener
import com.pravera.flutter_foreground_task.FlutterForegroundTaskPlugin
import com.pravera.flutter_foreground_task.FlutterForegroundTaskStarter
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger

/** Wires platform channels into the Guard engine for its lifetime. */
class CallSathiApplication : Application() {

    override fun onCreate() {
        super.onCreate()
        // ONNX Runtime 1.29 reads this before its first environment; with the
        // telemetry provider removed from the manifest, nothing is uploaded.
        try {
            android.system.Os.setenv("ORT_DISABLE_TELEMETRY", "1", true)
        } catch (_: Exception) {
        }
        // The DSP finds libQnnHtpV85Skel.so through this. Set here, once, on
        // the main thread, before any worker thread or ORT call reads the
        // environment (setenv is not safe against concurrent getenv).
        VoiceGuardNpu.setDspPath(this)
        FlutterForegroundTaskPlugin.addTaskLifecycleListener(object : FlutterForegroundTaskLifecycleListener {
            private var messenger: BinaryMessenger? = null

            override fun onEngineCreate(flutterEngine: FlutterEngine?) {
                val m = flutterEngine?.dartExecutor?.binaryMessenger ?: return
                messenger = m
                ScreeningBridge.attach(m)
                OverlayBridge.attach(m)
                MicBridge.attach(this@CallSathiApplication, m)
                SmsBridge.attach(this@CallSathiApplication, m)
                CallLogReader.attach(this@CallSathiApplication, m)
                Buzzer.attach(this@CallSathiApplication, m)
                // VoiceGuard runs in this engine (the Guard), so the NPU host lives here too.
                VoiceGuardNpu.attach(this@CallSathiApplication, m)
            }

            override fun onTaskStart(starter: FlutterForegroundTaskStarter) {}

            override fun onTaskRepeatEvent() {}

            override fun onTaskDestroy() {}

            override fun onEngineWillDestroy() {
                messenger?.let {
                    ScreeningBridge.detach(it)
                    OverlayBridge.detach()
                    MicBridge.detach(it)
                    SmsBridge.detach(it)
                    CallLogReader.detach(it)
                    Buzzer.detach(it)
                    VoiceGuardNpu.detach(it)
                }
                messenger = null
            }
        })
    }
}
