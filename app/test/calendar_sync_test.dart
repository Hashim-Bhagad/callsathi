// "Add to Google Calendar": the bulk import preview, the direct add from a
// Promise with its confirm card, the date-change update, and the draft
// fallback when calendar permission is denied.
import 'package:callsathi/data/clock.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/calendar/calendar_flow.dart';
import 'package:callsathi/features/calendar/calendar_import_screen.dart';
import 'package:callsathi/features/promises/promise_tile.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi_core/calendar.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// The User's own Memory: Sharma (saved), one Task the User owes and one
/// Promise owed to the User, both dated after "now".
class _Seed {
  _Seed() {
    final d = db.db;
    d.execute(
      "INSERT INTO person(display_name, name_source, contact_lookup_key, updated_at) VALUES ('Sharma ji', 'saved', 'lk:sharma', 0)",
    );
    person = d.lastInsertRowId;
    d.execute(
      'INSERT INTO call(person_id, source_key, e164, direction, started_at, trust_level) '
      "VALUES (?, 'real-1', '+919800000002', 'in', ?, 'looks_real')",
      [person, at(-1, 12)],
    );
    call = d.lastInsertRowId;
    owe = _promise('user', 'Deliver 200 bags', at(1, 11));
    d.execute("INSERT INTO task(promise_id, title, due_at, state) VALUES (?, 'Deliver 200 bags', ?, 'draft')", [owe, at(1, 11)]);
    owed = _promise('other', 'Pay ₹8,000', at(2, 15));
  }

  final db = MemoryDatabase.inMemory();
  late final int person, call, owe, owed;
  int _keys = 0;

  /// [days] after 16 Dec 2026 at [hour]:00, phone time.
  static int at(int days, int hour) => DateTime(2026, 12, 16 + days, hour).millisecondsSinceEpoch;

  int _promise(String owedBy, String what, int dueAt) {
    db.db.execute(
      'INSERT INTO promise(call_id, person_id, owed_by, what, due_at, status, confidence, extraction_key) '
      "VALUES (?, ?, ?, ?, ?, 'open', 0.9, ?)",
      [call, person, owedBy, what, dueAt, 'k${_keys++}'],
    );
    return db.db.lastInsertRowId;
  }
}

Future<(_Seed, FakePlatformApi)> _pump(WidgetTester tester, {CalendarAccess access = CalendarAccess.granted}) async {
  pinAppClock(() => DateTime(2026, 12, 16, 10));
  addTearDown(() => pinAppClock(null));
  final seed = _Seed();
  final api = FakePlatformApi();
  api.calendar.state = access;
  await pumpApp(tester, platform: api, overrides: [memoryDatabaseProvider.overrideWithValue(seed.db)]);
  await tester.tap(find.text('Promises'));
  await tester.pumpAndSettle();
  return (seed, api);
}

Finder _tileOf(String what) => find.ancestor(of: find.text(what), matching: find.byType(PromiseTile));

