import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/calls/calls_screen.dart';
import 'package:callsathi/features/onboarding/onboarding_screen.dart';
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

void main() {
  testWidgets('first launch runs the 7 onboarding steps in order and starts protection', (tester) async {
    final (prefs, api) = await pumpApp(tester, onboarded: false);
    expect(find.byType(OnboardingScreen), findsOneWidget);

    // 1. Hero and consent.
    expect(find.text("Knows who's real."), findsOneWidget);
    expect(find.textContaining('Sarvam'), findsOneWidget);
    expect(find.textContaining("Fireworks AI, which doesn't store it"), findsOneWidget);
    expect(find.textContaining('encrypted on this phone'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.textContaining('DPDP Act 2023'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('30 days unless you pin'), findsOneWidget);
    expect(find.textContaining('DPDP Act 2023'), findsOneWidget);
    await tester.scrollUntilVisible(find.byType(SwitchListTile), 200, scrollable: find.byType(Scrollable).first);
    expectNoFakeWord(tester);
    // Recording is opt-in: off until the User turns it on.
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    await tapAction(tester, 'I agree, continue');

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

    // 3. Private people: Contacts is asked here first, then starred are pre-ticked.
    expect(find.text('Private people'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(find.text('Allow Contacts to pick them'), findsOneWidget);
    await tester.tap(find.byKey(const Key('privateAllowContacts')));
    await tester.pumpAndSettle();
    expect(api.statuses[PermissionItem.contacts], PermissionStatusView.granted);
    final mummy = tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Mummy'));
    final mehta = tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Mehta ji'));
    expect(mummy.value, isTrue);
    expect(mehta.value, isFalse);
    await tapAction(tester, 'Continue');
    expect(prefs.getStringList(ProfileKeys.privateKeys), ['mum']);

    // 4. Permissions with live status: reading SMS is asked here, sending is not.
    expect(find.text('Permissions'), findsOneWidget);
    expect(find.text('Send SMS'), findsNothing);
    expect(find.byKey(const ValueKey('perm-sms')), findsOneWidget);
    // Without Read SMS the User is told the OTP shield is off.
    expect(find.byKey(const Key('otpShieldOff')), findsOneWidget);
    expect(find.text('Allow restricted settings'), findsOneWidget);
    // Honest progress from the live statuses.
    expect(find.textContaining(RegExp(r'^(\d+ of \d+|All \d+) allowed$')), findsOneWidget);
    final mic = find.byKey(const ValueKey('perm-microphone'));
    await tester.ensureVisible(mic);
    await tester.pumpAndSettle();
    expect(find.descendant(of: mic, matching: find.text('Allow')), findsOneWidget);
    await tester.tap(mic);
    await tester.pumpAndSettle();
    expect(find.descendant(of: mic, matching: find.text('Allowed')), findsOneWidget);
    expect(api.statuses[PermissionItem.microphone], PermissionStatusView.granted);
    final sms = find.byKey(const ValueKey('perm-sms'));
    await tester.ensureVisible(sms);
    await tester.pumpAndSettle();
    await tester.tap(sms);
    await tester.pumpAndSettle();
    expect(api.statuses[PermissionItem.sms], PermissionStatusView.granted);
    expect(api.statuses[PermissionItem.smsSend], PermissionStatusView.denied);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 3000));
    await tester.pumpAndSettle();
    expect(find.textContaining(RegExp(r'^(\d+ of \d+|All \d+) allowed$')), findsOneWidget);
    expect(find.byKey(const Key('otpShieldOff')), findsNothing);
    await tapAction(tester, 'Continue');

    // 5. Dialer recording check.
    expect(find.text('Dialer recordings'), findsOneWidget);
    // The same opt-in, turned on in step 1.
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);
    expect(find.text('On. Call audio goes to Sarvam to be turned into text.'), findsOneWidget);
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

    // 7. Model check, then protection starts.
    expect(find.text('Model check'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Start call protection')).onPressed, isNull);
    expect(find.text('Run the model check first.'), findsOneWidget);
    await tester.tap(find.text('Run model check'));
    await tester.pumpAndSettle();
    expect(find.text('42'), findsOneWidget);
    expect(find.text('CPU'), findsOneWidget);
    expect(find.text('Runs on the phone.'), findsOneWidget);
    expect(api.running, isFalse);
    expect(find.text('Run the model check first.'), findsNothing);
    await tapAction(tester, 'Start call protection');

    expect(api.running, isTrue);
    expect(prefs.getBool(ProfileKeys.onboarded), isTrue);
    expect(find.byType(CallsScreen), findsOneWidget);
  });

  testWidgets('Emergency contact can be skipped; recording can still be turned on at the dialer step', (tester) async {
    final (prefs, _) = await pumpApp(tester, onboarded: false);
    await tapAction(tester, 'I agree, continue');
    await tapAction(tester, 'Continue');
    await tapAction(tester, 'Continue');
    await tapAction(tester, 'Continue');
    // Skipped on the first screen: the dialer step says it is off and offers it.
    expect(find.text('Dialer recordings'), findsOneWidget);
    expect(find.text('Off. No voice checks, and Memory keeps only who called and when.'), findsOneWidget);
    expect(find.textContaining('once you turn this on'), findsOneWidget);
    expect(find.text('Find my newest recording'), findsNothing, reason: 'nothing to set up while it is off');
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(prefs.getBool(ProfileKeys.recordingOptIn), isTrue);
    expect(find.text('Find my newest recording'), findsOneWidget);
    await tapAction(tester, 'Continue');
    await tester.tap(find.text('Skip for now'));
    await tester.pumpAndSettle();
    expect(find.text('Model check'), findsOneWidget);
  });
}
