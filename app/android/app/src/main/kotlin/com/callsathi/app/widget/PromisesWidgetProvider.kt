package com.callsathi.app.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews
import com.callsathi.app.MainActivity
import com.callsathi.app.R
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONException

/**
 * The Promises widget: what is due now (a pixel meter and the same in words),
 * "You owe 3 · Owed to you 2", the next Promises with a tick box each, New
 * inquiries, Ask and a call-back button. The data is written by the Dart
 * HomeScreenWidgetRefresher (home_widget) as strings.
 *
 * Taps open the app at that place (deep links, see deep_links.dart). A tick
 * goes to [WidgetActionReceiver], which shows it at once and has the app's
 * background engine mark the Promise done (widget_actions.dart).
 *
 * The rows carry their due time, so every redraw (the midnight one too)
 * works out Today, Tomorrow and Late again without the app.
 *
 * Sizes: on Android 12+ one layout per size bucket ([SIZES]); below that the
 * size the launcher reports. Each draw shows only the sections that fit at
 * the phone's text size, so nothing is cut off.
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

    /** The User resized the widget (below Android 12 the layout depends on it). */
    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        draw(context, appWidgetManager, appWidgetId, HomeWidgetPlugin.getData(context))
    }

    companion object {
        const val KEY_YOU_OWE = "cs_widget_you_owe"
        const val KEY_OWED_TO_YOU = "cs_widget_owed_to_you"
        const val KEY_NEXT_PREFIX = "cs_widget_next_"
        const val KEY_LOADED = "cs_widget_loaded"
        const val KEY_CALL_NUMBER = "cs_widget_call_number"
        const val KEY_CALL_NAME = "cs_widget_call_name"
        const val KEY_ROWS = "cs_widget_rows"
        const val KEY_DUE = "cs_widget_due"
        const val KEY_NEW_INQUIRIES = "cs_widget_new_inquiries"
        const val KEY_PENDING_DONE = "cs_widget_pending_done"
        const val KEY_UNDO_ID = "cs_widget_undo_id"
        const val KEY_UNDO_WHAT = "cs_widget_undo_what"
        const val KEY_UNDO_AT = "cs_widget_undo_at"

        /** "Undo" shows this long after a tick (HomeScreenWidgetRefresher.undoWindow). */
        const val UNDO_WINDOW_MS = 5 * 60_000L

        /** A tick not saved by then is shown as open again (the save failed). */
        const val PENDING_MS = 60_000L

        private const val METER_CELLS = 10
        private const val COLOR_PAPER = 0xFFEDEDED.toInt()
        private const val COLOR_GREY = 0xFF8F8F8F.toInt()
        private const val COLOR_AMBER = 0xFFFFB224.toInt()
        private const val COLOR_AMBER_HOT = 0xFFFF7A1A.toInt()
        private const val COLOR_CELL_OPEN = 0xFF5E5E5E.toInt()
        private const val COLOR_CELL_EMPTY = 0xFF222222.toInt()

        private val ROW_IDS = intArrayOf(
            R.id.widget_row_1, R.id.widget_row_2, R.id.widget_row_3,
            R.id.widget_row_4, R.id.widget_row_5, R.id.widget_row_6,
        )
        private val DONE_IDS = intArrayOf(
            R.id.widget_row_1_done, R.id.widget_row_2_done, R.id.widget_row_3_done,
            R.id.widget_row_4_done, R.id.widget_row_5_done, R.id.widget_row_6_done,
        )
        private val WHAT_IDS = intArrayOf(
            R.id.widget_row_1_what, R.id.widget_row_2_what, R.id.widget_row_3_what,
            R.id.widget_row_4_what, R.id.widget_row_5_what, R.id.widget_row_6_what,
        )
        private val WHO_IDS = intArrayOf(
            R.id.widget_row_1_who, R.id.widget_row_2_who, R.id.widget_row_3_who,
            R.id.widget_row_4_who, R.id.widget_row_5_who, R.id.widget_row_6_who,
        )
        private val DUE_IDS = intArrayOf(
            R.id.widget_row_1_due, R.id.widget_row_2_due, R.id.widget_row_3_due,
            R.id.widget_row_4_due, R.id.widget_row_5_due, R.id.widget_row_6_due,
        )

        /**
         * Android 12+: one layout per size the launcher may give (dp). The
         * launcher picks the largest that fits. RemoteViews takes 16 at most.
         */
        private val SIZES = listOf(110f, 180f, 260f).flatMap { w ->
            listOf(110f, 150f, 190f, 250f, 330f).map { h -> SizeF(w, h) }
        } + SizeF(260f, 430f)

        /** Redraws every Promises widget from what is saved (after a tick). */
        fun redrawAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, PromisesWidgetProvider::class.java))
            val data = HomeWidgetPlugin.getData(context)
            for (id in ids) draw(context, manager, id, data)
        }

        fun draw(context: Context, manager: AppWidgetManager, id: Int, prefs: SharedPreferences) {
            val data = WidgetData.read(prefs, System.currentTimeMillis())
            val meter = meterBitmap(context, data)
            val scale = context.resources.configuration.fontScale.coerceAtLeast(1f)
            val views = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                RemoteViews(SIZES.associateWith { build(context, data, meter, plan(it.width, it.height, scale, data)) })
            } else {
                // Before Android 12 the launcher reports a range; the smaller
                // height is the safe one (landscape), so nothing is cut off.
                val o = manager.getAppWidgetOptions(id)
                val w = o?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0)?.takeIf { it > 0 } ?: 250
                val h = o?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0)?.takeIf { it > 0 } ?: 180
                build(context, data, meter, plan(w.toFloat(), h.toFloat(), scale, data))
            }
            manager.updateAppWidget(id, views)
        }

        // ------------------------------------------------------------ layout

        /** Which sections one size shows. */
        private data class Plan(
            val longStatus: Boolean,
            val askLabel: Boolean,
            val callLabel: Boolean,
            val counts: Boolean,
            val body: Boolean,
            val rows: Int,
            val footer: Boolean,
            val undo: Boolean,
            val inquiries: Boolean,
        )

        /**
         * Fills the height in order of what matters at a glance: the header
         * always, then the first row (or the empty state), Undo right after
         * a tick, the call-back and Ask row, the counts, New inquiries, then
         * more rows. A 2x2 or 4x2 widget so keeps its call-back, and the
         * meter and header still sum up what the counts would. Heights are
         * in dp at 1x text, grown with the phone's text size (the layout's
         * own minimums are the floor); widths decide which words fit.
         */
        private fun plan(w: Float, h: Float, s: Float, d: WidgetData): Plan {
            var left = h - 20f - 20f * s // vertical padding, header
            fun take(need: Float): Boolean = (need <= left).also { if (it) left -= need }
            val row = max(48f, 40f * s)
            val line = max(40f, 32f * s)
            val showsRows = d.loaded && d.rows.isNotEmpty()
            val body = take(if (showsRows) row else 18f + 51f * s)
            val undo = d.undoWhat != null && take(line)
            val footer = d.loaded && take(max(40f, 22f * s))
            val counts = d.loaded && take(6f + max(44f, 36f * s) + 9f) // with the divider under them
            val inquiries = d.newInquiries > 0 && take(line)
            var rows = if (body && showsRows) 1 else 0
            while (rows < min(d.rows.size, ROW_IDS.size) && take(row)) rows++
            // Narrow widgets and large text keep the icons and the short words;
            // TalkBack still hears all of it.
            return Plan(
                longStatus = w >= 120f + 120f * s,
                askLabel = w >= 200f + 60f * s,
                callLabel = w >= 120f + 60f * s,
                counts = counts,
                body = body,
                rows = rows,
                footer = footer,
                undo = undo,
                inquiries = inquiries,
            )
        }

        private fun build(context: Context, d: WidgetData, meter: Bitmap, p: Plan): RemoteViews {
            val v = RemoteViews(context.packageName, R.layout.promises_widget)
            val promises = launch(context, "promises")
            v.setOnClickPendingIntent(android.R.id.background, promises)
            drawHeader(context, v, d, p, meter, promises)
            drawCounts(context, v, d, p)
            v.setViewVisibility(R.id.widget_divider, visible(p.counts && p.body))
            drawRows(context, v, d, p)
            drawEmpty(context, v, d, p, promises)
            drawUndo(context, v, d, p)
            drawInquiries(context, v, d, p)
            drawFooter(context, v, d, p)
            return v
        }

        private fun drawHeader(
            context: Context,
            v: RemoteViews,
            d: WidgetData,
            p: Plan,
            meter: Bitmap,
            promises: PendingIntent,
        ) {
            v.setImageViewBitmap(R.id.widget_meter, meter)
            val status = when {
                !d.loaded -> context.getString(R.string.widget_title)
                d.late > 0 && d.today > 0 -> context.getString(R.string.widget_status_late_today, d.late, d.today)
                d.late > 0 -> context.getString(R.string.widget_status_late, d.late)
                d.today > 0 -> context.getString(R.string.widget_status_today, d.today)
                else -> context.getString(R.string.widget_status_clear)
            }
            // "1 late · 2 today" does not fit a narrow widget: "3 due" does.
            val shown = if (p.longStatus || !d.loaded) status else context.getString(R.string.widget_status_short, d.late + d.today)
            v.setTextViewText(R.id.widget_status, shown)
            v.setTextColor(R.id.widget_status, if (d.late + d.today > 0) COLOR_AMBER else COLOR_GREY)
            v.setContentDescription(R.id.widget_header, "$status. ${context.getString(R.string.widget_opens_promises)}")
            v.setOnClickPendingIntent(R.id.widget_header, promises)
        }

        private fun drawCounts(context: Context, v: RemoteViews, d: WidgetData, p: Plan) {
            v.setViewVisibility(R.id.widget_counts, visible(p.counts))
            if (!p.counts) return
            v.setTextViewText(R.id.widget_you_owe_count, d.youOwe.toString())
            v.setTextViewText(R.id.widget_owed_count, d.owedToYou.toString())
            v.setContentDescription(
                R.id.widget_count_owe,
                context.getString(R.string.widget_count_description, context.getString(R.string.widget_you_owe, d.youOwe)),
            )
            v.setContentDescription(
                R.id.widget_count_owed,
                context.getString(R.string.widget_count_description, context.getString(R.string.widget_owed_to_you, d.owedToYou)),
            )
            v.setOnClickPendingIntent(R.id.widget_count_owe, launch(context, "promises?side=owe"))
            v.setOnClickPendingIntent(R.id.widget_count_owed, launch(context, "promises?side=owed"))
        }

        private fun drawRows(context: Context, v: RemoteViews, d: WidgetData, p: Plan) {
            for (i in ROW_IDS.indices) {
                val row = d.rows.getOrNull(i)
                if (i >= p.rows || row == null) {
                    v.setViewVisibility(ROW_IDS[i], View.GONE)
                    continue
                }
                v.setViewVisibility(ROW_IDS[i], View.VISIBLE)
                val pending = row.id != null && row.id in d.pending
                val who = when {
                    row.who.isEmpty() -> ""
                    row.youOwe -> context.getString(R.string.widget_row_you_owe, row.who)
                    else -> context.getString(R.string.widget_row_owes_you, row.who)
                }
                val due = classify(row, d.now)
                v.setTextViewText(WHAT_IDS[i], row.what)
                v.setTextColor(WHAT_IDS[i], if (pending) COLOR_GREY else COLOR_PAPER)
                // A ticked row is struck through until it is saved and leaves the list.
                v.setInt(
                    WHAT_IDS[i],
                    "setPaintFlags",
                    Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or (if (pending) Paint.STRIKE_THRU_TEXT_FLAG else 0),
                )
                v.setTextViewText(WHO_IDS[i], who)
                v.setViewVisibility(WHO_IDS[i], visible(who.isNotEmpty()))
                v.setTextViewText(DUE_IDS[i], dueLabel(context, due, row))
                v.setViewVisibility(DUE_IDS[i], visible(due != Due.NONE))
                v.setTextColor(DUE_IDS[i], if (!pending && (due == Due.LATE || due == Due.TODAY)) COLOR_AMBER else COLOR_GREY)

                val spoken = context.getString(
                    R.string.widget_row_description,
                    who.ifEmpty { context.getString(R.string.widget_title) },
                    row.what,
                    dueSpoken(context, due, row),
                )
                v.setContentDescription(ROW_IDS[i], spoken)
                val side = if (row.youOwe) "owe" else "owed"
                v.setOnClickPendingIntent(
                    ROW_IDS[i],
                    launch(context, if (row.id == null) "promises" else "promises?side=$side&promise=${row.id}"),
                )
                drawTick(context, v, i, row, pending)
            }
        }

        /** The tick box: a CheckBox on Android 12+, an image button before. */
        private fun drawTick(context: Context, v: RemoteViews, i: Int, row: Row, pending: Boolean) {
            val id = row.id
            v.setViewVisibility(DONE_IDS[i], if (id == null) View.INVISIBLE else View.VISIBLE)
            if (id == null) return
            v.setContentDescription(DONE_IDS[i], context.getString(R.string.widget_mark_done, row.what))
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                // Set every time: the launcher may reuse a box another row ticked.
                v.setCompoundButtonChecked(DONE_IDS[i], pending)
                v.setOnCheckedChangeResponse(
                    DONE_IDS[i],
                    RemoteViews.RemoteResponse.fromPendingIntent(WidgetActionReceiver.tick(context, id, mutable = true)),
                )
            } else {
                v.setImageViewResource(DONE_IDS[i], if (pending) R.drawable.ic_widget_check_on else R.drawable.ic_widget_check_off)
                v.setOnClickPendingIntent(DONE_IDS[i], WidgetActionReceiver.tick(context, id, mutable = false))
            }
        }

        private fun drawEmpty(context: Context, v: RemoteViews, d: WidgetData, p: Plan, promises: PendingIntent) {
            val show = p.body && (!d.loaded || d.rows.isEmpty())
            v.setViewVisibility(R.id.widget_empty, visible(show))
            if (!show) return
            val title = context.getString(if (d.loaded) R.string.widget_empty else R.string.widget_not_loaded)
            val body = context.getString(if (d.loaded) R.string.widget_empty_body else R.string.widget_not_loaded_body)
            v.setTextViewText(R.id.widget_empty_title, title)
            v.setTextViewText(R.id.widget_empty_body, body)
            v.setContentDescription(R.id.widget_empty, "$title. $body ${context.getString(R.string.widget_opens_promises)}")
            v.setOnClickPendingIntent(R.id.widget_empty, promises)
        }

        private fun drawUndo(context: Context, v: RemoteViews, d: WidgetData, p: Plan) {
            val what = d.undoWhat
            v.setViewVisibility(R.id.widget_undo, visible(p.undo && what != null))
            if (!p.undo || what == null || d.undoId == null) return
            v.setTextViewText(R.id.widget_undo_text, context.getString(R.string.widget_undo_text, what))
            v.setContentDescription(R.id.widget_undo_action, context.getString(R.string.widget_undo_description, what))
            v.setOnClickPendingIntent(R.id.widget_undo_action, WidgetActionReceiver.undo(context, d.undoId))
        }

        private fun drawInquiries(context: Context, v: RemoteViews, d: WidgetData, p: Plan) {
            v.setViewVisibility(R.id.widget_inquiries, visible(p.inquiries))
            if (!p.inquiries) return
            val text = context.resources.getQuantityString(R.plurals.widget_new_inquiries, d.newInquiries, d.newInquiries)
            v.setTextViewText(R.id.widget_inquiries_text, text)
            v.setContentDescription(R.id.widget_inquiries, context.getString(R.string.widget_inquiries_description, text))
            v.setOnClickPendingIntent(R.id.widget_inquiries, launch(context, "calls/inquiries"))
        }

        /** "Ask" and "Call Ramesh". Call is hidden without a number; it never calls by itself. */
        private fun drawFooter(context: Context, v: RemoteViews, d: WidgetData, p: Plan) {
            v.setViewVisibility(R.id.widget_footer, visible(p.footer))
            if (!p.footer) return
            v.setOnClickPendingIntent(R.id.widget_ask, launch(context, "memory"))
            v.setViewVisibility(R.id.widget_ask_label, visible(p.askLabel))
            val number = d.callNumber
            v.setViewVisibility(R.id.widget_call, visible(number.isNotEmpty()))
            if (number.isEmpty()) return
            val label = if (d.callName.isEmpty()) {
                context.getString(R.string.widget_call_back)
            } else {
                context.getString(R.string.widget_call, d.callName)
            }
            v.setTextViewText(R.id.widget_call_label, label)
            v.setViewVisibility(R.id.widget_call_label, visible(p.callLabel))
            v.setContentDescription(R.id.widget_call, context.getString(R.string.widget_call_opens_dialer, label))
            val dial = Intent(Intent.ACTION_DIAL, Uri.fromParts("tel", number, null))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            v.setOnClickPendingIntent(
                R.id.widget_call,
                PendingIntent.getActivity(context, 0, dial, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE),
            )
        }

        /** Opens the app at `/<location>` (deep_links.dart routes it). */
        private fun launch(context: Context, location: String): PendingIntent = HomeWidgetLaunchIntent.getActivity(
            context,
            MainActivity::class.java,
            Uri.parse("callsathi://app/$location"),
        )

        private fun visible(show: Boolean) = if (show) View.VISIBLE else View.GONE

        // ------------------------------------------------------------ dates

        private enum class Due { NONE, LATE, TODAY, TOMORROW, LATER }

        private val IST: ZoneId = ZoneOffset.ofHoursMinutes(5, 30)

        private fun classify(row: Row, now: Long): Due = classify(row.due, row.dateOnly, now)

        private fun classify(at: Long?, dateOnly: Boolean, now: Long): Due {
            if (at == null) return Due.NONE
            if (at < now) return Due.LATE
            val zone = ZoneId.systemDefault()
            val day = Instant.ofEpochMilli(at).atZone(if (dateOnly) IST else zone).toLocalDate()
            val today = Instant.ofEpochMilli(now).atZone(zone).toLocalDate()
            return when {
                day.isBefore(today) -> Due.LATE
                day == today -> Due.TODAY
                day == today.plusDays(1) -> Due.TOMORROW
                else -> Due.LATER
            }
        }

        private val DAY = DateTimeFormatter.ofPattern("d MMM", Locale.ENGLISH)
        private val CLOCK = DateTimeFormatter.ofPattern("HH:mm", Locale.ENGLISH)

        private fun day(at: Long, dateOnly: Boolean) =
            DAY.format(Instant.ofEpochMilli(at).atZone(if (dateOnly) IST else ZoneId.systemDefault()))
        private fun clock(at: Long) = CLOCK.format(Instant.ofEpochMilli(at).atZone(ZoneId.systemDefault()))

        /** "Late", "Today", "Today 14:00", "Tomorrow" or "16 Dec". */
        private fun dueLabel(context: Context, due: Due, row: Row): String {
            val at = row.due ?: return ""
            return when (due) {
                Due.NONE -> ""
                Due.LATE -> context.getString(R.string.widget_due_late)
                Due.TODAY -> if (row.dateOnly) {
                    context.getString(R.string.widget_due_today)
                } else {
                    context.getString(R.string.widget_due_today_at, clock(at))
                }
                Due.TOMORROW -> context.getString(R.string.widget_due_tomorrow)
                Due.LATER -> day(at, row.dateOnly)
            }
        }

        /** What TalkBack says: "Was due 14 Dec", "Due today", "Due 16 Dec". */
        private fun dueSpoken(context: Context, due: Due, row: Row): String {
            val at = row.due ?: return ""
            return when (due) {
                Due.NONE -> ""
                Due.LATE -> context.getString(R.string.widget_due_spoken_late, day(at, row.dateOnly))
                Due.TODAY, Due.TOMORROW ->
                    context.getString(R.string.widget_due_spoken, dueLabel(context, due, row).lowercase(Locale.ENGLISH))
                Due.LATER -> context.getString(R.string.widget_due_spoken, day(at, row.dateOnly))
            }
        }

        // ------------------------------------------------------------ meter

        /**
         * The pixel meter: one cell per open Promise (10 at most). Like a VU
         * meter it fills from the left, and its top end runs hot: amber for
         * the ones due today, hot amber for the late ones. Drawn at the
         * phone's own pixel size, so the cells stay crisp at any density.
         */
        private fun meterBitmap(context: Context, d: WidgetData): Bitmap {
            val density = context.resources.displayMetrics.density
            val cell = (6 * density).roundToInt().coerceAtLeast(3)
            val gap = (2 * density).roundToInt().coerceAtLeast(1)
            val bitmap = Bitmap.createBitmap(METER_CELLS * cell + (METER_CELLS - 1) * gap, cell, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG)
            val radius = cell * 0.25f
            val lit = if (d.loaded) min(d.youOwe + d.owedToYou, METER_CELLS) else 0
            val hot = min(d.late, lit)
            val warm = min(d.today, lit - hot)
            for (i in 0 until METER_CELLS) {
                paint.color = when {
                    i >= lit -> COLOR_CELL_EMPTY
                    i >= lit - hot -> COLOR_AMBER_HOT
                    i >= lit - hot - warm -> COLOR_AMBER
                    else -> COLOR_CELL_OPEN
                }
                val x = (i * (cell + gap)).toFloat()
                canvas.drawRoundRect(RectF(x, 0f, x + cell, cell.toFloat()), radius, radius, paint)
            }
            return bitmap
        }

        // ------------------------------------------------------------ data

        private data class Row(
            val id: Long?,
            val youOwe: Boolean,
            val who: String,
            val what: String,
            val due: Long?,
            val dateOnly: Boolean,
        )

        private data class DueItem(
            val id: Long,
            val due: Long,
            val dateOnly: Boolean,
        )

        /** What the app saved, with ticks still being saved taken off already. */
        private class WidgetData(
            val loaded: Boolean,
            val youOwe: Int,
            val owedToYou: Int,
            val rows: List<Row>,
            val pending: Set<Long>,
            val late: Int,
            val today: Int,
            val newInquiries: Int,
            val callNumber: String,
            val callName: String,
            val undoId: Long?,
            val undoWhat: String?,
            val now: Long,
        ) {
            companion object {
                fun read(prefs: SharedPreferences, now: Long): WidgetData {
                    // Nothing written yet (placed before the app first opened):
                    // say so, rather than show 0 and 0 as if there were no Promises.
                    val loaded = prefs.contains(KEY_LOADED) || prefs.contains(KEY_YOU_OWE)
                    val rows = readRows(prefs)
                    val pending = pendingIds(prefs.getString(KEY_PENDING_DONE, null).orEmpty(), now)
                    val ticked = rows.filter { it.id != null && it.id in pending }
                    val open = rows.filter { it.id == null || it.id !in pending }
                    val dueItems = readDueItems(prefs)
                    var late = 0
                    var today = 0
                    if (dueItems != null) {
                        for (d in dueItems) {
                            if (d.id in pending) continue
                            when (classify(d.due, d.dateOnly, now)) {
                                Due.LATE -> late++
                                Due.TODAY -> today++
                                else -> {}
                            }
                        }
                    } else {
                        for (r in open) {
                            when (classify(r, now)) {
                                Due.LATE -> late++
                                Due.TODAY -> today++
                                else -> {}
                            }
                        }
                    }
                    val undoAt = prefs.getString(KEY_UNDO_AT, null)?.toLongOrNull() ?: 0L
                    val undoFresh = now - undoAt in 0 until UNDO_WINDOW_MS
                    val undoId = prefs.getString(KEY_UNDO_ID, null)?.toLongOrNull()?.takeIf { undoFresh }
                    return WidgetData(
                        loaded = loaded,
                        youOwe = max(0, int(prefs, KEY_YOU_OWE) - ticked.count { it.youOwe }),
                        owedToYou = max(0, int(prefs, KEY_OWED_TO_YOU) - ticked.count { !it.youOwe }),
                        rows = rows,
                        pending = pending,
                        late = late,
                        today = today,
                        newInquiries = int(prefs, KEY_NEW_INQUIRIES),
                        callNumber = prefs.getString(KEY_CALL_NUMBER, null).orEmpty(),
                        callName = prefs.getString(KEY_CALL_NAME, null).orEmpty(),
                        undoId = undoId,
                        undoWhat = prefs.getString(KEY_UNDO_WHAT, null)?.takeIf { undoId != null && it.isNotEmpty() },
                        now = now,
                    )
                }

                private fun int(prefs: SharedPreferences, key: String) =
                    prefs.getString(key, null)?.toIntOrNull() ?: 0

                /**
                 * The rows the app saved. Data saved by an older version has
                 * only the three text lines: those show, without a tick box,
                 * until the app writes rows.
                 */
                private fun readRows(prefs: SharedPreferences): List<Row> {
                    val raw = prefs.getString(KEY_ROWS, null)
                        ?: return (1..3).mapNotNull { i ->
                            prefs.getString("$KEY_NEXT_PREFIX$i", null)?.takeIf { it.isNotEmpty() }
                                ?.let { Row(null, true, "", it, null, false) }
                        }
                    return try {
                        val list = JSONArray(raw)
                        (0 until list.length()).map { i ->
                            val o = list.getJSONObject(i)
                            Row(
                                id = o.getLong("id"),
                                youOwe = o.optBoolean("owe", true),
                                who = o.optString("who", ""),
                                what = o.optString("what", ""),
                                due = if (o.isNull("due")) null else o.optLong("due"),
                                dateOnly = o.optBoolean("dateOnly", false),
                            )
                        }
                    } catch (e: JSONException) {
                        emptyList()
                    }
                }

                private fun readDueItems(prefs: SharedPreferences): List<DueItem>? {
                    val raw = prefs.getString(KEY_DUE, null) ?: return null
                    return try {
                        val list = JSONArray(raw)
                        (0 until list.length()).map { i ->
                            val o = list.getJSONObject(i)
                            DueItem(
                                id = o.getLong("id"),
                                due = o.getLong("due"),
                                dateOnly = o.optBoolean("dateOnly", false),
                            )
                        }
                    } catch (e: JSONException) {
                        null
                    }
                }

                /** "42@<ms>,43@<ms>": ids ticked in the last [PENDING_MS]. */
                fun pendingIds(raw: String, now: Long): Set<Long> = raw.split(',').mapNotNull { entry ->
                    val parts = entry.split('@')
                    val id = parts.getOrNull(0)?.toLongOrNull()
                    val at = parts.getOrNull(1)?.toLongOrNull()
                    if (id != null && at != null && now - at in 0 until PENDING_MS) id else null
                }.toSet()
            }
        }
    }
}
