// The download APK (--dart-define=CALLSATHI_DOWNLOAD_BUILD=true) has no SMS
// permissions and no accessibility service, so Google Play Protect lets it
// install from a link. These tests pin what it shows and never asks for, and
// that the full APK is unchanged. Both variants run here through
// buildVariantProvider, so the plain `flutter test` covers them.
import 'package:callsathi/app.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/onboarding/onboarding_screen.dart';
import 'package:callsathi/features/settings/permissions_list.dart';
import 'package:callsathi/guard/guard_brain_binding.dart' show emergencyContactFor;
import 'package:callsathi/platform/build_variant.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

const _download = BuildVariant.download;
const _full = BuildVariant.full;

FakePlatformApi _allowedButAccessibility() => FakePlatformApi()
  ..running = true
  ..statuses[PermissionItem.phone] = PermissionStatusView.granted
  ..statuses[PermissionItem.microphone] = PermissionStatusView.granted
  ..statuses[PermissionItem.callScreening] = PermissionStatusView.granted
  ..statuses[PermissionItem.overlay] = PermissionStatusView.granted
  ..statuses[PermissionItem.accessibility] = PermissionStatusView.denied;

Future<void> _pumpList(WidgetTester tester, BuildVariant variant) async {
  await usePhone(tester);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        platformApiProvider.overrideWithValue(FakePlatformApi()),
        buildVariantProvider.overrideWithValue(variant),
      ],
      child: themed(const PermissionsList()),
    ),
  );
  await tester.pumpAndSettle();
}

Future<SharedPreferences> _callAudioOn(WidgetTester tester, BuildVariant variant) async {
  final (prefs, _) = await pumpApp(
    tester,
    platform: _allowedButAccessibility(),
    overrides: [buildVariantProvider.overrideWithValue(variant)],
  );
  await prefs.setBool(ProfileKeys.recordingOptIn, true);
  ProviderScope.containerOf(tester.element(find.byType(CallSathiApp))).invalidate(profileProvider);
  await tester.pumpAndSettle();
  return prefs;
}

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Settings').first);
  await tester.pumpAndSettle();
}

