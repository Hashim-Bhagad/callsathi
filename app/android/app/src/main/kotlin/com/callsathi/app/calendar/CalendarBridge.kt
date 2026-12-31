package com.callsathi.app.calendar

import android.Manifest
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.provider.CalendarContract
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.TimeZone
import java.util.concurrent.Executors

/**
 * The phone's calendar provider (CalendarContract), for "Add to Google
 * Calendar" and free or busy. Writing into the provider on the User's
 * Google account calendar is enough: Google Calendar syncs it to the cloud
 * by itself, so there is no sign-in here.
 *
 * Channel `callsathi/calendar` (app engine only):
 * - `status` -> bool, READ_CALENDAR and WRITE_CALENDAR both granted
 * - `calendars` -> [{id, name, accountName, accountType, isPrimary, writable, color}]
 * - `insert` {calendarId, title, description, startMs, endMs, reminderMinutes?} -> event id or null
 * - `update` {eventId, title, description, startMs, endMs} -> bool
 * - `delete` {eventId} -> bool
 * - `exists` {eventId} -> bool (false once deleted in the calendar app)
 * - `busy` {fromMs, toMs} -> [{startMs, endMs, title, allDay}] on visible
 *   calendars, without events marked free, cancelled or declined
 *
 * The permission itself is asked from Dart (permission_handler). Nothing
 * here logs titles or times.
 */
