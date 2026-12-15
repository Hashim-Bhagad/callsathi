package com.callsathi.app.a11y

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Guard engine only. All window and service callbacks run on Android's main thread. */
object OverlayBridge {
    private var guard: MethodChannel? = null

    fun attach(messenger: BinaryMessenger) {
        val channel = MethodChannel(messenger, "callsathi/accessibility_overlay")
        guard = channel
        channel.setMethodCallHandler { call, result ->
            val service = CallMicService.connected
            when (call.method) {
                "showOverlay" -> result.success(
                    service != null && AccessibilityBridge.isEnabled(service) && service.showOverlay(
                        call.argument<Int>("width")!!,
                        call.argument<Int>("height")!!,
                        call.argument<Boolean>("enableDrag")!!,
                    ),
                )
                "closeOverlay" -> {
                    service?.closeOverlay()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun disconnected() {
        guard?.invokeMethod("disconnected", null)
    }

    fun detach() {
        guard?.setMethodCallHandler(null)
        guard = null
        CallMicService.connected?.closeOverlay()
    }
}