void main() {
  test('a plain build is the full APK', () {
    expect(BuildVariant.current, _full);
    expect(_full.missingPermissions, isEmpty);
    expect(_download.missingPermissions, {
      PermissionItem.sms,
      PermissionItem.smsSend,
      PermissionItem.accessibility,
    });
  });

  group('permissions list', () {
    testWidgets('the download APK never shows or asks for SMS or Accessibility', (tester) async {
      await _pumpList(tester, _download);
      for (final p in BuildVariant.downloadMissing) {
        expect(find.byKey(ValueKey('perm-${p.name}')), findsNothing, reason: p.name);
      }
      // The restricted settings guide is only for SMS and Accessibility.
      expect(find.byKey(const Key('restrictedGuide')), findsNothing);
      expect(find.text('Without it, the OTP shield stays off.'), findsNothing);
      final total = PermissionItem.values.length - BuildVariant.downloadMissing.length;
      expect(find.text('0 of $total allowed'), findsOneWidget);
      // Every row that is left can still be asked for.
      expect(find.byKey(const ValueKey('perm-microphone')), findsOneWidget);
      expect(find.byKey(const ValueKey('perm-overlay')), findsOneWidget);
      expectNoFakeWord(tester);
    });

    testWidgets('the full APK still lists them', (tester) async {
      await _pumpList(tester, _full);
      for (final p in BuildVariant.downloadMissing) {
        expect(find.byKey(ValueKey('perm-${p.name}')), findsOneWidget, reason: p.name);
      }
      expect(find.byKey(const Key('restrictedGuide')), findsOneWidget);
      expect(find.text('0 of ${PermissionItem.values.length} allowed'), findsOneWidget);
    });
  });

  group('status strip', () {
    testWidgets('download: no "Allow Accessibility" Fix with call audio on', (tester) async {
      await _callAudioOn(tester, _download);
      expect(find.text('Allow Accessibility to see the Trust check during calls.'), findsNothing);
      expect(find.text('Protecting your calls'), findsOneWidget);
      expect(find.byKey(const Key('protectionFix')), findsNothing);
    });

    testWidgets('full: still asks for Accessibility', (tester) async {
      await _callAudioOn(tester, _full);
      expect(find.text('Allow Accessibility to see the Trust check during calls.'), findsOneWidget);
      expect(find.byKey(const Key('protectionFix')), findsOneWidget);
    });
  });

  group('onboarding', () {
    test('the download APK skips the Emergency contact step, which asks for SMS', () {
      for (final callAudio in [true, false]) {
        expect(
          OnboardingScreen.shows(OnboardingScreen.emergency, callAudio: callAudio, variant: _download),
          isFalse,
        );
      }
      // The rest are as in the full APK.
      expect(OnboardingScreen.shows(OnboardingScreen.recording, callAudio: true, variant: _download), isTrue);
      expect(OnboardingScreen.shows(OnboardingScreen.permissions, callAudio: false, variant: _download), isTrue);
    });

    test('the full APK keeps it with call audio', () {
      expect(OnboardingScreen.shows(OnboardingScreen.emergency, callAudio: true, variant: _full), isTrue);
      expect(OnboardingScreen.shows(OnboardingScreen.emergency, callAudio: false, variant: _full), isFalse);
      for (var i = 0; i < OnboardingScreen.stepCount; i++) {
        expect(
          OnboardingScreen.shows(i, callAudio: true, variant: _full),
          isTrue,
          reason: 'step $i shows with call audio',
        );
      }
    });

    for (final variant in BuildVariant.values) {
      testWidgets('${variant.name} onboarding after the dialer recording step', (tester) async {
        await usePhone(tester);
        SharedPreferences.setMockInitialValues({
          ProfileKeys.recordingOptIn: true,
          ProfileKeys.onboardingStep: OnboardingScreen.recording,
        });
        final prefs = await SharedPreferences.getInstance();
        final api = FakePlatformApi();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPrefsProvider.overrideWithValue(prefs),
              platformApiProvider.overrideWithValue(api),
              buildVariantProvider.overrideWithValue(variant),
            ],
            child: const CallSathiApp(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Dialer recordings'), findsOneWidget);
        final next = find.widgetWithText(FilledButton, 'Continue');
        await tester.ensureVisible(next);
        await tester.tap(next);
        await tester.pumpAndSettle();
        if (variant.isDownload) {
          // Straight to the voice check: no step asks to send SMS.
          expect(find.text('Emergency contact'), findsNothing);
          expect(find.text('Voice check'), findsOneWidget);
        } else {
          expect(find.text('Emergency contact'), findsOneWidget);
          expect(find.widgetWithText(FilledButton, 'Save and allow SMS'), findsOneWidget);
        }
        expect(api.statuses[PermissionItem.smsSend], isNot(PermissionStatusView.granted));
        expectNoFakeWord(tester);
      });
    }
  });

  group('Emergency contact', () {
    test('the Guard never sends the SMS from the download APK', () async {
      SharedPreferences.setMockInitialValues({ProfileKeys.emergencyE164: '+919800000002'});
      final prefs = await SharedPreferences.getInstance();
      expect(emergencyContactFor(prefs, variant: _full), '+919800000002');
      expect(emergencyContactFor(prefs, variant: _download), isNull);
    });
  });

  group('Settings', () {
    testWidgets('download: each missing feature says why, in plain words', (tester) async {
      await pumpApp(tester, overrides: [buildVariantProvider.overrideWithValue(_download)]);
      await _openSettings(tester);
      final list = find.byType(Scrollable).first;
      for (final (key, text) in [
        ('otpShieldDownloadNote', DownloadVersionCopy.otpShield),
        ('emergencyContactTile', DownloadVersionCopy.emergencySms),
        ('accessibilityDownloadNote', DownloadVersionCopy.accessibility),
      ]) {
        final tile = find.byKey(Key(key));
        await dragUntilFound(tester, tile, list);
        expect(find.descendant(of: tile, matching: find.text(text)), findsOneWidget, reason: key);
        expect(text.contains('Not in the download version') || text.contains('is not in the download version'), isTrue);
      }
      // The Emergency contact row opens nothing: there is no SMS to send.
      final emergency = tester.widget<ListTile>(find.byKey(const Key('emergencyContactTile')));
      expect(emergency.onTap, isNull);
      expectNoFakeWord(tester);
    });

    testWidgets('full: no download lines, and the Emergency contact opens its picker', (tester) async {
      await pumpApp(tester, overrides: [buildVariantProvider.overrideWithValue(_full)]);
      await _openSettings(tester);
      final list = find.byType(Scrollable).first;
      final emergency = find.byKey(const Key('emergencyContactTile'));
      await dragUntilFound(tester, emergency, list);
      expect(tester.widget<ListTile>(emergency).onTap, isNotNull);
      expect(find.text('Optional. None chosen.'), findsOneWidget);
      await dragUntilFound(tester, find.byKey(const Key('callAudioTile')), list);
      expect(find.byKey(const Key('otpShieldDownloadNote')), findsNothing);
      expect(find.byKey(const Key('accessibilityDownloadNote')), findsNothing);
      expect(find.textContaining('download version'), findsNothing);
    });
  });
}
