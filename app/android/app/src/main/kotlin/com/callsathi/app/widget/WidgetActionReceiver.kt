package com.callsathi.app.widget

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.util.Log
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetBackgroundIntent
import es.antonborri.home_widget.HomeWidgetPlugin

/**
 * A tick (or Undo) on the Promises widget. Not exported: only the widget's
 * own PendingIntents reach it.
 *
 * It shows the tick at once (the row is struck through and leaves the
 * counts), then hands `callsathi://widget/done?id=42` to home_widget, whose
 * background engine marks the Promise done in Memory and redraws the widget
 * (widget_actions.dart). If that fails, the app clears the tick; if it never
 * runs, an alarm set here redraws the widget after
 * [PromisesWidgetProvider.PENDING_MS], and the tick shows as open again.
 */
class WidgetActionReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val uri = intent.data ?: return
        if (uri.path == PATH_EXPIRED) {
            PromisesWidgetProvider.redrawAll(context)
            return
        }
        val id = uri.getQueryParameter("id")?.toLongOrNull() ?: return
        // Android 12+ CheckBox: unticking a row that is still being saved opens it again.
        val checked = Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            intent.getBooleanExtra(RemoteViews.EXTRA_CHECKED, true)
        val done = uri.path == PATH_DONE && checked

        val prefs = HomeWidgetPlugin.getData(context)
        val key = PromisesWidgetProvider.KEY_PENDING_DONE
        val others = prefs.getString(key, null).orEmpty().split(',')
            .filter { it.isNotEmpty() && it.substringBefore('@') != id.toString() }
        val edit = prefs.edit()
        val now = System.currentTimeMillis()
        val pending = if (done) others + "$id@$now" else others
        if (pending.isEmpty()) edit.remove(key) else edit.putString(key, pending.joinToString(","))
        if (!done && prefs.getString(PromisesWidgetProvider.KEY_UNDO_ID, null) == id.toString()) {
            edit.remove(PromisesWidgetProvider.KEY_UNDO_ID)
                .remove(PromisesWidgetProvider.KEY_UNDO_WHAT)
                .remove(PromisesWidgetProvider.KEY_UNDO_AT)
        }
        edit.commit()
        PromisesWidgetProvider.redrawAll(context)
        if (done) {
            // Android may kill the save before it clears the tick and redraws.
            val alarms = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            alarms.set(AlarmManager.RTC, now + PromisesWidgetProvider.PENDING_MS, expired(context, id))
        }

        val action = Uri.parse("callsathi://widget${if (done) PATH_DONE else PATH_REOPEN}?id=$id")
        try {
            HomeWidgetBackgroundIntent.getBroadcast(context, action).send()
        } catch (e: PendingIntent.CanceledException) {
            // No Promise text, names or ids in the log.
            Log.w(TAG, "widget tick not handed on")
        }
    }

    companion object {
        private const val TAG = "CallSathiWidget"
        private const val PATH_DONE = "/done"
        private const val PATH_REOPEN = "/reopen"
        private const val PATH_EXPIRED = "/expired"

        /**
         * The tick box of Promise [id]. Android 12+ fills in whether the box
         * is now ticked, so its PendingIntent must be mutable; the Intent
         * names this receiver, so nothing else can take it.
         */
        fun tick(context: Context, id: Long, mutable: Boolean): PendingIntent {
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (mutable) PendingIntent.FLAG_MUTABLE else PendingIntent.FLAG_IMMUTABLE)
            return PendingIntent.getBroadcast(context, 0, intent(context, PATH_DONE, id), flags)
        }

        /** "Undo" on the widget: opens Promise [id] again. */
        fun undo(context: Context, id: Long): PendingIntent = PendingIntent.getBroadcast(
            context,
            0,
            intent(context, PATH_REOPEN, id),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        /** The redraw when the tick on Promise [id] has waited long enough to be saved. */
        private fun expired(context: Context, id: Long): PendingIntent = PendingIntent.getBroadcast(
            context,
            0,
            intent(context, PATH_EXPIRED, id),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        private fun intent(context: Context, path: String, id: Long) =
            Intent(context, WidgetActionReceiver::class.java)
                .setAction(ACTION)
                .setData(Uri.parse("callsathi://widget$path?id=$id"))

        private const val ACTION = "com.callsathi.app.widget.ACTION"
    }
}
