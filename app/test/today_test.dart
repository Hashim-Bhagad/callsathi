// Today (the Callback queue): the To do list on Home with why and a call
// button, the outcome sheet, and "Call back today" on Call detail.
import 'dart:convert';

import 'package:callsathi/data/clock.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/calls/call_detail_screen.dart';
import 'package:callsathi/features/today/today_screen.dart';
import 'package:callsathi/platform/platform_api.dart' show FakePlatformApi;
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/calendar.dart' show CalendarAccess;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show endOfIstDayMs;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

// Sat 19 Dec 2026, 11:00 IST.
final _now = DateTime.utc(2026, 12, 19, 5, 30);
final _nowMs = _now.millisecondsSinceEpoch;

/// An Unsaved person who asked for a kitchen quote two hours ago (call 1),
/// and a saved Person with an earlier call and no reason to call back (call 2).
MemoryDatabase _memory() {
  final db = MemoryDatabase.inMemory();
  db.db.execute("INSERT INTO person(id, display_name, name_source, updated_at) VALUES (1, NULL, 'inferred', 0)");
  db.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000002', 1)");
  db.db.execute(
    "INSERT INTO person(id, display_name, name_source, contact_lookup_key, updated_at) VALUES (2, 'Ramesh Tiles', 'saved', 'lk:r', 0)",
  );
  db.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919820011111', 2)");
  for (final (id, person, e164, ago) in [(1, 1, '+919800000002', 7200000), (2, 2, '+919820011111', 86400000)]) {
    db.db.execute(
      'INSERT INTO call(id, person_id, source_key, e164, direction, started_at, ended_at, duration_s, ingest_state) '
      "VALUES (?, ?, ?, ?, 'in', ?, ?, 60, 'indexed')",
      [id, person, 'k$id', e164, _nowMs - ago, _nowMs - ago + 60000],
    );
  }
  db.db.execute(
    'INSERT INTO turn(call_id, idx, speaker_id, speaker, t_start_ms, t_end_ms, text_original) VALUES '
    "(1, 0, '1', 'other', 0, 4000, 'Kitchen ka quote chahiye, kitna lagega?')",
  );
  db.db.execute(
    'INSERT INTO inquiry(call_id, brief_json, proc_version, created_at, updated_at) VALUES (1, ?, ?, 0, 0)',
    [
      jsonEncode({
        'want': {'text': 'A quote for a kitchen', 'turn_idx': 0},
      }),
      'inquiry:v1@test',
    ],
  );
  return db;
}

