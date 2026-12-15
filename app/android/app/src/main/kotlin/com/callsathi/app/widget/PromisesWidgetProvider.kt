package com.callsathi.app.widget

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import com.callsathi.app.MainActivity
import com.callsathi.app.R
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider

/**
 * "You owe 3 · Owed to you 2" plus the next 3 Promises. The data is written by
 * the Dart WidgetRefresher (home_widget) as strings; a tap opens /promises.
 */
class PromisesWidgetProvider : HomeWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val youOwe = widgetData.getString(KEY_YOU_OWE, null)?.toIntOrNull() ?: 0
        val owedToYou = widgetData.getString(KEY_OWED_TO_YOU, null)?.toIntOrNull() ?: 0
        val lines = (1..3).map { widgetData.getString("$KEY_NEXT_PREFIX$it", null).orEmpty() }
        val counts = context.getString(R.string.widget_you_owe, youOwe) + " · " +
            context.getString(R.string.widget_owed_to_you, owedToYou)

        for (id in appWidgetIds) {
            val views = RemoteViews(context.packageName, R.layout.promises_widget)
            views.setTextViewText(R.id.widget_you_owe_count, youOwe.toString())
            views.setTextViewText(R.id.widget_owed_count, owedToYou.toString())
            // One spoken line for TalkBack: "You owe 3 · Owed to you 2".
            views.setContentDescription(R.id.widget_root, counts)
            val ids = intArrayOf(R.id.widget_line_1, R.id.widget_line_2, R.id.widget_line_3)
            val empty = lines.all { it.isEmpty() }
            ids.forEachIndexed { i, viewId ->
                val text = if (empty && i == 0) context.getString(R.string.widget_empty) else lines[i]
                views.setTextViewText(viewId, text)
                views.setViewVisibility(viewId, if (text.isEmpty()) View.GONE else View.VISIBLE)
            }
            val launch = HomeWidgetLaunchIntent.getActivity(
                context,
                MainActivity::class.java,
                Uri.parse("callsathi://app/promises"),
            )
            views.setOnClickPendingIntent(R.id.widget_root, launch)
            appWidgetManager.updateAppWidget(id, views)
        }
    }

    companion object {
        const val KEY_YOU_OWE = "cs_widget_you_owe"
        const val KEY_OWED_TO_YOU = "cs_widget_owed_to_you"
        const val KEY_NEXT_PREFIX = "cs_widget_next_"
    }
}
