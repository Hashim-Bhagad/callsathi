package com.callsathi.app

import android.Manifest
import android.app.role.RoleManager
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsAnimation
import com.callsathi.app.a11y.AccessibilityBridge
import com.callsathi.app.audio.AudioClipper
import com.callsathi.app.calendar.CalendarBridge
import com.callsathi.app.callaudio.CallAudioBridge
import com.callsathi.app.calllog.CallLogReader
import com.callsathi.app.screening.ScreeningBridge
import com.callsathi.app.voiceguard.VoiceGuardNpu
import com.callsathi.app.whatsapp.WhatsAppInbox
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pendingRoleResult: MethodChannel.Result? = null
    private var pendingSmsResult: MethodChannel.Result? = null
    private var pendingSmsNames: List<String> = emptyList()
    private var routeChannel: MethodChannel? = null

    /**
     * Android starts a recreated activity, or one reopened from Recents, with
     * its old Intent: that link was opened already.
     */
    override fun onCreate(savedInstanceState: Bundle?) {
        val fromRecents = intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (savedInstanceState != null || fromRecents) intent.removeExtra(EXTRA_ROUTE)
        super.onCreate(savedInstanceState)
    }

    /**
     * A warm start from the overlay's "Ask about this Person" or the Guard
     * notification (flutter_foreground_task `launchApp`): the "route" extra
     * is read as the initial route only on a cold start, so it is handed to
     * Dart here, where DeepLinks checks it and navigates.
     */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val route = intent.getStringExtra(EXTRA_ROUTE) ?: return
        routeChannel?.invokeMethod("route", route)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) resyncKeyboardInsets()
    }

    private var watchingKeyboard = false

    /**
     * Flutter's keyboard sync (API 30+) replays a deferred keyboard animation
     * when the window comes back, and can end it on the keyboard's old height
     * if the keyboard closed while the app was covered (Home, an incoming
     * call). Every screen then keeps a blank band where the keyboard was,
     * until the keyboard is next used. So on focus, and after each keyboard
     * animation ends, a window with no keyboard up hands the FlutterView its
     * real insets. Posted, so it lands after Flutter's own handler.
     */
    private fun resyncKeyboardInsets() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val view = findViewById<View>(FLUTTER_VIEW_ID) ?: return
        watchKeyboardAnimations(view)
        view.post {
            val insets = view.rootWindowInsets ?: return@post
            if (!insets.isVisible(WindowInsets.Type.ime())) view.onApplyWindowInsets(insets)
        }
    }

    /**
     * Flutter's own animation callback sits on the FlutterView and passes
     * animations on, so one on its parent sees the same keyboard animations.
     */
    private fun watchKeyboardAnimations(view: View) {
        if (watchingKeyboard || Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val parent = view.parent as? View ?: return
        parent.setWindowInsetsAnimationCallback(
            object : WindowInsetsAnimation.Callback(DISPATCH_MODE_CONTINUE_ON_SUBTREE) {
                override fun onProgress(insets: WindowInsets, running: MutableList<WindowInsetsAnimation>) = insets

                override fun onEnd(animation: WindowInsetsAnimation) {
                    if (animation.typeMask and WindowInsets.Type.ime() != 0) resyncKeyboardInsets()
                }
            },
        )
        watchingKeyboard = true
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        routeChannel = MethodChannel(messenger, ROUTE_CHANNEL)
        ScreeningBridge.attach(messenger)
        AudioClipper.attach(messenger)
        CallLogReader.attach(this, messenger)
        // "Add to Google Calendar" and free or busy (app engine only).
        CalendarBridge.attach(this, messenger)
        AccessibilityBridge.attach(this, messenger)
        CallAudioBridge.attach(this, messenger)
        WhatsAppInbox.attach(this, messenger)
        // The model check and the Debug screen run in this engine.
        VoiceGuardNpu.attach(this, messenger)
        MethodChannel(messenger, ScreeningBridge.METHODS_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isRoleHeld" -> result.success(isScreeningRoleHeld())
                "isRoleAvailable" -> result.success(roleManager()?.isRoleAvailable(RoleManager.ROLE_CALL_SCREENING) == true)
                "requestRole" -> requestScreeningRole(result)
                else -> result.notImplemented()
            }
        }
        // Battery saver: the app's pixel effects hold still while it is on.
        MethodChannel(messenger, DEVICE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isPowerSaveMode" -> result.success(getSystemService(PowerManager::class.java)?.isPowerSaveMode == true)
                else -> result.notImplemented()
            }
        }
        // SMS split by use: receive and read for the OTP shield (permissions
        // checklist), send only once an Emergency contact is picked.
        // permission_handler can only ask for the whole SMS group.
        MethodChannel(messenger, SMS_PERMISSIONS_CHANNEL).setMethodCallHandler { call, result ->
            val names = smsNames(call.argument<String>("use"))
            if (names == null) {
                result.notImplemented()
                return@setMethodCallHandler
            }
            when (call.method) {
                "status" -> result.success(smsStatus(names))
                "request" -> requestSms(names, result)
                else -> result.notImplemented()
            }
        }
    }

    private fun smsNames(use: String?): List<String>? = when (use) {
        "read" -> listOf(Manifest.permission.RECEIVE_SMS, Manifest.permission.READ_SMS)
        "send" -> listOf(Manifest.permission.SEND_SMS)
        else -> null
    }

    /** granted, plus whether Android would still show its dialog (rationale). */
    private fun smsStatus(names: List<String>): Map<String, Boolean> = mapOf(
        "granted" to names.all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED },
        "rationale" to names.any { shouldShowRequestPermissionRationale(it) },
    )

    private fun requestSms(names: List<String>, result: MethodChannel.Result) {
        if (names.all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }) {
            result.success(smsStatus(names))
            return
        }
        pendingSmsResult?.success(smsStatus(pendingSmsNames))
        pendingSmsResult = result
        pendingSmsNames = names
        requestPermissions(names.toTypedArray(), REQUEST_SMS)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_SMS) return
        pendingSmsResult?.success(smsStatus(pendingSmsNames))
        pendingSmsResult = null
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        routeChannel = null
        ScreeningBridge.detach(flutterEngine.dartExecutor.binaryMessenger)
        CallLogReader.detach(flutterEngine.dartExecutor.binaryMessenger)
        CalendarBridge.detach(flutterEngine.dartExecutor.binaryMessenger)
        AccessibilityBridge.detach(flutterEngine.dartExecutor.binaryMessenger)
        CallAudioBridge.detach(flutterEngine.dartExecutor.binaryMessenger)
        WhatsAppInbox.detach(flutterEngine.dartExecutor.binaryMessenger)
        VoiceGuardNpu.detach(flutterEngine.dartExecutor.binaryMessenger)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun roleManager(): RoleManager? = getSystemService(RoleManager::class.java)

    private fun isScreeningRoleHeld(): Boolean = roleManager()?.isRoleHeld(RoleManager.ROLE_CALL_SCREENING) == true

    private fun requestScreeningRole(result: MethodChannel.Result) {
        val rm = roleManager()
        if (rm == null || !rm.isRoleAvailable(RoleManager.ROLE_CALL_SCREENING)) {
            result.success(false)
            return
        }
        if (rm.isRoleHeld(RoleManager.ROLE_CALL_SCREENING)) {
            result.success(true)
            return
        }
        pendingRoleResult?.success(false)
        pendingRoleResult = result
        @Suppress("DEPRECATION")
        startActivityForResult(rm.createRequestRoleIntent(RoleManager.ROLE_CALL_SCREENING), REQUEST_SCREENING_ROLE)
    }

    @Deprecated("FlutterActivity still routes results through onActivityResult")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQUEST_SCREENING_ROLE) {
            pendingRoleResult?.success(isScreeningRoleHeld())
            pendingRoleResult = null
            return
        }
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    private companion object {
        const val REQUEST_SCREENING_ROLE = 0xC511
        const val REQUEST_SMS = 0xC512
        const val SMS_PERMISSIONS_CHANNEL = "callsathi/sms_permissions"
        const val ROUTE_CHANNEL = "callsathi/route"
        const val DEVICE_CHANNEL = "callsathi/device"
        const val EXTRA_ROUTE = "route"
    }
}
