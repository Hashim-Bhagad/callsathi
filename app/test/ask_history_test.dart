import 'dart:async';

import 'package:callsathi/data/ask_backend.dart';
import 'package:callsathi/data/clock.dart';
import 'package:callsathi/data/sample_data.dart' show SampleKeys;
import 'package:callsathi/data/ask_history.dart';
import 'package:callsathi/data/core_ask_backend.dart';
import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/memory/ask_controller.dart';
import 'package:callsathi/features/memory/ask_history_screen.dart';
import 'package:callsathi_core/ask.dart' as core show AskAnswer, AskOutcome, AskService, CitationChip, CitationKind, CitationPart, TextPart;
import 'package:callsathi_core/ask.dart' show ConfirmCheck;
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// The sample backend, plus a record of the session it was asked to resume.
class _ResumeBackend implements AskBackend, ResumableAskBackend {
  _ResumeBackend(this.inner);
  final SampleAskBackend inner;
  List<AskTurnRecord>? resumed;

  @override
  bool get isSample => inner.isSample;
  @override
  void newConversation() => inner.newConversation();
  @override
  Stream<AskEvent> ask(String question, {int? personId}) => inner.ask(question, personId: personId);
  @override
  Future<List<Citation>> sources(String question, {int? personId}) => inner.sources(question, personId: personId);
  @override
  Future<ConfirmCheck> confirm(DraftAction draft, {String? editedBody, String? editedTitle}) => inner.confirm(draft);
  @override
  void resumeConversation(List<AskTurnRecord> turns) => resumed = turns;
}

/// A backend whose answer arrives only when the test sends it, so Memory
/// can change while a question is on its way.
class _HeldBackend implements AskBackend {
  _HeldBackend(this.repo);
  final MemoryRepo repo;

  /// The scope of every question asked, in order.
  final asked = <int?>[];
  StreamController<AskEvent>? open;

  @override
  bool get isSample => true;
  @override
  void newConversation() {}
  @override
  Stream<AskEvent> ask(String question, {int? personId}) {
    asked.add(personId);
    return (open = StreamController<AskEvent>()).stream;
  }

  /// Sends [e] and ends the run.
  void finish(AskEvent e) {
    open!
      ..add(e)
      ..close();
  }

  @override
  Future<List<Citation>> sources(String question, {int? personId}) async => const [];
  @override
  Future<ConfirmCheck> confirm(DraftAction draft, {String? editedBody, String? editedTitle}) async =>
      const ConfirmCheck.ok({});
}

const _retryable = AskAnswerEvent(AskAnswer(text: 'These calls match your words.', canRetry: true, asSources: true));

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));

Future<void> _openMemory(WidgetTester tester) async {
  await tester.tap(find.text('Memory'));
  await tester.pumpAndSettle();
}

Future<void> _ask(WidgetTester tester, String q) async {
  await tester.enterText(find.byKey(const Key('askField')), q);
  await tester.pump();
  await tester.tap(find.byKey(const Key('askSend')));
  await tester.pumpAndSettle();
}

