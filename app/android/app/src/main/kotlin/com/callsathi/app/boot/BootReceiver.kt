package com.callsathi.app.boot

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import com.callsathi.app.MainActivity
import com.callsathi.app.R

/**
 * After a restart, tells the User at once that call protection is off.
 *
 * A microphone service may not start from BOOT_COMPLETED on Android 14+, so
 * the Guard starts when the User opens the app. The 15-minute WorkManager
 * watch posts the same notice (same id) if this one is missed. Only when the
 * User had protection on: GuardService mirrors that flag to the legacy
 * SharedPreferences file as "flutter.guard.wanted".
 */
class BootReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return
        val prefs = context.getSharedPreferences(PREFS_FILE, Context.MODE_PRIVATE)
        if (!prefs.getBoolean(WANTED_KEY, false)) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) == null) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, CHANNEL_NAME, NotificationManager.IMPORTANCE_DEFAULT).apply {
                    description = "Shown when call protection is off and needs one tap"
                },
            )
        }
        val open = PendingIntent.getActivity(
            context,
            NOTIFICATION_ID,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification = Notification.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_guard)
            .setContentTitle("Tap to turn on call protection")
            .setContentText("CallSathi stopped when your phone restarted.")
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        manager.notify(NOTIFICATION_ID, notification)
    }

    companion object {
        /** shared_preferences (legacy API) file and key prefix. */
        const val PREFS_FILE = "FlutterSharedPreferences"
        const val WANTED_KEY = "flutter.guard.wanted"

        /** Same channel and id as LocalNotifier.showTurnOnProtection, so one replaces the other. */
        const val CHANNEL_ID = "callsathi_protection"
        const val CHANNEL_NAME = "Turn on call protection"
        const val NOTIFICATION_ID = 4100
    }
}