void main() {
  testWidgets('bulk import: a preview with tick boxes, then each chosen one added once', (tester) async {
    final (seed, api) = await _pump(tester, access: CalendarAccess.denied);
    api.calendar.grantOnRequest = true;

    await tester.tap(find.byKey(const Key('addUpcomingToCalendar')));
    await tester.pumpAndSettle();
    // The reason first, then Android's own dialog (granted here).
    expect(find.text(calendarRationale), findsOneWidget);
    await tester.tap(find.byKey(const Key('calendarAllow')));
    await tester.pumpAndSettle();
    expect(api.calendar.requests, 1);

    expect(find.byType(CalendarImportScreen), findsOneWidget);
    expect(find.text('Deliver 200 bags · Sharma ji'), findsOneWidget);
    expect(find.text('Follow up: Pay ₹8,000 · Sharma ji'), findsOneWidget);
    expect(find.text(calendarCloudNote), findsOneWidget);
    expect(find.text('Goes to you@gmail.com'), findsOneWidget);
    expect(find.text('Add 2 to calendar'), findsOneWidget);
    expectNoFakeWord(tester);

    // Leave the follow-up out.
    await tester.tap(find.byKey(ValueKey('import-${seed.owed}')));
    await tester.pump();
    expect(find.text('Add 1 to calendar'), findsOneWidget);
    await tester.tap(find.byKey(const Key('importAdd')));
    await tester.pumpAndSettle();

    expect(api.calendar.events.values.map((e) => e.spec.title), ['Deliver 200 bags · Sharma ji']);
    expect(api.calendarDrafts, isEmpty);
    expect(find.text('Added 1 to Google Calendar.'), findsOneWidget);
    // Back on Promises: only the one left out is offered again.
    expect(find.text('Add upcoming to Google Calendar (1)'), findsOneWidget);
    expect(find.descendant(of: _tileOf('Deliver 200 bags'), matching: find.text('ON CALENDAR')), findsOneWidget);

    await tester.tap(find.byKey(const Key('addUpcomingToCalendar')));
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsOneWidget, reason: 'the one already added is not listed again');
    await tester.tap(find.byKey(const Key('importAdd')));
    await tester.pumpAndSettle();
    expect(api.calendar.events, hasLength(2));
    expect(find.byKey(const Key('addUpcomingToCalendar')), findsNothing);
  });

  testWidgets('Add to calendar on a Promise: one confirm card with free or busy, written once', (tester) async {
    final (seed, api) = await _pump(tester);
    final due = _Seed.at(1, 11);
    api.calendar.others.add(BusyBlock(startMs: due, endMs: due + 3600000, title: 'Site visit'));

    final tile = _tileOf('Deliver 200 bags');
    await tester.tap(find.descendant(of: tile, matching: find.widgetWithText(OutlinedButton, 'Add to calendar')));
    await tester.pumpAndSettle();

    expect(find.text('Add to Google Calendar?'), findsOneWidget);
    expect(find.text('Busy: Site visit'), findsOneWidget);
    expect(find.text('Reminder 30 min before'), findsOneWidget);
    expect(find.text(calendarCloudNote), findsOneWidget);
    // The first free slot after the clash.
    final alt = due + 3600000;
    await tester.tap(find.byKey(ValueKey('calendarAlt-$alt')));
    await tester.pumpAndSettle();
    expect(find.text('Free'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('calendarTitleField')), 'Bags for Sharma');
    await tester.tap(find.byKey(const Key('calendarConfirm')));
    await tester.pumpAndSettle();

    final e = api.calendar.events.values.single;
    expect(e.spec.title, 'Bags for Sharma');
    expect(e.spec.startMs, alt);
    expect(e.spec.description, contains('Added by CallSathi'));
    expect(api.calendarDrafts, isEmpty);
    expect(find.text('Added to Google Calendar.'), findsOneWidget);
    final task = seed.db.db.select('SELECT state, target FROM task WHERE promise_id = ?', [seed.owe]).single;
    expect('${task['state']}/${task['target']}', 'confirmed/calendar');
    expect(find.descendant(of: _tileOf('Deliver 200 bags'), matching: find.text('ON CALENDAR')), findsOneWidget);

    // One owed to the User is offered too, as a follow-up.
    await tester.tap(find.text('Owed to you (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: _tileOf('Pay ₹8,000'), matching: find.widgetWithText(OutlinedButton, 'Add to calendar')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Follow up: Pay ₹8,000 · Sharma ji'), findsOneWidget);
    await tester.tap(find.byKey(const Key('calendarConfirm')));
    await tester.pumpAndSettle();
    expect(api.calendar.events, hasLength(2));
  });

  testWidgets('a changed due date offers to update the event', (tester) async {
    final (seed, api) = await _pump(tester);
    final sync = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first)).read(calendarSyncProvider);
    final r = await sync.addPromise(seed.owe);
    final moved = _Seed.at(3, 14);
    seed.db.db.execute('UPDATE promise SET due_at = ? WHERE id = ?', [moved, seed.owe]);
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first)).read(memoryActionsProvider).refresh();
    await tester.pumpAndSettle();

    expect(find.text('The date changed. Update the calendar event?'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('calendarApply-${seed.owe}')));
    await tester.pumpAndSettle();
    expect(api.calendar.events[r.eventId]!.spec.startMs, moved);
    expect(find.text('The date changed. Update the calendar event?'), findsNothing);
    expect(api.calendar.events, hasLength(1));
  });

  testWidgets('permission denied: the calendar app draft, nothing written', (tester) async {
    final (_, api) = await _pump(tester, access: CalendarAccess.denied);
    await tester.tap(find.descendant(of: _tileOf('Deliver 200 bags'), matching: find.widgetWithText(OutlinedButton, 'Add to calendar')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('calendarAllow')));
    await tester.pumpAndSettle();
    // Android said no: the draft re-check as before.
    expect(find.text('Add to your calendar?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Open calendar'));
    await tester.pumpAndSettle();
    expect(api.calendarDrafts.map((d) => d.title), ['Deliver 200 bags']);
    expect(api.calendar.events, isEmpty);
  });
}
