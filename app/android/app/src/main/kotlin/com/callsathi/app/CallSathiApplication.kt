package com.callsathi.app

import android.app.Application
import com.callsathi.app.a11y.OverlayBridge
import com.callsathi.app.audio.MicBridge
import com.callsathi.app.buzz.Buzzer
import com.callsathi.app.calllog.CallLogReader
import com.callsathi.app.screening.ScreeningBridge
import com.callsathi.app.sms.SmsBridge
import com.pravera.flutter_foreground_task.FlutterForegroundTaskLifecycleListener
import com.pravera.flutter_foreground_task.FlutterForegroundTaskPlugin
import com.pravera.flutter_foreground_task.FlutterForegroundTaskStarter
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger

/** Wires platform channels into the Guard engine for its lifetime. */
class CallSathiApplication : Application() {

    override fun onCreate() {
        super.onCreate()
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
                }
                messenger = null
            }
        })
    }
}
