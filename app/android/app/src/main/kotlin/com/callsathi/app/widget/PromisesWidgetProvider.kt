package com.callsathi.app.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import com.callsathi.app.MainActivity
import com.callsathi.app.R
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider

/**
 * "You owe 3 · Owed to you 2" plus the next 3 Promises. The data is written by
 * the Dart WidgetRefresher (home_widget) as strings; a tap opens /promises.
 * The call button opens the phone app with the number of the top line's
 * person filled in. It never calls by itself.
 *
 * The midnight redraw (HomeWidgetScheduledUpdateReceiver) only re-reads these
 * strings: the counts are of open Promises and the lines carry their own
 * dates, so nothing in them changes when the day turns. The app writes new
 * strings after every ingest and every User action on Promises.
 */
class PromisesWidgetProvider : HomeWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        for (id in appWidgetIds) draw(context, appWidgetManager, id, widgetData)
    }

    /** The User resized the widget: show as many lines as now fit. */
    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        draw(context, appWidgetManager, appWidgetId, HomeWidgetPlugin.getData(context))
    }

    private fun draw(context: Context, appWidgetManager: AppWidgetManager, id: Int, widgetData: SharedPreferences) {
        // Nothing written yet (placed before the app first opened): say so,
        // rather than show 0 and 0 as if there were no Promises.
        val loaded = widgetData.contains(KEY_LOADED) || widgetData.contains(KEY_YOU_OWE)
        val youOwe = widgetData.getString(KEY_YOU_OWE, null)?.toIntOrNull() ?: 0
        val owedToYou = widgetData.getString(KEY_OWED_TO_YOU, null)?.toIntOrNull() ?: 0
        val lines = (1..3).map { widgetData.getString("$KEY_NEXT_PREFIX$it", null).orEmpty() }

        val views = RemoteViews(context.packageName, R.layout.promises_widget)
        views.setTextViewText(R.id.widget_you_owe_count, if (loaded) youOwe.toString() else "-")
        views.setTextViewText(R.id.widget_owed_count, if (loaded) owedToYou.toString() else "-")

        val shown = linesThatFit(context, appWidgetManager, id)
        val ids = intArrayOf(R.id.widget_line_1, R.id.widget_line_2, R.id.widget_line_3)
        val empty = lines.all { it.isEmpty() }
        val visible = mutableListOf<String>()
        ids.forEachIndexed { i, viewId ->
            val text = when {
                !loaded -> if (i == 0) context.getString(R.string.widget_not_loaded) else ""
                empty && i == 0 -> context.getString(R.string.widget_empty)
                i < shown -> lines[i]
                else -> ""
            }
            views.setTextViewText(viewId, text)
            views.setViewVisibility(viewId, if (text.isEmpty()) View.GONE else View.VISIBLE)
            if (text.isNotEmpty()) visible.add(text)
        }

        // The root is the one tap target, so TalkBack reads it as one item:
        // it gets everything on the widget, not only the counts (a container's
        // description hides the text inside it).
        val counts = if (loaded) {
            context.getString(R.string.widget_you_owe, youOwe) + ", " +
                context.getString(R.string.widget_owed_to_you, owedToYou)
        } else {
            context.getString(R.string.widget_label)
        }
        val spoken = (listOf(counts) + visible + context.getString(R.string.widget_opens_promises))
            .joinToString(". ")
        views.setContentDescription(R.id.widget_root, spoken)

        val launch = HomeWidgetLaunchIntent.getActivity(
            context,
            MainActivity::class.java,
            Uri.parse("callsathi://app/promises"),
        )
        views.setOnClickPendingIntent(R.id.widget_root, launch)
        drawCallButton(context, views, id, widgetData)
        appWidgetManager.updateAppWidget(id, views)
    }

    /** "Call Ramesh", for the person in the top line. Hidden without a number. */
    private fun drawCallButton(context: Context, views: RemoteViews, id: Int, widgetData: SharedPreferences) {
        val number = widgetData.getString(KEY_CALL_NUMBER, null).orEmpty()
        views.setViewVisibility(R.id.widget_call, if (number.isEmpty()) View.GONE else View.VISIBLE)
        if (number.isEmpty()) return
        val name = widgetData.getString(KEY_CALL_NAME, null).orEmpty()
        val label = if (name.isEmpty()) {
            context.getString(R.string.widget_call_back)
        } else {
            context.getString(R.string.widget_call, name)
        }
        views.setTextViewText(R.id.widget_call_label, label)
        views.setContentDescription(R.id.widget_call, context.getString(R.string.widget_call_opens_dialer, label))
        val dial = Intent(Intent.ACTION_DIAL, Uri.fromParts("tel", number, null))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        views.setOnClickPendingIntent(
            R.id.widget_call,
            PendingIntent.getActivity(
                context,
                id,
                dial,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            ),
        )
    }

    /**
     * How many Promise lines fit in the widget's current height at the
     * phone's text size: the title, counts and divider take about 116 dp at
     * 1x text, each line about 24 dp. At least 1, at most 3.
     */
    private fun linesThatFit(context: Context, appWidgetManager: AppWidgetManager, id: Int): Int {
        val minHeightDp = appWidgetManager.getAppWidgetOptions(id)
            ?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0) ?: 0
        if (minHeightDp <= 0) return 3
        val scale = context.resources.configuration.fontScale.coerceAtLeast(1f)
        val fixed = 28 + 88 * scale
        val perLine = 24 * scale
        return ((minHeightDp - fixed) / perLine).toInt().coerceIn(1, 3)
    }

    companion object {
        const val KEY_YOU_OWE = "cs_widget_you_owe"
        const val KEY_OWED_TO_YOU = "cs_widget_owed_to_you"
        const val KEY_NEXT_PREFIX = "cs_widget_next_"
        const val KEY_LOADED = "cs_widget_loaded"
        const val KEY_CALL_NUMBER = "cs_widget_call_number"
        const val KEY_CALL_NAME = "cs_widget_call_name"
    }
}
