package com.callsathi.app.a11y

import android.annotation.SuppressLint
import android.graphics.PixelFormat
import android.view.Gravity
import android.view.MotionEvent
import android.view.ViewConfiguration
import android.view.WindowManager
import android.view.WindowManager.LayoutParams
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterTextureView
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

/** One window per call. Only the service's WindowManager has the accessibility token. */
internal class AccessibilityOverlay(private val service: CallMicService) {
    private val manager = service.getSystemService(WindowManager::class.java)!!
    private val params = LayoutParams().apply {
        type = LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
        flags = LayoutParams.FLAG_NOT_FOCUSABLE or LayoutParams.FLAG_HARDWARE_ACCELERATED
        format = PixelFormat.TRANSLUCENT
        gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
    }
    private val view = FlutterView(service, FlutterTextureView(service).apply { isOpaque = false })
    private val slop = ViewConfiguration.get(service).scaledTouchSlop
    private var engine: FlutterEngine? = null
    private var draggable = false
    private var pillX = 0
    private var pillY = 0

    @SuppressLint("ClickableViewAccessibility") // Flutter handles taps and semantics.
    fun show(width: Int, height: Int, drag: Boolean) {
        // No plugin registration: the normal overlay plugin owns its cached
        // engine and process-wide message channel even when its window is shut.
        val renderer = FlutterEngine(service.applicationContext, null, false)
        engine = renderer
        val messenger = renderer.dartExecutor.binaryMessenger
        // Match FlutterOverlayWindow.resizeOverlay and moveOverlay in this engine only.
        MethodChannel(messenger, "x-slayer/overlay").setMethodCallHandler { call, result ->
            if (call.method == "resizeOverlay") {
                resize(call.argument<Int>("width")!!, call.argument<Int>("height")!!,
                    call.argument<Boolean>("enableDrag")!!)
                result.success(update())
            } else result.notImplemented()
        }
        MethodChannel(messenger, "x-slayer/overlay_channel").setMethodCallHandler { call, result ->
            if (call.method == "moveOverlay") {
                result.success(move(px(call.argument<Int>("x")!!), px(call.argument<Int>("y")!!)))
            } else result.notImplemented()
        }
        resize(width, height, drag)
        view.setOnTouchListener { _, event -> dragPill(event) }
        view.attachToFlutterEngine(renderer)
        view.isFocusable = true
        view.isFocusableInTouchMode = true
        manager.addView(view, params)
        if (fullScreen) view.requestFocus()
        val bundle = FlutterInjector.instance().flutterLoader().findAppBundlePath()
        renderer.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(bundle, "accessibilityOverlayMain"))
        renderer.lifecycleChannel.appIsResumed()
    }

    private fun px(dp: Int) = (dp * service.resources.displayMetrics.density).roundToInt()

    private fun resize(width: Int, height: Int, drag: Boolean) {
        // The full-width card scrolls in Flutter. Keep the pill's position for collapse.
        draggable = drag && width > 0
        params.width = if (width > 0) px(width) else LayoutParams.MATCH_PARENT
        params.height = if (height > 0) px(height) else LayoutParams.MATCH_PARENT
        params.x = if (draggable) pillX else 0
        params.y = if (draggable) pillY else 0
        // Only the full-screen OTP shield takes key focus, so Back reaches
        // Flutter and dismisses it. The pill and card leave keys to the call.
        fullScreen = width <= 0 && height <= 0 && !drag
        params.flags = if (fullScreen) {
            LayoutParams.FLAG_HARDWARE_ACCELERATED
        } else {
            LayoutParams.FLAG_NOT_FOCUSABLE or LayoutParams.FLAG_HARDWARE_ACCELERATED
        }
    }

    private var fullScreen = false

    private fun update(): Boolean = runCatching {
        manager.updateViewLayout(view, params)
        if (fullScreen) view.requestFocus()
    }.isSuccess

    private fun move(x: Int, y: Int): Boolean {
        if (!draggable) return false
        val screen = service.resources.displayMetrics
        val edge = (screen.widthPixels - params.width).coerceAtLeast(0) / 2
        pillX = x.coerceIn(-edge, edge)
        pillY = y.coerceIn(0, (screen.heightPixels - params.height).coerceAtLeast(0))
        params.x = pillX
        params.y = pillY
        return update()
    }

    private var downX = 0f
    private var downY = 0f
    private var startX = 0
    private var startY = 0
    private var dragging = false

    private fun dragPill(event: MotionEvent): Boolean {
        if (!draggable) return false
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                dragging = false
                downX = event.rawX
                downY = event.rawY
                startX = pillX
                startY = pillY
            }
            MotionEvent.ACTION_MOVE -> {
                val dx = event.rawX - downX
                val dy = event.rawY - downY
                if (!dragging && dx * dx + dy * dy > slop * slop) {
                    // Cancel Flutter's pending tap before moving the window under the finger.
                    dragging = true
                    val cancel = MotionEvent.obtain(event)
                    cancel.action = MotionEvent.ACTION_CANCEL
                    view.onTouchEvent(cancel)
                    cancel.recycle()
                }
                if (dragging) move(startX + dx.roundToInt(), startY + dy.roundToInt())
            }
            MotionEvent.ACTION_CANCEL, MotionEvent.ACTION_UP -> {
                val consumed = dragging
                dragging = false
                return consumed
            }
        }
        return dragging
    }

    fun close() {
        val renderer = engine ?: return
        engine = null
        // The system may already have removed the window on service unbind.
        runCatching { manager.removeViewImmediate(view) }
        try {
            view.detachFromFlutterEngine()
        } finally {
            renderer.destroy()
        }
    }
}
