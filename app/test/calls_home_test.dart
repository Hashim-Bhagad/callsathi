import 'package:callsathi/app.dart';
import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/home/home_screen.dart';
import 'package:callsathi/features/home/to_do.dart';
import 'package:callsathi/features/settings/permissions_list.dart';
import 'package:callsathi/features/today/today_screen.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show CallbackItem, CallbackKind, CallbackRow;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

FakePlatformApi _allowed({bool accessibility = false}) => FakePlatformApi()
  ..statuses[PermissionItem.phone] = PermissionStatusView.granted
  ..statuses[PermissionItem.microphone] = PermissionStatusView.granted
  ..statuses[PermissionItem.callScreening] = PermissionStatusView.granted
  ..statuses[PermissionItem.overlay] = PermissionStatusView.granted
  ..statuses[PermissionItem.accessibility] =
      accessibility ? PermissionStatusView.granted : PermissionStatusView.denied;

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));

/// One call each from its own Unsaved person, ids from 1: the Trust level it
/// got and how many hours ago it started.
MemoryDatabase _memoryWithCalls(List<(String, int)> calls) {
  final m = MemoryDatabase.inMemory();
  final now = DateTime.now().millisecondsSinceEpoch;
  for (final (i, (level, hoursAgo)) in calls.indexed) {
    final id = i + 1, e164 = '+91982000000$id', at = now - hoursAgo * 3600000;
    m.db.execute("INSERT INTO person(id, display_name, name_source, updated_at) VALUES (?, NULL, 'inferred', 0)", [id]);
    m.db.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', [e164, id]);
    m.db.execute(
      'INSERT INTO call(id, person_id, source_key, e164, direction, started_at, ended_at, duration_s, ingest_state, '
      "trust_level) VALUES (?, ?, ?, ?, 'in', ?, ?, 60, 'indexed', ?)",
      [id, id, 'k$id', e164, at, at + 60000, level],
    );
  }
  return m;
}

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

    testWidgets('without Phone permission, strip never says Protecting and offers Fix', (tester) async {
      final api = _allowed(accessibility: true)..statuses[PermissionItem.phone] = PermissionStatusView.denied;
      final (prefs, _) = await pumpApp(tester, platform: api);
      await prefs.setBool(ProfileKeys.recordingOptIn, true);
      _container(tester).invalidate(profileProvider);
      await tester.pumpAndSettle();
      expect(find.text('Protecting your calls'), findsNothing);
      expect(find.text('Call protection is on'), findsOneWidget);
      expect(find.text('Allow Phone and call log so CallSathi can check your calls.'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Fix'), findsOneWidget);
      expectNoFakeWord(tester);
    });

    testWidgets('stopped without the Microphone, and off when the User turned it off', (tester) async {
      final api = FakePlatformApi()..canStart = false;
      final (prefs, _) = await pumpApp(tester, platform: api);
      await prefs.setBool(ProfileKeys.recordingOptIn, true);
      _container(tester).invalidate(profileProvider);
      await tester.pumpAndSettle();
      expect(find.text('Call protection stopped'), findsOneWidget);
      expect(find.text('The Microphone is not allowed.'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Fix'), findsOneWidget);

      // With call audio on, Fix lists everything call audio needs.
      await tester.tap(find.byKey(const Key('protectionFix')));
      await tester.pumpAndSettle();
      for (final p in PermissionsList.callAudioOnly) {
        expect(find.byKey(ValueKey('perm-${p.name}')), findsOneWidget, reason: p.name);
      }
      await tester.tapAt(const Offset(20, 20)); // Close the sheet.
      await tester.pumpAndSettle();

      final off = FakePlatformApi()..wanted = false;
      await pumpApp(tester, platform: off);
      expect(find.text('Call protection is off'), findsOneWidget);
      expect(find.text('Calls are not checked.'), findsOneWidget);
    });

    testWidgets('without call audio, protection that was never turned on is off, not stopped', (tester) async {
      // As onboarding leaves it: no call audio, so no Microphone and no start.
      await pumpApp(tester, platform: FakePlatformApi()..canStart = false);
      expect(find.text('Call protection is off'), findsOneWidget);
      expect(find.text('Calls are not checked.'), findsOneWidget);
      expect(find.textContaining('Microphone'), findsNothing);
      expect(find.widgetWithText(TextButton, 'Fix'), findsNothing);
      expect(find.widgetWithText(TextButton, 'Turn on'), findsOneWidget);
    });

    testWidgets('without call audio, Fix lists the Microphone protection needs but no other call-audio row', (
      tester,
    ) async {
      // Protection was on, then the Microphone was taken away.
      final api = FakePlatformApi()
        ..canStart = false
        ..wanted = true;
      await pumpApp(tester, platform: api);
      expect(find.text('Call protection stopped'), findsOneWidget);
      await tester.tap(find.byKey(const Key('protectionFix')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('perm-microphone')), findsOneWidget);
      expect(find.byKey(const ValueKey('perm-accessibility')), findsNothing);
      expect(find.byKey(const ValueKey('perm-audioFiles')), findsNothing);
      expect(find.byKey(const ValueKey('perm-callScreening')), findsOneWidget);
    });

    testWidgets('without call audio, Fix for a missing overlay leaves out every call-audio row', (tester) async {
      final api = _allowed()..statuses[PermissionItem.overlay] = PermissionStatusView.denied;
      await pumpApp(tester, platform: api);
      expect(find.text('Call protection is on'), findsOneWidget);
      await tester.tap(find.byKey(const Key('protectionFix')));
      await tester.pumpAndSettle();
      for (final p in PermissionsList.callAudioOnly) {
        expect(find.byKey(ValueKey('perm-${p.name}')), findsNothing, reason: p.name);
      }
      expect(find.byKey(const ValueKey('perm-overlay')), findsOneWidget);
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

    List<(ToDoKind, int?, int)> rows(WidgetTester tester) => [
      for (final i in _container(tester).read(toDoProvider)) (i.kind, i.callId, i.count),
    ];

    testWidgets('a Likely scam call from today is listed however many risky calls came after it', (tester) async {
      final db = _memoryWithCalls([('likely_scam', 6), for (var h = 5; h >= 1; h--) ('be_careful', h)]);
      addTearDown(db.close);
      await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
      expect(rows(tester), [(ToDoKind.likelyScam, 1, 0)]);
      expect(find.byKey(const Key('toDoScam-1')), findsOneWidget);
      expect(find.byKey(const Key('toDoRisky')), findsNothing);
    });

    testWidgets('a call marked "This was a mistake" leaves the list; other scam calls stay', (tester) async {
      final db = _memoryWithCalls([('likely_scam', 1), ('likely_scam', 2), ('likely_scam', 30)]);
      addTearDown(db.close);
      await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
      expect(rows(tester), [(ToDoKind.likelyScam, 1, 0), (ToDoKind.likelyScam, 2, 0)]);

      Future<void> mistake(int callId) async {
        _container(tester).read(memoryActionsProvider).run((r) => r.setTrustMistake(callId, true));
        await tester.pumpAndSettle();
      }

      await mistake(1);
      expect(rows(tester), [(ToDoKind.likelyScam, 2, 0)]);
      expect(find.byKey(const Key('toDoScam-1')), findsNothing);

      // Older than 24 hours: one of the risky calls of the week, until it is marked too.
      await mistake(2);
      expect(rows(tester), [(ToDoKind.risky, null, 1)]);
      await mistake(3);
      expect(rows(tester), isEmpty);
      expect(find.byKey(const Key('toDoEmpty')), findsOneWidget);
    });

    testWidgets('right after a Likely scam call with overlay missing, Home keeps the scam warning instead of a neutral brief', (
      tester,
    ) async {
      final db = _memoryWithCalls([('likely_scam', 0)]);
      addTearDown(db.close);
      // Overlay is denied by default on FakePlatformApi, so overlayMissingProvider is non-empty.
      await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
      expect(find.byKey(const Key('toDoScam-1')), findsOneWidget);
      expect(find.textContaining('Never share an OTP'), findsOneWidget);
      expect(find.byKey(const Key('toDoEmpty')), findsNothing);
      expect(find.text('CALLER BRIEF'), findsNothing);

      // Once marked a mistake, it is no longer a Likely scam and the recent brief can show.
      _container(tester).read(memoryActionsProvider).run((r) => r.setTrustMistake(1, true));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('toDoScam-1')), findsNothing);
      expect(find.text('CALLER BRIEF'), findsOneWidget);
    });

    testWidgets('recent normal call with overlay missing still shows Caller brief and hides only its callback row', (
      tester,
    ) async {
      final db = _memoryWithCalls([('looks_real', 0)]);
      addTearDown(db.close);
      // A Promise due now, and a message after the call that wants other terms for it.
      final now = DateTime.now().millisecondsSinceEpoch;
      db.db.execute(
        'INSERT INTO promise(id, call_id, person_id, owed_by, what, amount_paise, due_at, confidence, user_confirmed, extraction_key) '
        "VALUES (1, 1, 1, 'user', 'pay for the tiles', 600000, ?, 0.95, 1, 'p1')",
        [now],
      );
      db.db.execute(
        'INSERT INTO chat_source(id, kind, account_id, external_id, name, type, created_at) '
        "VALUES (1, 'whatsapp', 'me', 'c', 'Caller', 'dm', 0)",
      );
      db.db.execute(
        'INSERT INTO chat_person(id, kind, account_id, external_id, display_name, person_id, state, updated_at) '
        "VALUES (1, 'whatsapp', 'me', 'c', 'Caller', 1, 'linked', 0)",
      );
      db.db.execute(
        'INSERT INTO chat_fact(id, source_id, chat_person_id, message_id, sent_at, kind, owed_by, what, amount_paise, quote, '
        "confidence, extraction_key) VALUES (1, 1, 1, 'm1', ?, 'change', 'user', 'pay for the tiles', 500000, 'Make it 5000', "
        "0.95, 'f1')",
        [now + 1000],
      );
      db.db.execute("INSERT INTO fact_match(fact_id, promise_id, state) VALUES (1, 1, 'differs')");
      await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
      expect(rows(tester).map((r) => r.$1), [ToDoKind.newTerms, ToDoKind.person]);
      expect(find.text('CALLER BRIEF'), findsOneWidget);
      expect(find.byKey(const Key('today-1')), findsNothing, reason: 'callback row is not duplicated');
      expect(find.byKey(const Key('toDoTerms-1')), findsOneWidget, reason: 'New terms stays visible');
    });
  });
}
