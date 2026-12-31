import 'dart:async';
import 'dart:typed_data';

import 'package:callsathi/data/ask_backend.dart';
import 'package:callsathi/data/clock.dart';
import 'package:callsathi/data/sample_data.dart' show SampleKeys;
import 'package:callsathi/data/ask_history.dart';
import 'package:callsathi/data/core_ask_backend.dart';
import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/memory/ask_controller.dart';
import 'package:callsathi/features/memory/ask_history_screen.dart';
import 'package:callsathi/platform/voice_ask.dart';
import 'package:callsathi_core/ask.dart' as core show AskAnswer, AskOutcome, AskService, CitationChip, CitationKind, CitationPart, TextPart;
import 'package:callsathi_core/ask.dart' show ConfirmCheck, SpeechToEnglish, VoiceQuestion;
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:record/record.dart';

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
  await openTab(tester, 'Ask');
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
    // A Sample backend's steps are canned: no time is shown for them.
    expect(find.text('1 step'), findsOneWidget);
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

  testWidgets('a renamed Person has the new name in the answers on screen', (tester) async {
    await pumpApp(tester, overrides: instant);
    await _openMemory(tester);
    await _ask(tester, 'courier');
    await _ask(tester, 'What did the courier say?');
    final c = _container(tester);
    List<AskTurn> turns() => c.read(askControllerProvider);
    final before = turns();
    c.read(memoryActionsProvider).refresh();
    await tester.pumpAndSettle();
    expect(identical(turns().first, before.first) && identical(turns().last, before.last), isTrue, reason: 'nothing changed');

    final raju = c.read(peopleProvider).firstWhere((p) => p.displayName == 'Raju');
    await c.read(memoryActionsProvider).runAsync((r) async => r.editPerson(raju.id, name: 'Suresh', role: 'milkman'));
    await tester.pumpAndSettle();
    expect(turns().first.people!.people.map((p) => p.label), ['Suresh, milkman']);
    expect(turns().last.answer!.options.map((o) => o.personName), everyElement('Suresh'));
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
      await tester.pumpAndSettle();
      expect(held.asked, hasLength(1), reason: 'the Retry does not run at all');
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
      await openTab(tester, 'Calls');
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

  // Third review: each test fails without its fix.
  group('third review fixes', () {
    late _HeldBackend held;
    List<Override> heldOverride() => [askBackendProvider.overrideWith((ref) => held = _HeldBackend(ref.read(memoryRepoProvider)))];
    late _CountVoice voice;
    setUp(() => voice = _CountVoice());
    List<Override> withVoice(List<Override> o) =>
        [...o, voiceAskAvailableProvider.overrideWithValue(true), voiceAskProvider.overrideWithValue(voice)];

    Future<void> send(WidgetTester tester, String q) async {
      await tester.enterText(find.byKey(const Key('askField')), q);
      await tester.pump();
      await tester.tap(find.byKey(const Key('askSend')));
      await tester.pump();
    }

    int personNamed(ProviderContainer c, String name) => c.read(peopleProvider).firstWhere((p) => p.title.startsWith(name)).id;

    Future<void> erase(WidgetTester tester, ProviderContainer c, String name) async {
      final id = personNamed(c, name);
      await c.read(memoryActionsProvider).runAsync((r) => r.deletePerson(id));
      await tester.pumpAndSettle();
    }

    /// A cited moment in one of Ramesh's sample Passages, and that Passage.
    (Citation, int) rameshCite(ProviderContainer c) {
      final p = c.read(askHistoryProvider).m.db.select(
        'SELECT p.id, p.call_id, p.t_start_ms, p.text_original, c.started_at FROM passage p JOIN call c ON c.id = p.call_id '
        'WHERE c.source_key = ? ORDER BY p.idx LIMIT 1',
        [SampleKeys.ramesh],
      ).single;
      return (
        Citation(
          callId: p['call_id'] as int,
          personName: 'Ramesh',
          callStartedAtMs: p['started_at'] as int,
          tStartMs: p['t_start_ms'] as int,
          quote: p['text_original'] as String,
        ),
        p['id'] as int,
      );
    }

    test('finding 1: stopping while the speech engine is being set up keeps it silent', () async {
      final tts = _GateTts();
      final v = VoiceAsk(stt: _NoStt(), recorder: _NoRecorder(), tts: tts);
      final speaking = v.speak('Ramesh quoted 12,000 rupees.');
      await Future<void>.delayed(Duration.zero);
      await v.stopSpeaking();
      tts.gate.complete();
      await speaking;
      expect(tts.said, isEmpty);
      expect(v.state, VoiceAskState.idle);
      await v.speak('Next answer.');
      expect(tts.said, ['Next answer.'], reason: 'a later answer is still read');
    });

    testWidgets('finding 1: a new session stops reading out the last answer', (tester) async {
      await pumpApp(tester, overrides: withVoice(instant));
      await _openMemory(tester);
      final c = _container(tester);
      c.read(askControllerProvider.notifier).ask('What did the tile guy quote?', byVoice: true);
      await tester.pumpAndSettle();
      expect(voice.said, isNotEmpty);
      final before = voice.stops;
      c.read(askControllerProvider.notifier).historyDeleted(); // Settings Clear, History delete
      expect(voice.stops, before + 1);
    });

    testWidgets('finding 1: an answer redrawn because its source changed stops being read', (tester) async {
      await pumpApp(tester, overrides: withVoice(instant));
      await _openMemory(tester);
      final c = _container(tester);
      c.read(askControllerProvider.notifier).ask('What did the tile guy quote?', byVoice: true);
      await tester.pumpAndSettle();
      final saved = c.read(askHistoryProvider).conversation(c.read(askControllerProvider.notifier).conversationId).single;
      final before = voice.stops;
      for (final id in saved.answer.passageIds) {
        c.read(askHistoryProvider).m.db.execute('UPDATE passage SET text_original = ? WHERE id = ?', ['Kal baat karte hain.', id]);
      }
      c.read(memoryActionsProvider).refresh();
      await tester.pumpAndSettle();
      expect(find.text(ResolvedAskTurn.goneText), findsOneWidget);
      expect(voice.stops, greaterThan(before));
    });

    testWidgets('finding 2: deleting the bound Person mid-question ends the session, question and all', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      c.read(askPersonProvider.notifier).set(personNamed(c, 'Ramesh'));
      await tester.pumpAndSettle();
      await send(tester, 'What did Ramesh quote?');
      await erase(tester, c, 'Ramesh');
      expect(c.read(askControllerProvider), isEmpty);
      expect(c.read(askPersonProvider), isNull);
      expect(find.text('What did Ramesh quote?'), findsNothing);
    });

    testWidgets('finding 2: a Retry whose result names an erased Person goes with its row', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      await send(tester, 'Ramesh');
      held.finish(_retryable);
      await tester.pumpAndSettle();
      final history = c.read(askHistoryProvider);
      expect(history.count(), 1);
      c.read(askControllerProvider.notifier).retry(c.read(askControllerProvider).single.id);
      await tester.pump();
      held.open!.add(AskPeopleEvent([c.read(memoryRepoProvider).person(personNamed(c, 'Ramesh'))!]));
      await tester.pump();
      await erase(tester, c, 'Ramesh');
      expect(c.read(askControllerProvider), isEmpty);
      expect(history.count(), 0, reason: 'the row goes, not only the run');
    });

    testWidgets('finding 2: a turn stopped by an erase hides its question and has no Retry', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      await send(tester, 'What did Ramesh quote?');
      await erase(tester, c, 'Mehta');
      expect(find.text(askMemoryChangedText), findsOneWidget);
      expect(find.text('What did Ramesh quote?'), findsNothing);
      expect(find.text('Retry'), findsNothing);
      c.read(askControllerProvider.notifier).retry(c.read(askControllerProvider).single.id);
      expect(held.asked, hasLength(1), reason: 'its scope is forgotten');
      expectNoFakeWord(tester);
    });

    testWidgets('finding 4: a step that arrives after an erase is not shown', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      await send(tester, 'tile quote');
      // Another engine erased someone; the screens have not refreshed yet.
      c.read(askHistoryProvider).forgetPerson(999999);
      held.open!.add(const AskStepEvent(
          AgentStep(index: 0, kind: AgentStepKind.toolCall, label: "Finding person: 'Ramesh', 1 found", elapsedMs: 1)));
      await tester.pump();
      final t = c.read(askControllerProvider).single;
      expect(t.steps, isEmpty);
      expect(t.error, askMemoryChangedText);
    });

    testWidgets('finding 5: a Retry whose sources changed keeps its saved row', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      await send(tester, 'tile quote');
      held.finish(_retryable);
      await tester.pumpAndSettle();
      final history = c.read(askHistoryProvider);
      c.read(askControllerProvider.notifier).retry(c.read(askControllerProvider).single.id);
      await tester.pump();
      final (cite, passage) = rameshCite(c);
      held.open!.add(AskAnswerEvent(AskAnswer(text: 'Ramesh quoted ₹12,000.', citations: [cite])));
      await tester.pump();
      // Reprocessed in another engine before the save; no refresh yet.
      history.m.db.execute('UPDATE passage SET text_original = ? WHERE id = ?', ['Kal baat karte hain.', passage]);
      await held.open!.close();
      await tester.pumpAndSettle();
      expect(history.count(), 1);
      expect(history.conversation(c.read(askControllerProvider.notifier).conversationId).single.answer.answerText,
          'These calls match your words.');
      expect(c.read(askControllerProvider).single.error, askMemoryChangedText);
    });

    testWidgets('finding 6: Undo does not bind again after an erase', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      final ramesh = personNamed(c, 'Ramesh');
      final person = c.read(askPersonProvider.notifier)..set(ramesh);
      person.set(null); // "Ask about everyone"
      c.read(askHistoryProvider).forgetPerson(999999);
      person.restore(ramesh); // Undo
      expect(c.read(askPersonProvider), isNull);
    });

    testWidgets('finding 6: an id that now names someone else is not asked about', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      final ramesh = personNamed(c, 'Ramesh');
      c.read(askPersonProvider.notifier).set(ramesh);
      await tester.pumpAndSettle();
      // An erase, then SQLite gives the id to a new caller; no refresh yet.
      final db = c.read(askHistoryProvider).m;
      c.read(askHistoryProvider).forgetPerson(999999);
      db.db.execute('DELETE FROM person_phone WHERE person_id = ?', [ramesh]);
      db.db.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', ['+919811111111', ramesh]);
      await send(tester, 'any news?');
      expect(held.asked, [null]);
    });

    test('finding 9: a citation whose own Passage is gone does not borrow another one', () {
      final db = MemoryDatabase.inMemory();
      addTearDown(db.close);
      db.db.execute("INSERT INTO person(id, display_name, updated_at) VALUES (1, 'Ramesh', 0)");
      db.db.execute("INSERT INTO call(id, person_id, source_key, e164, direction, started_at) VALUES (1, 1, 'k', '+919800000002', 'in', 1000)");
      for (final (id, from, to, text) in [(1, 0, 1000, 'Bees box ka barah hazaar.'), (2, 5000, 6000, 'Parson tak delivery.')]) {
        db.db.execute('INSERT INTO passage(id, call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original) '
            'VALUES (?, 1, 1, ?, 0, 1, ?, ?, ?)', [id, id - 1, from, to, text]);
      }
      AskAnswer at(int ms, String quote) => AskAnswer(
          text: 'x', citations: [Citation(callId: 1, personName: 'Ramesh', callStartedAtMs: 1000, tStartMs: ms, quote: quote)]);
      expect(askTurnAnswerFromCitations(at(5500, 'Parson tak delivery.'), db)!.passageIds, [2]);
      db.db.execute('DELETE FROM passage WHERE id = 2');
      expect(askTurnAnswerFromCitations(at(5500, 'Parson tak delivery.'), db), isNull, reason: 'not the earlier Passage');
      db.db.execute('INSERT INTO passage(id, call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original) '
          "VALUES (2, 1, 1, 1, 0, 1, 5000, 6000, 'Parson tak delivery.')");
      db.db.execute('DELETE FROM passage WHERE id = 1');
      expect(askTurnAnswerFromCitations(at(500, 'Bees box ka barah hazaar.'), db), isNull, reason: 'not the later Passage');
    });

    testWidgets('finding 10: a screen pushed over an idle Ask leaves it until Back', (tester) async {
      var now = DateTime.now();
      pinAppClock(() => now);
      addTearDown(() => pinAppClock(null));
      await pumpApp(tester, overrides: instant);
      await _openMemory(tester);
      await _ask(tester, 'What did the tile guy quote?');
      final c = _container(tester);
      now = now.add(const Duration(minutes: 11));
      await tester.tap(find.byTooltip('Settings').first);
      await tester.pumpAndSettle();
      expect(c.read(askControllerProvider), hasLength(1), reason: 'Ask is not on screen');
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(c.read(askControllerProvider), isEmpty);
    });

    testWidgets('finding 11: Settings counts and clears Sample questions after the first real call', (tester) async {
      await pumpApp(tester, overrides: instant);
      await _openMemory(tester);
      await _ask(tester, 'What did the tile guy quote?');
      final c = _container(tester);
      final sample = AskHistory(c.read(sampleDatabaseProvider));
      expect(sample.count(), 1);
      final file = c.read(memoryDatabaseProvider);
      file.db.execute("INSERT INTO person(display_name, updated_at) VALUES ('Asha', 0)");
      file.db.execute(
        "INSERT INTO call(person_id, source_key, e164, direction, started_at) VALUES (?, 'real:1', '+919800000009', 'in', 1000)",
        [file.db.lastInsertRowId],
      );
      c.read(memoryActionsProvider).refresh();
      await tester.pumpAndSettle();
      expect(c.read(usingSampleProvider), isFalse);
      await tester.tap(find.byTooltip('Settings').first);
      await tester.pumpAndSettle();
      await dragUntilFound(tester, find.byKey(const Key('askHistoryCount')), find.byType(Scrollable).first);
      await tester.ensureVisible(find.byKey(const Key('clearAskHistory')));
      await tester.pumpAndSettle();
      expect(find.text('1 Ask question saved'), findsOneWidget);
      await tester.tap(find.byKey(const Key('clearAskHistory')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirmClearAskHistory')));
      await tester.pumpAndSettle();
      expect(sample.count(), 0);
    });
  });

  // Fourth review: each test fails without its fix.
  group('fourth review fixes', () {
    late _HeldBackend held;
    List<Override> heldOverride() => [askBackendProvider.overrideWith((ref) => held = _HeldBackend(ref.read(memoryRepoProvider)))];

    Future<void> send(WidgetTester tester, String q) async {
      await tester.enterText(find.byKey(const Key('askField')), q);
      await tester.pump();
      await tester.tap(find.byKey(const Key('askSend')));
      await tester.pump();
    }

    int personNamed(ProviderContainer c, String name) => c.read(peopleProvider).firstWhere((p) => p.title.startsWith(name)).id;

    test('finding 1: a newer answer stops the older one, so a later stop still reaches the engine', () async {
      final tts = _PlayTts();
      final v = VoiceAsk(stt: _NoStt(), recorder: _OkRecorder(), tts: tts);
      unawaited(v.speak('Ramesh quoted 12,000 rupees.'));
      await Future<void>.delayed(Duration.zero);
      // An engine that is busy skips a new text: the older answer is stopped first.
      unawaited(v.speak('Sunil said Friday.'));
      await Future<void>.delayed(Duration.zero);
      expect(tts.playing, 'Sunil said Friday.');
      await v.stopSpeaking();
      expect(tts.playing, isNull, reason: 'the stop reached the engine');
    });

    test('finding 1: an answer still being set up when Ask closes is never read', () async {
      final tts = _GateTts();
      final v = VoiceAsk(stt: _NoStt(), recorder: _OkRecorder(), tts: tts);
      final speaking = v.speak('Ramesh quoted 12,000 rupees.');
      await Future<void>.delayed(Duration.zero);
      final closing = v.dispose();
      tts.gate.complete();
      await speaking;
      await closing;
      expect(tts.said, isEmpty);
    });

    testWidgets('finding 3: Retry on a turn whose run started before an erase does not ask again', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      await send(tester, 'What did Ramesh quote?');
      c.read(askHistoryProvider).forgetPerson(999999); // Another engine; no refresh yet.
      c.read(askControllerProvider.notifier).retry(c.read(askControllerProvider).single.id);
      await tester.pump();
      expect(held.asked, hasLength(1));
      expect(c.read(askControllerProvider).single.error, askMemoryChangedText);
    });

    testWidgets('finding 3: Retry about a Person whose id now names someone else does not run', (tester) async {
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
      final db = c.read(askHistoryProvider).m;
      db.db.execute('DELETE FROM person_phone WHERE person_id = ?', [ramesh]);
      db.db.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', ['+919811111111', ramesh]);
      c.read(askControllerProvider.notifier).retry(c.read(askControllerProvider).single.id);
      await tester.pump();
      expect(held.asked, [ramesh]);
    });

    testWidgets('finding 3: Clear does not keep Ask bound to an id that names someone else', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      final ramesh = personNamed(c, 'Ramesh');
      c.read(askPersonProvider.notifier).set(ramesh);
      await tester.pumpAndSettle();
      final db = c.read(askHistoryProvider).m;
      c.read(askHistoryProvider).forgetPerson(999999);
      db.db.execute('DELETE FROM person_phone WHERE person_id = ?', [ramesh]);
      db.db.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', ['+919811111111', ramesh]);
      c.read(askControllerProvider.notifier).historyDeleted();
      expect(c.read(askPersonProvider), isNull);
    });

    testWidgets('finding 6: Undo after a new session does not bind again', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      final ramesh = personNamed(c, 'Ramesh');
      final person = c.read(askPersonProvider.notifier)..set(ramesh);
      person.set(null, keepUndo: true); // "Ask about everyone"
      c.read(askControllerProvider.notifier).newConversation();
      person.restore(ramesh); // Undo on the snack bar still open
      expect(c.read(askPersonProvider), isNull);
    });

    testWidgets('finding 6: a number added to the bound Person keeps Ask bound after an unrelated erase', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      final ramesh = personNamed(c, 'Ramesh');
      c.read(askPersonProvider.notifier).set(ramesh);
      await tester.pumpAndSettle();
      c.read(askHistoryProvider).m.db.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', ['+919811111112', ramesh]);
      final mehta = personNamed(c, 'Mehta');
      await c.read(memoryActionsProvider).runAsync((r) => r.deletePerson(mehta));
      await tester.pumpAndSettle();
      expect(c.read(askPersonProvider), ramesh);
    });

    testWidgets('finding 6: a session restored at start is not bound once a new one began', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      final c = _container(tester);
      final ramesh = personNamed(c, 'Ramesh');
      c.read(askHistoryProvider).add(AskTurnRecord(
        conversationId: 'recent',
        question: 'any news?',
        createdAt: appNow().millisecondsSinceEpoch - 60000,
        personId: ramesh,
        answer: const AskTurnAnswer(status: AskTurnStatus.noAnswer, answerText: "I couldn't find that in your calls."),
      ));
      c.read(askControllerProvider);
      c.read(askControllerProvider.notifier).newConversation();
      await tester.pump();
      expect(c.read(askPersonProvider), isNull);
    });

    testWidgets('finding 7: a Retry that failed after its result named an erased Person goes with its row', (tester) async {
      await pumpApp(tester, overrides: heldOverride());
      await _openMemory(tester);
      final c = _container(tester);
      await send(tester, 'Ramesh');
      held.finish(_retryable);
      await tester.pumpAndSettle();
      final history = c.read(askHistoryProvider);
      expect(history.count(), 1);
      c.read(askControllerProvider.notifier).retry(c.read(askControllerProvider).single.id);
      await tester.pump();
      final ramesh = personNamed(c, 'Ramesh');
      held.open!.add(AskPeopleEvent([c.read(memoryRepoProvider).person(ramesh)!]));
      await tester.pump();
      // Erased by another engine; the screens have not refreshed yet.
      history.forgetPerson(ramesh);
      history.m.db.execute('DELETE FROM person WHERE id = ?', [ramesh]);
      held.open!.addError(StateError('offline'));
      await held.open!.close();
      await tester.pump();
      expect(history.count(), 0);
      expect(c.read(askControllerProvider), isEmpty);
    });

    test('finding 9: Passages that touch: the one holding the quote, or none', () {
      final db = MemoryDatabase.inMemory();
      addTearDown(db.close);
      db.db.execute("INSERT INTO person(id, display_name, updated_at) VALUES (1, 'Ramesh', 0)");
      db.db.execute("INSERT INTO call(id, person_id, source_key, e164, direction, started_at) VALUES (1, 1, 'k', '+919800000002', 'in', 1000)");
      for (final (id, from, to, text) in [(1, 0, 1000, 'Hello ji.'), (2, 1000, 2000, 'Barah hazaar.')]) {
        db.db.execute('INSERT INTO passage(id, call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original) '
            'VALUES (?, 1, 1, ?, 0, 1, ?, ?, ?)', [id, id - 1, from, to, text]);
      }
      const a = AskAnswer(
          text: 'x', citations: [Citation(callId: 1, personName: 'Ramesh', callStartedAtMs: 1000, tStartMs: 1000, quote: 'Barah hazaar.')]);
      expect(askTurnAnswerFromCitations(a, db)!.passageIds, [2]);
      db.db.execute('DELETE FROM passage WHERE id = 2');
      expect(askTurnAnswerFromCitations(a, db), isNull);
    });
  });
}

