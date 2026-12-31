// "Did it come on time?": asked only after Mark done on a dated Promise owed
// to the User that was past its due day. Marking done is one tap and never
// blocked, closing the sheet records nothing, and Undo drops the answer.
// The Person page then shows one plain line, never a score.
import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/callsathi_core.dart' show MemoryDatabase;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

const _day = 86400000;
var _keys = 0;

({int person, int call}) _supplier(MemoryDatabase m) {
  m.db.execute(
    "INSERT INTO person(display_name, name_source, contact_lookup_key, is_sample, updated_at) VALUES ('Ramesh', 'saved', 'lk:r', 0, 0)",
  );
  final person = m.db.lastInsertRowId;
  m.db.execute(
    'INSERT INTO call(person_id, source_key, e164, direction, started_at, duration_s, is_sample, ingest_state) '
    "VALUES (?, 'test:r', '+919811100001', 'in', ?, 60, 0, 'indexed')",
    [person, DateTime.now().millisecondsSinceEpoch - 10 * _day],
  );
  return (person: person, call: m.db.lastInsertRowId);
}

int _promise(MemoryDatabase m, ({int person, int call}) s, {String owedBy = 'other', int? dueDaysAgo, String status = 'open'}) {
  final due = dueDaysAgo == null ? null : DateTime.now().millisecondsSinceEpoch - dueDaysAgo * _day;
  m.db.execute(
    'INSERT INTO promise(call_id, person_id, owed_by, what, due_at, status, confidence, user_confirmed, extraction_key) '
    "VALUES (?, ?, ?, 'Send 20 boxes of tiles', ?, ?, 0.95, 1, ?)",
    [s.call, s.person, owedBy, due, status, 'test:${_keys++}'],
  );
  return m.db.lastInsertRowId;
}

List<Map<String, Object?>> _outcomes(MemoryDatabase m, int id) =>
    m.db.select('SELECT days_late, source FROM promise_outcome WHERE promise_id = ?', [id]).toList();

String _status(MemoryDatabase m, int id) => m.db.select('SELECT status FROM promise WHERE id = ?', [id]).single['status'] as String;

Future<(ProviderContainer, MemoryDatabase, ({int person, int call}))> _setUp(WidgetTester tester) async {
  await pumpApp(tester);
  final c = _container(tester);
  final m = c.read(memoryDatabaseProvider);
  return (c, m, _supplier(m));
}

Future<void> _openPerson(WidgetTester tester, ProviderContainer c, int person) async {
  c.read(memoryActionsProvider).refresh();
  c.read(routerProvider).push(Routes.person(person));
  await tester.pumpAndSettle();
}

