package com.callsathi.app.whatsapp

import android.app.Notification
import android.app.Person
import android.os.Build
import android.os.Bundle
import android.os.Parcelable
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONArray
import org.json.JSONObject

/**
 * Reads WhatsApp's message notifications, and no other app's (ADR-0011).
 *
 * Off until the User turns WhatsApp on in Settings and allows notification
 * access. Full APK only: the download APK's manifest leaves it out.
 *
 * Our own, because notification_listener_service gives the title and the
 * text but not the list of messages, their times or the chat's ID.
 *
 * It only takes the notification apart. Who the chat is with, and whether it
 * may be kept, is decided in Dart (WhatsAppStore). Never log a name or words.
 */
class WhatsAppListener : NotificationListenerService() {

    /** The last thing each chat's notification said: WhatsApp posts it again and again. */
    private val last = object : LinkedHashMap<String, Int>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Int>?) = size > 200
    }

    /** Also catches what came while Android had the listener stopped. */
    override fun onListenerConnected() {
        if (!WhatsAppInbox.isOn(this)) return
        val now = runCatching { activeNotifications }.getOrNull() ?: return
        now.forEach { onNotificationPosted(it) }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null || sbn.packageName !in PACKAGES || !WhatsAppInbox.isOn(this)) return
        // A notification in a shape we do not know must not stop the listener.
        val notice = runCatching { read(sbn) }.getOrNull() ?: return
        val said = notice.toString().hashCode()
        if (last.put(sbn.key, said) == said) return
        WhatsAppInbox.add(this, notice)
    }

    private fun read(sbn: StatusBarNotification): JSONObject? {
        val n = sbn.notification ?: return null
        // The summary over several chats repeats what each chat's own one says.
        if (n.flags and Notification.FLAG_GROUP_SUMMARY != 0) return null
        if (n.flags and Notification.FLAG_ONGOING_EVENT != 0) return null
        val extras = n.extras ?: return null
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
        // Groups are left out, so their words are not even queued.
        if (title.isEmpty() || isGroup(extras, title)) return null
        val lines = messages(extras)
        if (lines.length() == 0) {
            // Without the message list, only a notification that says it is a message.
            if (n.category != Notification.CATEGORY_MESSAGE) return null
            val text = (extras.getCharSequence(Notification.EXTRA_BIG_TEXT) ?: extras.getCharSequence(Notification.EXTRA_TEXT))?.toString()
            if (text.isNullOrBlank()) return null
            lines.put(line(text, if (n.`when` > 0) n.`when` else sbn.postTime, false, null))
        }
        return JSONObject()
            .put("title", title)
            .put("chat", n.shortcutId ?: JSONObject.NULL)
            .put("group", false)
            .put("lines", lines)
    }

    /** Android's own flag, and a second look: in a one-to-one chat the sender is the title. */
    private fun isGroup(extras: Bundle, title: String): Boolean {
        if (extras.getBoolean(Notification.EXTRA_IS_GROUP_CONVERSATION)) return true
        if (extras.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE).isNullOrBlank()) return false
        val me = person(extras, Notification.EXTRA_MESSAGING_PERSON)?.name?.toString()
        return bundles(extras, Notification.EXTRA_MESSAGES).any {
            val sender = sender(it)
            !sender.isNullOrBlank() && sender != me && !title.startsWith(sender)
        }
    }

    private fun sender(b: Bundle) = person(b, "sender_person")?.name?.toString() ?: b.getCharSequence("sender")?.toString()

    /**
     * The messages of a MessagingStyle notification. Read from the bundles,
     * whose keys are the same on every Android version we run on.
     */
    private fun messages(extras: Bundle): JSONArray {
        val out = JSONArray()
        val me = person(extras, Notification.EXTRA_MESSAGING_PERSON)?.name?.toString()
        for (b in bundles(extras, Notification.EXTRA_MESSAGES)) {
            val text = b.getCharSequence("text")?.toString().orEmpty()
            val at = b.getLong("time")
            val mime = b.getString("type")
            if (at <= 0 || (text.isBlank() && mime == null)) continue
            // No sender means the User wrote it (MessagingStyle's own rule).
            val sender = sender(b)
            out.put(line(text, at, sender.isNullOrBlank() || (me != null && sender == me), mime))
        }
        return out
    }

    private fun line(text: String, at: Long, me: Boolean, mime: String?) = JSONObject()
        .put("text", text)
        .put("at", at)
        .put("me", me)
        .put("mime", mime ?: JSONObject.NULL)

    private fun person(b: Bundle, key: String): Person? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            b.getParcelable(key, Person::class.java)
        } else {
            @Suppress("DEPRECATION")
            b.getParcelable(key) as? Person
        }

    private fun bundles(b: Bundle, key: String): List<Bundle> {
        val all: Array<out Parcelable>? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            b.getParcelableArray(key, Parcelable::class.java)
        } else {
            @Suppress("DEPRECATION")
            b.getParcelableArray(key)
        }
        return all?.filterIsInstance<Bundle>().orEmpty()
    }

    private companion object {
        val PACKAGES = setOf("com.whatsapp", "com.whatsapp.w4b")
    }
}
