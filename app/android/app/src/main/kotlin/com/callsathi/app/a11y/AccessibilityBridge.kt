package com.callsathi.app.a11y

import android.accessibilityservice.AccessibilityServiceInfo
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.provider.Settings
import android.view.accessibility.AccessibilityManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Method channel "callsathi/accessibility": is [CallMicService] on, and opening its Settings page. */
object AccessibilityBridge {
    const val CHANNEL = "callsathi/accessibility"

    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isEnabled" -> result.success(isEnabled(app))
                "isConnected" -> result.success(CallMicService.connected != null && isEnabled(app))
                "openSettings" -> {
                    val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    result.success(runCatching { app.startActivity(intent) }.isSuccess)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun detach(messenger: BinaryMessenger) = MethodChannel(messenger, CHANNEL).setMethodCallHandler(null)

    fun isEnabled(context: Context): Boolean {
        val mine = ComponentName(context, CallMicService::class.java)
        val am = context.getSystemService(AccessibilityManager::class.java) ?: return false
        return am.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK).any {
            val info = it.resolveInfo?.serviceInfo ?: return@any false
            info.packageName == mine.packageName && info.name == mine.className
        }
    }
}
