import 'package:callsathi/app.dart';
import 'package:callsathi/data/clock.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi/ui/trust.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// Today and "Needs you": a Person whose last (missed) call was only the
/// soft voice level reads "Unusual voice on the last call. Check who this
/// is.", never "Be careful", and stays on the list.
const _softWords = 'Unusual voice on the last call. Check who this is.';
const _softReasons = '[{"code":"voice_unsure","text":"Voice sounds unusual. Check who this is.","strong":false}]';

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));

/// A new Unsaved person with one missed call an hour ago, at Be careful
/// with [reasonsJson]. Returns their Person id.
int _missed(ProviderContainer c, String reasonsJson, String e164) {
  final db = c.read(sampleDatabaseProvider).db;
  final now = appNow().millisecondsSinceEpoch;
  db.execute("INSERT INTO person(display_name, name_source, updated_at) VALUES (NULL, 'inferred', 0)");
  final person = db.lastInsertRowId;
  db.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', [e164, person]);
  db.execute(
    'INSERT INTO call(person_id, source_key, e164, direction, started_at, trust_level, trust_reasons_json, is_sample) '
    "VALUES (?, ?, ?, 'missed', ?, 'be_careful', ?, 1)",
    [person, 'soft-$e164', e164, now - const Duration(hours: 1).inMilliseconds, reasonsJson],
  );
  c.read(memoryRevisionProvider.notifier).bump();
  return person;
}

void main() {
  test('the words, and a strong level keeps its own', () {
    expect(lastCallWords(TrustLevel.beCareful, soft: true), _softWords);
    expect(lastCallWords(TrustLevel.beCareful), 'Be careful on the last call');
    expect(lastCallIcon(TrustLevel.beCareful, soft: true), Icons.record_voice_over_outlined);
    expect(lastCallIcon(TrustLevel.likelyScam), trustIcon(TrustLevel.likelyScam));
  });

  testWidgets('Needs you: the soft line, not "Be careful"', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final soft = _missed(c, _softReasons, '+919811100001');
    await tester.pumpAndSettle();
    final row = find.byKey(Key('triage-$soft'));
    // Risky call backs sort last: open the whole card first.
    final more = find.byKey(const Key('needsYouMore'));
    if (more.evaluate().isEmpty) await dragUntilFound(tester, more, find.byType(Scrollable).first);
    if (more.evaluate().isNotEmpty && row.evaluate().isEmpty) {
      await tester.ensureVisible(more);
      await tester.tap(more);
      await tester.pumpAndSettle();
    }
    await dragUntilFound(tester, row, find.byType(Scrollable).first);
    expect(find.descendant(of: row, matching: find.textContaining(_softWords)), findsOneWidget);
    expect(find.descendant(of: row, matching: find.textContaining('Be careful')), findsNothing);
    expect(find.descendant(of: row, matching: find.byIcon(Icons.record_voice_over_outlined)), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Unusual voice on the last call\\. Check who this is\\. Called once')), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('Today: the soft line, not "Be careful"; a strong one keeps "Be careful"', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final soft = _missed(c, _softReasons, '+919811100002');
    final strong = _missed(c, '[{"code":"ai_voice","text":"The voice sounds AI-made","strong":false}]', '+919811100003');
    c.read(routerProvider).go(Routes.today);
    await tester.pumpAndSettle();
    final softRow = find.byKey(Key('today-$soft'));
    await dragUntilFound(tester, softRow, find.byType(Scrollable).first);
    expect(find.descendant(of: softRow, matching: find.text(_softWords)), findsOneWidget);
    expect(find.descendant(of: softRow, matching: find.textContaining('Be careful')), findsNothing);
    final strongRow = find.byKey(Key('today-$strong'));
    await dragUntilFound(tester, strongRow, find.byType(Scrollable).first);
    expect(find.descendant(of: strongRow, matching: find.text('Be careful on the last call')), findsOneWidget);
    expectNoFakeWord(tester);
  });
}
