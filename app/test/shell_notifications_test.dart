// The shell's open and resume hooks for notifications (Jobs M6, L3) and the
// note when protection cannot start without the Microphone (Jobs H2).
import 'package:callsathi/app.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/settings/permissions_list.dart';
import 'package:callsathi/guard/daily_digest_job.dart' show DailyDigestJob, appOpenNotificationsProvider;
import 'package:callsathi/platform/platform_api.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  testWidgets('Jobs M6: app open and every resume run the notification hook (digest after 20:00, summary count)', (
    tester,
  ) async {
    var local = DateTime(2026, 12, 15, 19, 59);
    final attempts = <DateTime?>[];
    await pumpApp(
      tester,
      overrides: [
        appOpenNotificationsProvider.overrideWithValue(
          () => DailyDigestJob.onAppOpen(now: local, digest: ({required log, now}) async => attempts.add(now)),
        ),
      ],
    );
    expect(attempts, isEmpty, reason: 'before 20:00');
    local = DateTime(2026, 12, 15, 20);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(attempts, [local], reason: 'resume at 20:00');
  });

  testWidgets('Jobs M6: a cold start after 20:00 tries the digest', (tester) async {
    final local = DateTime(2026, 12, 15, 21);
    final attempts = <DateTime?>[];
    await pumpApp(
      tester,
      overrides: [
        appOpenNotificationsProvider.overrideWithValue(
          () => DailyDigestJob.onAppOpen(now: local, digest: ({required log, now}) async => attempts.add(now)),
        ),
      ],
    );
    expect(attempts, [local]);
  });

  testWidgets('Jobs H2: no note when protection was never on', (tester) async {
    final api = FakePlatformApi()..canStart = false;
    await pumpApp(tester, platform: api, overrides: [appOpenNotificationsProvider.overrideWithValue(() async {})]);
    expect(find.byKey(const Key('micMissingSnack')), findsNothing);
  });

  testWidgets('Jobs H2: protection was on but the Microphone was taken away: the app says why, once', (tester) async {
    final api = FakePlatformApi()
      ..canStart = false
      ..wanted = true;
    await pumpApp(tester, platform: api, overrides: [appOpenNotificationsProvider.overrideWithValue(() async {})]);
    expect(find.byKey(const Key('micMissingSnack')), findsOneWidget);
    expect(
      find.text('Call protection is off. Allow the Microphone in Permissions to turn it back on.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Permissions'));
    await tester.pumpAndSettle();
    expect(find.text('Microphone'), findsOneWidget);
    // Call audio is off: nothing else that only serves it is shown or asked for.
    expect(find.byKey(const ValueKey('perm-accessibility')), findsNothing);
    expect(find.byKey(const ValueKey('perm-audioFiles')), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('micMissingSnack')), findsNothing, reason: 'not again on every resume');
  });

  testWidgets('with call audio on, the Permissions list from that note has every call-audio row', (tester) async {
    final api = FakePlatformApi()
      ..canStart = false
      ..wanted = true;
    final (prefs, _) = await pumpApp(
      tester,
      platform: api,
      overrides: [appOpenNotificationsProvider.overrideWithValue(() async {})],
    );
    await prefs.setBool(ProfileKeys.recordingOptIn, true);
    ProviderScope.containerOf(tester.element(find.byType(CallSathiApp))).invalidate(profileProvider);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Permissions'));
    await tester.pumpAndSettle();
    for (final p in PermissionsList.callAudioOnly) {
      expect(find.byKey(ValueKey('perm-${p.name}')), findsOneWidget, reason: p.name);
    }
  });
}
