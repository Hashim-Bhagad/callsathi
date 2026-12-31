import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/settings/permissions_list.dart';
import 'package:callsathi/platform/adapters/npu_voiceguard_engine.dart' show NpuPlan;
import 'package:callsathi/platform/model_check.dart';
import 'package:callsathi/platform/model_download.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Settings').first);
  await tester.pumpAndSettle();
}

void main() {
  group('fetchVoiceModel', () {
    Future<ModelFetchResult> fetch({required bool npu, Object? throws, bool downloaded = true}) => fetchVoiceModel(
      plan: () async => NpuPlan(wanted: npu, reason: 'test'),
      fetch: ({required npu, required allowMobileData, onProgress}) async {
        if (throws != null) throw throws;
        return downloaded;
      },
      allowMobileData: false,
    );

    test('names the size of the model this phone gets and whether a file was downloaded', () async {
      expect((await fetch(npu: false)).megabytes, ModelDownload.megabytesFor(npu: false));
      expect((await fetch(npu: true)).megabytes, ModelDownload.megabytesFor(npu: true));
      expect(ModelDownload.megabytesFor(npu: false), ModelDownload.pairV04Megabytes);
      expect(ModelDownload.megabytesFor(npu: true), ModelDownload.pairV04NpuMegabytes);
      final done = await fetch(npu: false);
      expect((done.ok, done.downloaded), (true, true));
      final already = await fetch(npu: false, downloaded: false);
      expect((already.ok, already.downloaded), (true, false));
    });

    test('off Wi-Fi it waits; a failed download keeps its own message', () async {
      final wifi = await fetch(npu: false, throws: const ModelDownloadNeedsWifi());
      expect((wifi.needsWifi, wifi.error, wifi.ok), (true, null, false));
      final failed = await fetch(npu: false, throws: const ModelDownloadException('Download stalled'));
      expect((failed.needsWifi, failed.error), (false, 'Download stalled'));
      final odd = await fetch(npu: false, throws: StateError('x'));
      expect(odd.error, 'The download stopped (StateError)');
    });
  });

  testWidgets('Settings never says protection is on without saying call audio is off, and fixes it in place', (
    tester,
  ) async {
    final api = FakePlatformApi()..running = true;
    final (prefs, _) = await pumpApp(tester, platform: api);
    expect(prefs.getBool(ProfileKeys.recordingOptIn), isNull);
    await _openSettings(tester);
    final tile = find.byKey(const Key('protectionSwitch'));
    expect(
      find.descendant(
        of: tile,
        matching: find.text('On, without call audio: it shows who is calling, but voices are not checked.'),
      ),
      findsOneWidget,
    );
    final fix = find.byKey(const Key('turnOnCallAudio'));
    expect(fix, findsOneWidget);
    await tester.tap(fix);
    await tester.pumpAndSettle();
    expect(prefs.getBool(ProfileKeys.recordingOptIn), isTrue);
    expect(api.statuses[PermissionItem.microphone], PermissionStatusView.granted, reason: 'asked on this tap');
    expect(api.running, isTrue);
    expect(find.byKey(const Key('turnOnCallAudio')), findsNothing);
    expect(find.descendant(of: tile, matching: find.text('On. Trust checks run on calls.')), findsOneWidget);
    expect(api.downloads, [false], reason: 'the bigger model starts on Wi-Fi only');
  });

  testWidgets('a switch that cannot start names a fix Settings has: the Microphone row only with call audio on', (
    tester,
  ) async {
    final (prefs, _) = await pumpApp(tester, platform: FakePlatformApi()..canStart = false);
    await _openSettings(tester);
    Future<String> switchOn() async {
      await tester.tap(find.byKey(const Key('protectionSwitch')));
      await tester.pumpAndSettle();
      final said = tester.widget<Text>(
        find.descendant(of: find.byKey(const Key('protectionSnack')), matching: find.byType(Text)),
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      return said.data!;
    }

    // Without call audio the Permissions page has no Microphone row; the button under the switch asks for it.
    expect(await switchOn(), "Call protection didn't start. It needs the Microphone. Tap Turn on call audio to allow it.");
    expect(find.byKey(const Key('turnOnCallAudio')), findsOneWidget);

    await prefs.setBool(ProfileKeys.recordingOptIn, true);
    ProviderScope.containerOf(tester.element(find.byKey(const Key('protectionSwitch')))).invalidate(profileProvider);
    await tester.pumpAndSettle();
    expect(await switchOn(), "Call protection didn't start. Allow the Microphone in Permissions, then try again.");
  });

  testWidgets('the Settings permissions list leaves out call-audio rows while call audio is off', (tester) async {
    final api = FakePlatformApi();
    await usePhone(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [platformApiProvider.overrideWithValue(api)],
        child: themed(const PermissionsList(callAudio: false)),
      ),
    );
    await tester.pumpAndSettle();
    for (final p in PermissionsList.callAudioOnly) {
      expect(find.byKey(ValueKey('perm-${p.name}')), findsNothing, reason: p.name);
    }
    final total = PermissionItem.values.length - PermissionsList.callAudioOnly.length;
    expect(find.text('0 of $total allowed'), findsOneWidget);
    // Settings says what is off for each missing row, in plain grey words.
    expect(find.text('Without it, the OTP shield stays off.'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('a refused permission says what it costs and how to turn it on', (tester) async {
    final api = FakePlatformApi()..statuses[PermissionItem.contacts] = PermissionStatusView.permanentlyDenied;
    await usePhone(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [platformApiProvider.overrideWithValue(api)],
        child: themed(const PermissionsList(onboarding: true)),
      ),
    );
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('perm-contacts'));
    expect(find.descendant(of: row, matching: find.text('Open settings')), findsOneWidget);
    expect(find.descendant(of: row, matching: find.text('Without it, calls show numbers, not names.')), findsOneWidget);
    expect(find.descendant(of: row, matching: find.textContaining("Android won't ask again")), findsOneWidget);
    // Rows not asked yet stay quiet on the onboarding step.
    expect(find.byKey(const ValueKey('perm-phone-without')), findsNothing);
  });

  testWidgets('a restricted Accessibility opens the guide right under its group', (tester) async {
    final api = FakePlatformApi()..statuses[PermissionItem.accessibility] = PermissionStatusView.restricted;
    await usePhone(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [platformApiProvider.overrideWithValue(api)],
        child: themed(const PermissionsList(onboarding: true)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('NEEDED ON THIS PHONE'), findsOneWidget);
    expect(find.text('Tap Allow restricted settings and confirm.'), findsOneWidget, reason: 'open, not folded');
    final group = tester.getBottomLeft(find.byKey(const ValueKey('perm-autoStart'))).dy;
    expect(tester.getTopLeft(find.byKey(const Key('restrictedGuide'))).dy, greaterThan(group));
  });
}
