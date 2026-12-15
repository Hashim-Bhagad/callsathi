/// The 8 pm daily digest (SPEC story 85): "who called, what is pending and
/// what is due", posted once a day after 20:00 local time.
///
/// It rides on the 15-minute guard-watch WorkManager job instead of an exact
/// alarm: no exact-alarm permission, it survives reboots, and a phone in Doze
/// gets it at its next maintenance window. Nothing is posted on a day with
/// nothing to report.
library;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show DailyDigest, composeDailyDigest;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../platform/adapters/notifier.dart';
import '../platform/adapters/secret_store.dart';
import '../platform/storage.dart';

abstract final class DailyDigestJob {
  /// On by default; the Settings switch writes it.
  static const enabledPrefKey = 'daily_digest_enabled';

  /// The local day (yyyy-mm-dd) the digest was last handled, so it posts once.
  static const lastDayPrefKey = 'daily_digest_last_day';

  static const hour = 20;

  /// After midnight it is no longer "today's" digest: skip it.
  static bool isDue(DateTime local, String? lastDay) => local.hour >= hour && lastDay != dayKey(local);

  static String dayKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Posts today's digest when it is due. Safe to call from any engine and
  /// as often as wanted.
  static Future<void> maybeShow({required Log log, DateTime? now}) async {
    final prefs = SharedPreferencesAsync();
    if (!(await prefs.getBool(enabledPrefKey) ?? true)) return;
    final local = now ?? DateTime.now();
    if (!isDue(local, await prefs.getString(lastDayPrefKey))) return;
    // The day is marked only once it is handled (posted, or nothing to
    // report), so a failure to open Memory or post retries on the next tick.
    // Posting twice is harmless: the notification id is fixed, so a second
    // post (two engines at once, or a crash after posting) replaces the first.
    final db = await openMemoryDatabase(KeystoreSecretStore());
    try {
      final digest = composeDailyDigest(db, nowMs: local.millisecondsSinceEpoch, utcOffset: local.timeZoneOffset);
      if (digest == null) {
        log.log('Digest', LogLevel.info, 'daily digest: nothing to report');
      } else {
        await show(digest);
        log.log(
          'Digest',
          LogLevel.info,
          'daily digest posted: ${digest.callCount} calls, ${digest.youOweCount} owed, ${digest.owedToYouCount} owed to you',
        );
      }
      await prefs.setString(lastDayPrefKey, dayKey(local));
    } finally {
      db.close();
    }
  }

  /// Fixed, so a repeat post replaces the earlier one.
  static const notificationId = 4200;

  static Future<void> show(DailyDigest d) async {
    await LocalNotifications.init();
    await LocalNotifications.plugin.show(
      id: notificationId,
      title: d.title,
      body: d.body.isEmpty ? null : d.body.first,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          NotificationChannels.digestChannelId,
          NotificationChannels.digestChannelName,
          channelDescription: 'Once a day at 8 pm: who called, what you owe and what is due',
          importance: Importance.low,
          priority: Priority.low,
          icon: 'ic_stat_guard',
          autoCancel: true,
          // Lock screen shows only "CallSathi": the digest names people.
          visibility: NotificationVisibility.private,
          styleInformation: InboxStyleInformation(d.body, contentTitle: d.title),
        ),
      ),
      payload: '/promises',
    );
  }
}

/// The Settings switch for the daily digest (on unless the User turns it off).
class DailyDigestSetting extends AsyncNotifier<bool> {
  @override
  Future<bool> build() async => await SharedPreferencesAsync().getBool(DailyDigestJob.enabledPrefKey) ?? true;

  Future<void> set(bool on) async {
    state = AsyncData(on);
    await SharedPreferencesAsync().setBool(DailyDigestJob.enabledPrefKey, on);
  }
}

final dailyDigestSettingProvider = AsyncNotifierProvider<DailyDigestSetting, bool>(DailyDigestSetting.new);
