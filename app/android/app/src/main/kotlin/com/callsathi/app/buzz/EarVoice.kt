package com.callsathi.app.buzz

import android.annotation.TargetApi
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

/**
 * One short sentence spoken into the User's earbuds or headset during a call.
 *
 * Speech uses USAGE_VOICE_COMMUNICATION_SIGNALLING. In AOSP's audio policy
 * that usage follows the call's own route while a call is active, so it
 * plays on the same earbuds as the call, and app playback is not mixed into
 * the call's uplink. This has NOT been proven on every phone (vendor audio
 * policies differ): the setting is off by default until it is tried on a
 * real call.
 *
 * Right before each sentence, and again every [WATCH_MS] while it plays, the
 * real route is checked: a call must be active (mode IN_CALL or
 * IN_COMMUNICATION) and the call's device must be a headset (Bluetooth SCO,
 * BLE headset, hearing aid, wired headset or headphones, USB headset).
 * Loudspeaker, the plain earpiece and anything unknown are refused, and a
 * sentence stops at once if the route changes or the call ends.
 *
 * The voice runs on the phone: only an installed English voice that needs
 * no network is used (en-IN first), never a cloud voice; without one,
 * nothing is said. The speech engine starts on first use. No audio focus is
 * requested. The text is never logged. Everything runs on the main thread without
 * blocking: the engine speaks on its own thread.
 */
object EarVoice {
    const val CHANNEL = "com.callsathi.app/ear_voice"
    private const val TAG = "EarVoice"
    private const val WATCH_MS = 150L
    private const val INIT_TIMEOUT_MS = 4_000L

    private val main = Handler(Looper.getMainLooper())
    private var app: Context? = null
    private var tts: TextToSpeech? = null
    private var ready = false
    private var pending: Pending? = null
    private var current: String? = null
    private var sequence = 0
    private var generation = 0
    private var deviceCallback: AudioDeviceCallback? = null

    private class Pending(val text: String, val reply: (String) -> Unit)

    fun attach(context: Context, messenger: BinaryMessenger) {
        app = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            var answered = false
            val reply = { r: String ->
                if (!answered) {
                    answered = true
                    result.success(r)
                }
            }
            try {
                when (call.method) {
                    "speak" -> {
                        val text = call.argument<String>("text")
                        if (text.isNullOrBlank()) reply(UNAVAILABLE) else speak(text, reply)
                    }
                    "stop" -> {
                        stopNow()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                Log.w(TAG, "call failed: ${e.javaClass.simpleName}")
                if (call.method == "speak") reply(UNAVAILABLE) else if (!answered) result.success(null)
            }
        }
    }

    fun detach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler(null)
        shutdown()
    }

    private const val SPOKEN = "spoken"
    private const val NO_HEADSET = "noHeadset"
    private const val UNAVAILABLE = "unavailable"

    private fun audio(): AudioManager? = app?.getSystemService(AudioManager::class.java)

    private fun speak(text: String, reply: (String) -> Unit) {
        val context = app ?: return reply(UNAVAILABLE)
        val am = audio() ?: return reply(UNAVAILABLE)
        if (!headsetRoute(am)) return reply(NO_HEADSET)
        val engine = tts
        if (engine != null && ready) {
            reply(utter(engine, am, text))
            return
        }
        // Only the newest sentence waits for the engine; an older one is dropped.
        pending?.let { it.reply(UNAVAILABLE) }
        val waiting = Pending(text, reply)
        pending = waiting
        main.postDelayed({
            if (pending === waiting) {
                pending = null
                waiting.reply(UNAVAILABLE)
            }
        }, INIT_TIMEOUT_MS)
        if (engine == null) start(context)
    }

    private fun start(context: Context) {
        ready = false
        val gen = ++generation
        // Posted: the engine may call back from its constructor or another thread.
        tts = TextToSpeech(context) { status -> main.post { onInit(gen, status) } }
    }

    private fun onInit(gen: Int, status: Int) {
        val engine = tts
        if (gen != generation || engine == null) return
        try {
            if (status != TextToSpeech.SUCCESS || !setUp(engine)) {
                Log.w(TAG, "speech engine unavailable")
                shutdown()
                return
            }
            ready = true
            val waiting = pending ?: return
            pending = null
            val am = audio()
            waiting.reply(
                when {
                    am == null -> UNAVAILABLE
                    !headsetRoute(am) -> NO_HEADSET
                    else -> utter(engine, am, waiting.text)
                },
            )
        } catch (e: Exception) {
            Log.w(TAG, "speech engine failed: ${e.javaClass.simpleName}")
            shutdown()
        }
    }