void main() {
  setUp(() => pinAppClock(() => _now.toLocal()));
  tearDown(() => pinAppClock(null));

  testWidgets('Home lists who to call back: why, the call button, then Done takes the row off', (tester) async {
    final db = _memory();
    addTearDown(db.close);
    final (_, api) = await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);

    await openTab(tester, 'Calls');
    expect(homeCount(1), findsOneWidget);
    await openTab(tester, 'Home');
    expect(find.byKey(const Key('today-1')), findsOneWidget);
    expect(find.byKey(const Key('today-2')), findsNothing);
    expect(find.text('Asked about a quote for a kitchen today. Not called back yet'), findsOneWidget);
    expectNoFakeWord(tester);

    await tester.tap(find.byKey(const Key('todayCall-1')));
    await tester.pump();
    expect(api.dialed, ['+919800000002']);

    // The outcome sheet: the source line, then Done.
    await tester.tap(find.byKey(const Key('today-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('todaySheet')), findsOneWidget);
    expect(find.text('Open call line'), findsOneWidget);
    expect(find.byKey(const Key('outcomeNotLead')), findsOneWidget);
    expectNoFakeWord(tester);
    await tester.tap(find.byKey(const Key('outcomeDone')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('today-1')), findsNothing);
    expect(find.byKey(const Key('toDoEmpty')), findsOneWidget);
    await openTab(tester, 'Calls');
    expect(find.descendant(of: find.byType(NavigationBar), matching: find.byWidgetPredicate((w) => w is Badge && w.isLabelVisible)), findsNothing);
    expect(db.db.select('SELECT state FROM inquiry WHERE call_id = 1').first['state'], 'followed_up');
  });

  testWidgets('"Call back today" on a Call puts the Person on Today with the reason', (tester) async {
    final db = _memory();
    addTearDown(db.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);

    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first));
    container.read(routerProvider).push('/calls/2');
    await tester.pumpAndSettle();
    expect(find.byType(CallDetailScreen), findsOneWidget);

    await tester.tap(find.byKey(const Key('callBackToday')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('callBackSet')), findsOneWidget);
    expect(find.textContaining('Added to To do'), findsOneWidget);
    expectNoFakeWord(tester);

    final rows = container.read(todayCallbacksProvider);
    expect(rows.map((r) => r.personId), containsAll([1, 2]));
    final ramesh = rows.firstWhere((r) => r.personId == 2);
    expect(ramesh.primary.callId, 2);
    expect(ramesh.primary.reason, startsWith("Call yesterday, you said you'd call back today at "));
    expect(ramesh.canDial, isTrue);
  });

  testWidgets('a call back time that has passed today is set for tomorrow, and the app says which day', (tester) async {
    pinAppClock(() => DateTime(2026, 12, 19, 15));
    final db = _memory();
    addTearDown(db.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first));
    container.read(routerProvider).push('/calls/2');
    await tester.pumpAndSettle();
    int due() => callbacksOf(container.read(memoryRepoProvider)).openOnCall(2)!.dueAt;

    // The suggested time, 16:30, is still ahead: today, as before.
    await tester.tap(find.byKey(const Key('callBackToday')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('Added to To do: call back today at 16:30'), findsOneWidget);
    expect(find.descendant(of: find.byType(SnackBar), matching: find.text('Open To do')), findsOneWidget);
    expect(due(), DateTime(2026, 12, 19, 16, 30).millisecondsSinceEpoch);

    // 04:30 was hours ago: lands on tomorrow, so the snackbar does not claim
    // it is on today's To do list.
    await tester.tap(find.byKey(const Key('callBackChange')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AM'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(SnackBar), matching: find.text('Call back tomorrow at 04:30')), findsOneWidget);
    expect(find.descendant(of: find.byType(SnackBar), matching: find.text('Open To do')), findsNothing);
    expect(find.descendant(of: find.byKey(const Key('callBackSet')), matching: find.text('Call back tomorrow at 04:30')), findsOneWidget);
    expect(due(), DateTime(2026, 12, 20, 4, 30).millisecondsSinceEpoch);
    expectNoFakeWord(tester);
  });

  testWidgets('Pick a day on today does not save a time that has already passed', (tester) async {
    pinAppClock(() => DateTime(2026, 12, 19, 15));
    final db = _memory();
    addTearDown(db.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first));

    await openTab(tester, 'Home');
    await tester.tap(find.byKey(const Key('today-1')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('outcomePickDay')));
    await tester.tap(find.byKey(const Key('outcomePickDay')));
    await tester.pumpAndSettle();
    // Pick today (19) and accept the suggested time (16:30, ahead of 15:00).
    await tester.tap(find.text('19'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(
      callbacksOf(container.read(memoryRepoProvider)).openOnCall(1)!.dueAt,
      DateTime(2026, 12, 19, 16, 30).millisecondsSinceEpoch,
    );
  });

  testWidgets('late in the evening the suggested call back time is the coming night, not last night', (tester) async {
    pinAppClock(() => DateTime(2026, 12, 19, 23, 10));
    final db = _memory();
    addTearDown(db.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first));
    final tonight = DateTime(2026, 12, 20, 0, 30).millisecondsSinceEpoch;

    // "Later today" on the To do row.
    await openTab(tester, 'Home');
    await tester.tap(find.byKey(const Key('today-1')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('outcomeLaterToday')));
    await tester.tap(find.byKey(const Key('outcomeLaterToday')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('Call back tomorrow at 00:30'), findsOneWidget);
    expect(callbacksOf(container.read(memoryRepoProvider)).openOnCall(1)!.dueAt, tonight);

    // "Remind me" on a Call.
    container.read(routerProvider).push('/calls/2');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('callBackToday')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(SnackBar), matching: find.text('Call back tomorrow at 00:30')), findsOneWidget);
    expect(find.descendant(of: find.byType(SnackBar), matching: find.text('Open To do')), findsNothing);
    expect(callbacksOf(container.read(memoryRepoProvider)).openOnCall(2)!.dueAt, tonight);
  });

  testWidgets('"Add call back to calendar" is optional and one tap, on Call detail and on the Today row', (tester) async {
    final db = _memory();
    addTearDown(db.close);
    final api = FakePlatformApi()..calendar.state = CalendarAccess.granted;
    await pumpApp(tester, platform: api, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first));
    container.read(routerProvider).push('/calls/2');
    await tester.pumpAndSettle();

    // Nothing is offered until a time is set, and setting one writes nothing.
    expect(find.byKey(const Key('callBackCalendar')), findsNothing);
    await tester.tap(find.byKey(const Key('callBackToday')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(api.calendar.events, isEmpty);
    expect(api.calendarDrafts, isEmpty);

    await tester.tap(find.byKey(const Key('callBackCalendar')));
    await tester.pumpAndSettle();
    expect(find.text('Add to Google Calendar?'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Call back Ramesh Tiles'), findsOneWidget);
    await tester.tap(find.byKey(const Key('calendarConfirm')));
    await tester.pumpAndSettle();
    final mark = callbacksOf(container.read(memoryRepoProvider)).openOnCall(2)!;
    final e = api.calendar.events.values.single;
    expect(e.spec.startMs, mark.dueAt);
    expect(e.spec.description, isNot(contains('Kitchen')), reason: 'no transcript text');

    // The same time from the Today row: already there, nothing added twice.
    container.read(routerProvider).push(Routes.toDo);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('todayCalendar-1')), findsNothing, reason: 'only a set callback time is offered');
    await tester.tap(find.byKey(const Key('todayCalendar-2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('calendarConfirm')));
    await tester.pumpAndSettle();
    expect(api.calendar.events, hasLength(1));
    expectNoFakeWord(tester);
  });

  testWidgets('a call back is still added when its To do row went away while the confirm card was open', (tester) async {
    final db = _memory();
    addTearDown(db.close);
    // The only row on the list, so nothing takes its place when it goes.
    db.db.execute('DELETE FROM inquiry');
    final api = FakePlatformApi()..calendar.state = CalendarAccess.granted;
    await pumpApp(tester, platform: api, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first));
    final actions = container.read(memoryActionsProvider);
    actions.run((r) => callbacksOf(r).schedule(2, _nowMs + 3600000));
    container.read(routerProvider).push(Routes.toDo);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('todayCalendar-2')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('calendarConfirm')), findsOneWidget);

    // Memory changes under the card (the call back was done): the row leaves.
    actions.run((r) => callbacksOf(r).done(2, callId: 2));
    await tester.pumpAndSettle();
    expect(find.byType(TodayRowTile), findsNothing);

    await tester.tap(find.byKey(const Key('calendarConfirm')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(api.calendar.events.values.single.spec.title, 'Call back Ramesh Tiles');
    expect(find.text('Added to Google Calendar.'), findsOneWidget);
  });

  testWidgets('"Add call back to calendar" with no calendar and no calendar app says it could not open', (tester) async {
    final db = _memory();
    addTearDown(db.close);
    // No calendar on the phone (the default), so the calendar app's draft is the only way.
    final api = FakePlatformApi()..calendarOpens = false;
    await pumpApp(tester, platform: api, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first));
    container.read(memoryActionsProvider).run((r) => callbacksOf(r).schedule(2, _nowMs + 3600000));
    container.read(routerProvider).push('/calls/2');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('callBackCalendar')));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't open your calendar."), findsOneWidget);
    expect(api.calendarDrafts, isEmpty);

    // With a calendar app the draft opens and nothing is said.
    tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first).clearSnackBars();
    await tester.pumpAndSettle();
    api.calendarOpens = true;
    await tester.tap(find.byKey(const Key('callBackCalendar')));
    await tester.pumpAndSettle();
    expect(api.calendarDrafts.map((d) => d.title), ['Call back Ramesh Tiles']);
    expect(find.text("Couldn't open your calendar."), findsNothing);
  });

  testWidgets('Done and Not a lead say when a Promise keeps the Person on To do', (tester) async {
    final db = _memory();
    addTearDown(db.close);
    // Person 1 already has an inquiry (call 1); add an open Promise due today.
    db.db.execute(
      "INSERT INTO promise(call_id, person_id, owed_by, what, due_at, status, confidence, needs_review, extraction_key) "
      "VALUES (1, 1, 'user', 'Send revised quote', ?, 'open', 0.9, 0, 'p:1')",
      [endOfIstDayMs(DateTime.utc(2026, 12, 19))],
    );
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    await openTab(tester, 'Home');

    await tester.tap(find.byKey(const Key('today-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('outcomeDone')));
    await tester.pumpAndSettle();
    expect(find.text('Done. The Promise stays until you mark it done.'), findsOneWidget);
    expect(find.byKey(const Key('today-1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('today-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('outcomeNotLead')));
    await tester.pumpAndSettle();
    expect(find.text('Marked Not a lead. The Promise stays until you mark it done.'), findsOneWidget);
    expect(find.byKey(const Key('today-1')), findsOneWidget);
    expectNoFakeWord(tester);
  });
}
