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
import com.pravera.flutter_foreground_task.service.ForegroundServiceManager

/**
 * After a restart or an app update, tells the User at once that call
 * protection is off.
 *
 * A microphone service may not start from BOOT_COMPLETED or
 * MY_PACKAGE_REPLACED on Android 14+, so the Guard starts when the User opens
 * the app. The 15-minute WorkManager watch posts the same notice (same id) if
 * this one is missed. Only when the User had protection on: GuardService
 * mirrors that flag to the legacy SharedPreferences file as
 * "flutter.guard.wanted".
 */
class BootReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val text = when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED -> "CallSathi stopped when your phone restarted."
            Intent.ACTION_MY_PACKAGE_REPLACED -> "CallSathi stopped when it was updated."
            else -> return
        }
        // A reboot clears the shade. Replace any generic process-start
        // notice with the reason, without playing a second sound.
        postTurnOnNotice(context, text)
    }

    companion object {
        /** shared_preferences (legacy API) file and key prefix. */
        private const val PREFS_FILE = "FlutterSharedPreferences"
        private const val WANTED_KEY = "flutter.guard.wanted"

        /**
         * Set once the notice is posted, cleared by GuardService when the Guard
         * starts or the User turns it off (ProtectionReminder in notifier.dart).
         */
        private const val REMINDED_KEY = "flutter.guard.reminded"

        /** Same channel and id as LocalNotifier.showTurnOnProtection, so one replaces the other. */
        private const val CHANNEL_ID = "callsathi_protection"
        private const val CHANNEL_NAME = "Turn on call protection"
        private const val NOTIFICATION_ID = 4100

        /** The process and the watch share one reminder per outage. */
        fun postTurnOnNotice(context: Context, reason: String? = null) {
            try {
                val prefs = context.getSharedPreferences(PREFS_FILE, Context.MODE_PRIVATE)
                if (!prefs.getBoolean(WANTED_KEY, false)) return
                if (reason == null && prefs.getBoolean(REMINDED_KEY, false)) return
                if (ForegroundServiceManager().isRunningService()) return
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                    context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                ) return
                val manager = context.getSystemService(NotificationManager::class.java) ?: return
                if (!manager.areNotificationsEnabled()) return
                show(context, manager, reason ?: "Calls are not being checked right now.")
                prefs.edit().putBoolean(REMINDED_KEY, true).apply()
            } catch (_: Exception) {
                // Never block process startup. The watch can try again.
            }
        }

        private fun show(context: Context, manager: NotificationManager, text: String) {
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
                .setContentText(text)
                .setContentIntent(open)
                .setAutoCancel(true)
                // Replacing a notice still showing (same id) makes no second sound.
                .setOnlyAlertOnce(true)
                .build()
            manager.notify(NOTIFICATION_ID, notification)
        }
    }
}
