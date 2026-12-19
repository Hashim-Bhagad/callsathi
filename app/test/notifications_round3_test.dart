// Round 3, background work and notifications (review3_jobs.md): lock-screen
// visibility per kind (H1), one reminder per Guard outage (H2), the scam
// warning outside the calls group (M1), periodic tasks never asking
// WorkManager for backoff (M2), the digest cancelled with an erased Person
// (M5), app open posting the digest and fixing the summary (M6, L3), the
// notice cleared while the Guard runs (L2), and a late recap posting
// silently (L6).
import 'package:callsathi/guard/background_jobs.dart';
import 'package:callsathi/guard/daily_digest_job.dart';
import 'package:callsathi/platform/adapters/notifier.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show CallNotificationSpec, DailyDigest, scamAfterCallWarning;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  late List<MethodCall> calls;
  late List<Map<String, Object?>> active;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    SharedPreferences.setMockInitialValues({});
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

  Iterable<Map<Object?, Object?>> shown() =>
      calls.where((c) => c.method == 'show').map((c) => c.arguments as Map<Object?, Object?>);
  Map<Object?, Object?> android(Map<Object?, Object?> show) => show['platformSpecifics']! as Map<Object?, Object?>;
  List<Object?> cancelled() => [
    for (final c in calls.where((c) => c.method == 'cancel')) (c.arguments as Map<Object?, Object?>)['id'],
  ];
  Map<String, Object?> recapShowing(int id, {String? title}) => {
    'id': id,
    'channelId': NotificationChannels.callsChannelId,
    'groupKey': LocalNotifier.callsGroupKey,
    'title': ?title,
  };

  group('Jobs H1: lock-screen visibility per kind', () {
    test('a recap is secret, so nothing shows on a secure lock screen', () async {
      await LocalNotifier().show(
        CallNotificationSpec.recap(
          callId: 42,
          title: 'Ramesh Tiles: 1 Promise, recap ready',
          body: '20 boxes of tiles quoted at ₹12,000.',
        ),
      );
      final recap = android(shown().single);
      expect(recap['visibility'], NotificationVisibility.secret.index);
      expect(recap['channelId'], NotificationChannels.callsChannelId);
      expect(recap['silent'], isFalse);
    });

    test('a generic notification cannot become public from its id alone', () async {
      await LocalNotifier().show(const NotificationSpec(id: 422, title: 'Ramesh', body: 'Call details'));
      expect(android(shown().single)['visibility'], NotificationVisibility.secret.index);
    });

    test('the calls summary is secret', () async {
      active = [recapShowing(421), recapShowing(431)];
      await LocalNotifier.syncCallsSummary();
      expect(android(shown().single)['visibility'], NotificationVisibility.secret.index);
    });

    test('the daily digest is secret', () async {
      await DailyDigestJob.show(
        const DailyDigest(
          title: 'Today: 2 calls · You owe 1',
          body: ['Called: Ramesh Tiles, +919812345678', 'You owe Ramesh Tiles: Send the advance (₹5,000)'],
          callCount: 2,
          peopleCount: 1,
          youOwe: [],
          owedToYou: [],
        ),
      );
      final digest = shown().single;
      expect(digest['id'], DailyDigestJob.notificationId);
      expect(android(digest)['visibility'], NotificationVisibility.secret.index);
    });

    test('the scam warning stays public, on its own high-importance channel, outside the calls group', () async {
      await LocalNotifier().show(CallNotificationSpec.scamWarning(callId: 42, replay: false));
      expect(shown().single['body'], scamAfterCallWarning);
      expect(shown().single['payload'], '/calls/42');
      final warning = android(shown().single);
      expect(warning['visibility'], NotificationVisibility.public.index);
      expect(warning['channelId'], NotificationChannels.scamChannelId);
      expect(warning['importance'], Importance.high.value);
      expect(warning['groupKey'], isNull, reason: 'never folded under a calm summary (M1)');
      expect(calls.where((c) => c.method == 'getActiveNotifications'), isEmpty, reason: 'not counted as a call');
    });

    test('the protection reminder holds no personal data and stays as it was (not secret)', () async {
      await LocalNotifier.showTurnOnProtection();
      final reminder = android(shown().single);
      expect(reminder['visibility'], isNot(NotificationVisibility.secret.index));
      expect(reminder['onlyAlertOnce'], isTrue);
    });
  });

  group('Jobs M1 and L3: the summary counts calls', () {
    test('a recap and its scam warning are one call, not "2 calls ready"', () async {
      // Both ids of call 42 in the group (a warning posted by an older build).
      active = [recapShowing(421), recapShowing(422)];
      await LocalNotifier.syncCallsSummary();
      expect(shown(), isEmpty);

      active = [recapShowing(421), recapShowing(422), recapShowing(431)];
      await LocalNotifier.syncCallsSummary();
      expect(shown().single['title'], '2 calls ready');
    });

    test('one call left under "2 calls ready": the summary is re-posted with the right count', () async {
      active = [recapShowing(421), recapShowing(LocalNotifier.callsSummaryId, title: '2 calls ready')];
      await LocalNotifier.syncCallsSummary();
      final summary = shown().single;
      expect(summary['id'], LocalNotifier.callsSummaryId);
      expect(summary['title'], '1 call ready');
      expect(cancelled(), isEmpty, reason: 'cancelling the summary would take the call with it');

      calls.clear();
      active = [recapShowing(421), recapShowing(LocalNotifier.callsSummaryId, title: '1 call ready')];
      await LocalNotifier.syncCallsSummary();
      expect(shown(), isEmpty, reason: 'already right: no re-post');
    });

    test('app open fixes the summary; before 20:00 it does not try the digest', () async {
      active = [recapShowing(421), recapShowing(LocalNotifier.callsSummaryId, title: '2 calls ready')];
      await DailyDigestJob.onAppOpen(now: DateTime(2026, 12, 15, 19, 30));
      expect(shown().single['title'], '1 call ready');
    });

    test('app open after 20:00 never throws, even when Memory cannot open here', () async {
      await expectLater(DailyDigestJob.onAppOpen(now: DateTime(2026, 12, 15, 21)), completes);
    });
  });

  test('Jobs M6: the Guard tries hourly from 20:00 through 23:00, then waits until tomorrow', () {
    DateTime at(int hour, [int minute = 0]) => DateTime(2026, 12, 15, hour, minute);
    expect(DailyDigestJob.nextGuardCheck(at(8)), at(20));
    expect(DailyDigestJob.nextGuardCheck(at(19, 59)), at(20));
    expect(DailyDigestJob.nextGuardCheck(at(20)), at(21));
    expect(DailyDigestJob.nextGuardCheck(at(22, 15)), at(23));
    expect(DailyDigestJob.nextGuardCheck(at(23)), DateTime(2026, 12, 16, 20));
  });

  group('Jobs L6: a backlog posts silently', () {
    test('a late recap is silent; the summary makes no sound of its own', () async {
      await LocalNotifier().show(CallNotificationSpec.recap(callId: 42, title: 't', body: 'b', late: true));
      expect(android(shown().single)['silent'], isTrue);
      calls.clear();
      active = [recapShowing(421), recapShowing(431)];
      await LocalNotifier.syncCallsSummary();
      expect(android(shown().single)['groupAlertBehavior'], GroupAlertBehavior.children.index);
    });
  });

  group('Jobs M5: an erase takes the digest down too', () {
    test('cancelCalls cancels the recap, the warning, the failure notice and the digest', () async {
      await LocalNotifier.cancelCalls([42]);
      expect(cancelled(), [421, 422, 423, DailyDigestJob.notificationId]);
    });
  });

  group('Jobs H2 and L2: the protection reminder', () {
    test('posts once per outage, and again after the Guard ran', () async {
      expect(await ProtectionReminder.remindOnce(wanted: true), isTrue);
      expect(await ProtectionReminder.remindOnce(wanted: true), isFalse);
      expect(shown(), hasLength(1));
      expect((await SharedPreferences.getInstance()).getBool(ProtectionReminder.remindedPrefKey), isTrue);

      await ProtectionReminder.clear();
      expect(cancelled(), [LocalNotifier.protectionId]);
      expect(await ProtectionReminder.remindOnce(wanted: true), isTrue);
      expect(shown(), hasLength(2));
    });

    test('nothing when the User turned protection off', () async {
      expect(await ProtectionReminder.remindOnce(wanted: false), isFalse);
      expect(shown(), isEmpty);
    });

    test('the native side already posted it: the watch does not post again', () async {
      SharedPreferences.setMockInitialValues({ProtectionReminder.remindedPrefKey: true});
      expect(await ProtectionReminder.remindOnce(wanted: true), isFalse);
      expect(shown(), isEmpty);
    });

    GuardWatch watch({required bool running, List<String>? did}) => GuardWatch(
      log: const _NoLog(),
      digest: () async => did?.add('digest'),
      guardRunning: () async => running,
      wanted: () async => true,
      drain: () async => did?.add('drain'),
    );

    test('a second watch tick with the Guard still off posts nothing', () async {
      final did = <String>[];
      await watch(running: false, did: did).tick();
      await watch(running: false, did: did).tick();
      expect(shown().where((s) => s['id'] == LocalNotifier.protectionId), hasLength(1));
      expect(did, ['digest', 'drain', 'digest', 'drain']);
    });

    test('a Guard start racing the post removes the stale notice immediately', () async {
      var checks = 0;
      await GuardWatch(
        log: const _NoLog(),
        digest: () async {},
        guardRunning: () async => ++checks > 1,
        wanted: () async => true,
        drain: () async => fail('the Guard drains its own queue'),
      ).tick();
      expect(shown().single['id'], LocalNotifier.protectionId);
      expect(cancelled(), [LocalNotifier.protectionId]);
    });

    test('a watch tick that finds the Guard running takes the notice down (L2)', () async {
      SharedPreferences.setMockInitialValues({ProtectionReminder.remindedPrefKey: true});
      final did = <String>[];
      await watch(running: true, did: did).tick();
      expect(cancelled(), [LocalNotifier.protectionId]);
      expect(shown(), isEmpty);
      expect(did, ['digest'], reason: 'the Guard drains its own queue');
      expect((await SharedPreferences.getInstance()).getBool(ProtectionReminder.remindedPrefKey), isFalse);
    });
  });

  group('Jobs M2: periodic tasks never return false', () {
    test('a retention sweep that throws still reports success', () async {
      expect(
        await runBackgroundTask(BackgroundJobs.retentionTask, retention: () async => throw StateError('busy')),
        isTrue,
      );
    });

    test('a watch whose drain throws on every run still reports success', () async {
      final w = GuardWatch(
        log: const _NoLog(),
        digest: () async {},
        guardRunning: () async => false,
        wanted: () async => false,
        drain: () async => throw StateError('SQLITE_BUSY'),
      );
      expect(await runBackgroundTask(BackgroundJobs.guardWatchTask, watch: w), isTrue);
    });

    test('a watch that cannot even ask whether the Guard runs still reports success', () async {
      final w = GuardWatch(log: const _NoLog(), digest: () async {}, guardRunning: () async => throw StateError('x'));
      expect(await runBackgroundTask(BackgroundJobs.guardWatchTask, watch: w), isTrue);
    });
  });
}

class _NoLog implements Log {
  const _NoLog();
  @override
  void log(String tag, LogLevel level, String message) {}
}
