import 'dart:convert';

import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/calls/call_detail_screen.dart';
import 'package:callsathi/features/home/home_screen.dart';
import 'package:callsathi/features/inquiries/inquiries_screen.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show InquiryState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

final _now = DateTime.now().millisecondsSinceEpoch;

/// One Unsaved person with two calls, each an inquiry. The older one gave a
/// name on the call; the newer one did not.
MemoryDatabase _memoryWithInquiries() {
  final db = MemoryDatabase.inMemory();
  db.db.execute("INSERT INTO person(id, display_name, name_source, updated_at) VALUES (1, NULL, 'inferred', 0)");
  db.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000002', 1)");
  for (final (id, ago) in [(1, 7200000), (2, 600000)]) {
    db.db.execute(
      'INSERT INTO call(id, person_id, source_key, e164, direction, started_at, ended_at, duration_s, ingest_state) '
      "VALUES (?, 1, ?, '+919800000002', 'in', ?, ?, 60, 'indexed')",
      [id, 'k$id', _now - ago, _now - ago + 60000],
    );
  }
  db.db.execute(
    'INSERT INTO turn(call_id, idx, speaker_id, speaker, t_start_ms, t_end_ms, text_original) VALUES '
    "(1, 0, '1', 'other', 0, 4000, 'Main Priya bol rahi hoon, 2BHK ka interior karwana hai')",
  );
  void inquiry(int callId, Map<String, Object> brief) => db.db.execute(
    'INSERT INTO inquiry(call_id, brief_json, proc_version, created_at, updated_at) VALUES (?, ?, ?, 0, 0)',
    [callId, jsonEncode(brief), 'inquiry:v1@test'],
  );
  inquiry(1, {
    'want': {'text': 'Interior work for a 2BHK flat', 'turn_idx': 0},
    'caller_name': {'text': 'Priya', 'turn_idx': 0},
    'next_step': {'text': 'Site visit tomorrow', 'turn_idx': 0},
  });
  inquiry(2, {
    'want': {'text': 'A quote for a kitchen', 'turn_idx': 0},
  });
  return db;
}

void main() {
  testWidgets('Home shows the New count; the list is newest first, Not a lead hides one, and a card opens its call', (
    tester,
  ) async {
    final db = _memoryWithInquiries();
    addTearDown(db.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);

    final entry = find.byKey(const Key('homeInquiries'));
    expect(entry, findsOneWidget);
    expect(find.descendant(of: entry, matching: find.textContaining('2 new · ')), findsOneWidget);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.byType(InquiriesScreen), findsOneWidget);

    final tiles = find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('inquiry-'));
    expect([for (final e in tiles.evaluate()) (e.widget.key! as ValueKey<String>).value], ['inquiry-2', 'inquiry-1']);
    expect(find.text('Unsaved number'), findsOneWidget);
    expect(find.text('Probably: Priya'), findsOneWidget);
    expect(find.text('Next: Site visit tomorrow'), findsOneWidget);
    expect(find.byKey(const ValueKey('inquiryCall-1')), findsOneWidget);
    expectNoFakeWord(tester);

    await tester.tap(find.byKey(const ValueKey('inquiryState-2')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Not a lead').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('inquiry-2')), findsNothing);
    expect(find.text('Undo'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('inquiry-1')));
    await tester.pumpAndSettle();
    expect(find.byType(CallDetailScreen), findsOneWidget);
    expect(find.byKey(const Key('inquiryCard')), findsOneWidget);
    expect(find.text('Interior work for a 2BHK flat'), findsOneWidget);
    expect(find.text('Wants'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('the Home tile names the newest inquiry that is still New', (tester) async {
    final db = _memoryWithInquiries();
    addTearDown(db.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    final entry = find.byKey(const Key('homeInquiries'));
    expect(find.descendant(of: entry, matching: find.text('2 new · A quote for a kitchen')), findsOneWidget);

    final c = ProviderScope.containerOf(tester.element(find.byType(HomeScreen)));
    c.read(memoryActionsProvider).run((r) => r.setInquiryState(2, InquiryState.followedUp));
    await tester.pumpAndSettle();
    expect(find.descendant(of: entry, matching: find.text('1 new · Interior work for a 2BHK flat')), findsOneWidget);

    c.read(memoryActionsProvider).run((r) => r.setInquiryState(1, InquiryState.followedUp));
    await tester.pumpAndSettle();
    expect(find.descendant(of: entry, matching: find.text('No new ones')), findsOneWidget);
  });

  testWidgets('a later scam call removes the inquiry callback shortcut', (tester) async {
    final db = _memoryWithInquiries();
    addTearDown(db.close);
    db.db.execute(
      'INSERT INTO call(person_id, source_key, e164, direction, started_at, ended_at, ingest_state, trust_level) '
      "VALUES (1, 'later-scam', '+919800000002', 'in', ?, ?, 'indexed', 'likely_scam')",
      [_now - 120000, _now - 60000],
    );
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(db)]);
    await tester.tap(find.byKey(const Key('homeInquiries')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('inquiry-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('inquiryCall-1')), findsNothing);
    expect(find.byKey(const ValueKey('inquiryCall-2')), findsNothing);
  });
}
