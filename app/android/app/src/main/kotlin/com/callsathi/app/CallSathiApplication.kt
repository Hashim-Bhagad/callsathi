package com.callsathi.app

import android.app.Activity
import android.app.Application
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import com.callsathi.app.a11y.OverlayBridge
import com.callsathi.app.audio.MicBridge
import com.callsathi.app.boot.BootReceiver
import com.callsathi.app.buzz.Buzzer
import com.callsathi.app.buzz.EarVoice
import com.callsathi.app.callaudio.CallAudioBridge
import com.callsathi.app.calllog.CallLogReader
import com.callsathi.app.screening.ScreeningBridge
import com.callsathi.app.sms.SmsBridge
import com.callsathi.app.voiceguard.VoiceGuardNpu
import com.callsathi.app.whatsapp.WhatsAppInbox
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
        warnIfStartedWithoutUi()
        FlutterForegroundTaskPlugin.addTaskLifecycleListener(object : FlutterForegroundTaskLifecycleListener {
            private var messenger: BinaryMessenger? = null

            override fun onEngineCreate(flutterEngine: FlutterEngine?) {
                val m = flutterEngine?.dartExecutor?.binaryMessenger ?: return
                messenger = m
                ScreeningBridge.attach(m)
                OverlayBridge.attach(m)
                MicBridge.attach(this@CallSathiApplication, m)
                CallAudioBridge.attachGuard(this@CallSathiApplication, m)
                SmsBridge.attach(this@CallSathiApplication, m)
                WhatsAppInbox.attach(this@CallSathiApplication, m)
                CallLogReader.attach(this@CallSathiApplication, m)
                Buzzer.attach(this@CallSathiApplication, m)
                // Tips in the User's earbuds during a call (off unless the User turns it on).
                EarVoice.attach(this@CallSathiApplication, m)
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
                    CallAudioBridge.detach(it)
                    SmsBridge.detach(it)
                    WhatsAppInbox.detach(it)
                    CallLogReader.detach(it)
                    Buzzer.detach(it)
                    EarVoice.detach(it)
                    VoiceGuardNpu.detach(it)
                }
                messenger = null
            }
        })
    }

    /**
     * A new process may only be handling a screened call or background work,
     * and then call protection stays off: a microphone service cannot start
     * from the background. Tell the User within seconds, not at the next
     * 15-minute watch. When a screen opens, the app turns protection back on
     * by itself, so there is no notice (and no sound) on every cold start.
     */
    private fun warnIfStartedWithoutUi() {
        var uiOpened = false
        val screens = object : ActivityLifecycleCallbacks {
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {
                uiOpened = true
            }

            override fun onActivityStarted(activity: Activity) {}
            override fun onActivityResumed(activity: Activity) {}
            override fun onActivityPaused(activity: Activity) {}
            override fun onActivityStopped(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
            override fun onActivityDestroyed(activity: Activity) {}
        }
        registerActivityLifecycleCallbacks(screens)
        Handler(Looper.getMainLooper()).postDelayed({
            unregisterActivityLifecycleCallbacks(screens)
            if (!uiOpened) BootReceiver.postTurnOnNotice(this)
        }, NOTICE_DELAY_MS)
    }

    private companion object {
        const val NOTICE_DELAY_MS = 5_000L
    }
}