    /** en-IN, else English. False when neither can be spoken. */
    private fun setUp(engine: TextToSpeech): Boolean {
        engine.setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION_SIGNALLING)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build(),
        )
        engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) {}

            override fun onDone(utteranceId: String?) = ended(utteranceId)

            @Deprecated("Deprecated in Java")
            override fun onError(utteranceId: String?) = ended(utteranceId)

            override fun onError(utteranceId: String?, errorCode: Int) = ended(utteranceId)

            override fun onStop(utteranceId: String?, interrupted: Boolean) = ended(utteranceId)
        })
        val english = listOf(Locale.forLanguageTag("en-IN"), Locale.ENGLISH, Locale.US).any {
            engine.setLanguage(it) >= TextToSpeech.LANG_AVAILABLE
        }
        if (!english) return false
        // The engine's default may be a network voice, which would send the
        // sentence (names, prices) to a cloud service. Only an installed
        // voice on the phone is used; without one, nothing is said.
        val pick = onPhoneVoice(engine) ?: return false
        return engine.setVoice(pick) == TextToSpeech.SUCCESS
    }

    /** An installed English voice that needs no network, en-IN first. */
    private fun onPhoneVoice(engine: TextToSpeech): Voice? {
        val voices = engine.voices ?: return null
        val local = voices.filter { v ->
            v != null &&
                !v.isNetworkConnectionRequired &&
                v.features?.contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED) != true &&
                v.locale?.language in setOf("en", "eng")
        }
        // Some engines report three-letter codes ("eng", "IND").
        return local.firstOrNull { it.locale?.country in setOf("IN", "IND") } ?: local.firstOrNull()
    }

    private fun utter(engine: TextToSpeech, am: AudioManager, text: String): String {
        val id = "ear${++sequence}"
        // QUEUE_FLUSH: a newer sentence (the scam warning) replaces one still playing.
        if (engine.speak(text, TextToSpeech.QUEUE_FLUSH, Bundle(), id) != TextToSpeech.SUCCESS) {
            return UNAVAILABLE
        }
        current = id
        watch(am)
        return SPOKEN
    }

    private val check = object : Runnable {
        override fun run() {
            if (current == null) return
            val am = audio()
            if (am == null || !headsetRoute(am)) {
                stopNow()
                return
            }
            main.removeCallbacks(this)
            main.postDelayed(this, WATCH_MS)
        }
    }

    private fun watch(am: AudioManager) {
        main.removeCallbacks(check)
        main.postDelayed(check, WATCH_MS)
        if (deviceCallback == null) {
            val cb = object : AudioDeviceCallback() {
                override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) {
                    main.post(check)
                }

                override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) {
                    main.post(check)
                }
            }
            try {
                am.registerAudioDeviceCallback(cb, main)
                deviceCallback = cb
            } catch (e: Exception) {
                Log.w(TAG, "no device callback: ${e.javaClass.simpleName}")
            }
        }
    }

    /** From the engine's thread. */
    private fun ended(id: String?) {
        main.post {
            if (id != null && id == current) unwatch()
        }
    }

    private fun unwatch() {
        current = null
        main.removeCallbacks(check)
        val cb = deviceCallback ?: return
        deviceCallback = null
        try {
            audio()?.unregisterAudioDeviceCallback(cb)
        } catch (_: Exception) {
        }
    }

    private fun stopNow() {
        val playing = current != null
        unwatch()
        pending?.let {
            pending = null
            it.reply(UNAVAILABLE)
        }
        if (playing) {
            try {
                tts?.stop()
            } catch (e: Exception) {
                Log.w(TAG, "stop failed: ${e.javaClass.simpleName}")
            }
        }
    }

    private fun shutdown() {
        stopNow()
        val engine = tts
        tts = null
        ready = false
        try {
            engine?.shutdown()
        } catch (_: Exception) {
        }
    }

    /**
     * True only while a call is active and its audio is on earbuds or a
     * headset. Any doubt is false.
     */
    private fun headsetRoute(am: AudioManager): Boolean = try {
        val mode = am.mode
        val inCall = mode == AudioManager.MODE_IN_CALL || mode == AudioManager.MODE_IN_COMMUNICATION
        @Suppress("DEPRECATION")
        val speaker = am.isSpeakerphoneOn
        when {
            !inCall || speaker -> false
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> headsetDevice(am)
            else -> legacyHeadsetRoute(am)
        }
    } catch (e: Exception) {
        Log.w(TAG, "route check failed: ${e.javaClass.simpleName}")
        false
    }

    /** Android 12+: the device the call itself uses. */
    @TargetApi(Build.VERSION_CODES.S)
    private fun headsetDevice(am: AudioManager): Boolean {
        val type = am.communicationDevice?.type ?: return false
        return type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
            type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
            type == AudioDeviceInfo.TYPE_HEARING_AID ||
            type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
            type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
            type == AudioDeviceInfo.TYPE_USB_HEADSET
    }

    /**
     * Below Android 12 there is no communication device: Bluetooth SCO on,
     * or a wired or USB headset plugged in (call audio prefers it to the
     * earpiece). Speaker was ruled out before this.
     */
    @Suppress("DEPRECATION")
    private fun legacyHeadsetRoute(am: AudioManager): Boolean {
        if (am.isBluetoothScoOn) return true
        return am.getDevices(AudioManager.GET_DEVICES_OUTPUTS).any {
            it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                it.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
                it.type == AudioDeviceInfo.TYPE_USB_HEADSET
        }
    }
}
