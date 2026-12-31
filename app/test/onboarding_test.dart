import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/home/home_screen.dart';
import 'package:callsathi/features/onboarding/onboarding_screen.dart';
import 'package:callsathi/features/settings/permissions_list.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

Future<void> tapAction(WidgetTester tester, String label) async {
  final f = find.widgetWithText(FilledButton, label);
  await tester.ensureVisible(f);
  await tester.tap(f);
  await tester.pumpAndSettle();
}

Future<void> tapKey(WidgetTester tester, String key) async {
  final f = find.byKey(Key(key));
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('first launch with call audio runs the 7 steps in order and starts protection', (tester) async {
    final (prefs, api) = await pumpApp(tester, onboarded: false);
    expect(find.byType(OnboardingScreen), findsOneWidget);

    // 1. Hero and consent.
    expect(find.text("Knows who's real."), findsOneWidget);
    await tester.scrollUntilVisible(find.textContaining('Sarvam'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('Sarvam'), findsOneWidget);
    expect(find.textContaining("AI hosts that say they don't store it"), findsOneWidget);
    expect(find.textContaining('encrypted on this phone'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.textContaining('DPDP Act 2023'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('30 days unless you pin'), findsOneWidget);
    expect(find.textContaining('DPDP Act 2023'), findsOneWidget);
    expectNoFakeWord(tester);
    // The choice is two equal buttons, no switch and nothing picked for the User.
    expect(find.byType(SwitchListTile), findsNothing);
    final use = find.byKey(const Key('consentUseAudio'));
    final skip = find.byKey(const Key('consentNoAudio'));
    expect(tester.getSize(use), tester.getSize(skip));
    expect(find.descendant(of: use, matching: find.byType(FilledButton)), findsOneWidget);
    expect(find.descendant(of: skip, matching: find.byType(OutlinedButton)), findsOneWidget);
    expect(find.text("Don't use call audio"), findsOneWidget);
    expect(find.text('Call protection stays off. You can turn it on later in Settings.'), findsOneWidget);
    expect(find.textContaining('Memory keeps only who called'), findsNothing);
    expect(prefs.getBool(ProfileKeys.recordingOptIn), isNull);
    await tapKey(tester, 'consentUseAudio');
    expect(prefs.getBool(ProfileKeys.recordingOptIn), isTrue);

    // 2. You.
    expect(find.text('About you'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Your name'), 'Asad');
    await tester.enterText(find.widgetWithText(TextField, 'Your business'), 'Tiles shop');
    await tester.enterText(find.byKey(const Key('termField')), 'Kajaria');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('1 of 20'), findsOneWidget);
    await tapAction(tester, 'Continue');
    expect(prefs.getString(ProfileKeys.name), 'Asad');
    expect(prefs.getStringList(ProfileKeys.terms), ['Kajaria']);

    // 3. Permissions, grouped by how Android grants them; reading SMS is asked
    // here, sending is not, and there is no warning before anything is asked.
    expect(find.text('Permissions'), findsOneWidget);
    expect(find.text('Allow in one tap'), findsOneWidget);
    expect(find.text('Send SMS'), findsNothing);
    expect(find.byKey(const Key('otpShieldOff')), findsNothing);
    expect(find.textContaining('OTP shield'), findsNothing, reason: 'no warning before anything is asked');
    expect(find.byKey(const ValueKey('perm-sms')), findsOneWidget);
    expect(find.text('Get warned before you read out an OTP'), findsOneWidget, reason: 'rows say what they unlock');
    final mic = find.byKey(const ValueKey('perm-microphone'));
    await tester.ensureVisible(mic);
    await tester.pumpAndSettle();
    expect(find.descendant(of: mic, matching: find.text('Allow')), findsOneWidget);
    await tester.tap(mic);
    await tester.pumpAndSettle();
    expect(find.descendant(of: mic, matching: find.text('Allowed')), findsOneWidget);
    expect(api.statuses[PermissionItem.microphone], PermissionStatusView.granted);
    // One button asks for every one-tap row left, one system box after another.
    await tapKey(tester, 'permissionsAllowAll');
    for (final p in [PermissionItem.phone, PermissionItem.contacts, PermissionItem.sms, PermissionItem.battery]) {
      expect(api.statuses[p], PermissionStatusView.granted, reason: p.name);
    }
    expect(api.statuses[PermissionItem.smsSend], PermissionStatusView.denied);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(find.text('Turn on in Android Settings'), findsOneWidget);
    expect(find.text('Allow restricted settings'), findsOneWidget);
    await tapAction(tester, 'Continue');

    // 4. Private people, right after Contacts was allowed: starred are pre-ticked.
    expect(find.text('Private people'), findsOneWidget);
    final mummy = tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Mummy'));
    final mehta = tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Mehta ji'));
    expect(mummy.value, isTrue);
    expect(mehta.value, isFalse);
    await tapAction(tester, 'Continue');
    expect(prefs.getStringList(ProfileKeys.privateKeys), ['mum']);

    // 5. Dialer recording check, with no second call-audio switch.
    expect(find.text('Dialer recordings'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    await tester.tap(find.text('Find my newest recording'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Call recording Raju_241203.m4a'), findsOneWidget);
    await tapAction(tester, 'Continue');

    // 6. Emergency contact: optional, sending SMS asked only here.
    expect(find.text('Emergency contact'), findsOneWidget);
    expect(api.statuses[PermissionItem.smsSend], PermissionStatusView.denied);
    await tester.tap(find.text('Mehta ji'));
    await tester.pumpAndSettle();
    await tapAction(tester, 'Save and allow SMS');
    expect(api.statuses[PermissionItem.smsSend], PermissionStatusView.granted);
    expect(prefs.getString(ProfileKeys.emergencyE164), '+919800000002');

    // 7. The voice check ran by itself on the bundled model, named in words,
    // and the bigger model's download started in the background on Wi-Fi only.
    expect(find.text('Voice check'), findsOneWidget);
    expect(api.quickChecks, 1);
    expect(find.text('Run model check'), findsNothing);
    expect(find.text('Voice check works on this phone: 42 ms a check with VoiceGuard Lite.'), findsOneWidget);
    expect(find.text('VoiceGuard Lite'), findsOneWidget);
    expect(find.text('aasist-l-indic-v0.1'), findsNothing);
    expect(find.text('Runs on the CPU.'), findsOneWidget);
    expect(api.downloads, [false], reason: 'mobile data only when the User taps it');
    expect(api.running, isFalse);
    await tapAction(tester, 'Start call protection');

    expect(api.running, isTrue);
    expect(prefs.getBool(ProfileKeys.onboarded), isTrue);
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets('without call audio: no Microphone or call-audio rows, no recording or Emergency step, '
      'no protection start', (tester) async {
    // As on a phone without the Microphone allowed: Android refuses to start protection.
    final (prefs, api) = await pumpApp(tester, onboarded: false, platform: FakePlatformApi()..canStart = false);
    await tapKey(tester, 'consentNoAudio');
    expect(prefs.getBool(ProfileKeys.recordingOptIn), isFalse);
    await tapAction(tester, 'Continue');

    // Permissions: nothing that serves only call audio, and the intro says protection stays off.
    expect(find.text('Permissions'), findsOneWidget);
    expect(find.textContaining('Call protection stays off until you turn it on in Settings.'), findsOneWidget);
    for (final p in PermissionsList.callAudioOnly) {
      expect(find.byKey(ValueKey('perm-${p.name}')), findsNothing, reason: p.name);
    }
    await tapKey(tester, 'permissionsAllowAll');
    expect(api.statuses[PermissionItem.microphone], PermissionStatusView.denied);
    expect(api.statuses[PermissionItem.audioFiles], PermissionStatusView.denied);
    expect(api.statuses[PermissionItem.contacts], PermissionStatusView.granted);
    await tapAction(tester, 'Continue');

    // Private people, then straight to the voice check.
    expect(find.text('Private people'), findsOneWidget);
    await tapAction(tester, 'Continue');
    expect(find.text('Dialer recordings'), findsNothing);
    expect(find.text('Emergency contact'), findsNothing);
    expect(find.text('Voice check'), findsOneWidget);
    expect(find.bySemanticsLabel('Step 5 of 5'), findsOneWidget, reason: 'the cells count only these steps');
    expect(find.textContaining('Call protection stays off until you turn on call audio in Settings.'), findsOneWidget);
    expect(api.downloads, isEmpty, reason: 'no 356 MB model without call audio');

    // Back skips the steps this User never saw.
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Private people'), findsOneWidget);
    await tapAction(tester, 'Continue');

    await tapAction(tester, 'Go to my calls');
    expect(prefs.getBool(ProfileKeys.onboarded), isTrue);
    expect(api.running, isFalse);
    expect(api.statuses[PermissionItem.microphone], PermissionStatusView.denied, reason: 'never asked');
    expect(find.byKey(const Key('protectionOffNotice')), findsNothing);
    expect(find.byKey(const Key('micMissingSnack')), findsNothing, reason: 'no nudge towards the Microphone');
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.text('Call protection is off'), findsOneWidget);
  });

  testWidgets('the choice can be changed by going back to the first step', (tester) async {
    final (prefs, _) = await pumpApp(tester, onboarded: false);
    await tapKey(tester, 'consentNoAudio');
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await tapKey(tester, 'consentUseAudio');
    expect(prefs.getBool(ProfileKeys.recordingOptIn), isTrue);
    await tapAction(tester, 'Continue');
    expect(find.byKey(const ValueKey('perm-microphone')), findsOneWidget);
    await tapAction(tester, 'Continue');
    await tapAction(tester, 'Continue');
    expect(find.text('Dialer recordings'), findsOneWidget);
    await tapAction(tester, 'Continue');
    await tester.tap(find.text('Skip for now'));
    await tester.pumpAndSettle();
    expect(find.text('Voice check'), findsOneWidget);
  });
}
