import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show CallNotificationKind, CallNotificationSpec;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Notification channels. The Guard's own ongoing notification
/// ("CallSathi is protecting your calls") belongs to flutter_foreground_task
/// and uses [guardChannelId].
abstract final class NotificationChannels {
  static const guardChannelId = 'callsathi_guard';
  static const guardChannelName = 'Call protection running';

  static const callsChannelId = 'callsathi_calls';
  static const callsChannelName = 'Calls ready';

  /// The after-call scam warning: its own channel, so it is never folded
  /// under the calls summary and can alert louder than a recap.
  static const scamChannelId = 'callsathi_scam';
  static const scamChannelName = 'Scam warnings';

  /// A warning during a call (Be careful, Likely scam): heads-up, so the
  /// User sees it once the phone leaves their ear.
  static const liveWarningChannelId = 'callsathi_live_warning';
  static const liveWarningChannelName = 'Warnings during a call';

  static const protectionChannelId = 'callsathi_protection';
  static const protectionChannelName = 'Turn on call protection';

  static const digestChannelId = 'callsathi_digest';
  static const digestChannelName = 'Daily digest';
}

/// One plugin instance per engine. [init] must run once in each engine that
/// shows notifications (app, Guard, workmanager).
class LocalNotifications {
  LocalNotifications._();
  static final plugin = FlutterLocalNotificationsPlugin();
  static bool _initialised = false;

  static Future<void> init({void Function(NotificationResponse response)? onTap}) async {
    if (_initialised) return;
    await plugin.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings('ic_stat_guard')),
      onDidReceiveNotificationResponse: onTap,
    );
    _initialised = true;
  }
}

/// [Notifier] over flutter_local_notifications. The deep link travels as the
/// payload; the app engine routes it with go_router (see `deep_links.dart`).
///
/// Lock screen: recaps, the calls summary and the daily digest name people,
/// quote calls and show amounts, and Android shows a `private` notification
/// in full on a secure lock screen under its default "Show sensitive
/// content" setting. So they are `secret`: nothing on the lock screen. The
/// scam warning is a safety alert with fixed text, so it stays `public`.
class LocalNotifier implements Notifier {
  /// Recaps share one group. With two or more, Android folds them under a
  /// summary, and the summary Android makes itself only opens the app
  /// wherever it was. CallSathi's own summary opens Calls, where every ready
  /// call is at the top. One call shows on its own. The scam warning is not
  /// in the group.
  static const callsGroupKey = 'com.callsathi.app.CALLS';

  /// Call notifications use `callId * 10 + 1` (recap), `+ 2` (scam
  /// warning) and `+ 3` (failure notice), never a multiple of 10
  /// ([CallNotificationSpec.idsFor]).
  static const callsSummaryId = 4300;

  /// The 8 pm digest (see `daily_digest_job.dart`).
  static const digestId = 4200;

  /// "Tap to turn on call protection" (the native BootReceiver uses it too).
  static const protectionId = 4100;

  /// "News on Slack" and "News on WhatsApp" (see `chat_notice.dart`). The
  /// voice warning during a call has 4400.
  static const slackNewsId = 4500;
  static const whatsAppNewsId = 4510;

  static const _recapDescription = 'A call has been processed into Memory';

  @override
  Future<void> show(NotificationSpec spec) async {
    final call = spec is CallNotificationSpec ? spec : null;
    final scam = call?.kind == CallNotificationKind.scamWarning;
    final failed = call?.kind == CallNotificationKind.failed;
    await LocalNotifications.init();
    // A recap or warning for the Call means its processing went through
    // after all: an older failure notice for it is out of date.
    if (call != null && !failed) await cancelFailed(call.callId);
    await LocalNotifications.plugin.show(
      id: spec.id,
      title: spec.title,
      body: spec.body,
      notificationDetails: NotificationDetails(
        android: scam
            ? const AndroidNotificationDetails(
                NotificationChannels.scamChannelId,
                NotificationChannels.scamChannelName,
                channelDescription: 'Scam signs found on a call you just had',
                importance: Importance.high,
                priority: Priority.high,
                icon: 'ic_stat_guard',
                // A safety alert: the text is fixed and holds nothing personal.
                visibility: NotificationVisibility.public,
              )
            : AndroidNotificationDetails(
                NotificationChannels.callsChannelId,
                NotificationChannels.callsChannelName,
                channelDescription: _recapDescription,
                importance: Importance.defaultImportance,
                priority: Priority.defaultPriority,
                icon: 'ic_stat_guard',
                // Recaps name people and quote the call.
                visibility: NotificationVisibility.secret,
                // A failure notice is not a call that is ready: it stays out
                // of the "calls ready" group.
                groupKey: failed ? null : callsGroupKey,
                // A backlog processed long after the calls: no sound per call.
                silent: call?.late ?? false,
              ),
      ),
      payload: spec.deepLink,
    );
    if (!scam) await syncCallsSummary();
  }

  /// Takes the notifications of erased Calls (a Person deleted or made
  /// Private) off the screen, then fixes the summary. The digest may name the
  /// same Person, so it goes too; the next day's digest is composed afresh.
  /// Best effort: a notification the User already dismissed is not an error.
  static Future<void> cancelCalls(Iterable<int> callIds) async {
    if (callIds.isEmpty) return;
    try {
      await LocalNotifications.init();
      for (final id in [
        for (final callId in callIds) ...CallNotificationSpec.idsFor(callId),
        digestId,
      ]) {
        try {
          await LocalNotifications.plugin.cancel(id: id);
        } on Object {
          // Still remove the other notices, including the digest.
        }
      }
    } on Object {
      // The plugin is not there (tests) or failed; the summary sync still runs.
    }
    await syncCallsSummary();
  }

