import 'package:callsathi/app.dart';
import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/home/home_screen.dart';
import 'package:callsathi/features/home/to_do.dart';
import 'package:callsathi/features/today/today_screen.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show CallbackItem, CallbackKind, CallbackRow;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

FakePlatformApi _allowed({bool accessibility = false}) => FakePlatformApi()
  ..statuses[PermissionItem.microphone] = PermissionStatusView.granted
  ..statuses[PermissionItem.callScreening] = PermissionStatusView.granted
  ..statuses[PermissionItem.overlay] = PermissionStatusView.granted
  ..statuses[PermissionItem.accessibility] =
      accessibility ? PermissionStatusView.granted : PermissionStatusView.denied;

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));

void main() {
  group('the status strip', () {
    testWidgets('with no call audio it never says voices are checked', (tester) async {
      // Everything allowed, protection running, but the User chose "no call audio" (the default).
      await pumpApp(tester, platform: _allowed(accessibility: true));
      expect(find.text("Showing who's calling"), findsOneWidget);
      expect(find.textContaining('Voice check off'), findsOneWidget);
      expect(find.text('Protecting your calls'), findsNothing);
      expect(find.textContaining('Voice and Trust checks'), findsNothing);
      expect(find.widgetWithText(TextButton, 'Turn on'), findsOneWidget);
      expectNoFakeWord(tester);
    });

    testWidgets('a missing permission is named, and voice check still says off', (tester) async {
      final api = _allowed()..statuses[PermissionItem.overlay] = PermissionStatusView.denied;
      await pumpApp(tester, platform: api);
      expect(find.text('Call protection is on'), findsOneWidget);
      expect(
        find.text('Allow "Display over other apps" to see the Trust check during calls. Voice check off.'),
        findsOneWidget,
      );
      expect(find.text('Protecting your calls'), findsNothing);

      // Fix opens the permissions; allowing it there updates the strip.
      await tester.tap(find.byKey(const Key('protectionFix')));
      await tester.pumpAndSettle();
      expect(find.text('Permissions'), findsWidgets);
      api.statuses[PermissionItem.overlay] = PermissionStatusView.granted;
      await tester.tapAt(const Offset(20, 20)); // Close the sheet.
      await tester.pumpAndSettle();
      expect(find.text("Showing who's calling"), findsOneWidget);
    });

    testWidgets('with call audio on and everything allowed, it says calls are protected', (tester) async {
      final (prefs, _) = await pumpApp(tester, platform: _allowed(accessibility: true));
      await prefs.setBool(ProfileKeys.recordingOptIn, true);
      _container(tester).invalidate(profileProvider);
      await tester.pumpAndSettle();
      expect(find.text('Protecting your calls'), findsOneWidget);
      expect(find.text('Voice and Trust checks run on every call.'), findsOneWidget);
      expect(find.byKey(const Key('protectionFix')), findsNothing);
    });

    testWidgets('call audio on without Accessibility: protection names it, not "Protecting"', (tester) async {
      final (prefs, _) = await pumpApp(tester, platform: _allowed());
      await prefs.setBool(ProfileKeys.recordingOptIn, true);
      _container(tester).invalidate(profileProvider);
      await tester.pumpAndSettle();
      expect(find.text('Call protection is on'), findsOneWidget);
      expect(find.text('Allow Accessibility to see the Trust check during calls.'), findsOneWidget);
    });

    testWidgets('stopped without the Microphone, and off when the User turned it off', (tester) async {
      final api = FakePlatformApi()..canStart = false;
      await pumpApp(tester, platform: api);
      expect(find.text('Call protection stopped'), findsOneWidget);
      expect(find.text('The Microphone is not allowed.'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Fix'), findsOneWidget);

      final off = FakePlatformApi()..wanted = false;
      await pumpApp(tester, platform: off);
      expect(find.text('Call protection is off'), findsOneWidget);
      expect(find.text('Calls are not checked.'), findsOneWidget);
    });
  });

  group('To do', () {
    testWidgets('a Person due a Promise and to call back is on the list once', (tester) async {
      await pumpApp(tester);
      final c = _container(tester);
      final db = c.read(sampleDatabaseProvider).db;
      final sunita = c.read(memoryRepoProvider).calls().firstWhere((x) => x.person.name == 'Sunita').person.id;
      // Her delivery is due now: she is both a call back and a Promise due.
      db.execute("UPDATE promise SET due_at = ? WHERE person_id = ? AND owed_by = 'user'", [
        DateTime.now().millisecondsSinceEpoch,
        sunita,
      ]);
      c.read(memoryRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();

      final card = find.byKey(const Key('toDoCard'));
      expect(card, findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('Probably: Sunita, customer')), findsOneWidget);
      expect(find.byKey(Key('today-$sunita')), findsOneWidget);
      // The old separate cards are gone.
      expect(find.text('CALL BACK FIRST'), findsNothing);
      expect(find.text('NEEDS YOU'), findsNothing);
      expect(find.text('CALLER BRIEF'), findsNothing);
      expectNoFakeWord(tester);
    });

    testWidgets('the count on the Home tab is the length of the list, and See all opens all of it', (tester) async {
      await pumpApp(tester);
      final c = _container(tester);
      final db = c.read(sampleDatabaseProvider).db;
      final now = DateTime.now().millisecondsSinceEpoch;
      for (var i = 0; i < 5; i++) {
        db.execute("INSERT INTO person(display_name, name_source, updated_at) VALUES (NULL, 'inferred', 0)");
        final person = db.lastInsertRowId;
        db.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', ['+91981110010$i', person]);
        db.execute(
          'INSERT INTO call(person_id, source_key, e164, direction, started_at, is_sample) '
          "VALUES (?, ?, ?, 'missed', ?, 1)",
          [person, 'm$i', '+91981110010$i', now - 60000 * (i + 1)],
        );
      }
      c.read(memoryRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
      final all = c.read(toDoProvider).length;
      expect(all, greaterThan(HomeScreen.shown));
      await openTab(tester, 'People');
      expect(homeCount(all), findsOneWidget);
      await openTab(tester, 'Home');
      expect(tester.widget<ToDoCard>(find.byKey(const Key('toDoCard'))).items, hasLength(HomeScreen.shown));
      await tester.tap(find.text('See all $all'));
      await tester.pumpAndSettle();
      expect(find.byType(ToDoScreen), findsOneWidget);
      expect(tester.widget<ToDoCard>(find.descendant(of: find.byType(ToDoScreen), matching: find.byType(ToDoCard))).items, hasLength(all));
    });

    testWidgets('toDoItems: most urgent first, one row per Person', (tester) async {
      await pumpApp(tester);
      final repo = _container(tester).read(memoryRepoProvider);
      final scam = repo.calls(filter: CallFilter.risky).firstWhere((x) => x.trustLevel == TrustLevel.likelyScam);
      final other = repo.calls().firstWhere((x) => x.person.id != scam.person.id).person.id;
      CallbackRow due(int personId) => CallbackRow(
        personId: personId,
        label: 'x',
        displayName: null,
        items: const [CallbackItem(kind: CallbackKind.missed, callId: 1, reason: 'Called once', order: 0, group: 3)],
        e164: '+919800000009',
        canDial: true,
        trustLevel: TrustLevel.looksReal,
        inquiryCallIds: const [],
      );
      final items = toDoItems(
        pickCount: 1,
        firstPick: 7,
        failedCount: 2,
        firstFailed: 8,
        riskyWeek: 2,
        scamsToday: [scam, scam],
        today: [due(scam.person.id), due(other)],
      );
      expect([for (final i in items) (i.kind, i.personId, i.callId)], [
        (ToDoKind.pickRecording, null, 7),
        (ToDoKind.likelyScam, scam.person.id, scam.id),
        (ToDoKind.person, other, null),
        (ToDoKind.failed, null, 8),
      ], reason: 'the Likely scam row already stands for the risky calls');

      final quiet = toDoItems(pickCount: 0, failedCount: 0, riskyWeek: 2);
      expect([for (final i in quiet) (i.kind, i.count)], [(ToDoKind.risky, 2)]);
      expect(toDoItems(pickCount: 0, failedCount: 0, riskyWeek: 0), isEmpty);
    });
  });
}