Future<void> _markDone(WidgetTester tester, int id) async {
  final done = find.byKey(ValueKey('done-$id'));
  await tester.scrollUntilVisible(done, 200, scrollable: find.byType(Scrollable).first);
  await tester.tap(done);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('overdue and owed to you: asks, "Came today" records the days late, Undo drops it', (tester) async {
    final (c, m, s) = await _setUp(tester);
    final id = _promise(m, s, dueDaysAgo: 3);
    await _openPerson(tester, c, s.person);
    await _markDone(tester, id);

    // Done already, before any answer.
    expect(_status(m, id), 'done');
    expect(find.text('Did it come on time?'), findsOneWidget);
    expect(find.text('On time'), findsOneWidget);
    expect(find.text('Came today, 3 days late'), findsOneWidget);
    expect(find.text('Pick the day'), findsOneWidget);
    expectNoFakeWord(tester);

    await tester.tap(find.byKey(const Key('onTimeToday')));
    await tester.pumpAndSettle();
    expect(_outcomes(m, id), [
      {'days_late': 3, 'source': 'user'},
    ]);

    // The Undo comes after the sheet; reopening drops the answer.
    expect(find.text('Marked done.'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(_status(m, id), 'open');
    expect(_outcomes(m, id), isEmpty);
  });

  testWidgets('"On time" records 0 days late', (tester) async {
    final (c, m, s) = await _setUp(tester);
    final id = _promise(m, s, dueDaysAgo: 2);
    await _openPerson(tester, c, s.person);
    await _markDone(tester, id);
    await tester.tap(find.byKey(const Key('onTimeYes')));
    await tester.pumpAndSettle();
    expect(_outcomes(m, id), [
      {'days_late': 0, 'source': 'user'},
    ]);
  });

  testWidgets('"Pick the day" picks from the due day to today; today is the days late so far', (tester) async {
    final (c, m, s) = await _setUp(tester);
    final id = _promise(m, s, dueDaysAgo: 3);
    await _openPerson(tester, c, s.person);
    await _markDone(tester, id);
    await tester.tap(find.byKey(const Key('onTimePick')));
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(_outcomes(m, id), [
      {'days_late': 3, 'source': 'user'},
    ]);
  });

  testWidgets('the sheet fits at 200% text', (tester) async {
    final (c, m, s) = await _setUp(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final id = _promise(m, s, dueDaysAgo: 12);
    await _openPerson(tester, c, s.person);
    await _markDone(tester, id);
    expect(find.text('Came today, 12 days late'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byKey(const Key('onTimeYes'))).height, greaterThanOrEqualTo(48));
  });

  testWidgets('closing the sheet records nothing, and the Promise stays done', (tester) async {
    final (c, m, s) = await _setUp(tester);
    final id = _promise(m, s, dueDaysAgo: 3);
    await _openPerson(tester, c, s.person);
    await _markDone(tester, id);
    expect(find.byKey(const Key('onTimeSheet')), findsOneWidget);
    await tester.tapAt(const Offset(20, 40));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('onTimeSheet')), findsNothing);
    expect(_status(m, id), 'done');
    expect(_outcomes(m, id), isEmpty);
    expect(find.text('Marked done.'), findsOneWidget);
  });

  testWidgets('not overdue, owed by you, or undated: nothing is asked', (tester) async {
    final (c, m, s) = await _setUp(tester);
    final early = _promise(m, s, dueDaysAgo: -2);
    final mine = _promise(m, s, owedBy: 'user', dueDaysAgo: 3);
    final undated = _promise(m, s);
    await _openPerson(tester, c, s.person);

    await _markDone(tester, early);
    expect(find.text('Did it come on time?'), findsNothing);
    // Kept before its due day: counted on time without a question.
    expect(_outcomes(m, early), [
      {'days_late': 0, 'source': 'auto'},
    ]);

    await _markDone(tester, mine);
    expect(find.text('Did it come on time?'), findsNothing);
    expect(_outcomes(m, mine), isEmpty);

    await _markDone(tester, undated);
    expect(find.text('Did it come on time?'), findsNothing);
    expect(_outcomes(m, undated), isEmpty);
    expect(_status(m, undated), 'done');
  });

  test('setPromiseStatus says when a Promise owed to the User was overdue, and settles the rest', () {
    final m = MemoryDatabase.inMemory();
    addTearDown(m.close);
    final s = _supplier(m);
    final overdue = _promise(m, s, dueDaysAgo: 4);
    final early = _promise(m, s, dueDaysAgo: -1);
    final repo = MemoryRepo(m);
    expect(repo.setPromiseStatus(overdue, 'done'), isTrue);
    expect(_outcomes(m, overdue), isEmpty, reason: 'the User answers it');
    expect(repo.setPromiseStatus(early, 'done'), isFalse);
    expect(_outcomes(m, early), [
      {'days_late': 0, 'source': 'auto'},
    ]);
    repo.recordPromiseOutcome(overdue, late: 4);
    expect(_outcomes(m, overdue), [
      {'days_late': 4, 'source': 'user'},
    ]);
    expect(repo.setPromiseStatus(overdue, 'open'), isFalse);
    expect(_outcomes(m, overdue), isEmpty);
  });

  testWidgets('Person page: one plain line once 3 dates are known, with what it counts', (tester) async {
    final (c, m, s) = await _setUp(tester);
    final ids = [
      for (final d in [9, 6, 3]) _promise(m, s, dueDaysAgo: d, status: 'done'),
    ];
    void outcome(int id, int lateDays) => m.db.execute(
      "INSERT INTO promise_outcome(promise_id, days_late, source, decided_at) VALUES (?, ?, 'user', 0)",
      [id, lateDays],
    );
    outcome(ids[0], 0);
    outcome(ids[1], 2);
    await _openPerson(tester, c, s.person);
    // Two known dates say nothing about anyone.
    expect(find.byKey(const Key('wordRecord')), findsNothing);

    c.read(routerProvider).pop();
    await tester.pumpAndSettle();
    outcome(ids[2], 3);
    await _openPerson(tester, c, s.person);
    final line = find.byKey(const Key('wordRecord'));
    await tester.scrollUntilVisible(line, 200, scrollable: find.byType(Scrollable).first);
    expect(find.descendant(of: line, matching: find.text('Late on 2 of the last 3 dates, usually by 2 days')), findsOneWidget);
    expect(
      find.descendant(of: line, matching: find.text('Counts only dated Promises to you that you marked done.')),
      findsOneWidget,
    );
    expectNoFakeWord(tester);
  });

  testWidgets('Reopen + Undo puts back the on-time or late record, while plain Reopen still drops it', (tester) async {
    final (c, m, s) = await _setUp(tester);
    final userLate = _promise(m, s, dueDaysAgo: 3, status: 'done');
    final autoOnTime = _promise(m, s, dueDaysAgo: 2, status: 'done');
    final unknown = _promise(m, s, dueDaysAgo: 4, status: 'done');
    m.db.execute(
      "INSERT INTO promise_outcome(promise_id, days_late, source, decided_at) VALUES (?, 3, 'user', 1000)",
      [userLate],
    );
    m.db.execute(
      "INSERT INTO promise_outcome(promise_id, days_late, source, decided_at) VALUES (?, 0, 'auto', 2000)",
      [autoOnTime],
    );
    await _openPerson(tester, c, s.person);

    Future<void> reopenAndUndo(int id) async {
      final btn = find.byKey(ValueKey('reopen-$id'));
      await tester.scrollUntilVisible(btn, 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(btn);
      await tester.pumpAndSettle();
      expect(_status(m, id), 'open');
      expect(_outcomes(m, id), isEmpty, reason: 'reopening drops the outcome');
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(_status(m, id), 'done');
    }

    await reopenAndUndo(userLate);
    expect(_outcomes(m, userLate), [
      {'days_late': 3, 'source': 'user'},
    ]);

    await reopenAndUndo(autoOnTime);
    expect(_outcomes(m, autoOnTime), [
      {'days_late': 0, 'source': 'auto'},
    ]);

    // A done Promise with no recorded outcome still has none after Reopen + Undo.
    await reopenAndUndo(unknown);
    expect(_outcomes(m, unknown), isEmpty);
  });
}