object CalendarBridge {
    const val CHANNEL = "callsathi/calendar"
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "status") {
                result.success(granted(app))
                return@setMethodCallHandler
            }
            if (!granted(app)) {
                result.error("PERMISSION", "Calendar permission is not granted", null)
                return@setMethodCallHandler
            }
            worker.execute {
                try {
                    val value: Any? = when (call.method) {
                        "calendars" -> calendars(app)
                        "insert" -> insert(
                            app,
                            call.argument<String>("calendarId") ?: "",
                            call.argument<String>("title") ?: "",
                            call.argument<String>("description") ?: "",
                            long(call.argument<Number>("startMs")),
                            long(call.argument<Number>("endMs")),
                            call.argument<Number>("reminderMinutes")?.toInt(),
                        )
                        "update" -> update(
                            app,
                            call.argument<String>("eventId") ?: "",
                            call.argument<String>("title") ?: "",
                            call.argument<String>("description") ?: "",
                            long(call.argument<Number>("startMs")),
                            long(call.argument<Number>("endMs")),
                        )
                        "delete" -> delete(app, call.argument<String>("eventId") ?: "")
                        "exists" -> exists(app, call.argument<String>("eventId") ?: "")
                        "busy" -> busy(app, long(call.argument<Number>("fromMs")), long(call.argument<Number>("toMs")))
                        else -> null
                    }
                    if (call.method in METHODS) {
                        main.post { result.success(value) }
                    } else {
                        main.post { result.notImplemented() }
                    }
                } catch (e: Exception) {
                    // The type only: a message could carry an event title.
                    main.post { result.error("CALENDAR", e.javaClass.simpleName, null) }
                }
            }
        }
    }

    fun detach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler(null)
    }

    private val METHODS = setOf("calendars", "insert", "update", "delete", "exists", "busy")

    private fun long(n: Number?): Long = n?.toLong() ?: 0L

    private fun granted(context: Context): Boolean =
        context.checkSelfPermission(Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED &&
            context.checkSelfPermission(Manifest.permission.WRITE_CALENDAR) == PackageManager.PERMISSION_GRANTED

    private fun calendars(context: Context): List<Map<String, Any?>> {
        val projection = arrayOf(
            CalendarContract.Calendars._ID,
            CalendarContract.Calendars.CALENDAR_DISPLAY_NAME,
            CalendarContract.Calendars.ACCOUNT_NAME,
            CalendarContract.Calendars.ACCOUNT_TYPE,
            CalendarContract.Calendars.OWNER_ACCOUNT,
            CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL,
            CalendarContract.Calendars.CALENDAR_COLOR,
            CalendarContract.Calendars.IS_PRIMARY,
        )
        val out = ArrayList<Map<String, Any?>>()
        context.contentResolver.query(CalendarContract.Calendars.CONTENT_URI, projection, null, null, null)?.use { c ->
            while (c.moveToNext()) {
                val account = c.getString(2) ?: ""
                val owner = c.getString(4) ?: ""
                val access = if (c.isNull(5)) 0 else c.getInt(5)
                val primaryFlag = !c.isNull(7) && c.getInt(7) == 1
                out.add(
                    mapOf(
                        "id" to c.getLong(0).toString(),
                        "name" to (c.getString(1) ?: account),
                        "accountName" to account,
                        "accountType" to (c.getString(3) ?: ""),
                        // A Google account's own calendar is owned by the account itself.
                        "isPrimary" to (primaryFlag || (owner.isNotEmpty() && owner == account)),
                        "writable" to (access >= CalendarContract.Calendars.CAL_ACCESS_CONTRIBUTOR),
                        "color" to (if (c.isNull(6)) null else c.getInt(6)),
                    ),
                )
            }
        }
        return out
    }

    private fun eventValues(title: String, description: String, startMs: Long, endMs: Long) = ContentValues().apply {
        put(CalendarContract.Events.TITLE, title)
        put(CalendarContract.Events.DESCRIPTION, description)
        put(CalendarContract.Events.DTSTART, startMs)
        put(CalendarContract.Events.DTEND, endMs)
        put(CalendarContract.Events.EVENT_TIMEZONE, TimeZone.getDefault().id)
    }

    private fun insert(
        context: Context,
        calendarId: String,
        title: String,
        description: String,
        startMs: Long,
        endMs: Long,
        reminderMinutes: Int?,
    ): String? {
        val calId = calendarId.toLongOrNull() ?: return null
        if (endMs <= startMs) return null
        val values = eventValues(title, description, startMs, endMs).apply {
            put(CalendarContract.Events.CALENDAR_ID, calId)
            put(CalendarContract.Events.HAS_ALARM, if (reminderMinutes != null) 1 else 0)
        }
        val cr = context.contentResolver
        val uri = cr.insert(CalendarContract.Events.CONTENT_URI, values) ?: return null
        val id = ContentUris.parseId(uri)
        if (reminderMinutes != null) {
            cr.insert(
                CalendarContract.Reminders.CONTENT_URI,
                ContentValues().apply {
                    put(CalendarContract.Reminders.EVENT_ID, id)
                    put(CalendarContract.Reminders.MINUTES, reminderMinutes)
                    put(CalendarContract.Reminders.METHOD, CalendarContract.Reminders.METHOD_ALERT)
                },
            )
        }
        return id.toString()
    }

    private fun update(
        context: Context,
        eventId: String,
        title: String,
        description: String,
        startMs: Long,
        endMs: Long,
    ): Boolean {
        val id = eventId.toLongOrNull() ?: return false
        if (endMs <= startMs) return false
        val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, id)
        return context.contentResolver.update(uri, eventValues(title, description, startMs, endMs), null, null) > 0
    }

    private fun delete(context: Context, eventId: String): Boolean {
        val id = eventId.toLongOrNull() ?: return false
        val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, id)
        return context.contentResolver.delete(uri, null, null) > 0
    }

    private fun exists(context: Context, eventId: String): Boolean {
        val id = eventId.toLongOrNull() ?: return false
        val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, id)
        val projection = arrayOf(CalendarContract.Events._ID, CalendarContract.Events.DELETED)
        val rows = context.contentResolver.query(uri, projection, null, null, null) ?: error("no calendar provider")
        // A deleted event stays until it syncs, with DELETED set.
        return rows.use { c -> c.moveToFirst() && (c.isNull(1) || c.getInt(1) == 0) }
    }

    private fun busy(context: Context, fromMs: Long, toMs: Long): List<Map<String, Any?>> {
        if (toMs <= fromMs) return emptyList()
        val projection = arrayOf(
            CalendarContract.Instances.BEGIN,
            CalendarContract.Instances.END,
            CalendarContract.Instances.TITLE,
            CalendarContract.Instances.ALL_DAY,
            CalendarContract.Instances.AVAILABILITY,
            CalendarContract.Instances.SELF_ATTENDEE_STATUS,
            CalendarContract.Instances.STATUS,
        )
        val out = ArrayList<Map<String, Any?>>()
        // Only calendars the User shows (Instances.query selects visible=1).
        CalendarContract.Instances.query(context.contentResolver, projection, fromMs, toMs)?.use { c ->
            while (c.moveToNext()) {
                val availability = if (c.isNull(4)) CalendarContract.Events.AVAILABILITY_BUSY else c.getInt(4)
                if (availability == CalendarContract.Events.AVAILABILITY_FREE) continue
                if (!c.isNull(5) && c.getInt(5) == CalendarContract.Attendees.ATTENDEE_STATUS_DECLINED) continue
                if (!c.isNull(6) && c.getInt(6) == CalendarContract.Events.STATUS_CANCELED) continue
                out.add(
                    mapOf(
                        "startMs" to c.getLong(0),
                        "endMs" to c.getLong(1),
                        "title" to c.getString(2),
                        "allDay" to (!c.isNull(3) && c.getInt(3) == 1),
                    ),
                )
            }
        }
        return out
    }
}