void main() {
  final instant = [
    askBackendProvider.overrideWith((ref) => SampleAskBackend(ref.watch(memoryRepoProvider), stepDelay: Duration.zero)),
  ];

  testWidgets('a finished question is saved and listed in History; it opens read-only and can be deleted', (tester) async {
    await pumpApp(tester, overrides: instant);
    await _openMemory(tester);
    await _ask(tester, 'What did the tile guy quote?');
    final c = _container(tester);
    final history = c.read(askHistoryProvider);
    expect(history.count(), 1);
    final saved = history.conversation(c.read(askControllerProvider.notifier).conversationId).single;
    expect(saved.question, 'What did the tile guy quote?');
    expect(saved.isSample, isTrue);
    expect(saved.answer.status, AskTurnStatus.answered);
    expect(saved.answer.passageIds, hasLength(2));
    expect(saved.answer.steps.map((s) => s.label), contains('Answer with 2 citations'));

    await tester.tap(find.byKey(const Key('askHistory')));
    await tester.pumpAndSettle();
    expect(find.byType(AskHistoryScreen), findsOneWidget);
    expect(find.text('What did the tile guy quote?'), findsOneWidget);
    expect(find.textContaining('1 question'), findsOneWidget);
    expectNoFakeWord(tester);

    await tester.tap(find.text('What did the tile guy quote?'));
    await tester.pumpAndSettle();
    expect(find.byType(AskConversationScreen), findsOneWidget);
    expect(find.textContaining('Ramesh quoted ₹12,000 for 20 boxes'), findsOneWidget);
    expect(find.textContaining('Ramesh ·'), findsWidgets);
    expect(find.text('Retry'), findsNothing);

    await tester.tap(find.byKey(const Key('deleteAskConversation')));
    await tester.pumpAndSettle();
    expect(find.text('Delete this conversation?'), findsOneWidget);
    await tester.tap(find.byKey(const Key('confirmDeleteAskConversation')));
    await tester.pumpAndSettle();
    expect(history.count(), 0);
    expect(find.byType(AskHistoryScreen), findsOneWidget);
    expect(find.textContaining('No saved questions yet'), findsOneWidget);
    // It was the session on screen: Ask starts fresh.
    expect(c.read(askControllerProvider), isEmpty);
  });

  testWidgets('New conversation starts a new id; History lists both, newest first', (tester) async {
    await pumpApp(tester, overrides: instant);
    await _openMemory(tester);
    await _ask(tester, 'What did the tile guy quote?');
    final c = _container(tester);
    final first = c.read(askControllerProvider.notifier).conversationId;
    await tester.tap(find.byKey(const Key('askNewConversation')));
    await tester.pumpAndSettle();
    expect(c.read(askControllerProvider.notifier).conversationId, isNot(first));
    await _ask(tester, 'When does Mehta ji pay?');
    final list = c.read(askHistoryProvider).conversations();
    expect(list.map((x) => x.firstQuestion), ['When does Mehta ji pay?', 'What did the tile guy quote?']);
  });

  testWidgets('Ask opens on the latest session when it is recent, and the backend resumes it', (tester) async {
    late _ResumeBackend backend;
    await pumpApp(tester, overrides: [
      askBackendProvider.overrideWith((ref) {
        return backend = _ResumeBackend(SampleAskBackend(ref.watch(memoryRepoProvider), stepDelay: Duration.zero));
      }),
    ]);
    final c = _container(tester);
    final history = c.read(askHistoryProvider);
    final now = DateTime.now().millisecondsSinceEpoch;
    history.add(AskTurnRecord(
      conversationId: 'old',
      question: 'An old question',
      createdAt: now - const Duration(hours: 3).inMilliseconds,
      answer: const AskTurnAnswer(status: AskTurnStatus.noAnswer, answerText: "I couldn't find that in your calls."),
    ));
    history.add(AskTurnRecord(
      conversationId: 'recent',
      question: 'A recent question',
      createdAt: now - 60000,
      byVoice: true,
      answer: const AskTurnAnswer(
        status: AskTurnStatus.noAnswer,
        answerText: "I couldn't find that in your calls.",
        steps: [AskStepRecord(kind: 'toolCall', label: 'Searching calls', elapsedMs: 40)],
      ),
    ));
    await _openMemory(tester);
    expect(find.text('A recent question'), findsOneWidget);
    expect(find.text('An old question'), findsNothing);
    expect(find.textContaining("I couldn't find that in your calls"), findsOneWidget);
    expect(find.text('1 STEP · 0.0 s'), findsOneWidget);
    expect(c.read(askControllerProvider.notifier).conversationId, 'recent');
    expect(backend.resumed?.map((t) => t.question), ['A recent question']);

    // A follow-up is saved into the same conversation.
    await _ask(tester, 'What did the tile guy quote?');
    expect(history.conversation('recent').map((t) => t.question), ['A recent question', 'What did the tile guy quote?']);
  });

  testWidgets('Settings shows the count; Clear asks first, then empties History and the Ask screen', (tester) async {
    await pumpApp(tester, overrides: instant);
    await _openMemory(tester);
    await _ask(tester, 'What did the tile guy quote?');
    await _ask(tester, 'When does Mehta ji pay?');
    final c = _container(tester);

    await tester.tap(find.byTooltip('Settings').first);
    await tester.pumpAndSettle();
    final tile = find.byKey(const Key('askHistoryCount'));
    await dragUntilFound(tester, tile, find.byType(Scrollable).first);
    await tester.ensureVisible(find.byKey(const Key('clearAskHistory')));
    await tester.pumpAndSettle();
    expect(find.text('2 Ask questions saved'), findsOneWidget);
    expectNoFakeWord(tester);

    await tester.tap(find.byKey(const Key('clearAskHistory')));
    await tester.pumpAndSettle();
    expect(find.text('Clear Ask history?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(c.read(askHistoryProvider).count(), 2);

    await tester.tap(find.byKey(const Key('clearAskHistory')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirmClearAskHistory')));
    await tester.pumpAndSettle();
    expect(c.read(askHistoryProvider).count(), 0);
    expect(find.text('0 Ask questions saved'), findsOneWidget);
    expect(find.text('Ask history cleared'), findsOneWidget);
    expect(c.read(askControllerProvider), isEmpty);
  });

  testWidgets('deleting a Person removes the saved turns that cite them, and the screen drops them', (tester) async {
    await pumpApp(tester, overrides: instant);
    await _openMemory(tester);
    await _ask(tester, 'What did the tile guy quote?');
    await _ask(tester, 'When does Mehta ji pay?');
    final c = _container(tester);
    expect(c.read(askHistoryProvider).count(), 2);
    final ramesh = c.read(peopleProvider).firstWhere((p) => p.title.startsWith('Ramesh'));
    await c.read(memoryActionsProvider).runAsync((r) => r.deletePerson(ramesh.id));
    await tester.pumpAndSettle();
    final left = c.read(askHistoryProvider).conversation(c.read(askControllerProvider.notifier).conversationId);
    expect(left.map((t) => t.question), ['When does Mehta ji pay?']);
    expect(find.text('What did the tile guy quote?'), findsNothing);
    expect(find.textContaining('Ramesh quoted'), findsNothing);
    expect(find.text('When does Mehta ji pay?'), findsOneWidget);
  });

  testWidgets('a reprocessed call never shows stale evidence: the answer is checked again', (tester) async {
    await pumpApp(tester, overrides: instant);
    await _openMemory(tester);
    await _ask(tester, 'What did the tile guy quote?');
    final c = _container(tester);
    final saved = c.read(askHistoryProvider).conversation(c.read(askControllerProvider.notifier).conversationId).single;
    final db = c.read(askHistoryProvider).m;
    for (final id in saved.answer.passageIds) {
      db.db.execute('UPDATE passage SET text_original = ? WHERE id = ?', ['Kal baat karte hain.', id]);
    }
    c.read(memoryActionsProvider).refresh();
    await tester.pumpAndSettle();
    expect(find.textContaining('Ramesh quoted'), findsNothing);
    expect(find.text(ResolvedAskTurn.goneText), findsOneWidget);
    expect(find.textContaining('Kal baat karte hain'), findsNothing, reason: 'changed rows are not shown as its source');
  });

  test('the core backend stores the guarded text with its markers and a hashed fingerprint', () {
    final repo = MemoryRepo(MemoryDatabase.inMemory());
    addTearDown(repo.memory.close);
    final backend = CoreAskBackend(repo, Completer<core.AskService>().future);
    const chip = core.CitationChip(
      kind: core.CitationKind.passage,
      id: 7,
      label: 'Raju · 3 Dec · 02:14',
      callId: 1,
      tStartMs: 134000,
      quoteOriginal: 'Parcel kal aayega.',
    );
    final mapped = backend.mapAnswer(const core.AskAnswer(
      outcome: core.AskOutcome.answered,
      text: 'The parcel comes tomorrow.',
      parts: [core.TextPart('The parcel comes tomorrow '), core.CitationPart(chip), core.TextPart('.')],
      citations: [chip],
    ));
    final r = mapped.record!;
    expect(r.status, AskTurnStatus.answered);
    expect(r.answerText, 'The parcel comes tomorrow [[p:7]].');
    expect(r.passageIds, [7]);
    expect(r.fingerprints, {'p:7': AskHistory.fingerprint('Parcel kal aayega.')});
    expect(r.citeMs, {'p:7': 134000});
  });

  group('review fixes', () {
    late _HeldBackend held;
    List<Override> heldOverride() => [askBackendProvider.overrideWith((ref) => held = _HeldBackend(ref.read(memoryRepoProvider)))];

    Future<void> send(WidgetTester tester, String q) async {
      await tester.enterText(find.byKey(const Key('askField')), q);
      await tester.pump();
      await tester.tap(find.byKey(const Key('askSend')));
      await tester.pump();
    }

    int personNamed(ProviderContainer c, String name) => c.read(peopleProvider).firstWhere((p) => p.title.startsWith(name)).id;

    testWidgets('finding 1: an answer that arrives after its Person was deleted is not shown and not saved', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      final repo = c.read(memoryRepoProvider);
      // The agent has read Ramesh's call; then he is deleted before the answer arrives.
      final answer = (await SampleAskBackend(repo, stepDelay: Duration.zero).ask('What did the tile guy quote?').toList())
          .whereType<AskAnswerEvent>()
          .single;
      await send(tester, 'What did the tile guy quote?');
      await c.read(memoryActionsProvider).runAsync((r) => r.deletePerson(personNamed(c, 'Ramesh')));
      await tester.pumpAndSettle();
      held.finish(answer);
      await tester.pumpAndSettle();
      expect(find.textContaining('Ramesh quoted'), findsNothing);
      expect(c.read(askHistoryProvider).count(), 0);
    });

    testWidgets('finding 1: a Retry whose saved row was erased is not saved again', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      await send(tester, 'tile quote');
      held.finish(_retryable);
      await tester.pumpAndSettle();
      final history = c.read(askHistoryProvider);
      expect(history.count(), 1);
      history.clear(); // An erase took the row; the screen has not refreshed yet.
      c.read(askControllerProvider.notifier).retry(c.read(askControllerProvider).single.id);
      held.finish(_retryable);
      await tester.pumpAndSettle();
      expect(history.count(), 0);
      expect(c.read(askControllerProvider), isEmpty);
    });

    testWidgets('finding 2: a Sample question still running when the first real call arrives never reaches the Memory file',
        (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      final file = c.read(memoryDatabaseProvider);
      expect(identical(c.read(askHistoryProvider).m, file), isFalse, reason: 'the screens show the Sample');
      await send(tester, 'What did the tile guy quote?');

      file.db.execute("INSERT INTO person(display_name, updated_at) VALUES ('Asha', 0)");
      file.db.execute(
        "INSERT INTO call(person_id, source_key, e164, direction, started_at) VALUES (?, 'real:1', '+919800000009', 'in', 1000)",
        [file.db.lastInsertRowId],
      );
      c.read(memoryActionsProvider).refresh();
      await tester.pumpAndSettle();
      expect(identical(c.read(askHistoryProvider).m, file), isTrue, reason: 'now the real store');

      held.finish(_retryable);
      await tester.pumpAndSettle();
      expect(AskHistory(file).count(), 0);
      expect(file.db.select('SELECT count(*) AS n FROM ask_turn').single['n'], 0);
    });

    /// A recent saved turn citing two of Ramesh's sample Passages.
    Future<(int, int)> seedTwoSources(ProviderContainer c, List<(String, String)> turns) async {
      final history = c.read(askHistoryProvider);
      final rows = history.m.db.select(
        'SELECT p.id, p.text_original FROM passage p JOIN call c ON c.id = p.call_id WHERE c.source_key = ? ORDER BY p.idx LIMIT 2',
        [SampleKeys.ramesh],
      );
      final a = rows[0]['id'] as int, b = rows[1]['id'] as int;
      final prints = {for (final r in rows) 'p:${r['id']}': AskHistory.fingerprint(r['text_original'] as String)};
      final now = appNow().millisecondsSinceEpoch;
      for (final (i, (q, text)) in turns.indexed) {
        history.add(AskTurnRecord(
          conversationId: 'two',
          question: q,
          createdAt: now - 60000 + i,
          answer: AskTurnAnswer(
            status: AskTurnStatus.answered,
            answerText: text.replaceAll('#A', '$a').replaceAll('#B', '$b'),
            passageIds: [a, b],
            fingerprints: prints,
          ),
        ));
      }
      return (a, b);
    }

    testWidgets('finding 4: when one source goes, uncited text and claims that cite it go; the rest stays', (tester) async {
      await pumpApp(tester, overrides: instant);
      final c = _container(tester);
      final (a, _) = await seedTwoSources(c, [
        ('partial?', 'The delivery is Friday [[p:#A]]. The price is ₹12,000 [[p:#B]]. The Friday slot is confirmed.'),
        ('both?', 'Both calls agree on Monday [[p:#A]][[p:#B]]. The rate stays fixed [[p:#B]].'),
      ]);
      await _openMemory(tester);
      expect(find.textContaining('The Friday slot is confirmed'), findsOneWidget);
      expect(find.textContaining('Both calls agree on Monday'), findsOneWidget);

      c.read(askHistoryProvider).m.db.execute('DELETE FROM passage WHERE id = ?', [a]);
      c.read(memoryActionsProvider).refresh();
      await tester.pumpAndSettle();
      expect(find.textContaining('Friday'), findsNothing, reason: 'its claim and the uncited sentence go');
      expect(find.textContaining('The price is ₹12,000.'), findsOneWidget);
      expect(find.textContaining('Monday'), findsNothing, reason: 'a claim with one source gone goes');
      expect(find.textContaining('The rate stays fixed.'), findsOneWidget);
    });

    testWidgets('finding 5: a Memory refresh gives the rebuilt backend the session again', (tester) async {
      final backends = <_ResumeBackend>[];
      await pumpApp(tester, overrides: [
        askBackendProvider.overrideWith((ref) {
          final b = _ResumeBackend(SampleAskBackend(ref.watch(memoryRepoProvider), stepDelay: Duration.zero));
          backends.add(b);
          return b;
        }),
      ]);
      final c = _container(tester);
      c.read(askHistoryProvider).add(AskTurnRecord(
        conversationId: 'recent',
        question: 'A recent question',
        createdAt: DateTime.now().millisecondsSinceEpoch - 60000,
        answer: const AskTurnAnswer(status: AskTurnStatus.noAnswer, answerText: "I couldn't find that in your calls."),
      ));
      await _openMemory(tester);
      expect(backends.last.resumed?.map((t) => t.question), ['A recent question']);
      final before = backends.length;
      c.read(memoryActionsProvider).refresh();
      await tester.pumpAndSettle();
      expect(backends.length, greaterThan(before), reason: 'the refresh rebuilt the backend');
      expect(backends.last.resumed?.map((t) => t.question), ['A recent question']);
    });

    testWidgets('finding 5: coming back to Ask after the idle reset starts fresh', (tester) async {
      var now = DateTime.now();
      pinAppClock(() => now);
      addTearDown(() => pinAppClock(null));
      await pumpApp(tester, overrides: instant);
      final c = _container(tester);
      c.read(askHistoryProvider).add(AskTurnRecord(
        conversationId: 'recent',
        question: 'A recent question',
        createdAt: now.millisecondsSinceEpoch - 60000,
        answer: const AskTurnAnswer(status: AskTurnStatus.noAnswer, answerText: "I couldn't find that in your calls."),
      ));
      await _openMemory(tester);
      expect(find.text('A recent question'), findsOneWidget);
      await tester.tap(find.text('Calls'));
      await tester.pumpAndSettle();
      now = now.add(const Duration(minutes: 11));
      await _openMemory(tester);
      expect(find.text('A recent question'), findsNothing);
      expect(c.read(askControllerProvider), isEmpty);
    });

    testWidgets('finding 6: Retry asks about the same Person after the session was unbound', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      final ramesh = personNamed(c, 'Ramesh');
      c.read(askPersonProvider.notifier).set(ramesh);
      await tester.pumpAndSettle();
      await send(tester, 'any news?');
      held.finish(_retryable);
      await tester.pumpAndSettle();
      c.read(askPersonProvider.notifier).set(null);
      c.read(askControllerProvider.notifier).retry(c.read(askControllerProvider).single.id);
      held.finish(_retryable);
      await tester.pumpAndSettle();
      expect(held.asked, [ramesh, ramesh]);
      final saved = c.read(askHistoryProvider).conversation(c.read(askControllerProvider.notifier).conversationId).single;
      expect(saved.personId, ramesh);
    });

    testWidgets('finding 7: Settings counts and clears the Memory file while the screens show the Sample', (tester) async {
      await pumpApp(tester, overrides: instant);
      final c = _container(tester);
      final file = AskHistory(c.read(memoryDatabaseProvider));
      file.add(const AskTurnRecord(
        conversationId: 'real',
        question: 'A real question',
        createdAt: 1,
        answer: AskTurnAnswer(status: AskTurnStatus.noAnswer, answerText: "I couldn't find that in your calls."),
      ));
      expect(c.read(usingSampleProvider), isTrue);
      final semantics = tester.ensureSemantics();
      await tester.tap(find.byTooltip('Settings').first);
      await tester.pumpAndSettle();
      await dragUntilFound(tester, find.byKey(const Key('askHistoryCount')), find.byType(Scrollable).first);
      await tester.ensureVisible(find.byKey(const Key('clearAskHistory')));
      await tester.pumpAndSettle();
      expect(find.text('1 Ask question saved'), findsOneWidget);
      expect(
        tester.getSemantics(find.byKey(const Key('clearAskHistory'))),
        isSemantics(label: 'Clear Ask history', isButton: true, isEnabled: true),
      );
      await tester.tap(find.byKey(const Key('clearAskHistory')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirmClearAskHistory')));
      await tester.pumpAndSettle();
      expect(file.count(), 0);
      expect(find.text('0 Ask questions saved'), findsOneWidget);
      semantics.dispose();
    });
  });

  // Second review: each test fails without its fix.
  group('second review fixes', () {
    late _HeldBackend held;
    List<Override> heldOverride() => [askBackendProvider.overrideWith((ref) => held = _HeldBackend(ref.read(memoryRepoProvider)))];

    Future<void> send(WidgetTester tester, String q) async {
      await tester.enterText(find.byKey(const Key('askField')), q);
      await tester.pump();
      await tester.tap(find.byKey(const Key('askSend')));
      await tester.pump();
    }

    int personNamed(ProviderContainer c, String name) => c.read(peopleProvider).firstWhere((p) => p.title.startsWith(name)).id;

    Future<void> erase(WidgetTester tester, ProviderContainer c, String name, {bool private = false}) async {
      final id = personNamed(c, name);
      await c.read(memoryActionsProvider).runAsync((r) => private ? r.markPrivate(id) : r.deletePerson(id));
      await tester.pumpAndSettle();
    }

    testWidgets('finding 1: a question still running when anyone is erased is not shown, spoken or saved', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      final answer = (await SampleAskBackend(c.read(memoryRepoProvider), stepDelay: Duration.zero)
              .ask('What did the tile guy quote?')
              .toList())
          .whereType<AskAnswerEvent>()
          .single;
      await send(tester, 'What did the tile guy quote?');
      // Someone the answer does not cite: its evidence still looks live.
      await erase(tester, c, 'Mehta');
      expect(find.text(askMemoryChangedText), findsOneWidget, reason: 'the run stops at once');
      held.finish(answer);
      await tester.pumpAndSettle();
      expect(find.textContaining('Ramesh quoted'), findsNothing);
      expect(find.text(askMemoryChangedText), findsOneWidget);
      expect(c.read(askHistoryProvider).count(), 0);
      expectNoFakeWord(tester);
    });

    testWidgets('finding 3: Ask is unbound when its Person is marked Private outside the Person page', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      c.read(askPersonProvider.notifier).set(personNamed(c, 'Ramesh'));
      await tester.pumpAndSettle();
      await erase(tester, c, 'Ramesh', private: true);
      expect(c.read(askPersonProvider), isNull);
      await send(tester, 'any news?');
      expect(held.asked, [null], reason: 'not scoped to an id that names nobody');
    });

    testWidgets('finding 3: a store switch with nothing on screen unbinds Ask too', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      c.read(askPersonProvider.notifier).set(personNamed(c, 'Ramesh'));
      await tester.pumpAndSettle();
      final file = c.read(memoryDatabaseProvider);
      file.db.execute("INSERT INTO person(display_name, updated_at) VALUES ('Asha', 0)");
      file.db.execute(
        "INSERT INTO call(person_id, source_key, e164, direction, started_at) VALUES (?, 'real:1', '+919800000009', 'in', 1000)",
        [file.db.lastInsertRowId],
      );
      c.read(memoryActionsProvider).refresh();
      await tester.pumpAndSettle();
      expect(identical(c.read(askHistoryProvider).m, file), isTrue);
      expect(c.read(askPersonProvider), isNull);
    });

    testWidgets('finding 6: a draft is taken away once its answer\'s evidence changes', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      final db = c.read(askHistoryProvider).m;
      final p = db.db.select(
        'SELECT p.id, p.call_id, p.t_start_ms, p.text_original, c.started_at FROM passage p JOIN call c ON c.id = p.call_id '
        'WHERE c.source_key = ? ORDER BY p.idx LIMIT 1',
        [SampleKeys.ramesh],
      ).single;
      await send(tester, 'tile quote');
      held.finish(AskAnswerEvent(AskAnswer(
        text: 'Ramesh quoted ₹12,000 for 20 boxes.',
        citations: [
          Citation(
            callId: p['call_id'] as int,
            personName: 'Ramesh',
            callStartedAtMs: p['started_at'] as int,
            tStartMs: p['t_start_ms'] as int,
            quote: p['text_original'] as String,
          ),
        ],
        drafts: const [DraftAction(kind: DraftKind.whatsapp, title: 'WhatsApp to Ramesh', body: 'As discussed: 20 boxes.')],
      )));
      await tester.pumpAndSettle();
      expect(c.read(askHistoryProvider).count(), 1);
      expect(c.read(askControllerProvider).single.answer!.drafts, hasLength(1));
      db.db.execute('UPDATE passage SET text_original = ? WHERE id = ?', ['Kal baat karte hain.', p['id']]);
      c.read(memoryActionsProvider).refresh();
      await tester.pumpAndSettle();
      expect(c.read(askControllerProvider).single.answer!.text, ResolvedAskTurn.goneText);
      expect(c.read(askControllerProvider).single.answer!.drafts, isEmpty);
    });

    testWidgets('finding 7: a Retry still running when someone is erased saves nothing', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      await send(tester, 'tile quote');
      held.finish(_retryable);
      await tester.pumpAndSettle();
      c.read(askControllerProvider.notifier).retry(c.read(askControllerProvider).single.id);
      await tester.pump();
      await erase(tester, c, 'Mehta');
      expect(find.text(askMemoryChangedText), findsOneWidget);
      held.finish(const AskAnswerEvent(AskAnswer(text: 'A second try.', canRetry: true, asSources: true)));
      await tester.pumpAndSettle();
      expect(find.textContaining('A second try'), findsNothing);
      final saved = c.read(askHistoryProvider).conversation(c.read(askControllerProvider.notifier).conversationId).single;
      expect(saved.answer.answerText, 'These calls match your words.', reason: 'the row is left as it was');
    });

    testWidgets('finding 8: Back to Ask after the idle reset starts fresh', (tester) async {
      var now = DateTime.now();
      pinAppClock(() => now);
      addTearDown(() => pinAppClock(null));
      await pumpApp(tester, overrides: instant);
      await _openMemory(tester);
      await _ask(tester, 'What did the tile guy quote?');
      final c = _container(tester);
      expect(c.read(askControllerProvider), hasLength(1));
      await tester.tap(find.byTooltip('Settings').first);
      await tester.pumpAndSettle();
      now = now.add(const Duration(minutes: 11));
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(c.read(askControllerProvider), isEmpty);
    });

    testWidgets('finding 8: a clock that jumped back ends the session', (tester) async {
      var now = DateTime.now();
      pinAppClock(() => now);
      addTearDown(() => pinAppClock(null));
      await pumpApp(tester, overrides: instant);
      await _openMemory(tester);
      await _ask(tester, 'What did the tile guy quote?');
      final c = _container(tester);
      now = now.subtract(const Duration(minutes: 20));
      c.read(askControllerProvider.notifier).opened();
      await tester.pumpAndSettle();
      expect(c.read(askControllerProvider), isEmpty);
    });
  });

  test('finding 9: an answer citing a call with no Passages left is not stored or shown', () {
    final db = MemoryDatabase.inMemory();
    addTearDown(db.close);
    db.db.execute("INSERT INTO person(id, display_name, updated_at) VALUES (1, 'Raju', 0)");
    db.db.execute("INSERT INTO call(id, person_id, source_key, e164, direction, started_at) VALUES (1, 1, 'k', '+919800000002', 'in', 1000)");
    const cite = Citation(callId: 1, personName: 'Raju', callStartedAtMs: 1000, tStartMs: 500, quote: 'Parcel kal aayega.');
    const a = AskAnswer(text: 'The parcel comes tomorrow.', citations: [cite]);
    expect(askTurnAnswerFromCitations(a, db), isNull);
    db.db.execute('INSERT INTO passage(id, call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original) '
        "VALUES (9, 1, 1, 0, 0, 1, 2000, 3000, 'Parcel kal aayega.')");
    expect(askTurnAnswerFromCitations(a, db)!.passageIds, [9], reason: 'a moment before the first Passage opens it');
  });

  test('finding 10: the Settings count survives a store that cannot be read', () {
    final c = ProviderContainer(overrides: [askHistoryProvider.overrideWith((ref) => throw StateError('closed'))]);
    addTearDown(c.dispose);
    expect(c.read(askHistoryCountProvider), 0);
  });
}
