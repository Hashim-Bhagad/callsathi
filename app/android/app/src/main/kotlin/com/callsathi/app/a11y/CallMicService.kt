package com.callsathi.app.a11y

import android.accessibilityservice.AccessibilityService
import android.content.Intent
import android.view.accessibility.AccessibilityEvent

/**
 * Keeps the mic available during calls. Reads no screen content and takes no
 * actions. Android can bind at boot, so only a Guard request may start Flutter.
 */
class CallMicService : AccessibilityService() {
    companion object {
        var connected: CallMicService? = null
            private set
    }

    private var window: AccessibilityOverlay? = null

    override fun onServiceConnected() {
        connected = this
    }

    fun showOverlay(width: Int, height: Int, drag: Boolean): Boolean {
        if (window != null) return true
        return try {
            val overlay = AccessibilityOverlay(this)
            window = overlay
            overlay.show(width, height, drag)
            true
        } catch (_: RuntimeException) {
            // The system can revoke the window token while the Guard is starting.
            closeOverlay()
            false
        }
    }

    fun closeOverlay() {
        val overlay = window ?: return
        window = null
        overlay.close()
    }

    private fun disconnect() {
        if (connected === this) connected = null
        if (window != null) {
            closeOverlay()
            OverlayBridge.disconnected()
        }
    }

    override fun onUnbind(intent: Intent): Boolean {
        disconnect()
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        disconnect()
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) = Unit
    override fun onInterrupt() = Unit
}
