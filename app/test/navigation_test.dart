// Finding a call and moving between the four tabs: search on Calls, a name
// opens the Person, and Back returns to where the User was.
import 'package:callsathi/app.dart';
import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/calls/call_detail_screen.dart';
import 'package:callsathi/features/calls/calls_screen.dart';
import 'package:callsathi/features/home/home_screen.dart';
import 'package:callsathi/features/memory/ask_screen.dart';
import 'package:callsathi/features/memory/person_screen.dart';
import 'package:callsathi/features/promises/promises_screen.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi/ui/call_button.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));

GoRouter _router(WidgetTester tester) => _container(tester).read(routerProvider);

/// Ramesh (saved, call 1 says "tile adhesive"), an inferred name that is
/// not sure enough to show (call 2), and a Likely scam number (call 3).
MemoryDatabase _memory() {
  final m = MemoryDatabase.inMemory();
  final db = m.db;
  db.execute(
    "INSERT INTO person(id, display_name, name_source, name_confidence, contact_lookup_key, updated_at) VALUES "
    "(1, 'Ramesh Tiles', 'saved', 1.0, 'lk:r', 0), (2, 'Zubin', 'inferred', 0.1, NULL, 0), (3, NULL, 'inferred', NULL, NULL, 0)",
  );
  const numbers = ['+919820011111', '+919820022222', '+919820033333'];
  for (var id = 1; id <= 3; id++) {
    db.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', [numbers[id - 1], id]);
    db.execute(
      'INSERT INTO call(id, person_id, source_key, e164, direction, started_at, ended_at, duration_s, ingest_state, '
      "trust_level) VALUES (?, ?, ?, ?, 'in', ?, ?, 60, 'indexed', ?)",
      [id, id, 'k$id', numbers[id - 1], id * 1000000, id * 1000000 + 60000, id == 3 ? 'likely_scam' : 'looks_real'],
    );
  }
  db.execute(
    'INSERT INTO passage(id, call_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original) VALUES '
    "(1, 1, 0, 0, 0, 0, 4000, 'Tile adhesive kal bhej dunga.')",
  );
  db.execute("INSERT INTO passage_fts(rowid, text_original) VALUES (1, 'Tile adhesive kal bhej dunga.')");
  return m;
}

void main() {
  group('search on Calls', () {
    late MemoryDatabase db;
    late MemoryRepo repo;
    setUp(() => repo = MemoryRepo(db = _memory()));
    tearDown(() => db.close());
    List<int> find_(String q) {
      final ids = [for (final c in repo.calls(query: q)) c.id];
      expect(repo.callCount(query: q), ids.length, reason: 'the count matches the list for "$q"');
      return ids;
    }

    test('by name, by number however it is typed, and by a word that was said', () {
      expect(find_('ramesh'), [1]);
      expect(find_('98200 22222'), [2]);
      expect(find_('+91 98200-11111'), [1]);
      expect(find_('adhesive'), [1]);
      expect(find_('adhes'), [1], reason: 'the start of a word is enough');
      expect(find_('ramesh adhesive'), [1]);
      expect(find_('ramesh cement'), isEmpty, reason: 'every word must match');
    });

    test('a name the app is not sure of is not found by it', () {
      expect(repo.person(2)!.label, isNot(contains('Zubin')));
      expect(find_('zubin'), isEmpty);
    });

    test('signs and quotes are not a search error', () {
      for (final q in ['%', '_', '"', "'", '*', '???', 'a"b*', '-']) {
        expect(() => find_(q), returnsNormally, reason: q);
      }
      expect(find_('%'), isEmpty);
      expect(find_('   '), [3, 2, 1], reason: 'nothing typed: every call');
    });
  });

  testWidgets('typing in the search bar narrows the list; clearing it brings every call back', (tester) async {
    final db = _memory();
    addTearDown(db.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    await openTab(tester, 'Calls');
    expect(find.byType(CallTile), findsNWidgets(3));

    final field = find.descendant(of: find.byKey(const Key('callsSearch')), matching: find.byType(EditableText));
    await tester.enterText(field, 'adhesive');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('call-1')), findsOneWidget);
    expect(find.byType(CallTile), findsOneWidget);
    expect(find.text('1 call'), findsOneWidget);

    await tester.enterText(field, 'cement');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(find.text('No call matches "cement"'), findsOneWidget);

    await tester.tap(find.byTooltip('Clear'));
    await tester.pumpAndSettle();
    expect(find.byType(CallTile), findsNWidgets(3));
    expectNoFakeWord(tester);
  });

  testWidgets('call, name, "Ask about", and Back all the way to Calls', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final call = c.read(memoryRepoProvider).calls().firstWhere((x) => x.person.name == 'Ramesh' && x.summary.isNotEmpty);
    await openTab(tester, 'Calls');
    _router(tester).push(Routes.call(call.id));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('callPerson')));
    await tester.pumpAndSettle();
    expect(find.byType(PersonScreen), findsOneWidget);

    final ask = find.byKey(const Key('askAboutPerson'));
    await dragUntilFound(tester, ask, find.descendant(of: find.byType(PersonScreen), matching: find.byType(Scrollable)).first);
    await tester.ensureVisible(ask.first);
    await tester.pumpAndSettle();
    await tester.tap(ask.first);
    await tester.pumpAndSettle();
    expect(find.byType(AskScreen), findsOneWidget);
    expect(find.byKey(const Key('askBoundPerson')), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(PersonScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(CallDetailScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(CallsScreen), findsOneWidget);
  });

  testWidgets('a widget link to Promises has Home beneath it', (tester) async {
    await pumpApp(tester);
    _router(tester).go('/promises?side=owed');
    await tester.pumpAndSettle();
    expect(find.byType(PromisesScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets('People: one tap to call, but never a Likely scam number', (tester) async {
    final db = _memory();
    addTearDown(db.close);
    final (_, api) = await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    await openTab(tester, 'People');
    final buttons = find.descendant(of: find.byType(CallButton), matching: find.byType(IconButton));
    expect(buttons, findsNWidgets(2));
    expect(find.byTooltip(RegExp('33333')), findsNothing);
    await tester.tap(find.byTooltip(RegExp('^Call Ramesh')));
    await tester.pump();
    expect(api.dialed, ['+919820011111']);
  });

  testWidgets('Research opens from Your lists on Home', (tester) async {
    await pumpApp(tester);
    final row = find.byKey(const Key('homeResearch'));
    await dragUntilFound(tester, row, find.byType(Scrollable).first);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    expect(find.descendant(of: row, matching: find.text('Research')), findsOneWidget);
  });
}
