// The Private people and Emergency contact pickers in Settings: a contacts
// read that fails, and Saved contacts that share a number.

import 'dart:ui' show CheckedState;

import 'package:callsathi/app.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi_core/callsathi_core.dart' show SavedContactInfo;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

/// Contacts is allowed, but the phone does not hand the contacts over while
/// [fail] is set. [reads] counts every try.
class _FlakyContactsApi extends FakePlatformApi {
  var fail = true;
  var reads = 0;

  @override
  Future<List<SavedContactInfo>> savedContacts() async {
    reads++;
    if (fail) throw PlatformException(code: 'contacts');
    return super.savedContacts();
  }
}

/// Mummy and Papa are both saved with the home phone's number.
class _SharedNumberApi extends FakePlatformApi {
  @override
  Future<List<SavedContactInfo>> savedContacts() async => const [
    SavedContactInfo(lookupKey: 'mum', displayName: 'Mummy', numbersE164: ['+919800000001']),
    SavedContactInfo(lookupKey: 'papa', displayName: 'Papa', numbersE164: ['+919800000001']),
    SavedContactInfo(lookupKey: 'mehta', displayName: 'Mehta ji', numbersE164: ['+919800000002']),
  ];
}

/// An onboarded app with Contacts allowed, with Settings open.
Future<SharedPreferences> _openSettings(
  WidgetTester tester,
  FakePlatformApi api, {
  Map<String, Object> prefs = const {},
}) async {
  await usePhone(tester);
  SharedPreferences.setMockInitialValues({'onboarded': true, ...prefs});
  final p = await SharedPreferences.getInstance();
  api.statuses[PermissionItem.contacts] = PermissionStatusView.granted;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sharedPrefsProvider.overrideWithValue(p), platformApiProvider.overrideWithValue(api)],
      child: const CallSathiApp(),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Settings'));
  await tester.pumpAndSettle();
  return p;
}

/// Opens the 'Private people' or 'Emergency contact' picker from Settings.
Future<void> _openPicker(WidgetTester tester, String title) async {
  // Below the fold in Settings.
  await dragUntilFound(tester, find.text(title), find.byType(Scrollable).first);
  await tester.ensureVisible(find.text(title));
  await tester.pumpAndSettle();
  await tester.tap(find.text(title));
  await tester.pumpAndSettle();
}

Future<void> _leaveAndComeBack(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpAndSettle();
}

/// Whether the Emergency contact row with [name] is the one picked.
bool _picked(WidgetTester tester, String name) =>
    tester.getSemantics(find.text(name)).getSemanticsData().flagsCollection.isChecked == CheckedState.isTrue;

void main() {
  for (final (picker, contact) in [('Private people', 'Mummy'), ('Emergency contact', 'Mehta ji')]) {
    testWidgets('$picker: a contacts read that failed is tried again each time the User comes back', (tester) async {
      final api = _FlakyContactsApi();
      await _openSettings(tester, api);
      await _openPicker(tester, picker);
      expect(find.text("Can't read your contacts"), findsOneWidget);

      await _leaveAndComeBack(tester);
      expect(find.text("Can't read your contacts"), findsOneWidget, reason: 'still failing');

      api.fail = false;
      await _leaveAndComeBack(tester);
      expect(find.text("Can't read your contacts"), findsNothing);
      expect(find.text(contact), findsOneWidget);

      // Once listed, coming back reads nothing again.
      final reads = api.reads;
      await _leaveAndComeBack(tester);
      expect(api.reads, reads);
      expect(find.text(contact), findsOneWidget);
    });
  }

  group('Emergency contact', () {
    testWidgets('of two Saved contacts with the same number, the one tapped is picked and saved', (tester) async {
      final prefs = await _openSettings(tester, _SharedNumberApi());
      await _openPicker(tester, 'Emergency contact');
      await tester.tap(find.text('Papa'));
      await tester.pumpAndSettle();
      expect(_picked(tester, 'Papa'), isTrue);
      expect(_picked(tester, 'Mummy'), isFalse);
      expect(_picked(tester, 'Mehta ji'), isFalse);

      await tester.tap(find.widgetWithText(TextButton, 'Save'));
      await tester.pumpAndSettle();
      expect(prefs.getString(ProfileKeys.emergencyName), 'Papa');
      expect(prefs.getString(ProfileKeys.emergencyE164), '+919800000001');
      expect(find.text('Papa gets an SMS only on Likely scam'), findsOneWidget);

      // Opened again, the saved one is the one picked, not the other with that number.
      await _openPicker(tester, 'Emergency contact');
      expect(_picked(tester, 'Papa'), isTrue);
      expect(_picked(tester, 'Mummy'), isFalse);
    });

    testWidgets('a Saved contact renamed since it was chosen is still the one picked', (tester) async {
      await _openSettings(
        tester,
        FakePlatformApi(),
        prefs: {ProfileKeys.emergencyName: 'Mehta', ProfileKeys.emergencyE164: '+919800000002'},
      );
      await _openPicker(tester, 'Emergency contact');
      expect(_picked(tester, 'Mehta ji'), isTrue);
      expect(_picked(tester, 'Mummy'), isFalse);
    });
  });
}
