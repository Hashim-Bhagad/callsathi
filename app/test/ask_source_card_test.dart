import 'package:callsathi/data/ask_backend.dart';
import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/memory/ask_source_quote.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

/// A Passage spans both sides of a call. A source card headed by the Other
/// party's name read as if they said the User's own lines (seen on a phone:
/// "Mom · 16 Dec · 01:02" over lines the User said).
void main() {
  late MemoryDatabase db;
  late MemoryRepo repo;
  const quote = 'Kal aaogi kya?\nHaan, Sunday ko aaungi.';

  setUp(() {
    db = MemoryDatabase.inMemory();
    repo = MemoryRepo(db);
    db.db.execute("INSERT INTO person(id, display_name, name_source, updated_at) VALUES (1, 'Mom 👸', 'saved', 0)");
    db.db.execute("INSERT INTO call(id, person_id, source_key, e164, direction, started_at) VALUES (1, 1, 'k', '+919800000002', 'in', 1000)");
    for (final (i, (who, text)) in [('user', 'Hello?'), ('user', 'Kal aaogi kya?'), ('other', 'Haan, Sunday ko aaungi.')].indexed) {
      db.db.execute(
        'INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (1, ?, ?, ?, ?, ?)',
        [i, who, i * 1000, i * 1000 + 900, text],
      );
    }
  });
  tearDown(() => db.close());

  Citation cite(String q, {String name = 'Mom 👸'}) =>
      Citation(callId: 1, personName: name, callStartedAtMs: 1000, tStartMs: 62000, quote: q);

  test('the card is headed by the call, not by one speaker', () {
    expect(cite(quote).callLabel, startsWith('Call with Mom 👸 · '));
    expect(cite(quote).callLabel, endsWith(' · 01:02'));
  });

  test('each line says who said it: the User is "You", never the Other party', () {
    expect(quoteLines(repo, cite(quote)), [
      (who: 'You', text: 'Kal aaogi kya?'),
      (who: 'Mom 👸', text: 'Haan, Sunday ko aaungi.'),
    ]);
    expect(quoteLines(repo, cite('Kal aaogi kya?')), [(who: 'You', text: 'Kal aaogi kya?')]);
    // The sample Memory joins turns with a space.
    expect(quoteLines(repo, cite('Kal aaogi kya? Haan, Sunday ko aaungi.')).map((l) => l.who), ['You', 'Mom 👸']);
  });

  test('a guessed name is not put on a line; an unknown quote shows as it is', () {
    expect(quoteLines(repo, cite(quote, name: 'Probably: Asha')).last.who, 'Other party');
    expect(quoteLines(repo, cite('Something nobody said.')), isEmpty);
    expect(quoteLines(repo, const Citation(callId: 99, personName: 'X', callStartedAtMs: 0, tStartMs: 0, quote: 'Hello?')),
        isEmpty);
  });

  testWidgets('the card shows the call label and labels each line', (tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [memoryRepoProvider.overrideWithValue(repo)],
      child: themed(SourceQuote(citation: cite(quote))),
    ));
    final shown = visibleStrings(tester);
    expect(shown.where((s) => s.startsWith('Call with Mom 👸 · ')), hasLength(1));
    expect(shown.where((s) => s.startsWith('Mom 👸 · ')), isEmpty, reason: 'no header names one speaker');
    final body = shown.singleWhere((s) => s.contains('Kal aaogi'));
    expect(body, 'You: "Kal aaogi kya?"\nMom 👸: "Haan, Sunday ko aaungi."');
  });

  testWidgets('without turns: the plain quote under the call label', (tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [memoryRepoProvider.overrideWithValue(repo)],
      child: themed(SourceQuote(citation: cite('Something nobody said.'))),
    ));
    expect(find.text('"Something nobody said."'), findsOneWidget);
    expect(find.textContaining('Call with Mom 👸'), findsOneWidget);
  });
}