  /// Takes [callId]'s failure notice off the screen: the Call was tried
  /// again, or went through. Best effort.
  static Future<void> cancelFailed(int callId) async {
    try {
      await LocalNotifications.init();
      await LocalNotifications.plugin.cancel(id: CallNotificationSpec.failedId(callId));
    } on Object {
      // Already dismissed, or no plugin (tests).
    }
  }

  /// Posts, updates or removes the calls summary to match the recaps still
  /// showing. Runs after each post, after a tap and on app open and resume.
  /// Counts calls, not notifications. Android removes a group's calls along
  /// with its summary, so the summary is only removed once no call is left;
  /// with one call left it is re-posted with the right count.
  static Future<void> syncCallsSummary() async {
    try {
      await LocalNotifications.init();
      final active = await LocalNotifications.plugin.getActiveNotifications();
      final calls = {
        for (final n in active)
          // Recaps and other ready notices; never a failure notice.
          if (n.groupKey == callsGroupKey &&
              n.id != null &&
              n.id != callsSummaryId &&
              n.id! % 10 != CallNotificationSpec.failedId(0))
            n.id! ~/ 10,
      }.length;
      final summary = active.where((n) => n.id == callsSummaryId).firstOrNull;
      if (calls == 0) {
        if (summary != null) await LocalNotifications.plugin.cancel(id: callsSummaryId);
        return;
      }
      // One call and no summary: it shows on its own.
      if (calls < 2 && summary == null) return;
      final title = calls == 1 ? '1 call ready' : '$calls calls ready';
      if (summary?.title == title) return;
      await LocalNotifications.plugin.show(
        id: callsSummaryId,
        title: title,
        body: calls == 1 ? 'Open Calls to see it' : 'Open Calls to see them',
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            NotificationChannels.callsChannelId,
            NotificationChannels.callsChannelName,
            channelDescription: _recapDescription,
            importance: Importance.defaultImportance,
            priority: Priority.defaultPriority,
            icon: 'ic_stat_guard',
            visibility: NotificationVisibility.secret,
            groupKey: callsGroupKey,
            setAsGroupSummary: true,
            // The call itself already made the sound (or was posted silently).
            groupAlertBehavior: GroupAlertBehavior.children,
            onlyAlertOnce: true,
          ),
        ),
        payload: '/calls',
      );
    } on Object {
      // Best effort: without it Android's own summary shows.
    }
  }

  /// "Tap to turn on call protection" (after a reboot, or when the Guard was
  /// killed: this watch cannot tell which). A tap opens the app, and the app
  /// starts the Guard on open. Right after a reboot or an update the native
  /// BootReceiver posts it first, with the same id. Use
  /// [ProtectionReminder.remindOnce] rather than calling this directly.
  static Future<void> showTurnOnProtection() async {
    await LocalNotifications.init();
    await LocalNotifications.plugin.show(
      id: protectionId,
      title: 'Tap to turn on call protection',
      body: 'Calls are not being checked right now.',
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          NotificationChannels.protectionChannelId,
          NotificationChannels.protectionChannelName,
          channelDescription: 'Shown when call protection is off and needs one tap',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          icon: 'ic_stat_guard',
          autoCancel: true,
          // Replacing the BootReceiver's notice (same id) makes no second sound.
          onlyAlertOnce: true,
        ),
      ),
      payload: '/home',
    );
  }

  static Future<void> cancelTurnOnProtection() async {
    await LocalNotifications.init();
    await LocalNotifications.plugin.cancel(id: protectionId);
  }
}

/// "Tap to turn on call protection" once per Guard outage, not on every
/// 15-minute watch tick (Jobs H2). The flag lives in the legacy
/// SharedPreferences file, as "flutter.guard.reminded", because the native
/// side (BootReceiver and CallSathiApplication) reads and sets it too.
abstract final class ProtectionReminder {
  static const remindedPrefKey = 'guard.reminded';

  /// Posts the reminder when the User wants protection on and it has not
  /// been posted since the Guard last ran. Returns true if it posted.
  /// [wanted] is `guard.wanted` from SharedPreferencesAsync.
  static Future<bool> remindOnce({required bool wanted}) async {
    if (!wanted) return false;
    final prefs = await SharedPreferences.getInstance();
    // Another engine or the native side may have written it since.
    await prefs.reload();
    if (prefs.getBool(remindedPrefKey) ?? false) return false;
    await LocalNotifier.showTurnOnProtection();
    await prefs.setBool(remindedPrefKey, true);
    return true;
  }

  /// The Guard runs (or the User turned it off): the outage is over. Takes the
  /// notice down and lets the next outage post it again.
  static Future<void> clear() async {
    try {
      await LocalNotifier.cancelTurnOnProtection();
    } on Object {
      // No plugin (tests) or already gone.
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (prefs.getBool(remindedPrefKey) ?? false) await prefs.setBool(remindedPrefKey, false);
    } on Object {
      // The next start clears it.
    }
  }
}
