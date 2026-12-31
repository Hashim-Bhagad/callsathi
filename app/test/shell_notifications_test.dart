// The shell's open and resume hooks for notifications (Jobs M6, L3) and the
// note when protection cannot start without the Microphone (Jobs H2).
import 'package:callsathi/app.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/onboarding/voice_model_download.dart';
import 'package:callsathi/features/settings/permissions_list.dart';
import 'package:callsathi/guard/daily_digest_job.dart' show DailyDigestJob, appOpenNotificationsProvider;
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/router/router.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

class _CountingModelApi extends FakePlatformApi {
  _CountingModelApi({required this.result});
  ModelFetchResult result;
  int checks = 0;

  @override
  Future<ModelFetchResult> downloadVoiceModel({
    void Function(ModelDownloadProgress progress)? onProgress,
    bool allowMobileData = false,
  }) async {
    downloads.add(allowMobileData);
    return result;
  }

  @override
  Future<ModelCheckResult> runModelCheck({
    void Function(ModelDownloadProgress progress)? onDownloadProgress,
    bool allowMobileData = false,
  }) async {
    checks++;
    return const ModelCheckResult(modelId: 'voiceguard-pair-v0.4-int8', executionProvider: 'CPU', msPerWindow: 380);
  }
}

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

  testWidgets('app open with call audio on retries the bigger voice model on Wi-Fi after a restart', (tester) async {
    await usePhone(tester);
    SharedPreferences.setMockInitialValues({'onboarded': true, ProfileKeys.recordingOptIn: true});
    final prefs = await SharedPreferences.getInstance();
    final api = _CountingModelApi(result: const ModelFetchResult(megabytes: 635, needsWifi: true, downloaded: false));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          platformApiProvider.overrideWithValue(api),
          appOpenNotificationsProvider.overrideWithValue(() async {}),
        ],
        child: const CallSathiApp(),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));
    expect(api.downloads, [false], reason: 'Wi-Fi only on cold start');
    expect(api.checks, 0);
    expect(container.read(voiceModelDownloadProvider).phase, VoiceModelDownloadPhase.needsWifi);

    // Wi-Fi is back when the User returns: the download finishes and runs one check.
    api.result = const ModelFetchResult(megabytes: 635, downloaded: true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(api.downloads, [false, false]);
    expect(api.checks, 1);
    expect(container.read(voiceModelDownloadProvider).phase, VoiceModelDownloadPhase.ready);
  });

  testWidgets('app open skips the follow-up model check when the bigger model is already on the phone', (tester) async {
    await usePhone(tester);
    SharedPreferences.setMockInitialValues({'onboarded': true, ProfileKeys.recordingOptIn: true});
    final prefs = await SharedPreferences.getInstance();
    final api = _CountingModelApi(result: const ModelFetchResult(megabytes: 635, downloaded: false));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          platformApiProvider.overrideWithValue(api),
          appOpenNotificationsProvider.overrideWithValue(() async {}),
        ],
        child: const CallSathiApp(),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));
    expect(api.downloads, [false]);
    expect(api.checks, 0, reason: 'nothing was fetched, so skip the check');
    expect(container.read(voiceModelDownloadProvider).phase, VoiceModelDownloadPhase.idle);
  });

  testWidgets('app open with call audio off never starts the bigger voice model download', (tester) async {
    final api = _CountingModelApi(result: const ModelFetchResult(megabytes: 635, downloaded: true));
    await pumpApp(tester, platform: api, overrides: [appOpenNotificationsProvider.overrideWithValue(() async {})]);
    expect(api.downloads, isEmpty);
    expect(api.checks, 0);
  });

  testWidgets('turning call audio off clears a waiting download and stops Wi-Fi resume', (tester) async {
    await usePhone(tester);
    SharedPreferences.setMockInitialValues({'onboarded': true, ProfileKeys.recordingOptIn: true});
    final prefs = await SharedPreferences.getInstance();
    final api = _CountingModelApi(result: const ModelFetchResult(megabytes: 635, needsWifi: true, downloaded: false));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          platformApiProvider.overrideWithValue(api),
          appOpenNotificationsProvider.overrideWithValue(() async {}),
        ],
        child: const CallSathiApp(),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));
    expect(container.read(voiceModelDownloadProvider).phase, VoiceModelDownloadPhase.needsWifi);
    expect(api.downloads, [false]);

    // Turn call audio off: waiting card resets to idle, and resuming on Wi-Fi does not download.
    await container.read(profileProvider.notifier).setRecordingOptIn(false);
    await tester.pumpAndSettle();
    expect(container.read(voiceModelDownloadProvider).phase, VoiceModelDownloadPhase.idle);

    api.result = const ModelFetchResult(megabytes: 635, downloaded: true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(api.downloads, [false], reason: 'must not download after call audio is turned off');
  });

  testWidgets('Check again on On-phone AI clears a stale waiting or failed download card', (tester) async {
    await usePhone(tester);
    SharedPreferences.setMockInitialValues({'onboarded': true, ProfileKeys.recordingOptIn: true});
    final prefs = await SharedPreferences.getInstance();
    final api = _CountingModelApi(result: const ModelFetchResult(megabytes: 635, error: 'offline', downloaded: false));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          platformApiProvider.overrideWithValue(api),
          appOpenNotificationsProvider.overrideWithValue(() async {}),
        ],
        child: const CallSathiApp(),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));
    expect(container.read(voiceModelDownloadProvider).phase, VoiceModelDownloadPhase.failed);

    container.read(routerProvider).push(Routes.onPhoneAi);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('voiceModelDownload')), findsOneWidget);

    await tester.tap(find.byKey(const Key('modelCheckAgain')));
    await tester.pumpAndSettle();
    expect(container.read(voiceModelDownloadProvider).phase, VoiceModelDownloadPhase.idle);
    expect(find.byKey(const Key('voiceModelDownload')), findsNothing);
  });
}
