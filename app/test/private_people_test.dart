import 'package:callsathi/app.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

/// Opens Settings, then the Private people picker, on an onboarded app whose
/// prefs start as [prefs].
Future<void> _openPicker(WidgetTester tester, Map<String, Object> prefs) async {
  await usePhone(tester);
  SharedPreferences.setMockInitialValues({'onboarded': true, ...prefs});
  final p = await SharedPreferences.getInstance();
  final api = FakePlatformApi()..statuses[PermissionItem.contacts] = PermissionStatusView.granted;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sharedPrefsProvider.overrideWithValue(p), platformApiProvider.overrideWithValue(api)],
      child: const CallSathiApp(),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Settings'));
  await tester.pumpAndSettle();
  // Below the fold in Settings.
  await dragUntilFound(tester, find.text('Private people'), find.byType(Scrollable).first);
  await tester.ensureVisible(find.text('Private people'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Private people'));
  await tester.pumpAndSettle();
}

bool _ticked(WidgetTester tester, String name) =>
    tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, name)).value ?? false;

void main() {
  testWidgets('starred contacts are pre-ticked before any choice is saved', (tester) async {
    await _openPicker(tester, const {});
    expect(_ticked(tester, 'Mummy'), isTrue);
  });

  testWidgets('after saving nobody, Settings and the picker both say nobody', (tester) async {
    await _openPicker(tester, const {ProfileKeys.privateKeys: <String>[]});
    expect(find.textContaining('None chosen. Calls with people'), findsOneWidget);
    expect(_ticked(tester, 'Mummy'), isFalse, reason: 'the User removed the tick; it does not come back');
  });
}
