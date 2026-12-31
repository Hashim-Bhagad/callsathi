import 'package:callsathi/platform/adapters/notifier.dart';
import 'package:callsathi/platform/adapters/warning_alerts.dart';
import 'package:callsathi/platform/chat_notice.dart';
import 'package:callsathi_core/chat.dart' show ChatApp;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show CallNotificationSpec;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

/// Call notifications share one group under CallSathi's own summary, which
/// opens Calls. Android's own summary only opened the app where it was, so
/// a tap on two folded calls led nowhere useful.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  late List<MethodCall> calls;
  late List<Map<String, Object?>> active;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    calls = [];
    active = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      return switch (c.method) {
        'initialize' => true,
        'getActiveNotifications' => active,
        _ => null,
      };
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  Map<String, Object?> callNotification(int id) => {
    'id': id,
    'channelId': NotificationChannels.callsChannelId,
    'groupKey': LocalNotifier.callsGroupKey,
    'title': 'Ramesh: recap ready',
  };
  Map<String, Object?> summaryNotification({String title = '1 call ready'}) => {
    'id': LocalNotifier.callsSummaryId,
    'channelId': NotificationChannels.callsChannelId,
    'groupKey': LocalNotifier.callsGroupKey,
    'title': title,
  };
  Iterable<Map<Object?, Object?>> shown() =>
      calls.where((c) => c.method == 'show').map((c) => c.arguments as Map<Object?, Object?>);
  Map<Object?, Object?> android(Map<Object?, Object?> show) => show['platformSpecifics']! as Map<Object?, Object?>;

  test('a call notification joins the calls group; one call shows on its own', () async {
    active = [callNotification(421)];
    await LocalNotifier().show(
      const NotificationSpec(id: 421, title: 'Ramesh: recap ready', body: 'b', deepLink: '/calls/42'),
    );
    final posted = shown().toList();
    expect(posted, hasLength(1));
    expect(posted.single['payload'], '/calls/42');
    expect(android(posted.single)['groupKey'], LocalNotifier.callsGroupKey);
    expect(android(posted.single)['setAsGroupSummary'], isFalse);
    expect(calls.where((c) => c.method == 'cancel'), isEmpty);
  });

  test('news from a chat never takes the place of the voice warning or a call', () async {
    for (final app in ChatApp.values) {
      await showChatNotice(app, changed: 1, newTerms: 0);
    }
    final ids = [for (final s in shown()) s['id']! as int];
    expect(ids.toSet(), hasLength(ChatApp.values.length));
    expect(ids, isNot(contains(WarningNotice.id)));
    expect(ids, everyElement(predicate((int id) => id % 10 == 0, 'is no id of a call')));
  });

  test('two calls get a summary that says how many and opens Calls', () async {
    active = [callNotification(421), callNotification(431)];
    await LocalNotifier.syncCallsSummary();
    final summary = shown().single;
    expect(summary['id'], LocalNotifier.callsSummaryId);
    expect(summary['title'], '2 calls ready');
    expect(summary['payload'], '/calls');
    expect(android(summary)['setAsGroupSummary'], isTrue);
    expect(android(summary)['groupKey'], LocalNotifier.callsGroupKey);
  });

  test('the summary goes once no call is under it, and never while one is', () async {
    // Removing a summary takes its calls with it, so one call left keeps it
    // (with the right count, see notifications_round3_test.dart).
    active = [callNotification(421), summaryNotification()];
    await LocalNotifier.syncCallsSummary();
    expect(calls.where((c) => c.method == 'cancel' || c.method == 'show'), isEmpty);

    active = [summaryNotification()];
    await LocalNotifier.syncCallsSummary();
    final cancel = calls.singleWhere((c) => c.method == 'cancel');
    expect((cancel.arguments as Map<Object?, Object?>)['id'], LocalNotifier.callsSummaryId);
  });

  test('after-call M14: an erased Call\'s notifications are cancelled, then the summary is fixed', () async {
    active = [callNotification(431), summaryNotification()];
    await LocalNotifier.cancelCalls([42]);
    final cancelled = [
      for (final c in calls.where((c) => c.method == 'cancel')) (c.arguments as Map<Object?, Object?>)['id'],
    ];
    // The digest may name the erased Person too (Jobs M5).
    expect(cancelled, [421, 422, 423, LocalNotifier.digestId]);
    // One call is still showing, so the summary stays.
    expect(calls.where((c) => c.method == 'getActiveNotifications'), hasLength(1));
    calls.clear();
    await LocalNotifier.cancelCalls(const []);
    expect(calls, isEmpty, reason: 'nothing to cancel, nothing asked of the plugin');
  });

  test('a failure notice stays out of the calls group and is never counted as a ready call', () async {
    await LocalNotifier().show(CallNotificationSpec.failed(callId: 42));
    final posted = shown().single;
    expect(posted['id'], 423);
    expect(android(posted)['groupKey'], isNull);
    calls.clear();
    // Even one left in the group by an older version is not a ready call.
    active = [callNotification(421), callNotification(433)];
    await LocalNotifier.syncCallsSummary();
    expect(shown(), isEmpty, reason: 'one ready call shows on its own');
  });

  test('a recap for a Call takes its old failure notice down', () async {
    await LocalNotifier().show(CallNotificationSpec.recap(callId: 42, title: 'Ramesh: recap ready', body: 'b'));
    final cancelled = [
      for (final c in calls.where((c) => c.method == 'cancel')) (c.arguments as Map<Object?, Object?>)['id'],
    ];
    expect(cancelled, [423]);
  });

  test('other notifications are not counted as calls', () async {
    active = [
      callNotification(421),
      {'id': 4000, 'channelId': 'callsathi_guard', 'groupKey': null},
      {'id': 4100, 'channelId': NotificationChannels.protectionChannelId},
    ];
    await LocalNotifier.syncCallsSummary();
    expect(shown(), isEmpty);
  });
}
