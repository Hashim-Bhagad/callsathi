import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Notification channels. The Guard's own ongoing notification
/// ("CallSathi is protecting your calls") belongs to flutter_foreground_task
/// and uses [guardChannelId].
abstract final class NotificationChannels {
  static const guardChannelId = 'callsathi_guard';
  static const guardChannelName = 'Call protection running';

  static const callsChannelId = 'callsathi_calls';
  static const callsChannelName = 'Calls ready';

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
class LocalNotifier implements Notifier {
  /// Call notifications share one group. With two or more, Android folds
  /// them under a summary, and the summary Android makes itself only opens
  /// the app wherever it was. CallSathi's own summary opens Calls, where
  /// every ready call is at the top. One call shows on its own.
  static const callsGroupKey = 'com.callsathi.app.CALLS';

  /// Call notifications use `callId * 10 + 1` and `+ 2`, never a multiple of 10.
  static const callsSummaryId = 4300;

  @override
  Future<void> show(NotificationSpec spec) async {
    await LocalNotifications.init();
    await LocalNotifications.plugin.show(
      id: spec.id,
      title: spec.title,
      body: spec.body,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          NotificationChannels.callsChannelId,
          NotificationChannels.callsChannelName,
          channelDescription: 'A call has been processed into Memory',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          icon: 'ic_stat_guard',
          // Lock screen shows only "CallSathi": recaps can name people.
          visibility: NotificationVisibility.private,
          groupKey: callsGroupKey,
        ),
      ),
      payload: spec.deepLink,
    );
    await syncCallsSummary();
  }

  /// Takes the notifications of erased Calls (a Person deleted or made
  /// Private) off the screen, then fixes the summary. Best effort: a
  /// notification the User already dismissed is not an error.
  static Future<void> cancelCalls(Iterable<int> callIds) async {
    if (callIds.isEmpty) return;
    try {
      await LocalNotifications.init();
      for (final id in callIds) {
        await LocalNotifications.plugin.cancel(id: id * 10 + 1);
        await LocalNotifications.plugin.cancel(id: id * 10 + 2);
      }
    } on Object {
      // The plugin is not there (tests) or failed; the summary sync still runs.
    }
    await syncCallsSummary();
  }

  /// Posts, updates or removes the calls summary to match the call
  /// notifications still showing. Also run on app open: a summary left with
  /// no calls under it goes. Android removes a group's calls along with its
  /// summary, so the summary is only removed once no call is left.
  static Future<void> syncCallsSummary() async {
    try {
      await LocalNotifications.init();
      final active = await LocalNotifications.plugin.getActiveNotifications();
      final calls = active.where((n) => n.groupKey == callsGroupKey && n.id != callsSummaryId).length;
      if (calls == 0) {
        if (active.any((n) => n.id == callsSummaryId)) await LocalNotifications.plugin.cancel(id: callsSummaryId);
        return;
      }
      if (calls < 2) return;
      await LocalNotifications.plugin.show(
        id: callsSummaryId,
        title: '$calls calls ready',
        body: 'Open Calls to see them',
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            NotificationChannels.callsChannelId,
            NotificationChannels.callsChannelName,
            channelDescription: 'A call has been processed into Memory',
            importance: Importance.defaultImportance,
            priority: Priority.defaultPriority,
            icon: 'ic_stat_guard',
            visibility: NotificationVisibility.private,
            groupKey: callsGroupKey,
            setAsGroupSummary: true,
            // The call itself already made the sound.
            groupAlertBehavior: GroupAlertBehavior.children,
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
  /// starts the Guard on open. Right after a reboot the native BootReceiver
  /// posts it first, with the same id.
  static Future<void> showTurnOnProtection() async {
    await LocalNotifications.init();
    await LocalNotifications.plugin.show(
      id: 4100,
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
        ),
      ),
      payload: '/calls',
    );
  }

  static Future<void> cancelTurnOnProtection() async {
    await LocalNotifications.init();
    await LocalNotifications.plugin.cancel(id: 4100);
  }
}