/// Records what it reads aloud and every stop.
class _CountVoice extends VoiceAsk {
  _CountVoice() : super(stt: _NoStt(), recorder: _NoRecorder(), tts: _NoTts());
  final said = <String>[];
  var stops = 0;
  @override
  Future<void> speak(String text) async => said.add(text);
  @override
  Future<void> stopSpeaking() async => stops++;
  @override
  Future<void> dispose() async {}
}

/// A speech engine whose set-up waits for [gate].
class _GateTts implements FlutterTts {
  final gate = Completer<void>();
  final said = <String>[];
  @override
  Future<dynamic> awaitSpeakCompletion(bool awaitCompletion) async => 1;
  @override
  Future<dynamic> isLanguageAvailable(String language) async => true;
  @override
  Future<dynamic> setLanguage(String language) async {
    await gate.future;
    return 1;
  }

  @override
  Future<dynamic> setSpeechRate(double rate) async => 1;
  @override
  Future<dynamic> speak(String text, {bool focus = false}) async {
    said.add(text);
    return 1;
  }

  @override
  Future<dynamic> stop() async => 1;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoTts implements FlutterTts {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoStt implements SpeechToEnglish {
  @override
  Future<VoiceQuestion> translate(Uint8List audio, {required String filename}) => throw UnimplementedError();
}

class _NoRecorder implements AudioRecorder {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// An engine that plays one text at a time and, like Android's, skips a
/// new one while busy. [playing] is what it is reading now.
class _PlayTts implements FlutterTts {
  String? playing;
  Completer<void>? _done;
  @override
  Future<dynamic> awaitSpeakCompletion(bool awaitCompletion) async => 1;
  @override
  Future<dynamic> isLanguageAvailable(String language) async => true;
  @override
  Future<dynamic> setLanguage(String language) async => 1;
  @override
  Future<dynamic> setSpeechRate(double rate) async => 1;
  @override
  Future<dynamic> speak(String text, {bool focus = false}) async {
    if (playing != null) return 0;
    playing = text;
    await (_done = Completer<void>()).future;
    return 1;
  }

  @override
  Future<dynamic> stop() async {
    playing = null;
    _done?.complete();
    _done = null;
    return 1;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OkRecorder implements AudioRecorder {
  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
