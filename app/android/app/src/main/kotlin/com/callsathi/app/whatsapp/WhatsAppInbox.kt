package com.callsathi.app.whatsapp

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.service.notification.NotificationListenerService
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONArray
import org.json.JSONObject

/**
 * What [WhatsAppListener] read and Memory has not stored yet.
 *
 * Android keeps the listener running when no Flutter engine is, so each
 * notice waits in a file, encrypted with a key that never leaves the Android
 * Keystore, until the app or the Guard takes it over. A notice goes only
 * after Dart says it is stored, so a crash in between loses nothing (Memory
 * knows a message it already has).
 *
 * Methods on "callsathi/whatsapp": isEnabled, openSettings, setOn, pending,
 * done. An event on "callsathi/whatsapp_events" says only that something
 * came. File and Keystore work run on one worker thread.
 */
object WhatsAppInbox {
    const val CHANNEL = "callsathi/whatsapp"
    const val EVENTS_CHANNEL = "callsathi/whatsapp_events"

    private const val PREFS = "callsathi_whatsapp"
    private const val PREF_ON = "on"
    private const val PREF_NEXT = "next"
    private const val FILE = "whatsapp_inbox"
    private const val KEY_ALIAS = "callsathi_whatsapp_inbox"
    private const val MAX_WAITING = 1000

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val sinks = LinkedHashMap<BinaryMessenger, EventChannel.EventSink>()

    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isEnabled" -> result.success(isEnabled(app))
                "openSettings" -> result.success(openSettings(app))
                "setOn" -> {
                    val on = call.arguments == true
                    prefs(app).edit().putBoolean(PREF_ON, on).apply()
                    if (on && isEnabled(app)) {
                        // Android can leave a listener stopped after an app update.
                        runCatching { NotificationListenerService.requestRebind(component(app)) }
                    }
                    if (on) result.success(null) else work(result) { file(app).delete(); null }
                }
                "pending" -> work(result) { pending(app) }
                "done" -> {
                    val upTo = (call.arguments as? Number)?.toLong() ?: 0L
                    work(result) { drop(app, upTo); null }
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, EVENTS_CHANNEL).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                sinks[messenger] = events
            }

            override fun onCancel(arguments: Any?) {
                sinks.remove(messenger)
            }
        })
    }

    fun detach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler(null)
        EventChannel(messenger, EVENTS_CHANNEL).setStreamHandler(null)
        sinks.remove(messenger)
    }

    fun isOn(context: Context) = prefs(context).getBoolean(PREF_ON, false)

    fun add(context: Context, notice: JSONObject) {
        val app = context.applicationContext
        worker.execute {
            val stored = runCatching {
                // Turned off while this one waited for the worker.
                if (!isOn(app)) return@execute
                val id = prefs(app).getLong(PREF_NEXT, 1)
                prefs(app).edit().putLong(PREF_NEXT, id + 1).apply()
                val f = file(app)
                f.appendText("$id ${encrypt(notice.toString())}\n")
                val lines = f.readLines()
                if (lines.size > MAX_WAITING) write(f, lines.takeLast(MAX_WAITING))
            }.isSuccess
            if (stored) main.post { sinks.values.toList().forEach { s -> runCatching { s.success(null) } } }
        }
    }

    /** `{upTo, notices}`, oldest first. A line that cannot be read any more is skipped. */
    private fun pending(app: Context): Map<String, Any?> {
        val f = file(app)
        var upTo = 0L
        val notices = ArrayList<Any?>()
        if (f.exists()) {
            for (l in f.readLines()) {
                val id = l.substringBefore(' ').toLongOrNull() ?: continue
                upTo = maxOf(upTo, id)
                runCatching { notices += plain(JSONObject(decrypt(l.substringAfter(' ')))) }
            }
        }
        return mapOf("upTo" to upTo, "notices" to notices)
    }

    private fun drop(app: Context, upTo: Long) {
        val f = file(app)
        if (!f.exists()) return
        val rest = f.readLines().filter { (it.substringBefore(' ').toLongOrNull() ?: 0L) > upTo }
        if (rest.isEmpty()) f.delete() else write(f, rest)
    }

    /** Whole or not at all, also if the process dies in the middle. */
    private fun write(f: File, lines: List<String>) {
        val tmp = File(f.path + ".tmp")
        tmp.writeText(lines.joinToString("\n", postfix = "\n"))
        if (!tmp.renameTo(f)) tmp.delete()
    }

    private fun work(result: MethodChannel.Result, task: () -> Any?) = worker.execute {
        val r = runCatching(task)
        main.post {
            // The class only: a message could hold words from a chat.
            r.fold({ result.success(it) }, { result.error("whatsapp", it.javaClass.simpleName, null) })
        }
    }

    // ----------------------------------------------------------- access

    private fun component(context: Context) = ComponentName(context, WhatsAppListener::class.java)

    private fun isEnabled(context: Context): Boolean =
        Settings.Secure.getString(context.contentResolver, "enabled_notification_listeners").orEmpty()
            .split(':')
            .any { ComponentName.unflattenFromString(it) == component(context) }

    /** CallSathi's own switch where Android has a page for it, else the list. */
    private fun openSettings(app: Context): Boolean {
        val pages = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                add(
                    Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS)
                        .putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME, component(app).flattenToString()),
                )
            }
            add(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
        }
        return pages.any { runCatching { app.startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }.isSuccess }
    }

    // ---------------------------------------------------------- storage

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun file(context: Context) = File(context.noBackupFilesDir, FILE)

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(
                KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build(),
            )
        }.generateKey()
    }

    private fun encrypt(text: String): String {
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        return Base64.encodeToString(c.iv + c.doFinal(text.toByteArray()), Base64.NO_WRAP)
    }

    private fun decrypt(text: String): String {
        val b = Base64.decode(text, Base64.NO_WRAP)
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, b, 0, 12)) }
        return String(c.doFinal(b, 12, b.size - 12))
    }

    /** JSON as the maps and lists a Flutter channel can carry. */
    private fun plain(v: Any?): Any? = when (v) {
        is JSONObject -> v.keys().asSequence().associateWith { plain(v.get(it)) }
        is JSONArray -> (0 until v.length()).map { plain(v.get(it)) }
        JSONObject.NULL -> null
        else -> v
    }
}
