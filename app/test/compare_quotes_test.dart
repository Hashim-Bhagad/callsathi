// Compare quotes: pick calls from the Calls tab, one column per supplier,
// missing terms as questions, no "lowest" when GST does not match, a tap on
// a value opens its line, and "Read quote details" only on a tap, never for
// the Sample.
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/quote_compare.dart' show readQuoteDetailsProvider;
import 'package:callsathi/data/sample_data.dart' show SampleKeys;
import 'package:callsathi/features/calls/call_detail_screen.dart';
import 'package:callsathi/features/calls/compare_quotes_screen.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/memory.dart'
    show QuoteDetail, QuoteField, QuoteReadResult, StoredQuoteDetails, TaxBasis, quotePromptVersion;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

int _ramesh(ProviderContainer c) => c
    .read(memoryRepoProvider)
    .memory
    .db
    .select('SELECT id FROM call WHERE source_key = ?', [SampleKeys.ramesh])
    .single['id'] as int;

/// A second tile supplier: ₹650 per box, GST included, free transport.
int _patel(ProviderContainer c, {bool sample = true}) {
  final db = c.read(memoryRepoProvider).memory.db;
  db.execute(
    "INSERT INTO person(display_name, name_source, contact_lookup_key, role, is_sample, updated_at) "
    "VALUES ('Patel Tiles', 'saved', 'lk:patel', 'tile supplier', ?, 0)",
    [sample ? 1 : 0],
  );
  final person = db.lastInsertRowId;
  db.execute(
    'INSERT INTO call(person_id, source_key, e164, direction, started_at, duration_s, is_sample, ingest_state) '
    "VALUES (?, 'test:patel', '+919812399999', 'out', ?, 95, ?, 'indexed')",
    [person, DateTime.now().millisecondsSinceEpoch - 3600000, sample ? 1 : 0],
  );
  final id = db.lastInsertRowId;
  const turns = [
    ('other', '2x2 vitrified tiles 650 rupaye per box, GST included.'),
    ('user', '20 box chahiye.'),
    ('other', 'Delivery 3 din mein, transport free.'),
  ];
  for (final (i, t) in turns.indexed) {
    db.execute(
      'INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (?, ?, ?, ?, ?, ?)',
      [id, i, t.$1, i * 4000, i * 4000 + 3500, t.$2],
    );
  }
  c.read(memoryActionsProvider).refresh();
  return id;
}

Future<void> _open(WidgetTester tester, ProviderContainer c, String route) async {
  c.read(routerProvider).push(route);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('one column per supplier, questions for missing terms, no lowest when GST differs, tap opens the line', (
    tester,
  ) async {
    await pumpApp(tester);
    final c = _container(tester);
    final ramesh = _ramesh(c);
    final patel = _patel(c);
    await _open(tester, c, Routes.compareQuotes([ramesh, patel]));

    expect(find.byType(CompareQuotesScreen), findsOneWidget);
    expect(find.text('Ramesh'), findsOneWidget);
    expect(find.text('Patel Tiles'), findsOneWidget);
    // Ramesh said a total for 20 boxes: the unit price is worked out.
    expect(find.text('₹12,000'), findsOneWidget);
    expect(find.text('₹600 per box'), findsOneWidget);
    expect(find.text('₹12,000 ÷ 20 boxes'), findsOneWidget);
    expect(find.text('₹650 per box'), findsOneWidget);
    expect(find.text('GST included'), findsOneWidget);
    expect(find.text('Free delivery'), findsOneWidget);
    expect(find.text('in 3 days'), findsOneWidget);
    // Ramesh never said GST or validity: questions, not blanks.
    expect(find.bySemanticsLabel('GST not mentioned: ask'), findsOneWidget);
    expect(find.bySemanticsLabel('Validity not mentioned: ask'), findsNWidgets(2));
    // GST included on one side and unknown on the other: no lowest, and why.
    expect(find.text('LOWEST'), findsNothing);
    await tester.scrollUntilVisible(find.text('Ask on your next call'), 300, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('GST is not clear for Ramesh'), findsWidgets);
    expect(find.textContaining('Ramesh: '), findsOneWidget, reason: 'the ask list');
    // Sample calls are never sent to the AI.
    expect(find.byKey(const Key('readQuoteDetails')), findsNothing);
    expectNoFakeWord(tester);

    // The total came from the recap, tied to the turn that says ₹12,000.
    final total = find.byKey(ValueKey('cell-$ramesh-total'));
    await tester.scrollUntilVisible(total, -300, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(total);
    await tester.pumpAndSettle();
    final detail = tester.widget<CallDetailScreen>(find.byType(CallDetailScreen));
    expect(detail.callId, ramesh);
    expect(detail.seekToMs, 9700);
  });

  testWidgets('Read quote details runs only on a tap, for real calls, and its answer fills the gap', (tester) async {
    final asked = <List<int>>[];
    await pumpApp(
      tester,
      overrides: [
        readQuoteDetailsProvider.overrideWith(
          (ref) => (ids) async {
            asked.add(ids);
            final memory = ref.read(memoryRepoProvider).memory;
            final id = ids.first;
            final rev = memory.db.select('SELECT ingest_rev FROM call WHERE id = ?', [id]).single['ingest_rev'] as int;
            StoredQuoteDetails(
              version: quotePromptVersion,
              ingestRev: rev,
              model: 'quote:v$quotePromptVersion@test',
              fields: const [QuoteDetail(field: QuoteField.gst, value: 'GST included', turnIdx: 2, gst: TaxBasis.included)],
            ).save(memory, id);
            ref.read(memoryActionsProvider).refresh();
            return const QuoteReadResult(read: 1);
          },
        ),
      ],
    );
    final c = _container(tester);
    final ramesh = _ramesh(c);
    c.read(memoryRepoProvider).memory.db.execute('UPDATE call SET is_sample = 0 WHERE id = ?', [ramesh]);
    final patel = _patel(c, sample: false);
    await _open(tester, c, Routes.compareQuotes([ramesh, patel]));

    expect(asked, isEmpty, reason: 'never automatic');
    final read = find.byKey(const Key('readQuoteDetails'));
    await tester.scrollUntilVisible(read, 300, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(read);
    await tester.pumpAndSettle();

    expect(asked.single, [ramesh, patel]);
    expect(find.text('Read by AI, 00:09'), findsOneWidget);
    // Both now include GST, both per box: Ramesh's ₹600 is the lowest.
    expect(find.text('LOWEST'), findsWidgets);
    expect(find.bySemanticsLabel('GST not mentioned: ask'), findsNothing);
  });

  testWidgets('the call Compare quotes was opened from leads the list, ticked, however old it is', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final ramesh = _ramesh(c);
    final tile = find.byKey(ValueKey('pick-$ramesh'));

    await _open(tester, c, Routes.pickQuotes(withCall: ramesh));
    expect(tile, findsOneWidget);
    expect(tester.widget<CheckboxListTile>(tile).value, isTrue);
    c.read(routerProvider).pop();
    await tester.pumpAndSettle();

    // 150 newer calls push it off the page the list is read from.
    final db = c.read(memoryRepoProvider).memory.db;
    final person = db.select('SELECT person_id FROM call WHERE id = ?', [ramesh]).single['person_id'];
    final now = DateTime.now().millisecondsSinceEpoch;
    for (var i = 0; i < 150; i++) {
      db.execute(
        'INSERT INTO call(person_id, source_key, e164, direction, started_at, duration_s, is_sample, ingest_state) '
        "VALUES (?, ?, '+919812399999', 'out', ?, 30, 1, 'indexed')",
        [person, 'test:newer$i', now + i],
      );
    }
    c.read(memoryActionsProvider).refresh();
    await _open(tester, c, Routes.pickQuotes(withCall: ramesh));
    expect(tile, findsOneWidget);
    expect(tester.widget<CheckboxListTile>(tile).value, isTrue);
    expect(tester.getTopLeft(tile).dy, lessThan(tester.getTopLeft(find.byType(CheckboxListTile).at(1)).dy));
    expect(find.text('Pick one more call'), findsOneWidget);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text('Pick 2 calls'), findsOneWidget);
  });

  testWidgets('pick calls from the Calls tab, at least two', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final ramesh = _ramesh(c);
    final patel = _patel(c);
    await tester.pumpAndSettle();

    await openTab(tester, 'Calls');
    await tester.tap(find.byKey(const Key('callsShow-topics')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('compareQuotes')));
    await tester.pumpAndSettle();
    expect(find.byType(PickQuotesScreen), findsOneWidget);
    expect(find.text('Pick 2 calls'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('pick-$ramesh')));
    await tester.pumpAndSettle();
    expect(find.text('Pick one more call'), findsOneWidget);
    final patelTile = find.byKey(ValueKey('pick-$patel'));
    await tester.ensureVisible(patelTile);
    await tester.tap(patelTile);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('compareQuotesGo')));
    await tester.pumpAndSettle();
    expect(find.byType(CompareQuotesScreen), findsOneWidget);
    expect(find.text('Patel Tiles'), findsOneWidget);
  });
}
